"""Single-process, durable turn ownership. SSE connections are observers only."""

from __future__ import annotations

import asyncio
import logging
import time
import uuid
from collections import deque
from contextlib import suppress
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from typing import Any

import httpx

from .db import utc_now
from .goal_context import parse_iso
from .hermes.client import HermesApprovalConflict
from .hermes.parser import response_text
from .media_extract import notification_body
from .openui import extract_inline_openui

logger = logging.getLogger("talaria.turns")
TERMINAL = {"completed": "chat.message", "failed": "chat.error", "cancelled": "chat.stopped"}
DEFAULT_APPROVAL_TIMEOUT_SECONDS = 180
VALID_APPROVAL_DECISIONS = frozenset({"allow_once", "allow_session", "deny"})


def _public_approval(row: Any) -> dict[str, Any]:
    data = dict(row)
    allow_session = bool(data.get("allow_session", 1))
    allowed = ["deny", "allow_once", *(["allow_session"] if allow_session else [])]
    return {
        "approval_id": data["request_id"],
        "request_id": data["request_id"],
        "turn_id": int(data["turn_id"]),
        "run_id": data["run_id"],
        "tool_name": data.get("tool_name") or "dangerous_tool",
        "command": data.get("command") or "",
        "description": data.get("description") or "",
        "why": data.get("why") or "",
        "pattern_key": data.get("pattern_key") or "",
        "allow_session": allow_session,
        "allowed_decisions": allowed,
        "status": data["status"],
        "decision": data.get("decision"),
        "reason": data.get("reason"),
        "timeout_seconds": data.get("timeout_seconds"),
        "expires_at": data.get("expires_at"),
        "created_at": data["created_at"],
        "resolved_at": data.get("resolved_at"),
    }


def _approval_expired(expires_at: str | None, *, now: datetime | None = None) -> bool:
    parsed = parse_iso(expires_at)
    if parsed is None:
        return False
    current = now or datetime.now(timezone.utc)
    if current.tzinfo is None:
        current = current.replace(tzinfo=timezone.utc)
    return current >= parsed


def _approval_notify_body(approval: dict[str, Any]) -> str:
    tool = str(approval.get("tool_name") or "高危工具").strip()
    preview = str(approval.get("command") or approval.get("description") or "").strip()
    preview = " ".join(preview.split())
    if preview:
        if len(preview) > 100:
            preview = preview[:99] + "…"
        return f"请求执行 {tool}：{preview}"
    return f"请求执行高危工具 {tool}，请尽快审批"


class AttachmentNotFound(ValueError):
    pass


class Conflict(ValueError):
    pass


class TurnNotFound(LookupError):
    pass


@dataclass
class Turn:
    id: int
    segment_id: int = 0
    state: str = "queued"
    frames: deque = field(default_factory=lambda: deque(maxlen=256))
    changed: asyncio.Event = field(default_factory=asyncio.Event)
    stop: asyncio.Event = field(default_factory=asyncio.Event)
    # Completion future kept for callers/tests that await ``turn.task``.
    task: asyncio.Future | None = None
    upstream: asyncio.Task | None = None
    response_id: str | None = None
    seq: int = 0
    text: str = ""
    commentary: str = ""
    tools: list = field(default_factory=list)
    goal_index_signature: str | None = None
    channel_hint_signature: str | None = None
    feed_request_key: str | None = None
    proactive_ids: list[int] = field(default_factory=list)
    terminal: dict | None = None
    committing: bool = False
    queue_order: int | None = None
    msg: dict[str, Any] | None = None
    segment: dict[str, Any] | None = None
    attachments: list[dict[str, Any]] = field(default_factory=list)
    hermes_text: str | None = None
    pending_approval: dict[str, Any] | None = None
    approval_timer: asyncio.Task | None = None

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
                    approval=self.pending_approval,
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
        self._queue: list[Turn] = []
        self._queue_lock = asyncio.Lock()
        self._queue_changed = asyncio.Event()
        self._dispatcher: asyncio.Task | None = None
        self._cancel_tasks: set[asyncio.Task] = set()
        self._bg_tasks: set[asyncio.Task] = set()
        self._approval_locks: dict[int, asyncio.Lock] = {}
        self.admission = asyncio.Lock()
        self.admission_count = 0

    def _approval_lock(self, turn_id: int) -> asyncio.Lock:
        lock = self._approval_locks.get(turn_id)
        if lock is None:
            lock = asyncio.Lock()
            self._approval_locks[turn_id] = lock
        return lock

    def _spawn_bg(self, coro) -> asyncio.Task:
        task = asyncio.create_task(coro)
        self._bg_tasks.add(task)
        task.add_done_callback(self._bg_tasks.discard)
        return task

    async def _expire_stale_approvals(self, turn_id: int | None = None) -> None:
        if turn_id is not None:
            rows = await self.repo.db.fetchall(
                "SELECT * FROM turn_approvals WHERE turn_id=? AND status='pending'",
                (int(turn_id),),
            )
        else:
            rows = await self.repo.db.fetchall(
                "SELECT * FROM turn_approvals WHERE status='pending'"
            )
        now = datetime.now(timezone.utc)
        for row in rows:
            if _approval_expired(row["expires_at"], now=now):
                await self._settle_approval(
                    int(row["turn_id"]),
                    str(row["request_id"]),
                    status="expired",
                    reason="timeout",
                )

    async def _latest_pending_approval(self, turn_id: int) -> dict[str, Any] | None:
        row = await self.repo.db.fetchone(
            "SELECT * FROM turn_approvals WHERE turn_id=? AND status='pending' ORDER BY id DESC LIMIT 1",
            (int(turn_id),),
        )
        return _public_approval(row) if row else None

    async def _list_turn_approvals(self, turn_id: int) -> list[dict[str, Any]]:
        rows = await self.repo.db.fetchall(
            "SELECT * FROM turn_approvals WHERE turn_id=? ORDER BY id ASC",
            (int(turn_id),),
        )
        return [_public_approval(row) for row in rows]

    async def _record_approval_required(
        self, turn: Turn, raw: dict[str, Any]
    ) -> dict[str, Any] | None:
        request_id = str(raw.get("request_id") or "").strip() or f"appr-{uuid.uuid4().hex[:12]}"
        run_id = str(raw.get("run_id") or turn.response_id or "").strip() or f"turn-{turn.id}"
        if run_id and not turn.response_id:
            turn.response_id = run_id
            async with self.repo.db.transaction() as conn:
                await conn.execute(
                    "UPDATE turns SET response_id=? WHERE turn_id=?", (turn.response_id, turn.id)
                )
        raw_timeout = raw.get("timeout_seconds")
        timeout_seconds = (
            int(raw_timeout)
            if isinstance(raw_timeout, int) and not isinstance(raw_timeout, bool) and raw_timeout > 0
            else DEFAULT_APPROVAL_TIMEOUT_SECONDS
        )
        now_dt = datetime.now(timezone.utc)
        now_iso = now_dt.isoformat(timespec="milliseconds")
        expires_at = raw.get("expires_at")
        parsed_expires = parse_iso(expires_at) if isinstance(expires_at, str) else None
        if parsed_expires is None:
            parsed_expires = now_dt + timedelta(seconds=timeout_seconds)
            expires_at = parsed_expires.isoformat(timespec="milliseconds")
        else:
            expires_at = parsed_expires.isoformat(timespec="milliseconds")

        async with self._approval_lock(turn.id):
            existing = await self.repo.db.fetchone(
                "SELECT * FROM turn_approvals WHERE turn_id=? AND request_id=?",
                (turn.id, request_id),
            )
            if existing is not None:
                if existing["status"] != "pending":
                    return None
                approval = _public_approval(existing)
                turn.pending_approval = approval
                return approval

            raw_gen = raw.get("execution_generation")
            exec_gen = (
                int(raw_gen)
                if isinstance(raw_gen, int) and not isinstance(raw_gen, bool)
                else None
            )
            async with self.repo.db.transaction() as conn:
                await conn.execute(
                    "INSERT INTO turn_approvals("
                    "turn_id, run_id, request_id, execution_generation, tool_name, command, "
                    "description, why, pattern_key, allow_session, status, timeout_seconds, "
                    "expires_at, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    (
                        turn.id,
                        run_id,
                        request_id,
                        exec_gen,
                        str(raw.get("tool_name") or "dangerous_tool"),
                        str(raw.get("command") or ""),
                        str(raw.get("description") or ""),
                        str(raw.get("why") or ""),
                        str(raw.get("pattern_key") or ""),
                        1 if raw.get("allow_session", True) else 0,
                        "pending",
                        timeout_seconds,
                        expires_at,
                        now_iso,
                    ),
                )
                row = await (
                    await conn.execute(
                        "SELECT * FROM turn_approvals WHERE turn_id=? AND request_id=?",
                        (turn.id, request_id),
                    )
                ).fetchone()
                approval = _public_approval(row)
                notify = {
                    "level": "important",
                    "title": f"{self.services.settings.assistant_name} 需要审批",
                    "body": _approval_notify_body(approval),
                }
                event = await self.repo.append_event(
                    "turn.approval_required",
                    {
                        "turn_id": turn.id,
                        "message_id": turn.id,
                        "approval": approval,
                    },
                    notify=notify,
                )
            turn.pending_approval = approval
            if turn.approval_timer is not None and not turn.approval_timer.done():
                turn.approval_timer.cancel()
            delay = max(0.05, (parsed_expires - datetime.now(timezone.utc)).total_seconds())
            turn.approval_timer = self._spawn_bg(
                self._watch_approval_expiry(turn.id, request_id, delay)
            )
            await self.services.bus.publish(event)
            turn.push("turn.approval_required", approval=approval)
            return approval

    async def _watch_approval_expiry(
        self, turn_id: int, request_id: str, delay_seconds: float
    ) -> None:
        try:
            await asyncio.sleep(delay_seconds)
            await self._settle_approval(
                turn_id, request_id, status="expired", reason="timeout"
            )
        except asyncio.CancelledError:
            return
        except Exception:
            logger.exception("turn=%s approval expiry watcher failed", turn_id)

    async def _settle_approval(
        self,
        turn_id: int,
        request_id: str | None,
        *,
        status: str,
        decision: str | None = None,
        reason: str | None = None,
    ) -> dict[str, Any] | None:
        async with self._approval_lock(turn_id):
            if request_id:
                row = await self.repo.db.fetchone(
                    "SELECT * FROM turn_approvals WHERE turn_id=? AND request_id=? AND status='pending'",
                    (turn_id, request_id),
                )
            else:
                row = await self.repo.db.fetchone(
                    "SELECT * FROM turn_approvals WHERE turn_id=? AND status='pending' ORDER BY id DESC LIMIT 1",
                    (turn_id,),
                )
            if row is None:
                return None
            resolved_at = utc_now()
            target_req = str(row["request_id"])
            async with self.repo.db.transaction() as conn:
                cur = await conn.execute(
                    "UPDATE turn_approvals SET status=?, decision=COALESCE(?, decision), "
                    "reason=COALESCE(?, reason), resolved_at=? "
                    "WHERE turn_id=? AND request_id=? AND status='pending'",
                    (status, decision, reason, resolved_at, turn_id, target_req),
                )
                if cur.rowcount == 0:
                    return None
                updated_row = await (
                    await conn.execute(
                        "SELECT * FROM turn_approvals WHERE turn_id=? AND request_id=?",
                        (turn_id, target_req),
                    )
                ).fetchone()
                approval = _public_approval(updated_row)
                event = await self.repo.append_event(
                    "turn.approval_resolved",
                    {
                        "turn_id": turn_id,
                        "message_id": turn_id,
                        "approval": approval,
                    },
                )
            turn = self._active.get(turn_id)
            if isinstance(turn, Turn):
                if (
                    turn.pending_approval is not None
                    and turn.pending_approval.get("request_id") == target_req
                ):
                    turn.pending_approval = None
                    if turn.approval_timer is not None and not turn.approval_timer.done():
                        turn.approval_timer.cancel()
                        turn.approval_timer = None
                turn.push("turn.approval_resolved", approval=approval)
            await self.services.bus.publish(event)
            return approval

    async def _settle_all_pending_approvals(
        self, turn_id: int, *, status: str, reason: str | None = None
    ) -> None:
        rows = await self.repo.db.fetchall(
            "SELECT request_id FROM turn_approvals WHERE turn_id=? AND status='pending'",
            (int(turn_id),),
        )
        for row in rows:
            await self._settle_approval(
                int(turn_id), str(row["request_id"]), status=status, reason=reason
            )

    async def submit_approval(
        self,
        turn_id: int,
        *,
        decision: str,
        request_id: str | None = None,
    ) -> dict[str, Any]:
        tid = int(turn_id)
        if decision not in VALID_APPROVAL_DECISIONS:
            raise ValueError("decision 必须为 allow_once、allow_session 或 deny")
        turn_row = await self.repo.db.fetchone(
            "SELECT * FROM turns WHERE turn_id=?", (tid,)
        )
        if turn_row is None:
            raise TurnNotFound(tid)

        async with self._approval_lock(tid):
            if turn_row["result_id"] is not None or turn_row["status"] in TERMINAL:
                raise Conflict("回合已结束，无法审批")

            if request_id:
                row = await self.repo.db.fetchone(
                    "SELECT * FROM turn_approvals WHERE turn_id=? AND request_id=?",
                    (tid, request_id),
                )
            else:
                row = await self.repo.db.fetchone(
                    "SELECT * FROM turn_approvals WHERE turn_id=? ORDER BY id DESC LIMIT 1",
                    (tid,),
                )
            if row is None:
                raise Conflict("当前回合没有待审批请求")

            target_req = str(row["request_id"])
            if row["status"] == "pending" and _approval_expired(row["expires_at"]):
                resolved_at = utc_now()
                async with self.repo.db.transaction() as conn:
                    await conn.execute(
                        "UPDATE turn_approvals SET status='expired', reason='timeout', resolved_at=? "
                        "WHERE turn_id=? AND request_id=? AND status='pending'",
                        (resolved_at, tid, target_req),
                    )
                    updated_row = await (
                        await conn.execute(
                            "SELECT * FROM turn_approvals WHERE turn_id=? AND request_id=?",
                            (tid, target_req),
                        )
                    ).fetchone()
                    expired_approval = _public_approval(updated_row)
                    event = await self.repo.append_event(
                        "turn.approval_resolved",
                        {
                            "turn_id": tid,
                            "message_id": tid,
                            "approval": expired_approval,
                        },
                    )
                turn = self._active.get(tid)
                if isinstance(turn, Turn):
                    turn.pending_approval = None
                    if turn.approval_timer is not None and not turn.approval_timer.done():
                        turn.approval_timer.cancel()
                        turn.approval_timer = None
                    turn.push("turn.approval_resolved", approval=expired_approval)
                await self.services.bus.publish(event)
                raise Conflict("审批请求已超时失效")

            if row["status"] == "expired":
                raise Conflict("审批请求已超时失效")
            if row["status"] != "pending":
                raise Conflict("审批请求已处理，请勿重复提交")

            if decision == "allow_session" and not bool(row["allow_session"]):
                raise ValueError("当前操作仅支持允许一次或拒绝")

            if not hasattr(self.services.hermes, "submit_approval"):
                raise Conflict("当前 Hermes 客户端未启用审批回传")

            try:
                await self.services.hermes.submit_approval(
                    str(row["run_id"]),
                    decision=decision,
                    request_id=target_req,
                    execution_generation=row["execution_generation"],
                )
            except HermesApprovalConflict as exc:
                resolved_at = utc_now()
                async with self.repo.db.transaction() as conn:
                    await conn.execute(
                        "UPDATE turn_approvals SET status='expired', reason='upstream_not_pending', resolved_at=? "
                        "WHERE turn_id=? AND request_id=? AND status='pending'",
                        (resolved_at, tid, target_req),
                    )
                    updated_row = await (
                        await conn.execute(
                            "SELECT * FROM turn_approvals WHERE turn_id=? AND request_id=?",
                            (tid, target_req),
                        )
                    ).fetchone()
                    stale_approval = _public_approval(updated_row)
                    event = await self.repo.append_event(
                        "turn.approval_resolved",
                        {
                            "turn_id": tid,
                            "message_id": tid,
                            "approval": stale_approval,
                        },
                    )
                turn = self._active.get(tid)
                if isinstance(turn, Turn):
                    turn.pending_approval = None
                    if turn.approval_timer is not None and not turn.approval_timer.done():
                        turn.approval_timer.cancel()
                        turn.approval_timer = None
                    turn.push("turn.approval_resolved", approval=stale_approval)
                await self.services.bus.publish(event)
                raise Conflict("审批已失效或已在其他端处理") from exc

            resolved_at = utc_now()
            async with self.repo.db.transaction() as conn:
                await conn.execute(
                    "UPDATE turn_approvals SET status='resolved', decision=?, resolved_at=? "
                    "WHERE turn_id=? AND request_id=? AND status='pending'",
                    (decision, resolved_at, tid, target_req),
                )
                updated_row = await (
                    await conn.execute(
                        "SELECT * FROM turn_approvals WHERE turn_id=? AND request_id=?",
                        (tid, target_req),
                    )
                ).fetchone()
                approval = _public_approval(updated_row)
                event = await self.repo.append_event(
                    "turn.approval_resolved",
                    {
                        "turn_id": tid,
                        "message_id": tid,
                        "approval": approval,
                    },
                )
            turn = self._active.get(tid)
            if isinstance(turn, Turn):
                if (
                    turn.pending_approval is not None
                    and turn.pending_approval.get("request_id") == target_req
                ):
                    turn.pending_approval = None
                    if turn.approval_timer is not None and not turn.approval_timer.done():
                        turn.approval_timer.cancel()
                        turn.approval_timer = None
                turn.push("turn.approval_resolved", approval=approval)
            await self.services.bus.publish(event)
            return {"turn_id": tid, "approval": approval}

    def _ensure_dispatcher(self) -> None:
        if self._dispatcher is None or self._dispatcher.done():
            self._dispatcher = asyncio.create_task(
                self._dispatch_loop(), name="talaria-turn-dispatcher"
            )

    async def pending_turns(self) -> list[dict[str, Any]]:
        await self._expire_stale_approvals()
        rows = await self.repo.db.fetchall(
            "SELECT turn_id, status, request_id, COALESCE(queue_order, turn_id) AS queue_order "
            "FROM turns WHERE result_id IS NULL "
            "ORDER BY CASE status WHEN 'running' THEN 0 ELSE 1 END, "
            "COALESCE(queue_order, turn_id) ASC, turn_id ASC"
        )
        items: list[dict[str, Any]] = []
        for row in rows:
            tid = int(row["turn_id"])
            entry: dict[str, Any] = {
                "turn_id": tid,
                "status": row["status"],
                "request_id": row["request_id"],
                "queue_order": int(
                    row["queue_order"] if row["queue_order"] is not None else tid
                ),
            }
            pending_approval = await self._latest_pending_approval(tid)
            if pending_approval is not None:
                entry["pending_approval"] = pending_approval
            items.append(entry)
        return items

    def _current_running_turn_id(self) -> int | None:
        for turn in self._active.values():
            if isinstance(turn, Turn) and turn.state == "running":
                return turn.id
        return None

    def _queue_base(self, queued: list[Turn]) -> int:
        queued_ids = {turn.id for turn in queued}
        running_orders = [
            int(turn.queue_order or 0)
            for turn in self._active.values()
            if isinstance(turn, Turn)
            and turn.state == "running"
            and turn.id not in queued_ids
        ]
        return max(running_orders, default=0)

    @staticmethod
    async def _write_queue_orders(conn: Any, queued: list[Turn], *, base: int = 0) -> None:
        for offset, turn in enumerate(queued, start=1):
            order = base + offset
            await conn.execute(
                "UPDATE turns SET queue_order=? WHERE turn_id=?", (order, turn.id)
            )

    @staticmethod
    def _resolve_turn_future(turn: Turn) -> None:
        future = turn.task
        if isinstance(future, asyncio.Future) and not future.done():
            future.set_result(None)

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
        await self._expire_stale_approvals(int(turn_id))
        row = await self.repo.db.fetchone("SELECT * FROM turns WHERE turn_id=?", (turn_id,))
        if not row:
            return None
        result = dict(row)
        result["message"] = await self.repo.get_message(turn_id)
        pending_approval = await self._latest_pending_approval(int(turn_id))
        result["pending_approval"] = pending_approval
        approvals = await self._list_turn_approvals(int(turn_id))
        if approvals:
            result["approvals"] = approvals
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
                    if isinstance(previous, Turn) and previous.task is not None:
                        _, pending = await asyncio.wait([previous.task], timeout=5)
                    else:
                        pending = set()
                    status = await self.status(interrupt_turn_id)
                    if pending or status is None or not status.get("result_id"):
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
                turn.msg = msg
                turn.segment = segment
                turn.attachments = list(attachments or [])
                turn.hermes_text = hermes_text
                turn.task = asyncio.get_running_loop().create_future()
                order_cur = await conn.execute(
                    "SELECT COALESCE(MAX(queue_order), 0) + 1 AS next_order FROM turns"
                )
                order_row = await order_cur.fetchone()
                queue_order = int(order_row["next_order"])
                turn.queue_order = queue_order
                await conn.execute(
                    "INSERT INTO turns(turn_id,request_id,status,interaction_id,card_id,queue_order) "
                    "VALUES(?,?,?,?,?,?)",
                    (
                        turn.id,
                        key,
                        turn.state,
                        action["id"] if action else None,
                        card,
                        queue_order,
                    ),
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
            for event in events:
                await self.services.bus.publish(event)
            async with self._queue_lock:
                self._queue.append(turn)
            self._ensure_dispatcher()
            self._queue_changed.set()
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
        channel_hint = None
        if hasattr(self.services, "channel_hint_for_segment"):
            pending_hint = await self.services.channel_hint_for_segment(segment["id"])
            if pending_hint is not None:
                channel_hint, turn.channel_hint_signature = pending_hint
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
            channel_hint=channel_hint,
            interactive_approvals=True,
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
            elif event.kind == "approval_required":
                await self._record_approval_required(turn, event.approval or {})
            elif event.kind == "approval_resolved":
                info = event.approval or {}
                settled_status = (
                    "expired"
                    if info.get("expired")
                    else ("cancelled" if info.get("cancelled") else "resolved")
                )
                await self._settle_approval(
                    turn.id,
                    info.get("request_id") or None,
                    status=settled_status,
                    decision=info.get("decision"),
                    reason=info.get("reason"),
                )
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

    async def _next_queued_turn(self) -> Turn | None:
        async with self._queue_lock:
            while self._queue:
                turn = self._queue.pop(0)
                if turn.state == "queued" and not turn.stop.is_set():
                    # Mark the transition atomically under the queue lock so a
                    # concurrent stop/reorder cannot treat it as still queued.
                    turn.state = "running"
                    return turn
            return None

    async def _dispatch_loop(self) -> None:
        while True:
            turn = await self._next_queued_turn()
            if turn is None:
                self._queue_changed.clear()
                async with self._queue_lock:
                    if self._queue:
                        continue
                await self._queue_changed.wait()
                continue
            await self._run(turn)

    async def _run(self, turn: Turn) -> None:
        start = time.monotonic()
        try:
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
                    assert turn.msg is not None and turn.segment is not None
                    turn.upstream = asyncio.create_task(
                        self._consume_or_recover(
                            turn,
                            turn.msg,
                            turn.segment,
                            turn.attachments,
                            hermes_text=turn.hermes_text,
                        )
                    )
                    try:
                        outcome = await turn.upstream
                    except asyncio.CancelledError:
                        if not turn.stop.is_set() or asyncio.current_task().cancelling():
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
                turn.segment_id,
                *outcome,
                queued_cancel=(outcome[0] == "cancelled" and not started),
            )
        except Exception:
            logger.exception("turn=%s persistence failed", turn.id)
            turn.push("message.failed", error="保存回复失败，请刷新核对")
        finally:
            self._active.pop(turn.id, None)
            self._resolve_turn_future(turn)
            logger.info(
                "turn=%s status=%s elapsed=%.2f",
                turn.id,
                turn.state,
                time.monotonic() - start,
            )

    async def _move_to_front(
        self, requested: list[int], *, target: Turn | None = None
    ) -> dict[str, Any]:
        # The caller holds admission until both the committed order and its
        # notification are visible, even if the HTTP request is cancelled.
        task = asyncio.create_task(self._commit_order(requested, target))
        try:
            return await asyncio.shield(task)
        except asyncio.CancelledError:
            while not task.done():
                with suppress(asyncio.CancelledError):
                    await asyncio.shield(task)
            task.result()
            raise

    async def _commit_order(
        self, requested: list[int], target: Turn | None
    ) -> dict[str, Any]:
        async with self._queue_lock:
            queued = {
                turn.id: turn for turn in self._queue
                if turn.state == "queued" and not turn.stop.is_set()
            }
            if target is not None:
                if target.stop.is_set():
                    raise Conflict("回合已停止")
                if target.state == "running":
                    return {"active_turn_id": target.id, "queued_turn_ids": list(queued)}
                if target.id not in queued:
                    raise Conflict("回合已结束")

            ordered = [queued.pop(tid) for tid in requested if tid in queued]
            ordered.extend(queued.values())
            base = self._queue_base(ordered)
            async with self.repo.db.transaction() as conn:
                await self._write_queue_orders(conn, ordered, base=base)
                payload = {
                    "active_turn_id": self._current_running_turn_id(),
                    "queued_turn_ids": [turn.id for turn in ordered],
                }
                event = await self.repo.append_event("chat.queue_reordered", payload)
            self._queue = ordered
            for order, turn in enumerate(ordered, base + 1):
                turn.queue_order = order
            self._queue_changed.set()
        await self.services.bus.publish(event)
        return payload

    async def reorder_turns(self, turn_ids: list[int]) -> dict[str, Any]:
        async with self.admission:
            payload = await self._move_to_front(turn_ids)
        return {**payload, "pending": await self.pending_turns()}

    async def send_now(self, turn_id: int) -> dict[str, Any]:
        tid = int(turn_id)
        async with self.admission:
            turn = self._active.get(tid)
            if not isinstance(turn, Turn):
                record = await self.status(tid)
                if record is None:
                    raise TurnNotFound(tid)
                if record.get("status") in TERMINAL:
                    raise Conflict("回合已结束")
                raise Conflict("回合当前不可操作")
            payload = await self._move_to_front([tid], target=turn)
            active_id = payload["active_turn_id"]
            queued_ids = payload["queued_turn_ids"]
            if active_id == tid:
                return {
                    "turn_id": tid,
                    "interrupted_turn_id": None,
                    "queued_turn_ids": queued_ids,
                    "status": "running",
                }
            # Publishing can yield to a concurrent stop. Check the target again
            # and signal the running turn without yielding between these steps.
            async with self._queue_lock:
                if turn.stop.is_set() or turn.state == "cancelled":
                    raise Conflict("回合已停止")
                active = self._active.get(active_id) if active_id is not None else None
                if (
                    turn.state != "queued" or not self._queue or self._queue[0] is not turn
                    or not isinstance(active, Turn) or active.state != "running"
                    or not self._request_stop(active)
                ):
                    active_id = None
                elif (
                    active.response_id
                    and active.response_id.startswith("run_")
                    and hasattr(self.services.hermes, "stop_run")
                ):
                    self._spawn_bg(self.services.hermes.stop_run(active.response_id))
            return {
                "turn_id": tid,
                "interrupted_turn_id": active_id,
                "queued_turn_ids": queued_ids,
                "status": "promoted",
            }

    async def _finish(self, turn, segment_id, state, value, *, queued_cancel=False):
        async with self.services.media_batch():
            extracted = None
            openui_extracted = None
            if state == "completed" and not turn.stop.is_set():
                turn.upstream = asyncio.create_task(self.services.extract_inline_media(value))
                try:
                    extracted = await turn.upstream
                except asyncio.CancelledError:
                    if not turn.stop.is_set() or asyncio.current_task().cancelling():
                        raise
                if extracted is not None and not turn.stop.is_set():
                    openui_extracted = extract_inline_openui(extracted.content_md)
            await self._persist_result(
                turn, segment_id, state, value, extracted, openui_extracted, queued_cancel
            )

    async def _persist_result(
        self, turn, segment_id, state, value, extracted, openui_extracted, queued_cancel
    ):
        if turn.stop.is_set() and state != "cancelled":
            state = "cancelled"
            value = ""
        turn.committing = True
        if turn.approval_timer is not None and not turn.approval_timer.done():
            turn.approval_timer.cancel()
            turn.approval_timer = None
        turn.pending_approval = None
        await self._settle_all_pending_approvals(
            turn.id,
            status="cancelled" if state in {"cancelled", "failed"} else "expired",
            reason=f"turn_{state}",
        )
        for item in turn.tools:
            if item["status"] == "running":
                item.update(
                    status="completed" if state == "completed" else "stopped", finished_at=utc_now()
                )
        notify = None
        attachments = None
        openui_dsl = None
        content_blocks = None
        if state == "completed":
            source = "agent"
            assert extracted is not None
            if openui_extracted is not None:
                text = openui_extracted.content_md
                openui_dsl = openui_extracted.openui_dsl
                content_blocks = openui_extracted.content_blocks
                fallback = (
                    (openui_extracted.card_title or "[卡片]")
                    if openui_dsl
                    else "回复已完成"
                )
            else:
                text = extracted.content_md
                fallback = "回复已完成"
            attachments = extracted.attachments
            notify = {
                "level": "normal",
                "title": self.services.settings.assistant_name,
                "body": notification_body(text, attachments, fallback=fallback),
            }
        elif state == "cancelled":
            source = "cancelled_queued" if queued_cancel else "stopped"
            text = (turn.text + "\n\n已停止生成。").strip()
        else:
            source = "system"
            text = (turn.text + "\n\nHermes 调用失败：" + value).strip()
        async with self.repo.db.transaction() as conn:
            await self.services.persist_media(attachments)
            message = await self.repo.add_message(
                segment_id,
                "assistant",
                text,
                openui_dsl=openui_dsl,
                content_blocks=content_blocks,
                tool_trace=turn.tools,
                attachments=attachments,
                source_type=source,
            )
            await conn.execute(
                "UPDATE turns SET status=?, result_id=? WHERE turn_id=?", (state, message["id"], turn.id)
            )
            if state == "completed" and turn.goal_index_signature:
                await self.services.mark_goal_index_injected(segment_id, turn.goal_index_signature)
            if state == "completed" and turn.channel_hint_signature:
                await self.services.mark_channel_hint_injected(segment_id, turn.channel_hint_signature)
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
        turn.state = state
        await self.services.bus.publish(event)
        turn.push("message." + state, **{k: v for k, v in data.items() if k != "turn_id"})

    async def stop_active(self, turn_id=None):
        if turn_id is None:
            if len(self._active) > 1:
                raise Conflict("存在多个回合，请指定回合编号")
            turn_id = next(iter(self._active), None)
        turn = self._active.get(turn_id)
        if not isinstance(turn, Turn) or not self._request_stop(turn):
            return False
        if (
            turn.response_id
            and turn.response_id.startswith("run_")
            and hasattr(self.services.hermes, "stop_run")
        ):
            self._spawn_bg(self.services.hermes.stop_run(turn.response_id))
        if turn.state == "queued":
            async with self._queue_lock:
                self._queue = [item for item in self._queue if item is not turn]
            task = asyncio.create_task(self._cancel_waiting(turn))
            self._cancel_tasks.add(task)
            task.add_done_callback(self._cancel_tasks.discard)
        return True

    @staticmethod
    def _request_stop(turn: Turn) -> bool:
        if turn.committing or turn.state in TERMINAL or turn.stop.is_set():
            return False
        turn.stop.set()
        logger.info("turn=%s explicit stop", turn.id)
        if turn.upstream and not turn.upstream.done():
            turn.upstream.cancel()
        return True

    async def _cancel_waiting(self, turn):
        try:
            await self._finish(turn, turn.segment_id, "cancelled", "", queued_cancel=True)
        finally:
            self._active.pop(turn.id, None)
            self._resolve_turn_future(turn)

    async def close(self):
        dispatcher = self._dispatcher
        self._dispatcher = None
        if dispatcher is not None and not dispatcher.done():
            dispatcher.cancel()
        cancel_tasks = list(self._cancel_tasks)
        for task in cancel_tasks:
            task.cancel()
        bg_tasks = list(self._bg_tasks)
        for task in bg_tasks:
            task.cancel()
        upstreams: list[asyncio.Task] = []
        for turn in list(self._active.values()):
            if not isinstance(turn, Turn):
                continue
            if turn.approval_timer is not None and not turn.approval_timer.done():
                turn.approval_timer.cancel()
            if turn.upstream is not None and not turn.upstream.done():
                turn.upstream.cancel()
                upstreams.append(turn.upstream)
            self._resolve_turn_future(turn)
        self._queue.clear()
        self._active.clear()
        if dispatcher is not None:
            with suppress(asyncio.CancelledError, Exception):
                await dispatcher
        if cancel_tasks:
            await asyncio.gather(*cancel_tasks, return_exceptions=True)
        if bg_tasks:
            await asyncio.gather(*bg_tasks, return_exceptions=True)
        if upstreams:
            await asyncio.gather(*upstreams, return_exceptions=True)
