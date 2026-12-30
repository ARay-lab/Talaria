"""Single-process, durable turn ownership. SSE connections are observers only."""

from __future__ import annotations

import asyncio
import logging
import time
import uuid
from collections import deque
from dataclasses import dataclass, field

import httpx

from .db import utc_now
from .hermes.parser import response_text
from .media_extract import notification_body

logger = logging.getLogger("talaria.turns")
TERMINAL = {"completed": "chat.message", "failed": "chat.error", "cancelled": "chat.stopped"}


class AttachmentNotFound(ValueError):
    pass


class Conflict(ValueError):
    pass


@dataclass
class Turn:
    id: int
    segment_id: int = 0
    state: str = "queued"
    frames: deque = field(default_factory=lambda: deque(maxlen=256))
    changed: asyncio.Event = field(default_factory=asyncio.Event)
    stop: asyncio.Event = field(default_factory=asyncio.Event)
    task: asyncio.Task | None = None
    upstream: asyncio.Task | None = None
    response_id: str | None = None
    seq: int = 0
    text: str = ""
    commentary: str = ""
    tools: list = field(default_factory=list)
    goal_index_signature: str | None = None
    feed_request_key: str | None = None
    proactive_ids: list[int] = field(default_factory=list)
    terminal: dict | None = None

    def push(self, kind, **data):
        self.seq += 1
        frame = dict(type=kind, turn_id=self.id, seq=self.seq, **data)
        self.frames.append(frame)
        if kind.removeprefix("message.") in TERMINAL:
            self.terminal = frame
        self.changed.set()
        self.changed = asyncio.Event()

    async def stream(self, since=0):
        while True:
            wake = self.changed
            if self.frames and since < self.frames[0]["seq"] - 1:
                since = self.seq
                yield self.terminal or dict(
                    type="message.snapshot",
                    turn_id=self.id,
                    seq=since,
                    text=self.text,
                    tools=self.tools,
                    commentary=self.commentary,
                )
            for frame in list(self.frames):
                if frame["seq"] > since:
                    since = frame["seq"]
                    yield frame
            if self.terminal and since >= self.seq:
                return
            try:
                await asyncio.wait_for(wake.wait(), timeout=12)
            except TimeoutError:
                yield {"type": "heartbeat", "turn_id": self.id}


class ChatService:
    def __init__(self, services):
        self.services = services
        self.repo = services.repo
        self._active: dict[int, Turn] = {}
        self.admission = asyncio.Lock()
        self.admission_count = 0
        self.execution = asyncio.Lock()

    async def resolve_attachments(self, ids):
        files = []
        for id_ in dict.fromkeys(ids):
            item = await self.repo.get_attachment(id_)
            if not item:
                raise AttachmentNotFound(id_)
            files.append(item)
        return files

    async def session_key(self, segment):
        row = await self.repo.db.fetchone(
            "SELECT session_key FROM segment_keys WHERE segment_id=?", (segment["id"],)
        )
        return row[0] if row else self.services.settings.hermes_session_key

    async def status(self, turn_id):
        row = await self.repo.db.fetchone("SELECT * FROM turns WHERE turn_id=?", (turn_id,))
        if not row:
            return None
        result = dict(row)
        result["message"] = await self.repo.get_message(turn_id)
        if row["result_id"]:
            result["result"] = await self.repo.get_message(row["result_id"])
            if result["result"] and result["result"].get("source_type") == "cancelled_queued":
                result["cancelled_queued"] = True
        return result

    async def submit(
        self,
        text,
        *,
        quote_ref=None,
        attachments=None,
        source_type="user",
        client_request_id=None,
        interaction=None,
        interaction_meta=None,
        hermes_text=None,
        interrupt_turn_id=None,
    ):
        key = client_request_id or uuid.uuid4().hex
        card = interaction["card_id"] if interaction else None
        async with self.admission:
            prior = await self.repo.db.fetchone(
                "SELECT turn_id,card_id FROM turns WHERE request_id=? OR card_id=?", (key, card)
            )
            if prior:
                if prior["card_id"] != card:
                    raise Conflict("请求编号已被使用")
                return await self.status(prior["turn_id"])

            # A retry can arrive after its own WS echo. Check identity before
            # stopping anything and serialize replacement with other admissions.
            if interrupt_turn_id is not None:
                if self._active.keys() - {interrupt_turn_id}:
                    raise Conflict("当前回合已变化，请确认后再试")
                previous = self._active.get(interrupt_turn_id)
                if previous:
                    await self.stop_active(interrupt_turn_id)
                    _, pending = await asyncio.wait([previous.task], timeout=5)
                    if pending or not (await self.status(interrupt_turn_id))["result_id"]:
                        raise Conflict("尚未确认停止，请稍后再试")
            events = []
            async with self.repo.db.transaction() as conn:
                segment = await self.repo.get_or_create_active_segment()
                action = None
                msg_interaction = dict(interaction_meta) if isinstance(interaction_meta, dict) else None
                if interaction:
                    action = await self.repo.create_interaction(**interaction)
                    events.append(await self.repo.append_event("interaction.created", action))
                    if msg_interaction is not None:
                        msg_interaction["id"] = action["id"]
                msg = await self.repo.add_message(
                    segment["id"],
                    "user",
                    text,
                    quote_ref=quote_ref,
                    attachments=attachments,
                    interaction=msg_interaction,
                    source_type=source_type,
                )
                turn = Turn(msg["id"], segment["id"])
                await conn.execute(
                    "INSERT INTO turns(turn_id,request_id,status,interaction_id,card_id) VALUES(?,?,?,?,?)",
                    (turn.id, key, turn.state, action["id"] if action else None, card),
                )
                events.append(
                    await self.repo.append_event(
                        "chat.message",
                        {
                            "turn_id": turn.id,
                            "message": msg,
                            "message_id": turn.id,
                            "status": "queued",
                            "card_id": card,
                            "request_id": key,
                        },
                    )
                )
            self.admission_count += 1
            self._active[turn.id] = turn
            turn.push("message.user", message=msg, request_id=key)
            turn.task = asyncio.create_task(
                self._run(turn, msg, segment, attachments or [], hermes_text=hermes_text)
            )
            for event in events:
                await self.services.bus.publish(event)
            return dict(
                turn_id=turn.id,
                message=msg,
                status="queued",
                request_id=key,
                interaction_id=action["id"] if action else None,
                card_id=card,
            )

    async def stream(self, turn_id, since=0):
        turn = self._active.get(turn_id)
        if turn:
            async for frame in turn.stream(since):
                yield frame
            return
        data = await self.status(turn_id)
        if data:
            if not since:
                yield dict(type="message.user", turn_id=turn_id, message=data["message"])
            if data.get("result"):
                yield dict(
                    type="message." + data["status"],
                    turn_id=turn_id,
                    message=data["result"],
                    response_id=data["response_id"],
                )

    async def _consume(self, turn, msg, segment, attachments, *, hermes_text=None):
        tool_trace = turn.tools
        running_by_call = {}
        proactive_messages = await self.repo.list_unconsumed_proactive_messages(
            segment["id"],
            before_message_id=msg["id"],
            limit=5,
        )
        if hasattr(self.services.hermes, "select_proactive_context"):
            _, included_proactive_ids = self.services.hermes.select_proactive_context(
                proactive_messages
            )
            included_set = set(included_proactive_ids)
            sent_proactive = [m for m in proactive_messages if int(m["id"]) in included_set]
        else:
            sent_proactive = proactive_messages
            included_proactive_ids = [int(m["id"]) for m in sent_proactive]
        turn.proactive_ids = included_proactive_ids
        input_text = hermes_text if hermes_text is not None else msg["content_md"]
        goal_index = None
        if hasattr(self.services, "goal_index_for_segment"):
            pending = await self.services.goal_index_for_segment(segment["id"])
            if pending is not None:
                goal_index, turn.goal_index_signature = pending
        if self.services.feed_autonomy.generating:
            turn.feed_request_key = f"chat-feed-{uuid.uuid4().hex}"
            input_text += (
                "\n\n[系统提示：仅当用户明确要求生成动态时，调用 talaria_trigger_feed_refresh "
                f"必须传入 request_key={turn.feed_request_key}，不要向用户展示此参数。]"
            )
        async for event in self.services.hermes.stream_turn(
            input_text,
            segment_external_id=segment["external_id"],
            session_key=await self.session_key(segment),
            message_id=str(turn.id),
            quote=msg["quote_ref"],
            attachments=attachments,
            proactive_context=sent_proactive,
            goal_index=goal_index,
        ):
            if event.response_id and event.response_id != turn.response_id:
                turn.response_id = event.response_id
                async with self.repo.db.transaction() as conn:
                    await conn.execute(
                        "UPDATE turns SET response_id=? WHERE turn_id=?", (turn.response_id, turn.id)
                    )
            if event.kind == "delta":
                turn.text += event.text
                turn.push("message.delta", delta=event.text)
            elif event.kind == "commentary":
                turn.commentary = event.text
                turn.push("message.commentary", text=event.text)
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
                turn.push("tool.progress", tool=item.copy())
            elif event.kind == "tool_completed":
                item = running_by_call.pop(event.tool_call_id, None) if event.tool_call_id else None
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
                turn.push("tool.progress", tool=item.copy())
            elif event.kind == "completed":
                return "completed", event.text or turn.text
            elif event.kind in ("failed", "cancelled"):
                turn.text = event.text or turn.text
                return "failed", event.error or "Hermes 未完成回复"
        return await self._recover(turn, "上游连接结束，未收到完成事件")

    async def _recover(self, turn, reason):
        if turn.response_id:
            try:
                data = await self.services.hermes.get_response(turn.response_id)
                if data.get("status") == "completed":
                    return "completed", response_text(data) or turn.text
                turn.text = response_text(data) or turn.text
            except (httpx.HTTPError, ValueError, TypeError, AttributeError):
                logger.warning("turn=%s response lookup failed", turn.id)
        return "failed", reason

    async def recover_pending(self):
        rows = await self.repo.db.fetchall(
            "SELECT t.*,m.segment_id FROM turns t JOIN messages m ON m.id=t.turn_id WHERE result_id IS NULL"
        )
        for row in rows:
            turn = Turn(row["turn_id"], response_id=row["response_id"])
            result = await self._recover(turn, "服务重启，未确认完成。请核对后重试")
            await self._finish(turn, row["segment_id"], *result)

    async def _consume_or_recover(self, turn, msg, segment, attachments, *, hermes_text=None):
        # Keep the status lookup inside the same cancellable upstream task.
        try:
            return await self._consume(
                turn, msg, segment, attachments, hermes_text=hermes_text
            )
        except httpx.HTTPError as exc:
            reason = "上游读取超时" if isinstance(exc, httpx.ReadTimeout) else "Hermes 连接异常"
            return await self._recover(turn, reason)

    async def _run(self, turn, msg, segment, attachments, *, hermes_text=None):
        start = time.monotonic()
        try:
            async with self.execution:
                outcome = ("cancelled", "")
                started = False
                if not turn.stop.is_set():
                    started = True
                    turn.state = "running"
                    async with self.repo.db.transaction() as conn:
                        await conn.execute(
                            "UPDATE turns SET status='running' WHERE turn_id=?", (turn.id,)
                        )
                    await self.services.emit("chat.started", {"turn_id": turn.id})
                    if not turn.stop.is_set():
                        turn.upstream = asyncio.create_task(
                            self._consume_or_recover(
                                turn, msg, segment, attachments, hermes_text=hermes_text
                            )
                        )
                        try:
                            outcome = await turn.upstream
                        except asyncio.CancelledError:
                            if not turn.stop.is_set():
                                raise
                        except OSError:
                            outcome = ("failed", "附件读取失败，请重新上传")
                        except (ValueError, RuntimeError) as e:
                            outcome = ("failed", str(e) or type(e).__name__)
                        except Exception:
                            logger.exception("turn=%s unexpected upstream failure", turn.id)
                            outcome = ("failed", "助手执行异常，请检查服务日志")
                # An accepted stop wins even if the lookup ignored cancellation.
                if turn.stop.is_set():
                    outcome = ("cancelled", "")
                await self._finish(
                    turn,
                    segment["id"],
                    *outcome,
                    queued_cancel=(outcome[0] == "cancelled" and not started),
                )
        except Exception:
            logger.exception("turn=%s persistence failed", turn.id)
            turn.push("message.failed", error="保存回复失败，请刷新核对")
        finally:
            if turn.task is asyncio.current_task():
                self._active.pop(turn.id, None)
            logger.info("turn=%s status=%s elapsed=%.2f", turn.id, turn.state, time.monotonic() - start)

    async def _finish(self, turn, segment_id, state, value, *, queued_cancel=False):
        if turn.stop.is_set() and state != "cancelled":
            state = "cancelled"
            value = ""
        turn.state = state
        for item in turn.tools:
            if item["status"] == "running":
                item.update(
                    status="completed" if state == "completed" else "stopped", finished_at=utc_now()
                )
        notify = None
        attachments = None
        if state == "completed":
            source = "agent"
            extracted = await self.services.extract_inline_media(value)
            text = extracted.content_md
            attachments = extracted.attachments
            notify = {
                "level": "normal",
                "title": self.services.settings.assistant_name,
                "body": notification_body(text, attachments, fallback="回复已完成"),
            }
        elif state == "cancelled":
            source = "cancelled_queued" if queued_cancel else "stopped"
            text = (turn.text + "\n\n已停止生成。").strip()
        else:
            source = "system"
            text = (turn.text + "\n\nHermes 调用失败：" + value).strip()
        async with self.repo.db.transaction() as conn:
            message = await self.repo.add_message(
                segment_id,
                "assistant",
                text,
                tool_trace=turn.tools,
                attachments=attachments,
                source_type=source,
            )
            await conn.execute(
                "UPDATE turns SET status=?, result_id=? WHERE turn_id=?", (state, message["id"], turn.id)
            )
            if state == "completed" and turn.goal_index_signature:
                await self.services.mark_goal_index_injected(segment_id, turn.goal_index_signature)
            if state == "completed" and turn.proactive_ids:
                await self.repo.mark_messages_context_consumed(turn.proactive_ids)
            message["reply_to_turn_id"] = turn.id
            data = dict(
                turn_id=turn.id,
                message_id=message["id"],
                message=message,
                status=state,
                response_id=turn.response_id,
            )
            if queued_cancel:
                data["cancelled_queued"] = True
            if state == "failed":
                data["error"] = value
            event = await self.repo.append_event(TERMINAL[state], data, notify)
        await self.services.bus.publish(event)
        turn.push("message." + state, **{k: v for k, v in data.items() if k != "turn_id"})

    async def stop_active(self, turn_id=None):
        if turn_id is None:
            if len(self._active) > 1:
                raise Conflict("存在多个回合，请指定回合编号")
            turn_id = next(iter(self._active), None)
        turn = self._active.get(turn_id)
        if not turn or turn.state in TERMINAL or turn.stop.is_set():
            return False
        turn.stop.set()
        logger.info("turn=%s explicit stop", turn.id)
        if turn.state == "queued":
            # An item waiting on the execution lock should disappear immediately.
            turn.task.cancel()
            turn.task = asyncio.create_task(self._cancel_waiting(turn))
        elif turn.upstream and not turn.upstream.done():
            turn.upstream.cancel()
        return True

    async def _cancel_waiting(self, turn):
        try:
            await self._finish(turn, turn.segment_id, "cancelled", "", queued_cancel=True)
        finally:
            self._active.pop(turn.id, None)

    async def close(self):
        tasks = [turn.task for turn in self._active.values()]
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
