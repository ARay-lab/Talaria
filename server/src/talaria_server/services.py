from __future__ import annotations

import asyncio
import hashlib
import json
import logging
import mimetypes
import os
import uuid
from contextlib import asynccontextmanager, suppress
from contextvars import ContextVar
from pathlib import Path
from typing import Any, BinaryIO

from talaria_server.config import Settings
from talaria_server.db import Event, Repository, utc_now
from talaria_server.events import EventBus
from talaria_server.goal_context import (
    GOAL_INDEX_MAX_CHARS,
    days_since_activity,
    format_goal_followups,
    format_goal_index,
    parse_iso,
)
from talaria_server.hermes import HermesError

from .db.repository import public_attachment
from .feed_autonomy import FeedAutonomyService, content_fingerprint
from .interactions import build_interaction_receipt
from .media_extract import (
    discover_feed_media,
    extract_urls,
    localize_feed_media,
    notification_body,
    process_media_text,
)
from .runtime import acp_commands
from .runtime.acp import ACPError, HermesACPBackend
from .schemas import normalize_feed_media, normalize_topic, normalize_source_urls
from .turns import ChatService, Conflict
from .wakeup import WakeupService

logger = logging.getLogger("talaria.services")

HERMES_HEALTH_POLL_SECONDS = 25.0


class NotFound(LookupError):
    pass


class FeedAttachmentNotFound(LookupError):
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
    ) -> None:
        self.settings = settings
        self.repo = repo
        self.bus = bus
        self.acp_runtime = HermesACPBackend(settings, repo)
        self.default_model_lock = asyncio.Lock()
        self.management_lock = asyncio.Lock()
        self.default_model_cache = (None, 0, None)
        self.connector_tests = {}
        self.chat = ChatService(self)
        self.wakeup = WakeupService(self)
        self.feed_autonomy = FeedAutonomyService(self)
        self._staged_media: ContextVar[dict[str, Path] | None] = ContextVar(
            "staged_media", default=None
        )
        self.http_transport: Any | None = None
        self.health_poll_interval = HERMES_HEALTH_POLL_SECONDS
        self._health_state: dict[str, Any] = {"status": "unknown", "reachable": False}
        self._health_initialized = False
        self._health_task: asyncio.Task | None = None
        self.acp_warmup_initial_delay = 1.0
        self.acp_warmup_backoff_base = 2.0
        self.acp_warmup_backoff_max = 60.0
        self._acp_warmup_task: asyncio.Task | None = None
        self._acp_warmup_event = asyncio.Event()
        self.acp_runtime.on_disconnect = self.request_acp_warmup
        self._mcp = {"seen": False, "last_seen_at": None, "request_count": 0, "last_method": None}

    async def probe_acp(self, *, rebind=False):
        async with self.chat.admission:
            active = await self.repo.get_or_create_active_segment()
            try:
                await self.acp_runtime.ensure_session(active["id"], rebind=rebind)
            except ACPError as exc:
                raise Conflict(str(exc)) from None
            return await self.acp_runtime.diagnostics()

    def observe_mcp(self, method: str) -> None:
        self._mcp.update(
            seen=True, last_seen_at=utc_now(), request_count=self._mcp["request_count"] + 1,
            last_method=method if method in {"GET", "POST", "DELETE"} else "OTHER",
        )

    async def hermes_diagnostics(self) -> dict[str, Any]:
        acp = await self.acp_runtime.diagnostics()
        return {
            "mcp": dict(self._mcp), "transport": "acp",
            "capabilities": acp["capabilities"], "acp": acp,
        }

    async def session_model(self):
        active = await self.repo.get_or_create_active_segment()
        binding = await self.repo.segment_binding(active["id"])
        return self.acp_runtime.models.get(binding["upstream_session_id"], "Hermes 默认模型")

    async def close(self) -> None:
        await self.stop_acp_warmup()
        await self.stop_health_monitor()
        await self.feed_autonomy.close()
        await self.wakeup.close()
        await self.chat.close()
        await self.acp_runtime.close()

    async def _read_hermes_health(self) -> dict[str, Any]:
        try:
            result = await self.acp_runtime.health()
            error = result.get("error") or result.get("reason")
            return {"status": result["status"], "reachable": result["reachable"],
                    **({"error": error} if error else {})}
        except Exception:
            return {"status": "unreachable", "reachable": False}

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

    def request_acp_warmup(self) -> None:
        self._acp_warmup_event.set()

    def start_acp_warmup(self) -> None:
        if not self.acp_runtime.argv:
            return
        if self._acp_warmup_task is not None and not self._acp_warmup_task.done():
            return
        self._acp_warmup_event.clear()
        self._acp_warmup_task = asyncio.create_task(
            self._acp_warmup_loop(), name="talaria-acp-warmup"
        )

    async def stop_acp_warmup(self) -> None:
        task = self._acp_warmup_task
        self._acp_warmup_task = None
        if task is not None and not task.done():
            task.cancel()
            with suppress(asyncio.CancelledError, Exception):
                await task

    async def warmup_acp_once(self) -> str:
        """Warm up the active segment's ACP session.

        Returns 'ready', 'skipped', 'retarget' (active segment changed), or 'retry'.
        """
        if not self.acp_runtime.argv:
            return "ready"
        if self.chat._active:
            return "skipped"
        active = await self.repo.get_or_create_active_segment()
        if self.acp_runtime.is_session_ready(active["id"]):
            return "ready"
        try:
            session = await self.acp_runtime.ensure_session(active["id"])
        except ACPError as exc:
            logger.warning("ACP background warmup failed: %s", exc)
            await self.probe_hermes_health()
            return "retry"
        latest = await self.repo.get_or_create_active_segment()
        if latest["id"] != active["id"]:
            with suppress(ACPError):
                await self.acp_runtime.close_session(session.session_id)
            return "retarget"
        await self.probe_hermes_health()
        if session.mcp_degraded:
            logger.warning("ACP background warmup observed degraded MCP mount; will retry")
            return "retry"
        return "ready"

    async def _acp_warmup_loop(self) -> None:
        if self.acp_warmup_initial_delay > 0:
            await asyncio.sleep(self.acp_warmup_initial_delay)
        failures = 0
        while True:
            try:
                self._acp_warmup_event.clear()
                outcome = await self.warmup_acp_once()
                if outcome in {"ready", "skipped"}:
                    failures = 0
                    await self._acp_warmup_event.wait()
                    continue
                if outcome == "retarget":
                    failures = 0
                    continue
                failures += 1
                delay = min(
                    self.acp_warmup_backoff_max,
                    self.acp_warmup_backoff_base * (2 ** min(failures - 1, 5)),
                )
                await asyncio.sleep(delay)
            except asyncio.CancelledError:
                raise
            except Exception:  # noqa: BLE001 - keep warmup loop alive
                logger.exception("ACP background warmup crashed")
                failures += 1
                delay = min(
                    self.acp_warmup_backoff_max,
                    self.acp_warmup_backoff_base * (2 ** min(failures - 1, 5)),
                )
                await asyncio.sleep(delay)

    async def _health_monitor_loop(self) -> None:
        while True:
            try:
                await asyncio.sleep(self.health_poll_interval)
                await self.probe_hermes_health()
                if (
                    self.settings.acp_warmup_enabled
                    and self.acp_runtime.argv
                    and not self.chat._active
                ):
                    active = await self.repo.get_or_create_active_segment()
                    if not self.acp_runtime.is_session_ready(active["id"]):
                        self.request_acp_warmup()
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
        commands = [
            {"name": name, "description": desc, "source": "local", "args": args}
            for name, desc, args in (
                ("new", "新对话段落", ""),
                ("status", "连接与回合状态", ""),
                ("help", "列出可用指令", ""),
                ("answer", "按澄清卡指令回答问题", "卡片编号 选项"),
            )
        ]
        active = await self.repo.get_or_create_active_segment()
        binding = await self.repo.segment_binding(active["id"])
        sid = binding["upstream_session_id"]
        commands.extend(dict(name=name, description=desc, source="acp", args="")
                        for name, desc in acp_commands.advertised(self.acp_runtime, sid).items())
        return commands

    async def execute_command(self, command_text: str) -> dict[str, Any]:
        if self.chat.admission.locked():
            raise Conflict("正在处理其他请求，请稍后再试")
        stripped = command_text.strip()
        cmd_name = stripped.split(maxsplit=1)[0].lower() if stripped else ""
        timeout_seconds = 60.0 if cmd_name in {"/compact", "/compress"} else 15.0
        async with self.chat.admission:
            try:
                async with asyncio.timeout(timeout_seconds):
                    return await self._execute_command(command_text)
            except TimeoutError as exc:
                raise HermesError("指令超时，执行结果未知，请先核对") from exc

    async def _execute_command(self, command_text):
        stripped = command_text.strip()
        name = stripped.split(maxsplit=1)[0].lower()
        active = await self.repo.get_or_create_active_segment()

        if len(stripped.splitlines()) != 1:
            raise Conflict("请分开发送指令")
        local = {"/status", "/help", "/answer"}
        if self.chat._active and name not in local:
            raise Conflict("请等待当前回合结束或先停止生成")
        if name == "/new":
            previous = await self.repo.segment_binding(active["id"])
            async with self.repo.db.transaction():
                new_segment = await self.repo.create_segment()
            if previous["upstream_session_id"]:
                with suppress(ACPError):
                    await self.acp_runtime.close_session(previous["upstream_session_id"])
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
            if self.settings.acp_warmup_enabled:
                self.request_acp_warmup()
            return {
                "message": divider,
                "divider": {"kind": "new", "label": label},
                "segment_id": new_segment["id"],
            }

        if name == "/retry":
            raise Conflict("为避免重复执行，ACP 禁用 /retry，请核对结果后手动发送")
        if name not in local:
            if name[1:] not in acp_commands.NATIVE:
                raise Conflict("未知或未开放的指令，请输入 /help 查看可用指令")
            sid = await self.chat._check_runtime(active)
        try:
            if name == "/answer":
                result = await acp_commands.answer(self.chat, stripped)
            elif name not in local:
                result = await acp_commands.execute(self.acp_runtime, sid, stripped)
            elif name == "/help":
                listed = await self.list_commands()
                lines = [f"- /{c['name']} · {c['description']}" for c in listed]
                if not any(c.get("source") == "acp" for c in listed):
                    lines.append(
                        "\n（ACP 当前空闲，发送一条消息或建连后将显示 Hermes 可用的 /model、/compact、/undo 等指令）"
                    )
                result = {"reply": "Talaria 本地指令\n\n" + "\n".join(lines)}
            elif name == "/status":
                health = await self.acp_runtime.health()
                model = await self.session_model()
                mount = {True: "降级", False: "已挂载", None: "未验证"}[health["mcp_degraded"]]
                backend = f"acp · MCP {mount}"
                result = {
                    "reply": f"Talaria 本地状态 · {backend} · Hermes {health.get('status', '未知')} · "
                    f"{model} · 待完成 {len(self.chat._active)} 轮"
                }
        except (HermesError, Conflict):
            raise
        except Exception:
            raise HermesError("ACP 指令异常，请核对执行结果") from None

        reply = str(result.get("reply") or "")
        if not reply and isinstance(result.get("message"), dict):
            reply = str(result["message"].get("content_md") or "")
        if not reply.strip():
            raise HermesError("指令未返回有效结果")
        feedback = await self.repo.add_message(active["id"], "system", reply, source_type="command")
        await self.emit("chat.message", {"message": feedback, "message_id": feedback["id"]})
        payload: dict[str, Any] = {"message": feedback, "segment_id": active["id"]}

        return payload

    @asynccontextmanager
    async def media_batch(self):
        """Publish attachment rows only with their owning message or feed item."""
        paths: dict[str, Path] = {}
        token = self._staged_media.set(paths)
        try:
            yield
        finally:
            self._staged_media.reset(token)
            # Check committed rows even when cancellation coincided with COMMIT.
            for attachment_id, path in paths.items():
                if await self.repo.get_attachment(attachment_id) is None:
                    try:
                        path.unlink(missing_ok=True)
                    except OSError:
                        logger.warning("Failed to remove unused media %s", attachment_id)

    async def persist_media(self, items: list[dict[str, Any]] | None) -> None:
        paths = self._staged_media.get()
        if not paths:
            return
        for item in items or []:
            key = item.get("id")
            if isinstance(key, str) and key in paths:
                await self.repo.add_attachment(
                    key, item["filename"], item["mime_type"], item["size"],
                    str(paths[key]), item["kind"],
                )

    async def save_attachment(
        self,
        filename: str,
        mime_type: str | None,
        data: bytes | BinaryIO,
    ) -> dict[str, Any]:
        if isinstance(data, bytes) and len(data) > self.settings.max_attachment_bytes:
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
        staged = self._staged_media.get()
        def write_file():
            size = 0
            with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o640), "wb") as out:
                if isinstance(data, bytes):
                    return out.write(data)
                while chunk := data.read(512 * 1024):
                    size += len(chunk)
                    if size > self.settings.max_attachment_bytes:
                        raise ValueError("attachment too large")
                    out.write(chunk)
            return size

        if staged is not None:
            staged[attachment_id] = path
        writer = asyncio.create_task(asyncio.to_thread(write_file))
        try:
            size = await asyncio.shield(writer)
            if staged is None:
                meta = await self.repo.add_attachment(
                    attachment_id, safe_name, type_, size, str(path), kind
                )
            else:
                meta = dict(id=attachment_id, filename=safe_name, mime_type=type_,
                            size=size, kind=kind, created_at=utc_now())
        except BaseException:
            await asyncio.gather(writer, return_exceptions=True)
            if await self.repo.get_attachment(attachment_id) is None:
                path.unlink(missing_ok=True)
            raise
        return public_attachment(meta)

    async def get_attachment(self, attachment_id: str) -> dict[str, Any]:
        meta = await self.repo.get_attachment(attachment_id)
        if meta is None:
            raise NotFound(attachment_id)
        return meta

    async def extract_inline_media(self, text: str):
        """Resolve MEDIA: markers in assistant/proactive messages."""
        return await process_media_text(self, text)

    async def prepare_feed_media(
        self,
        *,
        media: list[dict[str, Any]] | None = None,
        content_md: str = "",
        source_urls: list[str] | None = None,
    ) -> list[dict[str, Any]]:
        """Localize explicit media or auto-discover images for a Feed item.

        Network IO here always happens outside any database transaction.
        """
        normalized_media = list(normalize_feed_media(media) or [])
        if normalized_media:
            try:
                return await localize_feed_media(self, normalized_media)
            except Exception:  # noqa: BLE001 - never fail feed creation
                logger.exception("failed to localize feed media")
                return normalized_media
        urls: list[str] = []
        for raw in normalize_source_urls(source_urls):
            if raw not in urls:
                urls.append(raw)
        for url in extract_urls(content_md):
            if url not in urls:
                urls.append(url)
        if not urls:
            return []
        try:
            return await discover_feed_media(self, urls)
        except Exception:  # noqa: BLE001 - force graceful degradation to media=[]
            logger.exception("failed to auto-discover feed media")
            return []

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

    @staticmethod
    def _feed_attachment_media(meta: dict[str, Any]) -> dict[str, Any]:
        return {
            "id": meta["id"],
            "url": f"/api/v1/attachments/{meta['id']}",
            "filename": meta["filename"],
            "mime_type": meta["mime_type"],
            "size": meta["size"],
            "kind": meta["kind"],
        }

    async def resolve_feed_media(
        self,
        *,
        media: list[dict[str, Any]] | None = None,
        attachment_ids: list[str] | None = None,
    ) -> list[dict[str, Any]]:
        merged = list(normalize_feed_media(media) or [])
        seen_urls = {
            str(item.get("url"))
            for item in merged
            if isinstance(item.get("url"), str) and item.get("url")
        }
        for attachment_id in dict.fromkeys(attachment_ids or []):
            if not isinstance(attachment_id, str) or not attachment_id.strip():
                raise FeedAttachmentNotFound(str(attachment_id))
            meta = await self.repo.get_attachment(attachment_id)
            if meta is None:
                raise FeedAttachmentNotFound(attachment_id)
            url = f"/api/v1/attachments/{meta['id']}"
            if url in seen_urls:
                continue
            merged.append(self._feed_attachment_media(meta))
            seen_urls.add(url)
        return merged

    async def publish_feed(
        self,
        *,
        title: str,
        summary: str = "",
        content_md: str = "",
        openui_dsl: str | None = None,
        media: list[dict[str, Any]] | None = None,
        attachment_ids: list[str] | None = None,
        source_tag: str = "agent",
        priority: str = "normal",
        topic: str | None = None,
        notify_level: str = "silent",
        origin: str = "external",
        dedup_hash: str | None = None,
        source_urls: list[str] | None = None,
        created_at: str | None = None,
    ) -> tuple[dict[str, Any], Event]:
        # Feed items are always silent: notify_level is accepted for backwards
        # compatibility but never forwarded into the event notification envelope.
        del notify_level
        cleaned_topic = normalize_topic(topic)
        cleaned_source_urls = normalize_source_urls(source_urls)
        resolved_media = await self.resolve_feed_media(
            media=media,
            attachment_ids=attachment_ids,
        )
        async with self.media_batch():
            # Network image localization/discovery must stay outside DB transactions.
            resolved_media = await self.prepare_feed_media(
                media=resolved_media,
                content_md=content_md,
                source_urls=cleaned_source_urls,
            )
            fingerprint = dedup_hash or content_fingerprint(title, summary, content_md)
            async with self.repo.db.transaction():
                await self.persist_media(resolved_media)
                item = await self.repo.create_feed_item(
                    title=title,
                    summary=summary,
                    content_md=content_md,
                    openui_dsl=openui_dsl,
                    media=resolved_media,
                    source_tag=source_tag,
                    priority=priority,
                    topic=cleaned_topic,
                    origin=origin,
                    dedup_hash=fingerprint,
                    source_urls=cleaned_source_urls,
                    created_at=created_at,
                )
                event = await self.repo.append_event(
                    "feed.created",
                    {"feed_item": item, "feed_item_id": item["id"]},
                    notify=None,
                )
        await self.bus.publish(event)
        return item, event

    async def mark_feed_read_batch(self, item_ids: list[int]) -> dict[str, Any]:
        ids = [int(item_id) for item_id in dict.fromkeys(item_ids) if int(item_id) > 0]
        if not ids:
            return {
                "updated": 0,
                "item_ids": [],
                "unread_count": await self.repo.unread_feed_count(),
            }
        async with self.repo.db.transaction():
            updated = await self.repo.mark_feed_read_batch(ids)
            unread = await self.repo.unread_feed_count()
            event = None
            if updated:
                event = await self.repo.append_event(
                    "feed.updated",
                    {
                        "item_ids": updated,
                        "changes": {"is_read": True},
                        "unread_count": unread,
                    },
                    notify=None,
                )
        if event is not None:
            await self.bus.publish(event)
        return {"updated": len(updated), "item_ids": updated, "unread_count": unread}

    async def mark_all_feed_read(self) -> dict[str, Any]:
        async with self.repo.db.transaction():
            updated = await self.repo.mark_all_feed_read()
            unread = await self.repo.unread_feed_count()
            event = None
            if updated:
                event = await self.repo.append_event(
                    "feed.updated",
                    {
                        "item_ids": updated,
                        "changes": {"is_read": True},
                        "unread_count": unread,
                    },
                    notify=None,
                )
        if event is not None:
            await self.bus.publish(event)
        return {"updated": len(updated), "item_ids": updated, "unread_count": unread}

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

    async def get_feed_preferences(self) -> dict[str, Any]:
        return await self.feed_autonomy.preferences_payload()

    async def update_feed_preferences(self, **changes: Any) -> dict[str, Any]:
        preferences = await self.feed_autonomy.update_preferences(**changes)
        return {
            "preferences": preferences,
            **preferences,
            "by_topic": await self.repo.feedback_by_topic(),
        }

    async def clear_feed_preferences(self) -> dict[str, Any]:
        return await self.feed_autonomy.clear_preferences()

    async def publish_proactive_message(
        self,
        text: str,
        *,
        notify_level: str = "normal",
        openui_dsl: str | None = None,
        wakeup_id: str | None = None,
    ) -> tuple[dict[str, Any], Event]:
        if wakeup_id is not None:
            await self.wakeup.validate_send(wakeup_id)
        async with self.media_batch():
            extracted = await self.extract_inline_media(text)
            content = extracted.content_md
            attachments = extracted.attachments
            segment = await self.repo.get_or_create_active_segment()
            if wakeup_id is not None:
                message = await self.wakeup.add_message(
                    wakeup_id, segment["id"], content, openui_dsl, attachments=attachments
                )
            else:
                async with self.repo.db.transaction():
                    await self.persist_media(attachments)
                    message = await self.repo.add_message(
                        segment["id"], "assistant", content,
                        openui_dsl=openui_dsl, attachments=attachments, source_type="proactive",
                    )
        notify = {
            "level": notify_level,
            "title": self.settings.assistant_name,
            "body": notification_body(content, attachments, fallback=""),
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
        if target != "chat":
            raise ValueError("Only chat sharing is supported")
        result = await self.chat.submit(
            combined, attachments=attachments, source_type="share",
            client_request_id=payload.get("client_request_id"),
        )
        return {"target": "chat", **result}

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
                "model": await self.session_model(),
                "command_count": len(await self.list_commands()),
                "diagnostics": await self.hermes_diagnostics(),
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

    # --------------------------------------------------------------------- goals
    GOAL_STATUSES = ("active", "archived")
    GOAL_ENTRY_TYPES = ("note", "milestone", "adjustment", "review")

    @staticmethod
    def _public_goal(goal: dict[str, Any]) -> dict[str, Any]:
        return {
            "id": goal["id"],
            "parent_id": goal.get("parent_id"),
            "category": goal.get("category", "custom"),
            "title": goal["title"],
            "description": goal.get("description") or "",
            "status": goal.get("status", "active"),
            "progress": goal.get("progress"),
            "allow_proactive": bool(goal.get("allow_proactive", True)),
            "created_at": goal.get("created_at"),
            "updated_at": goal.get("updated_at"),
        }

    @staticmethod
    def _public_goal_log(log: dict[str, Any], *, subgoal_title: str | None = None) -> dict[str, Any]:
        return {
            "id": log["id"],
            "goal_id": log["goal_id"],
            "content_md": log.get("content_md") or "",
            "author": log.get("author", "user"),
            "entry_type": log.get("entry_type", "note"),
            "created_at": log.get("created_at"),
            "subgoal_title": subgoal_title,
        }

    @staticmethod
    def _max_timestamp(values: list[str | None]) -> str | None:
        best: str | None = None
        best_dt = None
        for value in values:
            if not value:
                continue
            parsed = parse_iso(str(value))
            if parsed is None:
                if best is None:
                    best = str(value)
                continue
            if best_dt is None or parsed > best_dt:
                best_dt = parsed
                best = str(value)
        return best

    @staticmethod
    def _log_sort_key(log: dict[str, Any]) -> tuple[Any, int]:
        parsed = parse_iso(log.get("created_at"))
        return (parsed.timestamp() if parsed else 0.0, int(log.get("id") or 0))

    async def _load_goal_tree(self) -> dict[str, Any]:
        goals = await self.repo.list_all_goals()
        by_id = {int(goal["id"]): goal for goal in goals}
        children: dict[int, list[dict[str, Any]]] = {}
        top_level: list[dict[str, Any]] = []
        for goal in goals:
            parent_id = goal.get("parent_id")
            if parent_id is None or int(parent_id) not in by_id:
                top_level.append(goal)
            else:
                children.setdefault(int(parent_id), []).append(goal)
        stats = await self.repo.goal_log_stats()
        latest_ids = [
            int(entry["latest_log_id"])
            for entry in stats.values()
            if entry.get("latest_log_id") is not None
        ]
        latest_logs = await self.repo.get_goal_logs_by_ids(latest_ids)
        return {
            "goals": goals,
            "by_id": by_id,
            "top_level": top_level,
            "children": children,
            "stats": stats,
            "latest_logs": latest_logs,
        }

    @staticmethod
    def _goal_scope_ids(
        goal: dict[str, Any],
        children: dict[int, list[dict[str, Any]]],
        *,
        include_subgoals: bool = True,
    ) -> list[int]:
        ids = [int(goal["id"])]
        if include_subgoals and goal.get("parent_id") is None:
            ids.extend(int(child["id"]) for child in children.get(int(goal["id"]), []))
        return ids

    def _goal_last_activity(
        self,
        goal: dict[str, Any],
        children: dict[int, list[dict[str, Any]]],
        stats: dict[int, dict[str, Any]],
        *,
        include_subgoals: bool = True,
    ) -> str | None:
        scope = self._goal_scope_ids(goal, children, include_subgoals=include_subgoals)
        values: list[str | None] = [goal.get("updated_at"), goal.get("created_at")]
        for child in children.get(int(goal["id"]), []) if include_subgoals else []:
            values.extend([child.get("updated_at"), child.get("created_at")])
        for gid in scope:
            values.append((stats.get(gid) or {}).get("last_log_at"))
        return self._max_timestamp(values)

    def _goal_summary(
        self,
        goal: dict[str, Any],
        tree: dict[str, Any],
        *,
        include_subgoals: bool = True,
    ) -> dict[str, Any]:
        children_map = tree["children"]
        stats = tree["stats"]
        latest_logs = tree["latest_logs"]
        child_rows = children_map.get(int(goal["id"]), []) if include_subgoals else []
        scope_ids = self._goal_scope_ids(goal, children_map, include_subgoals=include_subgoals)
        subgoal_titles = {int(child["id"]): child["title"] for child in child_rows}

        log_count = 0
        latest_log: dict[str, Any] | None = None
        for gid in scope_ids:
            stat = stats.get(gid) or {}
            log_count += int(stat.get("log_count") or 0)
            log_id = stat.get("latest_log_id")
            if log_id is not None:
                raw_log = latest_logs.get(int(log_id))
                if raw_log is None:
                    continue
                candidate = self._public_goal_log(
                    raw_log, subgoal_title=subgoal_titles.get(int(raw_log["goal_id"]))
                )
                if latest_log is None or self._log_sort_key(candidate) > self._log_sort_key(latest_log):
                    latest_log = candidate

        subgoals: list[dict[str, Any]] = []
        for child in child_rows:
            child_id = int(child["id"])
            child_stat = stats.get(child_id) or {}
            child_latest_raw = None
            if child_stat.get("latest_log_id") is not None:
                child_latest_raw = latest_logs.get(int(child_stat["latest_log_id"]))
            child_latest = (
                self._public_goal_log(child_latest_raw, subgoal_title=child["title"])
                if child_latest_raw is not None
                else None
            )
            subgoals.append(
                {
                    **self._public_goal(child),
                    "subgoals": [],
                    "log_count": int(child_stat.get("log_count") or 0),
                    "latest_log": child_latest,
                    "last_activity_at": self._max_timestamp(
                        [
                            child.get("updated_at"),
                            child.get("created_at"),
                            child_stat.get("last_log_at"),
                        ]
                    ),
                }
            )

        return {
            **self._public_goal(goal),
            "subgoals": subgoals,
            "latest_log": latest_log,
            "log_count": log_count,
            "last_activity_at": self._goal_last_activity(
                goal, children_map, stats, include_subgoals=include_subgoals
            ),
        }

    async def _active_goal_count(self, tree: dict[str, Any] | None = None) -> int:
        if tree is None:
            tree = await self._load_goal_tree()
        return sum(
            1
            for goal in tree["top_level"]
            if goal.get("status", "active") == "active"
        )

    async def _archived_goal_count(self, tree: dict[str, Any] | None = None) -> int:
        if tree is None:
            tree = await self._load_goal_tree()
        return sum(
            1
            for goal in tree["top_level"]
            if goal.get("status") == "archived"
        )

    async def _goal_counts(self, tree: dict[str, Any] | None = None) -> tuple[int, int]:
        if tree is None:
            tree = await self._load_goal_tree()
        active_count = sum(
            1 for goal in tree["top_level"] if goal.get("status", "active") == "active"
        )
        archived_count = sum(
            1 for goal in tree["top_level"] if goal.get("status") == "archived"
        )
        return active_count, archived_count

    @staticmethod
    def _normalize_goal_status(status: Any) -> str:
        if isinstance(status, str):
            cleaned = status.strip().lower()
            if cleaned == "completed":
                return "archived"
            return cleaned
        return str(status)

    async def goal_counts(self) -> dict[str, int]:
        active_count, archived_count = await self._goal_counts()
        return {"active_count": active_count, "archived_count": archived_count}

    async def _goal_detail_summary(
        self, goal_id: int, tree: dict[str, Any] | None = None
    ) -> dict[str, Any] | None:
        if tree is None:
            tree = await self._load_goal_tree()
        goal = tree["by_id"].get(int(goal_id))
        if goal is None:
            return None
        if goal.get("parent_id") is None:
            return self._goal_summary(goal, tree, include_subgoals=True)
        # Subgoal summaries still expose their own aggregated activity.
        summary = self._goal_summary(goal, tree, include_subgoals=False)
        return summary

    @staticmethod
    def _validate_goal_status(status: Any) -> str:
        normalized = Services._normalize_goal_status(status)
        if normalized not in ("active", "archived"):
            raise ValueError("status 必须为 active 或 archived")
        return normalized

    @staticmethod
    def _validate_entry_type(entry_type: Any) -> str:
        if entry_type not in ("note", "milestone", "adjustment", "review"):
            raise ValueError("entry_type 必须为 note、milestone、adjustment 或 review")
        return str(entry_type)

    @staticmethod
    def _validate_author(author: Any) -> str:
        if author not in ("user", "agent"):
            raise ValueError("author 必须为 user 或 agent")
        return str(author)

    @staticmethod
    def _clean_goal_title(title: Any) -> str:
        if not isinstance(title, str) or not title.strip():
            raise ValueError("目标标题不能为空")
        return title.strip()

    async def list_goals(self, status: str = "active") -> dict[str, Any]:
        normalized_status = self._normalize_goal_status(status)
        if normalized_status not in ("active", "archived", "all"):
            raise ValueError("status 必须为 active、archived 或 all")
        tree = await self._load_goal_tree()
        children_map = tree["children"]
        logs_by_goal = await self.repo.recent_goal_logs()
        items: list[dict[str, Any]] = []
        for goal in tree["top_level"]:
            if (
                normalized_status != "all"
                and goal.get("status", "active") != normalized_status
            ):
                continue
            summary = self._goal_summary(goal, tree, include_subgoals=True)
            child_titles = {
                int(child["id"]): child["title"]
                for child in children_map.get(int(goal["id"]), [])
            }
            rows = logs_by_goal.get(goal["id"], [])
            recent_logs = [
                self._public_goal_log(row, subgoal_title=child_titles.get(int(row["goal_id"])))
                for row in rows
            ]
            summary["recent_logs"] = recent_logs
            summary["latest_log"] = recent_logs[0] if recent_logs else summary.get("latest_log")
            items.append(summary)
        items.sort(
            key=lambda item: (
                parse_iso(item.get("last_activity_at")) or parse_iso("1970-01-01T00:00:00Z"),
                int(item["id"]),
            ),
            reverse=True,
        )
        active_count, archived_count = await self._goal_counts(tree)
        return {
            "items": items,
            "count": len(items),
            "active_count": active_count,
            "archived_count": archived_count,
        }

    async def get_goal_detail(
        self,
        goal_id: int,
        *,
        limit: int = 30,
        before_id: int | None = None,
        before_created_at: str | None = None,
    ) -> dict[str, Any]:
        if before_created_at is not None and (
            before_id is None or parse_iso(before_created_at) is None
        ):
            raise ValueError("before_created_at 需要有效时间和 before_id")
        tree = await self._load_goal_tree()
        goal = tree["by_id"].get(int(goal_id))
        if goal is None:
            raise NotFound(f"goal {goal_id}")
        scope_ids = self._goal_scope_ids(goal, tree["children"], include_subgoals=True)
        child_rows = tree["children"].get(int(goal["id"]), []) if goal.get("parent_id") is None else []
        titles = {int(child["id"]): child["title"] for child in child_rows}
        clamped_limit = max(1, min(int(limit), 100))
        rows = await self.repo.list_goal_logs(
            scope_ids, limit=clamped_limit + 1,
            before_id=before_id, before_created_at=before_created_at,
        )
        has_more = len(rows) > clamped_limit
        logs = [
            self._public_goal_log(row, subgoal_title=titles.get(int(row["goal_id"])))
            for row in rows[:clamped_limit]
        ]
        return {
            **self._goal_summary(goal, tree),
            "logs": logs,
            "has_more": has_more,
        }

    async def create_goal(
        self,
        *,
        title: str,
        description: str = "",
        parent_id: int | None = None,
        status: str = "active",
        progress: float | None = None,
        allow_proactive: bool = True,
    ) -> dict[str, Any]:
        cleaned_title = self._clean_goal_title(title)
        validated_status = self._validate_goal_status(status)
        if parent_id is not None:
            parent = await self.repo.get_goal(int(parent_id))
            if parent is None:
                raise NotFound(f"parent goal {parent_id}")
            if parent.get("parent_id") is not None:
                raise ValueError("目标最多支持两层：不能给子目标再创建子目标")
        numeric_progress = None if progress is None else float(progress)
        async with self.repo.db.transaction():
            goal = await self.repo.create_goal(
                title=cleaned_title,
                description=description or "",
                parent_id=int(parent_id) if parent_id is not None else None,
                status=validated_status,
                progress=numeric_progress,
                allow_proactive=bool(allow_proactive),
            )
            tree = await self._load_goal_tree()
            summary = await self._goal_detail_summary(goal["id"], tree)
            assert summary is not None
            active_count, archived_count = await self._goal_counts(tree)
            event = await self.repo.append_event(
                "goal.created",
                {
                    "goal": summary,
                    "goal_id": goal["id"],
                    "parent_id": goal.get("parent_id"),
                    "active_count": active_count,
                    "archived_count": archived_count,
                },
            )
        await self.bus.publish(event)
        return summary

    async def update_goal(self, goal_id: int, changes: dict[str, Any]) -> dict[str, Any]:
        cleaned: dict[str, Any] = {}
        if "title" in changes:
            cleaned["title"] = self._clean_goal_title(changes["title"])
        if "description" in changes:
            value = changes["description"]
            cleaned["description"] = "" if value is None else str(value)
        if "status" in changes:
            cleaned["status"] = self._validate_goal_status(changes["status"])
        if "progress" in changes:
            value = changes["progress"]
            cleaned["progress"] = None if value is None else float(value)
        if "allow_proactive" in changes:
            cleaned["allow_proactive"] = bool(changes["allow_proactive"])
        if "parent_id" in changes:
            new_parent = changes["parent_id"]
            cleaned["parent_id"] = int(new_parent) if new_parent is not None else None

        async with self.repo.db.transaction():
            existing = await self.repo.get_goal(int(goal_id))
            if existing is None:
                raise NotFound(f"goal {goal_id}")
            if "parent_id" in cleaned and cleaned["parent_id"] != existing.get("parent_id"):
                new_parent_id = cleaned["parent_id"]
                if new_parent_id is not None:
                    if new_parent_id == int(goal_id):
                        raise ValueError("目标不能成为自己的子目标")
                    parent = await self.repo.get_goal(new_parent_id)
                    if parent is None:
                        raise NotFound(f"parent goal {new_parent_id}")
                    if parent.get("parent_id") is not None:
                        raise ValueError("目标最多支持两层：父目标必须为顶层目标")
                    children = await self.repo.list_goal_children(int(goal_id))
                    if children:
                        raise ValueError("已有子目标的目标不能移动为子目标")
            updated = await self.repo.update_goal(int(goal_id), cleaned)
            if updated is None:
                raise NotFound(f"goal {goal_id}")
            tree = await self._load_goal_tree()
            summary = await self._goal_detail_summary(goal_id, tree)
            assert summary is not None
            active_count, archived_count = await self._goal_counts(tree)
            event = None
            if cleaned:
                event = await self.repo.append_event(
                    "goal.updated",
                    {
                        "goal": summary,
                        "goal_id": int(goal_id),
                        "parent_id": updated.get("parent_id"),
                        "changes": cleaned,
                        "active_count": active_count,
                        "archived_count": archived_count,
                    },
                )
        if event is not None:
            await self.bus.publish(event)
        return summary

    async def delete_goal(self, goal_id: int) -> dict[str, Any]:
        async with self.repo.db.transaction():
            existing = await self.repo.get_goal(int(goal_id))
            if existing is None:
                raise NotFound(f"goal {goal_id}")
            deleted_ids = await self.repo.delete_goal(int(goal_id))
            if not deleted_ids:
                raise NotFound(f"goal {goal_id}")
            tree = await self._load_goal_tree()
            active_count, archived_count = await self._goal_counts(tree)
            event = await self.repo.append_event(
                "goal.deleted",
                {
                    "goal_id": int(goal_id),
                    "deleted_goal_ids": deleted_ids,
                    "parent_id": existing.get("parent_id"),
                    "active_count": active_count,
                    "archived_count": archived_count,
                },
            )
        await self.bus.publish(event)
        return {
            "deleted": True,
            "goal_id": int(goal_id),
            "deleted_goal_ids": deleted_ids,
            "active_count": active_count,
            "archived_count": archived_count,
        }

    async def add_goal_log(
        self,
        goal_id: int,
        *,
        content_md: str,
        entry_type: str = "note",
        author: str = "user",
    ) -> dict[str, Any]:
        if not isinstance(content_md, str) or not content_md.strip():
            raise ValueError("动态内容不能为空")
        validated_entry = self._validate_entry_type(entry_type)
        validated_author = self._validate_author(author)
        async with self.repo.db.transaction():
            goal = await self.repo.get_goal(int(goal_id))
            if goal is None:
                raise NotFound(f"goal {goal_id}")
            log = await self.repo.add_goal_log(
                int(goal_id),
                content_md.strip(),
                author=validated_author,
                entry_type=validated_entry,
            )
            subgoal_title = goal["title"] if goal.get("parent_id") is not None else None
            public_log = self._public_goal_log(log, subgoal_title=subgoal_title)
            tree = await self._load_goal_tree()
            active_count, archived_count = await self._goal_counts(tree)
            event = await self.repo.append_event(
                "goal.log_created",
                {
                    "goal_id": int(goal_id),
                    "log_id": log["id"],
                    "log": public_log,
                    "active_count": active_count,
                    "archived_count": archived_count,
                },
            )
        await self.bus.publish(event)
        return public_log

    async def update_goal_log(
        self,
        goal_id: int,
        log_id: int,
        changes: dict[str, Any],
    ) -> dict[str, Any]:
        cleaned: dict[str, Any] = {}
        if "content_md" in changes:
            value = changes["content_md"]
            if not isinstance(value, str) or not value.strip():
                raise ValueError("动态内容不能为空")
            cleaned["content_md"] = value.strip()
        if "entry_type" in changes:
            cleaned["entry_type"] = self._validate_entry_type(changes["entry_type"])
        async with self.repo.db.transaction():
            goal = await self.repo.get_goal(int(goal_id))
            if goal is None:
                raise NotFound(f"goal {goal_id}")
            existing = await self.repo.get_goal_log(int(goal_id), int(log_id))
            if existing is None:
                raise NotFound(f"goal log {log_id}")
            updated = await self.repo.update_goal_log(int(goal_id), int(log_id), cleaned)
            if updated is None:
                raise NotFound(f"goal log {log_id}")
            subgoal_title = goal["title"] if goal.get("parent_id") is not None else None
            public_log = self._public_goal_log(updated, subgoal_title=subgoal_title)
            tree = await self._load_goal_tree()
            active_count, archived_count = await self._goal_counts(tree)
            event = None
            if cleaned:
                event = await self.repo.append_event(
                    "goal.log_updated",
                    {
                        "goal_id": int(goal_id),
                        "log_id": int(log_id),
                        "log": public_log,
                        "changes": cleaned,
                        "active_count": active_count,
                        "archived_count": archived_count,
                    },
                )
        if event is not None:
            await self.bus.publish(event)
        return public_log

    async def delete_goal_log(self, goal_id: int, log_id: int) -> dict[str, Any]:
        async with self.repo.db.transaction():
            goal = await self.repo.get_goal(int(goal_id))
            if goal is None:
                raise NotFound(f"goal {goal_id}")
            existing = await self.repo.get_goal_log(int(goal_id), int(log_id))
            if existing is None:
                raise NotFound(f"goal log {log_id}")
            deleted = await self.repo.delete_goal_log(int(goal_id), int(log_id))
            if not deleted:
                raise NotFound(f"goal log {log_id}")
            subgoal_title = goal["title"] if goal.get("parent_id") is not None else None
            public_log = self._public_goal_log(existing, subgoal_title=subgoal_title)
            tree = await self._load_goal_tree()
            active_count, archived_count = await self._goal_counts(tree)
            event = await self.repo.append_event(
                "goal.log_deleted",
                {
                    "goal_id": int(goal_id),
                    "log_id": int(log_id),
                    "log": public_log,
                    "active_count": active_count,
                    "archived_count": archived_count,
                },
            )
        await self.bus.publish(event)
        return {
            "deleted": True,
            "goal_id": int(goal_id),
            "log_id": int(log_id),
            "active_count": active_count,
            "archived_count": archived_count,
        }

    async def goal_overview(
        self,
        status: str = "active",
        *,
        include_subgoals: bool = True,
        recent_logs_per_goal: int = 3,
        proactive_only: bool = False,
    ) -> list[dict[str, Any]]:
        normalized_status = self._normalize_goal_status(status)
        if normalized_status not in ("active", "archived", "all"):
            raise ValueError("status 必须为 active、archived 或 all")
        tree = await self._load_goal_tree()
        if proactive_only:
            # Filter before computing the latest log and last activity for each parent.
            tree["children"] = {
                gid: [child for child in children if child["allow_proactive"]]
                for gid, children in tree["children"].items()
            }
            tree["top_level"] = [g for g in tree["top_level"] if g["allow_proactive"]]
        per_goal = max(0, min(int(recent_logs_per_goal), 20))
        now = parse_iso(utc_now())
        results: list[dict[str, Any]] = []
        for goal in tree["top_level"]:
            if (
                normalized_status != "all"
                and goal.get("status", "active") != normalized_status
            ):
                continue
            summary = self._goal_summary(goal, tree, include_subgoals=include_subgoals)
            scope_ids = self._goal_scope_ids(
                goal, tree["children"], include_subgoals=include_subgoals
            )
            child_rows = (
                tree["children"].get(int(goal["id"]), []) if include_subgoals else []
            )
            titles = {int(child["id"]): child["title"] for child in child_rows}
            recent_logs: list[dict[str, Any]] = []
            if per_goal > 0:
                rows = await self.repo.list_goal_logs(scope_ids, limit=per_goal)
                recent_logs = [
                    self._public_goal_log(row, subgoal_title=titles.get(int(row["goal_id"])))
                    for row in rows
                ]
            latest_log = recent_logs[0] if recent_logs else summary.get("latest_log")
            summary["latest_log"] = latest_log
            summary["recent_logs"] = recent_logs
            summary["days_since_activity"] = days_since_activity(
                summary.get("last_activity_at"), now
            )
            results.append(summary)
        results.sort(
            key=lambda item: (
                parse_iso(item.get("last_activity_at")) or parse_iso("1970-01-01T00:00:00Z"),
                int(item["id"]),
            ),
            reverse=True,
        )
        return results

    async def active_goal_followup_context(self) -> str:
        proactive = await self.goal_overview(
            status="active", include_subgoals=True, recent_logs_per_goal=1, proactive_only=True
        )
        if not proactive:
            return ""
        now = parse_iso(utc_now())
        assert now is not None
        return format_goal_followups(proactive, now)

    @staticmethod
    def _goal_signature(overview: list[dict[str, Any]]) -> str:
        payload = []
        for goal in overview:
            payload.append(
                [
                    goal.get("id"),
                    goal.get("parent_id"),
                    goal.get("title"),
                    goal.get("description"),
                    goal.get("status"),
                    bool(goal.get("allow_proactive")),
                    goal.get("updated_at"),
                    goal.get("log_count"),
                    (goal.get("latest_log") or {}).get("id"),
                    (goal.get("latest_log") or {}).get("content_md"),
                    [
                        [
                            sub.get("id"),
                            sub.get("title"),
                            sub.get("status"),
                            sub.get("updated_at"),
                            sub.get("log_count"),
                        ]
                        for sub in (goal.get("subgoals") or [])
                    ],
                ]
            )
        encoded = json.dumps(payload, ensure_ascii=False, sort_keys=True)
        return hashlib.sha1(encoded.encode("utf-8")).hexdigest()

    async def goal_index_for_segment(self, segment_id: int) -> tuple[str, str] | None:
        """Return the index and its snapshot signature for a pending turn."""
        overview = await self.goal_overview(
            status="active", include_subgoals=True, recent_logs_per_goal=0
        )
        if not overview:
            return None
        signature = self._goal_signature(overview)
        key = f"goal_index_injected::{int(segment_id)}"
        previous = await self.repo.get_app_setting(key)
        if previous == signature:
            return None
        text = format_goal_index(overview, max_chars=GOAL_INDEX_MAX_CHARS)
        if not text:
            return None
        return text, signature

    async def mark_goal_index_injected(self, segment_id: int, signature: str) -> None:
        await self.repo.set_app_setting(f"goal_index_injected::{int(segment_id)}", signature)


def sse_event(payload: dict[str, Any]) -> str:
    event_type = str(payload.get("type", "message"))
    return f"event: {event_type}\ndata: {json.dumps(payload, ensure_ascii=False)}\n\n"
