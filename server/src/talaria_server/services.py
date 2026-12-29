from __future__ import annotations

import asyncio
import json
import logging
import mimetypes
import os
import uuid
from contextlib import suppress
from pathlib import Path
from typing import Any

from talaria_server.config import Settings
from talaria_server.db import Event, Repository, utc_now
from talaria_server.events import EventBus
from talaria_server.hermes import HermesError

from .db.repository import public_attachment
from .interactions import build_interaction_receipt
from .turns import ChatService, Conflict
from .wakeup import WakeupService

logger = logging.getLogger("talaria.services")

HERMES_HEALTH_POLL_SECONDS = 25.0


class NotFound(LookupError):
    pass


class StaleFeedbackConflict(Conflict):
    def __init__(self, message: str, item: dict[str, Any]):
        super().__init__(message)
        self.item = item


class Services:
    def __init__(
        self,
        settings: Settings,
        repo: Repository,
        bus: EventBus,
        hermes: Any,
        commands: Any,
    ) -> None:
        self.settings = settings
        self.repo = repo
        self.bus = bus
        self.hermes = hermes
        self.commands = commands
        self.chat = ChatService(self)
        self.wakeup = WakeupService(self)
        self.health_poll_interval = HERMES_HEALTH_POLL_SECONDS
        self._health_state: dict[str, Any] = {"status": "unknown", "reachable": False}
        self._health_initialized = False
        self._health_task: asyncio.Task | None = None

    async def close(self) -> None:
        await self.stop_health_monitor()
        await self.wakeup.close()
        await self.chat.close()
        with suppress(Exception):
            await self.commands.close()
        with suppress(Exception):
            await self.hermes.close()

    # --------------------------------------------------------------- hermes health
    async def _read_hermes_health(self) -> dict[str, Any]:
        health: dict[str, Any] = {"status": "unknown", "reachable": False}
        if hasattr(self.hermes, "health"):
            try:
                result = await self.hermes.health()
                if isinstance(result, dict):
                    health = {
                        "status": str(result.get("status") or "unknown"),
                        "reachable": bool(result.get("reachable")),
                    }
                    if result.get("error"):
                        health["error"] = str(result["error"])[:300]
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001 - health probe must stay lightweight
                health = {
                    "status": "unreachable",
                    "reachable": False,
                    "error": (str(exc) or type(exc).__name__)[:300],
                }
        return health

    def server_health_payload(self, health: dict[str, Any] | None = None) -> dict[str, Any]:
        current = health if health is not None else self._health_state
        payload: dict[str, Any] = {
            "hermes_reachable": bool(current.get("reachable")),
            "hermes_status": str(current.get("status") or "unknown"),
        }
        if current.get("error"):
            payload["error"] = str(current["error"])
        return payload

    async def probe_hermes_health(self) -> dict[str, Any]:
        health = await self._read_hermes_health()
        previous = self._health_state
        self._health_state = health
        changed = (
            bool(previous.get("reachable")) != bool(health.get("reachable"))
            or str(previous.get("status") or "unknown")
            != str(health.get("status") or "unknown")
        )
        if self._health_initialized and changed:
            await self.emit("server.health", self.server_health_payload(health))
        self._health_initialized = True
        return dict(health)

    def start_health_monitor(self) -> None:
        if self._health_task is not None and not self._health_task.done():
            return
        self._health_task = asyncio.create_task(
            self._health_monitor_loop(), name="talaria-hermes-health"
        )

    async def stop_health_monitor(self) -> None:
        task = self._health_task
        self._health_task = None
        if task is not None and not task.done():
            task.cancel()
            with suppress(asyncio.CancelledError, Exception):
                await task

    async def _health_monitor_loop(self) -> None:
        while True:
            try:
                await asyncio.sleep(self.health_poll_interval)
                await self.probe_hermes_health()
            except asyncio.CancelledError:
                raise
            except Exception:  # noqa: BLE001 - keep monitor alive
                logger.exception("Hermes health probe failed")

    async def emit(
        self,
        type: str,
        payload: dict[str, Any] | None = None,
        notify: dict[str, Any] | None = None,
    ) -> Event:
        return await self.bus.emit(self.repo, type, payload=payload or {}, notify=notify)

    async def list_commands(self) -> list[dict[str, Any]]:
        if not self.commands.bridge_client:
            return [
                {"name": name, "description": desc, "source": "local", "args": ""}
                for name, desc in (
                    ("new", "新对话段落"),
                    ("status", "连接与回合状态"),
                    ("help", "列出可用指令"),
                )
            ]
        return await self.commands.list_commands(hermes_client=self.hermes)

    async def execute_command(self, command_text: str) -> dict[str, Any]:
        if self.chat.admission.locked():
            raise Conflict("正在处理其他请求，请稍后再试")
        async with self.chat.admission:
            try:
                async with asyncio.timeout(15):
                    return await self._execute_command(command_text)
            except TimeoutError as exc:
                raise HermesError("指令超时，执行结果未知，请先核对") from exc

    async def _execute_command(self, command_text):
        stripped = command_text.strip()
        name = stripped.split(maxsplit=1)[0].lower()
        active = await self.repo.get_or_create_active_segment()

        if len(stripped.splitlines()) != 1:
            raise Conflict("请分开发送指令")
        if self.chat._active and (self.commands.bridge_client or name not in {"/status", "/help"}):
            raise Conflict("请等待当前回合结束或先停止生成")
        if name == "/new":
            async with self.repo.db.transaction() as conn:
                new_segment = await self.repo.create_segment()
                await conn.execute(
                    "INSERT INTO segment_keys VALUES (?,?)",
                    (
                        new_segment["id"],
                        self.settings.hermes_session_key + "-" + new_segment["external_id"],
                    ),
                )
            label = "── 新对话段落 ──"
            divider = await self.repo.add_message(
                new_segment["id"], "system", label, source_type="system"
            )
            await self.emit(
                "chat.divider",
                {
                    "kind": "new",
                    "label": label,
                    "message": divider,
                    "message_id": divider["id"],
                    "segment_id": new_segment["id"],
                },
            )
            return {
                "message": divider,
                "divider": {"kind": "new", "label": label},
                "segment_id": new_segment["id"],
            }

        command_id = f"cmd-{uuid.uuid4().hex}"
        try:
            if self.commands.bridge_client:
                result = await self.commands.execute(
                    command_text,
                    message_id=command_id,
                    segment_external_id=active["external_id"],
                    session_key=await self.chat.session_key(active),
                )
            elif name == "/help":
                result = {
                    "reply": "Talaria 本地指令\n\n"
                    + "\n".join(
                        f"- /{c['name']} · {c['description']}" for c in await self.list_commands()
                    )
                }
            elif name == "/status":
                health = await self.hermes.health() if hasattr(self.hermes, "health") else {}
                result = {
                    "reply": f"Talaria 本地状态 · Hermes {health.get('status', '未知')} · "
                    f"配置模型 {self.settings.hermes_model} · 待完成 {len(self.chat._active)} 轮"
                }
            else:
                raise HermesError(f"未配置指令桥，暂不支持 {name}。输入 /help 查看可用指令")
        except HermesError:
            raise
        except Exception as exc:
            raise HermesError(str(exc)) from exc

        reply = str(result.get("reply") or "")
        if not reply and isinstance(result.get("message"), dict):
            reply = str(result["message"].get("content_md") or "")
        if not reply.strip():
            raise HermesError("指令未返回有效结果")
        feedback = await self.repo.add_message(active["id"], "system", reply, source_type="command")
        await self.emit("chat.message", {"message": feedback, "message_id": feedback["id"]})
        payload: dict[str, Any] = {"message": feedback, "segment_id": active["id"]}

        if name in {"/compact", "/compress"} and result.get("success") is True:
            label = "── 上下文已压缩 ──"
            divider = await self.repo.add_message(active["id"], "system", label, source_type="system")
            await self.emit(
                "chat.divider",
                {
                    "kind": "compact",
                    "label": label,
                    "message": divider,
                    "message_id": divider["id"],
                    "segment_id": active["id"],
                },
            )
            payload["divider"] = {"kind": "compact", "label": label}
        return payload

    async def save_attachment(
        self,
        filename: str,
        mime_type: str | None,
        data: bytes,
    ) -> dict[str, Any]:
        if len(data) > self.settings.max_attachment_bytes:
            raise ValueError("attachment too large")
        safe_name = Path(filename or "file").name or "file"
        attachment_id = uuid.uuid4().hex
        suffix = Path(safe_name).suffix[:20]
        base_mime, _, mime_params = (mime_type or "").partition(";")
        cleaned_mime = base_mime.strip().lower()
        cleaned_params = mime_params.strip()
        if not cleaned_mime or cleaned_mime == "application/octet-stream":
            guessed_type, guessed_encoding = mimetypes.guess_type(safe_name)
            if guessed_encoding:
                encoding_mime_map = {
                    "gzip": "application/gzip",
                    "bzip2": "application/x-bzip2",
                    "xz": "application/x-xz",
                    "compress": "application/x-compress",
                    "br": "application/x-brotli",
                }
                type_ = encoding_mime_map.get(guessed_encoding.lower(), "application/octet-stream")
            else:
                type_ = guessed_type or "application/octet-stream"
        else:
            type_ = f"{cleaned_mime}; {cleaned_params}" if cleaned_params else cleaned_mime
        kind = "image" if type_.partition(";")[0].strip().lower().startswith("image/") else "file"
        dir_existed = self.settings.attachments_dir.exists()
        self.settings.attachments_dir.mkdir(parents=True, exist_ok=True)
        if not dir_existed and os.name == "posix":
            os.chmod(self.settings.attachments_dir, 0o750)
        path = self.settings.attachments_dir / f"{attachment_id}{suffix}"
        if os.name == "posix":
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o640)
            with os.fdopen(fd, "wb") as f:
                f.write(data)
            os.chmod(path, 0o640)
        else:
            path.write_bytes(data)
        meta = await self.repo.add_attachment(
            attachment_id, safe_name, type_, len(data), str(path), kind
        )
        return {
            "id": meta["id"],
            "filename": meta["filename"],
            "mime_type": meta["mime_type"],
            "size": meta["size"],
            "kind": meta["kind"],
            "created_at": meta["created_at"],
            "url": f"/api/v1/attachments/{meta['id']}",
        }

    async def get_attachment(self, attachment_id: str) -> dict[str, Any]:
        meta = await self.repo.get_attachment(attachment_id)
        if meta is None:
            raise NotFound(attachment_id)
        return meta

    async def upload_profile_avatar(
        self,
        filename: str,
        mime_type: str | None,
        data: bytes,
    ) -> dict[str, Any]:
        mime = (mime_type or "").partition(";")[0].strip().lower()
        if mime in {"", "application/octet-stream"}:
            mime = mimetypes.guess_type(filename)[0] or ""
        # Validate before save_attachment creates either a file or a database row.
        signatures = {
            "image/png": data.startswith(b"\x89PNG\r\n\x1a\n"),
            "image/jpeg": data.startswith(b"\xff\xd8\xff"),
            "image/gif": data.startswith((b"GIF87a", b"GIF89a")),
            "image/webp": data.startswith(b"RIFF") and data[8:12] == b"WEBP",
        }
        if not signatures.get(mime):
            raise ValueError("头像必须为 PNG、JPEG、GIF 或 WebP 图片")
        return await self.save_attachment(filename, mime, data)

    async def publish_feed(
        self,
        *,
        title: str,
        summary: str = "",
        content_md: str = "",
        openui_dsl: str | None = None,
        media: list[dict[str, Any]] | None = None,
        source_tag: str = "agent",
        priority: str = "normal",
        topic: str | None = None,
        notify_level: str = "silent",
    ) -> tuple[dict[str, Any], Event]:
        cleaned_topic = topic.strip() if isinstance(topic, str) else None
        if cleaned_topic == "":
            cleaned_topic = None
        item = await self.repo.create_feed_item(
            title=title,
            summary=summary,
            content_md=content_md,
            openui_dsl=openui_dsl,
            media=media or [],
            source_tag=source_tag,
            priority=priority,
            topic=cleaned_topic,
        )
        notify = None
        if notify_level and notify_level != "silent":
            notify = {
                "level": notify_level,
                "title": title,
                "body": (summary or content_md)[:160],
            }
        event = await self.emit(
            "feed.created",
            {"feed_item": item, "feed_item_id": item["id"]},
            notify=notify,
        )
        return item, event

    async def update_feed(
        self,
        item_id: int,
        changes: dict[str, Any],
        *,
        expected_feedback_rev: int | None = None,
        client_id: str | None = None,
        client_seq: int | None = None,
    ) -> tuple[dict[str, Any], Event | None]:
        async with self.repo.db.transaction():
            existing = await self.repo.get_feed_item(item_id)
            if existing is None:
                raise NotFound(item_id)
            item, applied, stale = await self.repo.update_feed_item_checked(
                item_id,
                changes,
                expected_feedback_rev=expected_feedback_rev,
                client_id=client_id,
                client_seq=client_seq,
            )
            if item is None:
                raise NotFound(item_id)
            if stale:
                raise StaleFeedbackConflict("Stale feedback revision", item)
            event = None
            if applied:
                event = await self.repo.append_event(
                    "feed.updated",
                    {"feed_item": item, "feed_item_id": item["id"], "changes": changes},
                )
        if event is not None:
            await self.bus.publish(event)
        return item, event

    async def set_feed_feedback(
        self,
        item_id: int,
        feedback: str | None,
        *,
        expected_feedback_rev: int | None = None,
        client_id: str | None = None,
        client_seq: int | None = None,
    ) -> tuple[dict[str, Any], Event | None]:
        return await self.update_feed(
            item_id,
            {"feedback": feedback},
            expected_feedback_rev=expected_feedback_rev,
            client_id=client_id,
            client_seq=client_seq,
        )

    async def list_feed_feedback(
        self, *, limit: int = 20, feedback: str | None = None
    ) -> list[dict[str, Any]]:
        items = await self.repo.list_feed_feedback(limit=limit, feedback=feedback)
        return [
            {
                "id": item["id"],
                "title": item["title"],
                "summary": item["summary"],
                "source_tag": item["source_tag"],
                "priority": item["priority"],
                "topic": item.get("topic"),
                "feedback": item["feedback"],
                "created_at": item["created_at"],
                "updated_at": item["updated_at"],
            }
            for item in items
        ]

    async def feedback_by_topic(self) -> list[dict[str, Any]]:
        return await self.repo.feedback_by_topic()

    async def publish_proactive_message(
        self,
        text: str,
        *,
        notify_level: str = "normal",
        openui_dsl: str | None = None,
        wakeup_id: str | None = None,
    ) -> tuple[dict[str, Any], Event]:
        segment = await self.repo.get_or_create_active_segment()
        if wakeup_id is not None:
            message = await self.wakeup.add_message(
                wakeup_id, segment["id"], text, openui_dsl
            )
        else:
            message = await self.repo.add_message(
                segment["id"], "assistant", text,
                openui_dsl=openui_dsl, source_type="proactive",
            )
        notify = {
            "level": notify_level,
            "title": self.settings.assistant_name,
            "body": text[:160],
        }
        event = await self.emit(
            "chat.proactive",
            {"message_id": message["id"], "message": message},
            notify=notify,
        )
        return message, event

    async def publish_message(
        self, *, text: str, notify_level: str = "normal", openui_dsl: str | None = None
    ) -> dict[str, Any]:
        message, _ = await self.publish_proactive_message(
            text, notify_level=notify_level, openui_dsl=openui_dsl
        )
        return message

    async def create_interaction(self, payload: dict[str, Any]) -> dict[str, Any]:
        action = {
            field: payload.get(field) for field in ("card_id", "message_id", "feed_item_id", "action_id")
        }
        action["payload"] = dict(payload.get("payload") or {})
        if payload.get("values") is not None:
            action["payload"]["values"] = payload["values"]
        # Legacy clients emit every change. Only a committed action opens a turn.
        if (
            not action["action_id"]
            or action["action_id"].startswith("choice:")
            or not (action["message_id"] or action["feed_item_id"])
        ):
            interaction = await self.repo.create_interaction(**action)
            await self.emit("interaction.created", interaction)
            return interaction
        source = (
            await self.repo.get_message(action["message_id"])
            if action["message_id"]
            else await self.repo.get_feed_item(action["feed_item_id"])
        )
        content_md, hermes_text, interaction_meta = build_interaction_receipt(action, source)
        turn = await self.chat.submit(
            content_md,
            source_type="interaction",
            interaction=action,
            interaction_meta=interaction_meta,
            hermes_text=hermes_text,
            client_request_id=payload.get("client_request_id"),
        )
        return {**action, **turn, "id": turn["interaction_id"]}

    async def record_interaction(self, payload: dict[str, Any]) -> dict[str, Any]:
        return await self.create_interaction(payload)

    def _compose_share(self, *, text: str, url: str | None, note: str | None) -> str:
        parts: list[str] = []
        if note and note.strip():
            parts.append(note.strip())
        clean_text = text.strip()
        if clean_text:
            parts.append(clean_text)
        clean_url = (url or "").strip()
        if clean_url and clean_url not in clean_text:
            parts.append(clean_url)
        return "\n\n".join(parts)

    async def share(
        self,
        payload: dict[str, Any],
        attachments: list[dict[str, Any]],
    ) -> dict[str, Any]:
        target = payload["target"]
        text = str(payload.get("text") or "")
        url = payload.get("url")
        note = payload.get("note")
        combined = self._compose_share(text=text, url=url, note=note)
        media = [public_attachment(a) for a in attachments]
        if target == "chat":
            result = await self.chat.submit(
                combined,
                attachments=attachments,
                source_type="share",
                client_request_id=payload.get("client_request_id"),
            )
            return {"target": "chat", **result}

        if target != "space":
            raise ValueError(f"unsupported share target: {target}")

        key = payload.get("client_request_id")
        async with self.repo.db.transaction() as conn:
            if key:
                previous = await self.repo.db.fetchone(
                    "SELECT response_json FROM share_receipts WHERE target=? AND request_id=?",
                    (target, key),
                )
                if previous:
                    return json.loads(previous["response_json"])

            space_id = payload.get("space_id")
            if space_id is not None:
                space = await self.repo.get_space(int(space_id))
                if space is None:
                    raise NotFound(f"space {space_id}")
            else:
                space = await self.repo.get_or_create_space("收件箱")
            inbox = await self.repo.get_space_kv(space["id"], "inbox", [])
            if not isinstance(inbox, list):
                inbox = []
            entry = {
                "id": uuid.uuid4().hex,
                "text": text,
                "url": url,
                "note": note,
                "attachments": media,
                "created_at": utc_now(),
            }
            inbox.append(entry)
            await self.repo.set_space_kv(space["id"], "inbox", inbox)
            event = await self.repo.append_event(
                "space.updated", {"space_id": space["id"], "space": space, "entry": entry}
            )
            result = {"target": target, "space_entry": entry}
            if key:
                await conn.execute(
                    "INSERT INTO share_receipts(target,request_id,response_json) VALUES(?,?,?)",
                    (target, key, json.dumps(result, ensure_ascii=False)),
                )

        await self.bus.publish(event)
        return result

    async def profile_view(self) -> dict[str, Any]:
        profile = await self.repo.get_profile()
        health = await self.probe_hermes_health()
        return {
            **profile,
            "assistant": profile["assistant"],
            "theme": profile["theme"],
            "unread_feed_count": await self.repo.unread_feed_count(),
            "server": {
                "health": health,
                "model": self.settings.hermes_model,
                "command_count": len(await self.list_commands()),
            },
        }

    async def profile_payload(self) -> dict[str, Any]:
        return await self.profile_view()

    async def update_profile(self, *, assistant: Any = None, theme: Any = None) -> dict[str, Any]:
        name = assistant.name if assistant is not None and assistant.name is not None else None
        avatar_provided = assistant is not None and "avatar_url" in assistant.model_fields_set
        avatar = assistant.avatar_url if avatar_provided else None
        mode = theme.mode if theme is not None and theme.mode is not None else None
        profile = await self.repo.update_profile(
            name=name,
            avatar_url=avatar,
            theme_mode=mode,
            avatar_provided=avatar_provided,
        )
        await self.emit("profile.updated", profile)
        return profile


def sse_event(payload: dict[str, Any]) -> str:
    event_type = str(payload.get("type", "message"))
    return f"event: {event_type}\ndata: {json.dumps(payload, ensure_ascii=False)}\n\n"
