from __future__ import annotations

import asyncio
import json
import logging
import uuid
from contextlib import suppress
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, AsyncIterator, Awaitable

from talaria_server.config import Settings
from talaria_server.db import Event, Repository, utc_now
from talaria_server.events import EventBus
from talaria_server.hermes import HermesError, HermesEvent

logger = logging.getLogger("talaria.services")


class AttachmentNotFound(ValueError):
    pass


class NotFound(LookupError):
    pass


@dataclass(slots=True)
class _ActiveTurn:
    user_message_id: int
    stop_event: asyncio.Event = field(default_factory=asyncio.Event)
    response_id: str | None = None


class ChatService:
    def __init__(self, services: "Services") -> None:
        self.services = services
        self._active: dict[int, _ActiveTurn] = {}

    @property
    def repo(self) -> Repository:
        return self.services.repo

    async def resolve_attachments(self, ids: list[str]) -> list[dict[str, Any]]:
        out: list[dict[str, Any]] = []
        for attachment_id in ids:
            item = await self.repo.get_attachment(attachment_id)
            if item is None:
                raise AttachmentNotFound(attachment_id)
            out.append(item)
        return out

    async def add_user_message(
        self,
        *,
        text: str,
        quote_ref: dict[str, Any] | None = None,
        attachments: list[dict[str, Any]] | None = None,
        source_type: str = "user",
    ) -> tuple[dict[str, Any], dict[str, Any]]:
        segment = await self.repo.get_or_create_active_segment()
        user_msg = await self.repo.add_message(
            segment["id"],
            "user",
            text,
            quote_ref=quote_ref,
            attachments=attachments or [],
            source_type=source_type,
        )
        await self.services.emit(
            "chat.message", {"message": user_msg, "message_id": user_msg["id"]}
        )
        return user_msg, segment

    async def stream_new_message(
        self,
        text: str,
        *,
        quote_ref: dict[str, Any] | None = None,
        attachments: list[dict[str, Any]] | None = None,
        source_type: str = "user",
    ) -> AsyncIterator[dict[str, Any]]:
        user_msg, segment = await self.add_user_message(
            text=text,
            quote_ref=quote_ref,
            attachments=attachments,
            source_type=source_type,
        )
        turn = self.run_turn(
            user_msg,
            segment,
            quote_ref=quote_ref,
            attachments=attachments or [],
        )
        turn_started = False

        try:
            # The yield itself is inside the cancellation guard: a client that
            # disconnects right after message.user must still leave a terminal
            # system error in the timeline.
            yield {"type": "message.user", "message": user_msg}
            turn_started = True
            async for item in turn:
                yield item
        except (asyncio.CancelledError, GeneratorExit) as exc:
            if not turn_started:
                await self._finish_terminal_write(
                    self._persist_turn_failure(
                        segment["id"],
                        [],
                        "Hermes 调用被中断（客户端连接已断开）",
                    ),
                    exc,
                )
            raise
        finally:
            # Closing/cancelling the outer SSE generator must propagate
            # GeneratorExit into run_turn so its terminal error is persisted
            # before the response finishes (async-for alone does not close it).
            if turn_started:
                await turn.aclose()

    async def _persist_turn_failure(
        self,
        segment_id: int,
        tool_trace: list[dict[str, Any]],
        error: str,
    ) -> dict[str, Any]:
        assistant = await self.repo.add_message(
            segment_id,
            "assistant",
            f"Hermes 调用失败：{error}",
            tool_trace=tool_trace,
            source_type="system",
        )
        await self.services.emit(
            "chat.error",
            {"message": assistant, "message_id": assistant["id"], "error": error},
        )
        return assistant

    async def _finish_terminal_write(
        self,
        coro: Awaitable[Any],
        interrupted: BaseException | None = None,
    ) -> Any:
        """Await a terminal DB write to completion even if the SSE task is cancelled.

        A client disconnect during the final add_message/emit must not discard the
        terminal assistant message: keep waiting on the shielded write, then
        re-raise the original cancellation/GeneratorExit.
        """
        task = asyncio.create_task(coro)
        pending = interrupted
        while True:
            try:
                await asyncio.shield(task)
                break
            except (asyncio.CancelledError, GeneratorExit) as exc:
                pending = pending or exc
                if task.done():
                    break
        if pending is not None:
            error = task.exception() if task.done() and not task.cancelled() else None
            if error is not None:
                raise error
            raise pending
        return task.result()

    async def _persist_stopped_turn(
        self,
        segment_id: int,
        content: str,
        tool_trace: list[dict[str, Any]],
    ) -> dict[str, Any]:
        assistant = await self.repo.add_message(
            segment_id,
            "assistant",
            content,
            tool_trace=tool_trace,
            source_type="system",
        )
        await self.services.emit(
            "chat.stopped",
            {"message": assistant, "message_id": assistant["id"]},
        )
        return assistant

    async def _persist_completed_turn(
        self,
        segment_id: int,
        content: str,
        tool_trace: list[dict[str, Any]],
    ) -> dict[str, Any]:
        assistant = await self.repo.add_message(
            segment_id,
            "assistant",
            content,
            tool_trace=tool_trace,
            source_type="agent",
        )
        await self.services.emit(
            "chat.message", {"message": assistant, "message_id": assistant["id"]}
        )
        return assistant

    async def run_turn_in_background(
        self,
        user_msg: dict[str, Any],
        segment: dict[str, Any],
        *,
        quote_ref: dict[str, Any] | None = None,
        attachments: list[dict[str, Any]] | None = None,
    ) -> None:
        async for _ in self.run_turn(
            user_msg,
            segment,
            quote_ref=quote_ref,
            attachments=attachments or [],
        ):
            pass

    async def run_turn(
        self,
        user_msg: dict[str, Any],
        segment: dict[str, Any],
        *,
        quote_ref: dict[str, Any] | None = None,
        attachments: list[dict[str, Any]] | None = None,
    ) -> AsyncIterator[dict[str, Any]]:
        user_id = int(user_msg["id"])
        active = _ActiveTurn(user_message_id=user_id)
        self._active[user_id] = active
        queue: asyncio.Queue[tuple[str, Any]] = asyncio.Queue()
        attachment_names = [str(a.get("filename", "")) for a in (attachments or [])]

        async def producer() -> None:
            try:
                async for event in self.services.hermes.stream_turn(
                    user_msg["content_md"],
                    segment_external_id=segment["external_id"],
                    message_id=str(user_id),
                    quote=quote_ref,
                    attachment_names=attachment_names,
                ):
                    await queue.put(("event", event))
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001
                await queue.put(("error", exc))
            finally:
                with suppress(Exception):
                    queue.put_nowait(("end", None))

        producer_task = asyncio.create_task(producer())
        deltas: list[str] = []
        tool_trace: list[dict[str, Any]] = []
        running_by_call: dict[str, dict[str, Any]] = {}
        final_text: str | None = None
        terminal: str | None = None
        error: str | None = None
        response_id: str | None = None
        stopped = False
        cancelled_exc: BaseException | None = None

        try:
            while terminal is None and not stopped:
                if active.stop_event.is_set():
                    stopped = True
                    break
                get_task = asyncio.create_task(queue.get())
                stop_task = asyncio.create_task(active.stop_event.wait())
                done, pending = await asyncio.wait(
                    {get_task, stop_task}, return_when=asyncio.FIRST_COMPLETED
                )
                for task in pending:
                    task.cancel()
                for task in pending:
                    with suppress(asyncio.CancelledError):
                        await task
                if stop_task in done and stop_task.result():
                    stopped = True
                    break
                if get_task not in done:
                    continue

                kind, payload = get_task.result()
                if kind == "end":
                    if terminal is None and not stopped:
                        error = "Hermes stream ended before terminal event"
                        terminal = "failed"
                    break
                if kind == "error":
                    error = str(payload) or payload.__class__.__name__
                    terminal = "failed"
                    break

                event: HermesEvent = payload
                if event.kind == "delta":
                    deltas.append(event.text)
                    yield {"type": "message.delta", "delta": event.text, "message_id": user_id}
                elif event.kind == "reasoning":
                    continue
                elif event.kind == "commentary":
                    yield {"type": "message.commentary", "text": event.text, "message_id": user_id}
                elif event.kind == "tool_started":
                    call_id = event.tool_call_id or f"tool-{len(tool_trace) + 1}"
                    item = {
                        "id": call_id,
                        "call_id": event.tool_call_id,
                        "name": event.tool_name or "tool",
                        "arguments": event.arguments or "",
                        "status": "running",
                        "output": "",
                        "started_at": utc_now(),
                        "finished_at": None,
                    }
                    if event.tool_call_id:
                        running_by_call[event.tool_call_id] = item
                    tool_trace.append(item)
                    yield {"type": "tool.progress", "tool": item, "message_id": user_id}
                elif event.kind == "tool_completed":
                    item = (
                        running_by_call.pop(event.tool_call_id, None)
                        if event.tool_call_id
                        else None
                    )
                    if item is None:
                        item = next(
                            (
                                t
                                for t in reversed(tool_trace)
                                if t["status"] == "running"
                                and (not event.tool_name or t["name"] == event.tool_name)
                            ),
                            None,
                        )
                    if item is None:
                        item = {
                            "id": event.tool_call_id or f"tool-{len(tool_trace) + 1}",
                            "call_id": event.tool_call_id,
                            "name": event.tool_name or "tool",
                            "arguments": "",
                            "status": "completed",
                            "output": "",
                            "started_at": utc_now(),
                            "finished_at": utc_now(),
                        }
                        tool_trace.append(item)
                    item["status"] = "error" if event.error else "completed"
                    item["output"] = (event.output or "")[:4000]
                    if event.error:
                        item["error"] = event.error
                    item["finished_at"] = utc_now()
                    yield {"type": "tool.progress", "tool": item, "message_id": user_id}
                elif event.kind == "completed":
                    final_text = event.text or "".join(deltas)
                    response_id = event.response_id
                    active.response_id = response_id
                    terminal = "completed"
                    break
                elif event.kind == "failed":
                    error = event.error or "Hermes run failed"
                    terminal = "failed"
                    break
                elif event.kind == "cancelled":
                    if active.stop_event.is_set():
                        stopped = True
                    else:
                        error = event.error or "Hermes run cancelled"
                        terminal = "failed"
                    break
        except (asyncio.CancelledError, GeneratorExit) as exc:
            # Client disconnect (GeneratorExit) or task cancellation must still
            # leave a retrievable terminal error message (DESIGN review focus).
            cancelled_exc = exc
            terminal = "failed"
            error = error or "Hermes 调用被中断（客户端连接已断开）"
        finally:
            if not producer_task.done():
                producer_task.cancel()
                with suppress(asyncio.CancelledError, Exception):
                    await producer_task
            self._active.pop(user_id, None)

        for item in tool_trace:
            if item["status"] == "running":
                item["status"] = "stopped" if (stopped or cancelled_exc is not None) else "completed"
                item["finished_at"] = utc_now()

        if cancelled_exc is not None:
            await self._finish_terminal_write(
                self._persist_turn_failure(segment["id"], tool_trace, error or "unknown error"),
                cancelled_exc,
            )
            return

        if stopped:
            partial = "".join(deltas)
            content = partial if partial else "已停止生成。"
            assistant = await self._finish_terminal_write(
                self._persist_stopped_turn(segment["id"], content, tool_trace)
            )
            yield {"type": "message.cancelled", "message": assistant}
            return

        if terminal == "failed":
            assistant = await self._finish_terminal_write(
                self._persist_turn_failure(segment["id"], tool_trace, error or "unknown error")
            )
            yield {"type": "message.failed", "error": error, "message": assistant}
            return

        if final_text is None:
            final_text = "".join(deltas)
        assistant = await self._finish_terminal_write(
            self._persist_completed_turn(segment["id"], final_text, tool_trace)
        )
        yield {
            "type": "message.completed",
            "message": assistant,
            "response_id": response_id,
        }

    async def stop_active(self) -> bool:
        turns = list(self._active.values())
        if not turns:
            return False
        for turn in turns:
            turn.stop_event.set()
            if turn.response_id:
                asyncio.create_task(self.services.hermes.stop(turn.response_id))
        return True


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

    async def close(self) -> None:
        with suppress(Exception):
            await self.commands.close()
        with suppress(Exception):
            await self.hermes.close()

    async def emit(
        self,
        type: str,
        payload: dict[str, Any] | None = None,
        notify: dict[str, Any] | None = None,
    ) -> Event:
        return await self.bus.emit(self.repo, type, payload=payload or {}, notify=notify)

    async def list_commands(self) -> list[dict[str, Any]]:
        return await self.commands.list_commands(hermes_client=self.hermes)

    async def execute_command(self, command_text: str) -> dict[str, Any]:
        stripped = command_text.strip()
        name = stripped.split(maxsplit=1)[0].lower()
        active = await self.repo.get_or_create_active_segment()

        if name == "/new":
            new_segment = await self.repo.create_segment()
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
            result = await self.commands.execute(
                command_text,
                message_id=command_id,
                segment_external_id=active["external_id"],
                hermes_client=self.hermes,
            )
        except HermesError:
            raise
        except Exception as exc:
            raise HermesError(str(exc)) from exc

        reply = str(result.get("reply") or "")
        if not reply and isinstance(result.get("message"), dict):
            reply = str(result["message"].get("content_md") or "")
        feedback = await self.repo.add_message(
            active["id"], "system", reply, source_type="command"
        )
        await self.emit(
            "chat.message", {"message": feedback, "message_id": feedback["id"]}
        )
        payload: dict[str, Any] = {"message": feedback, "segment_id": active["id"]}

        if name in {"/compact", "/compress"}:
            label = "── 上下文已压缩 ──"
            divider = await self.repo.add_message(
                active["id"], "system", label, source_type="system"
            )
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
        type_ = mime_type or __import__("mimetypes").guess_type(safe_name)[0] or "application/octet-stream"
        kind = "image" if type_.startswith("image/") else "file"
        self.settings.attachments_dir.mkdir(parents=True, exist_ok=True)
        path = self.settings.attachments_dir / f"{attachment_id}{suffix}"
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
        notify_level: str = "silent",
    ) -> tuple[dict[str, Any], Event]:
        item = await self.repo.create_feed_item(
            title=title,
            summary=summary,
            content_md=content_md,
            openui_dsl=openui_dsl,
            media=media or [],
            source_tag=source_tag,
            priority=priority,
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
        self, item_id: int, changes: dict[str, Any]
    ) -> tuple[dict[str, Any], Event]:
        existing = await self.repo.get_feed_item(item_id)
        if existing is None:
            raise NotFound(item_id)
        item = await self.repo.update_feed_item(item_id, changes)
        if item is None:
            raise NotFound(item_id)
        event = await self.emit(
            "feed.updated",
            {"feed_item": item, "feed_item_id": item["id"], "changes": changes},
        )
        return item, event

    async def publish_proactive_message(
        self,
        text: str,
        *,
        notify_level: str = "normal",
        openui_dsl: str | None = None,
    ) -> tuple[dict[str, Any], Event]:
        segment = await self.repo.get_or_create_active_segment()
        message = await self.repo.add_message(
            segment["id"],
            "assistant",
            text,
            openui_dsl=openui_dsl,
            source_type="proactive",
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

    async def publish_message(self, *, text: str, notify_level: str = "normal", openui_dsl: str | None = None) -> dict[str, Any]:
        message, _ = await self.publish_proactive_message(
            text, notify_level=notify_level, openui_dsl=openui_dsl
        )
        return message

    async def create_interaction(self, payload: dict[str, Any]) -> dict[str, Any]:
        interaction = await self.repo.create_interaction(
            card_id=payload["card_id"],
            message_id=payload.get("message_id"),
            feed_item_id=payload.get("feed_item_id"),
            action_id=payload.get("action_id"),
            payload=payload.get("payload") or {},
        )
        await self.emit("interaction.created", interaction)
        return interaction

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
        if attachments:
            combined = f"{combined}\n\n[附件: " + ", ".join(a["filename"] for a in attachments) + "]"
        combined = combined.strip() or "（分享内容）"

        if target == "chat":
            user_msg, segment = await self.chat.add_user_message(
                text=combined,
                attachments=attachments,
                source_type="share",
            )
            return {
                "target": "chat",
                "message": user_msg,
                "segment": segment,
                "_attachments": attachments,
            }

        if target == "feed":
            title = (text.strip().splitlines()[0] if text.strip() else "") or (note or "").strip() or (url or "").strip() or "分享内容"
            item, _ = await self.publish_feed(
                title=title[:80],
                summary=(note or text or url or "")[:200],
                content_md=combined,
                media=[{"type": "url", "url": url}] if url else [],
                source_tag="share",
                priority="normal",
                notify_level="silent",
            )
            return {"target": "feed", "feed_item": item}

        if target == "space":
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
                "attachments": [a["filename"] for a in attachments],
                "created_at": utc_now(),
            }
            inbox.append(entry)
            await self.repo.set_space_kv(space["id"], "inbox", inbox)
            await self.emit(
                "space.updated",
                {"space_id": space["id"], "space": space, "entry": entry},
            )
            return {"target": "space", "space_entry": entry}

        raise ValueError(f"unsupported share target: {target}")

    async def profile_view(self) -> dict[str, Any]:
        profile = await self.repo.get_profile()
        health: dict[str, Any] = {"status": "unknown", "reachable": False}
        if hasattr(self.hermes, "health"):
            with suppress(Exception):
                health = await self.hermes.health()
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

    async def update_profile(
        self, *, assistant: Any = None, theme: Any = None
    ) -> dict[str, Any]:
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
