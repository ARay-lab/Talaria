from __future__ import annotations

import json
import uuid
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any

from ..interactions import build_interaction_receipt
from ..schemas import normalize_topic
from .database import Database

# Fetch the original card even when it falls outside the requested history page.
_MESSAGE_SELECT = """
    SELECT m.*, s.external_id AS segment_external_id, t.turn_id AS reply_to_turn_id,
           i.id AS _legacy_interaction_id, i.card_id AS _legacy_card_id,
           i.message_id AS _legacy_message_id, i.feed_item_id AS _legacy_feed_item_id,
           i.action_id AS _legacy_action_id, i.payload_json AS _legacy_payload_json,
           COALESCE(src.openui_dsl, f.openui_dsl) AS _legacy_dsl,
           src.content_md AS _legacy_context, f.title AS _legacy_title
    FROM messages m
    JOIN context_segments s ON s.id = m.segment_id
    LEFT JOIN turns t ON t.result_id = m.id
    LEFT JOIN turns ti ON ti.turn_id = m.id AND m.interaction_json IS NULL
    LEFT JOIN interactions i ON i.id = ti.interaction_id
    LEFT JOIN messages src ON src.id = i.message_id
    LEFT JOIN feed_items f ON f.id = i.feed_item_id AND i.message_id IS NULL
"""


# Cancelled queued turns have two hidden rows: the original request and
# its cancellation receipt. Neither should reappear via search or context.
_VISIBLE_HISTORY = """
    m.source_type != 'cancelled_queued' AND NOT EXISTS (
        SELECT 1 FROM turns q LEFT JOIN messages r ON r.id = q.result_id
        WHERE q.turn_id = m.id AND (q.status = 'queued' OR r.source_type = 'cancelled_queued')
    )
"""


@dataclass(frozen=True)
class WakeupQuota:
    day: str
    sent_at: str
    limit: int


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def _row_dict(row: Any) -> dict[str, Any]:
    return dict(row) if row is not None else None


def _json(value: Any, default: Any) -> str:
    return json.dumps(value if value is not None else default, ensure_ascii=False)


def _loads(raw: str | None, default: Any) -> Any:
    if raw is None:
        return default
    try:
        return json.loads(raw)
    except (TypeError, ValueError):
        return default


def public_attachment(item: dict) -> dict:
    data = {
        key: item[key]
        for key in ("id", "filename", "mime_type", "kind", "size", "created_at")
        if key in item
    }
    if data.get("id"):
        data["url"] = f"/api/v1/attachments/{data['id']}"
    return data


def public_payload(payload: dict) -> dict:
    # Old events predate the public attachment representation.
    message = payload.get("message")
    if isinstance(message, dict) and message.get("attachments"):
        message["attachments"] = [public_attachment(a) for a in message["attachments"]]
    return payload


@dataclass(slots=True)
class Event:
    event_id: int
    type: str
    payload: dict[str, Any]
    notify: dict[str, Any] | None
    created_at: str

    def as_dict(self) -> dict[str, Any]:
        return {
            "event_id": self.event_id,
            "type": self.type,
            "notify": self.notify,
            "payload": self.payload,
            "created_at": self.created_at,
        }


class Repository:
    def __init__(self, db: Database):
        self.db = db

    # ------------------------------------------------------------------ events
    async def append_event(
        self,
        type: str,
        payload: dict[str, Any] | None = None,
        notify: dict[str, Any] | None = None,
    ) -> Event:
        created_at = utc_now()
        payload = payload or {}
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                "INSERT INTO events(type, payload_json, notify_json, created_at) VALUES (?, ?, ?, ?)",
                (
                    type,
                    _json(payload, {}),
                    _json(notify, None) if notify is not None else None,
                    created_at,
                ),
            )
            event_id = int(cur.lastrowid)
        return Event(event_id, type, payload, notify, created_at)

    async def list_events(self, since: int = 0, limit: int = 500) -> list[Event]:
        rows = await self.db.fetchall(
            "SELECT event_id, type, payload_json, notify_json, created_at "
            "FROM events WHERE event_id > ? ORDER BY event_id ASC LIMIT ?",
            (since, limit),
        )
        return [
            Event(
                event_id=row["event_id"],
                type=row["type"],
                payload=public_payload(_loads(row["payload_json"], {})),
                notify=_loads(row["notify_json"], None),
                created_at=row["created_at"],
            )
            for row in rows
        ]

    async def latest_event_id(self) -> int:
        row = await self.db.fetchone("SELECT COALESCE(MAX(event_id), 0) AS id FROM events")
        return int(row["id"]) if row else 0

    # ----------------------------------------------------------------- segments
    async def get_or_create_active_segment(self, title: str | None = None) -> dict[str, Any]:
        now = utc_now()
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                "SELECT * FROM context_segments WHERE status = 'active' ORDER BY id DESC LIMIT 1"
            )
            row = await cur.fetchone()
            if row is not None:
                return dict(row)
            external_id = uuid.uuid4().hex
            cur = await conn.execute(
                "INSERT INTO context_segments(external_id, title, status, created_at) "
                "VALUES (?, ?, 'active', ?)",
                (external_id, title, now),
            )
            seg_id = int(cur.lastrowid)
            await conn.execute(
                "INSERT INTO segment_keys(segment_id,session_key,runtime_backend) VALUES (?,?,'acp')",
                (seg_id, external_id),
            )
            cur = await conn.execute("SELECT * FROM context_segments WHERE id = ?", (seg_id,))
            return dict(await cur.fetchone())

    async def segment_binding(self, segment_id: int) -> dict[str, Any]:
        row = await self.db.fetchone("SELECT * FROM segment_keys WHERE segment_id=?", (segment_id,))
        if row is None:
            return dict(segment_id=segment_id, runtime_backend="acp",
                        session_key=None, upstream_session_id=None)
        return dict(row)

    async def bind_acp_session(self, segment_id: int, session_id: str) -> None:
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                "UPDATE segment_keys SET upstream_session_id=? WHERE segment_id=? "
                "AND runtime_backend='acp' AND upstream_session_id IS NULL",
                (session_id, segment_id),
            )
            if cur.rowcount != 1:
                raise ValueError("ACP segment binding changed")

    async def create_segment(self, title: str | None = None) -> dict[str, Any]:
        now = utc_now()
        async with self.db.transaction() as conn:
            await conn.execute("UPDATE context_segments SET status = 'closed' WHERE status = 'active'")
            external_id = uuid.uuid4().hex
            cur = await conn.execute(
                "INSERT INTO context_segments(external_id, title, status, created_at) "
                "VALUES (?, ?, 'active', ?)",
                (external_id, title, now),
            )
            seg_id = int(cur.lastrowid)
            await conn.execute(
                "INSERT INTO segment_keys(segment_id,session_key,runtime_backend) VALUES (?,?,'acp')",
                (seg_id, external_id),
            )
            cur = await conn.execute("SELECT * FROM context_segments WHERE id = ?", (seg_id,))
            return dict(await cur.fetchone())

    async def list_segments(self) -> list[dict[str, Any]]:
        rows = await self.db.fetchall("SELECT * FROM context_segments ORDER BY id ASC")
        return [dict(r) for r in rows]

    # ----------------------------------------------------------------- messages
    @staticmethod
    def _decode_message(row: Any) -> dict[str, Any]:
        data = dict(row)
        data.pop("context_consumed_at", None)
        data["tool_trace"] = _loads(data.pop("tool_trace_json", "[]"), [])
        data["quote_ref"] = _loads(data.pop("quote_ref_json", None), None)
        data["attachments"] = [
            public_attachment(a) for a in _loads(data.pop("attachments_json", "[]"), [])
        ]
        raw_blocks = _loads(data.pop("content_blocks_json", None), None)
        data["content_blocks"] = raw_blocks if isinstance(raw_blocks, list) else None
        interaction = _loads(data.pop("interaction_json", None), None)
        legacy_id = data.pop("_legacy_interaction_id", None)
        legacy_card_id = data.pop("_legacy_card_id", None)
        legacy_message_id = data.pop("_legacy_message_id", None)
        legacy_feed_item_id = data.pop("_legacy_feed_item_id", None)
        legacy_action_id = data.pop("_legacy_action_id", None)
        legacy_payload_json = data.pop("_legacy_payload_json", None)
        source = {
            "openui_dsl": data.pop("_legacy_dsl", None),
            "content_md": data.pop("_legacy_context", None),
            "title": data.pop("_legacy_title", None),
        }
        if interaction is None and legacy_card_id is not None:
            interaction = {
                "id": legacy_id,
                "card_id": legacy_card_id,
                "message_id": legacy_message_id,
                "feed_item_id": legacy_feed_item_id,
                "action_id": legacy_action_id,
                "payload": _loads(legacy_payload_json, {}),
            }
            if source["openui_dsl"]:
                # Reconstruct on read without rewriting historical rows.
                data["content_md"], _, interaction = build_interaction_receipt(interaction, source)
                interaction["id"] = legacy_id
        data["interaction"] = interaction
        return data

    async def add_message(
        self,
        segment_id: int,
        role: str,
        content_md: str,
        *,
        openui_dsl: str | None = None,
        content_blocks: list[dict[str, Any]] | None = None,
        tool_trace: list[dict[str, Any]] | None = None,
        quote_ref: dict[str, Any] | None = None,
        attachments: list[dict[str, Any]] | None = None,
        interaction: dict[str, Any] | None = None,
        source_type: str = "user",
        wakeup_quota: WakeupQuota | None = None,
    ) -> dict[str, Any]:
        now = utc_now()
        async with self.db.transaction() as conn:
            if wakeup_quota is not None:
                # Charge only committed messages, even if Hermes later fails.
                charge = await conn.execute(
                    "UPDATE wakeup_state SET daily_sent = daily_sent + 1, "
                    "last_sent_at = ?, updated_at = ? "
                    "WHERE id = 1 AND day_key = ? AND daily_sent < ?",
                    (wakeup_quota.sent_at, wakeup_quota.sent_at,
                     wakeup_quota.day, wakeup_quota.limit),
                )
                if charge.rowcount != 1:
                    raise ValueError("唤醒已过期或今日主动消息已达上限")
            cur = await conn.execute(
                "INSERT INTO messages(segment_id, role, content_md, openui_dsl, content_blocks_json, "
                "tool_trace_json, quote_ref_json, attachments_json, interaction_json, source_type, created_at) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (
                    segment_id,
                    role,
                    content_md,
                    openui_dsl,
                    _json(content_blocks, None) if content_blocks is not None else None,
                    _json(tool_trace, []),
                    _json(quote_ref, None) if quote_ref is not None else None,
                    _json([public_attachment(a) for a in attachments or []], []),
                    _json(interaction, None) if interaction is not None else None,
                    source_type,
                    now,
                ),
            )
            msg_id = int(cur.lastrowid)
        msg = await self.get_message(msg_id)
        assert msg is not None
        return msg

    async def get_message(self, message_id: int) -> dict[str, Any] | None:
        row = await self.db.fetchone(
            f"{_MESSAGE_SELECT} WHERE m.id = ?",
            (message_id,),
        )
        return self._decode_message(row) if row else None

    async def list_messages(
        self, after_id: int | None = None, limit: int = 500, *, before_id: int | None = None
    ) -> list[dict[str, Any]]:
        # Page by physical message ID first. A late reply can sort before
        # several lower IDs in display order and must never advance past them.
        where, args = "", ()
        if after_id is not None:
            where, args = "WHERE m.id > ?", (after_id,)
        elif before_id is not None:
            where, args = "WHERE m.id < ?", (before_id,)
        order = "ASC" if after_id is not None else "DESC"
        rows = await self.db.fetchall(
            f"SELECT * FROM ({_MESSAGE_SELECT} {where} ORDER BY m.id {order} LIMIT ?) "
            "ORDER BY COALESCE(reply_to_turn_id, id), reply_to_turn_id IS NOT NULL, id",
            (*args, max(1, min(limit, 1001))),
        )
        return [self._decode_message(r) for r in rows]

    async def search_messages(self, query: str, before_id: int | None, limit: int):
        # Literal Unicode substring search, including CJK and SQL wildcards.
        # Read on a separate WAL reader so scanning a large history never
        # occupies the chat writer's transaction lock.
        sql = f"""
            SELECT m.id, m.role, m.created_at, m.content_md
            FROM messages m
            WHERE m.id < ? AND instr(casefold(m.content_md), ?) > 0 AND {_VISIBLE_HISTORY}
            ORDER BY m.id DESC LIMIT ?
        """
        needle = query.casefold()
        params = (before_id or 9223372036854775807, needle, limit + 1)
        async with self.db.history_reader() as conn:
            await conn.create_function("casefold", 1, str.casefold, deterministic=True)
            async with conn.execute(sql, params) as cursor:
                rows = await cursor.fetchall()
        hits = []
        for mid, role, created, text in rows[:limit]:
            folded = text.casefold()
            index = folded.index(needle)
            if len(folded) != len(text):
                # Some letters expand when folded, e.g. ß → ss.
                offset = 0
                for pos, char in enumerate(text):
                    offset += len(char.casefold())
                    if offset > index:
                        index = pos
                        break
            start = max(0, index - 32)
            end = index + len(needle) + 80
            snippet = ("…" if start else "") + text[start:end] + ("…" if end < len(text) else "")
            hits.append(dict(id=mid, role=role, created_at=created, snippet=snippet))
        return {"matches": hits, "has_more": len(rows) > limit}

    async def message_context(self, message_id: int):
        # Keep distant search hits separate from the client's live timeline.
        rows = await self.db.fetchall(
            f"""SELECT * FROM (
                {_MESSAGE_SELECT} WHERE m.id < ? AND {_VISIBLE_HISTORY} ORDER BY m.id DESC LIMIT 5
            ) UNION ALL SELECT * FROM (
                {_MESSAGE_SELECT} WHERE m.id >= ? AND {_VISIBLE_HISTORY} ORDER BY m.id ASC LIMIT 6
            ) ORDER BY id""",
            (message_id, message_id),
        )
        return [self._decode_message(row) for row in rows]

    async def list_unconsumed_proactive_messages(
        self,
        segment_id: int,
        *,
        before_message_id: int,
        limit: int = 5,
    ) -> list[dict[str, Any]]:
        limit = max(1, min(limit, 20))
        rows = await self.db.fetchall(
            "SELECT * FROM ("
            "SELECT m.*, s.external_id AS segment_external_id, NULL AS reply_to_turn_id "
            "FROM messages m "
            "JOIN context_segments s ON s.id = m.segment_id "
            "WHERE m.segment_id = ? AND m.source_type = 'proactive' "
            "AND m.context_consumed_at IS NULL AND m.id < ? "
            "ORDER BY m.id DESC LIMIT ?"
            ") ORDER BY id ASC",
            (segment_id, before_message_id, limit),
        )
        return [self._decode_message(r) for r in rows]

    async def mark_messages_context_consumed(self, message_ids: list[int]) -> None:
        ids = [int(mid) for mid in dict.fromkeys(message_ids)]
        if not ids:
            return
        now = utc_now()
        placeholders = ",".join("?" for _ in ids)
        async with self.db.transaction() as conn:
            await conn.execute(
                f"UPDATE messages SET context_consumed_at = ? "
                f"WHERE id IN ({placeholders}) AND context_consumed_at IS NULL",
                (now, *ids),
            )

    # -------------------------------------------------------------- attachments
    async def add_attachment(
        self,
        attachment_id: str,
        filename: str,
        mime_type: str,
        size: int,
        path: str,
        kind: str,
    ) -> dict[str, Any]:
        now = utc_now()
        async with self.db.transaction() as conn:
            await conn.execute(
                "INSERT INTO attachments(id, filename, mime_type, size, path, kind, created_at) "
                "VALUES (?, ?, ?, ?, ?, ?, ?)",
                (attachment_id, filename, mime_type, size, path, kind, now),
            )
        item = await self.get_attachment(attachment_id)
        assert item is not None
        return item

    async def get_attachment(self, attachment_id: str) -> dict[str, Any] | None:
        row = await self.db.fetchone("SELECT * FROM attachments WHERE id = ?", (attachment_id,))
        return dict(row) if row else None

    # --------------------------------------------------------------------- feed
    @staticmethod
    def _decode_feed(row: Any) -> dict[str, Any]:
        data = dict(row)
        data.pop("feedback_client_id", None)
        data.pop("feedback_client_seq", None)
        data.pop("feedback_client_seqs_json", None)
        data["feedback_rev"] = int(data.get("feedback_rev") or 0)
        data["topic"] = normalize_topic(data.get("topic"))
        media = _loads(data.pop("media_json", "[]"), [])
        data["media"] = media if isinstance(media, list) else []
        source_urls = _loads(data.pop("source_urls_json", "[]"), [])
        if not isinstance(source_urls, list):
            source_urls = []
        data["source_urls"] = [
            str(url).strip()
            for url in source_urls
            if isinstance(url, str) and url.strip()
        ]
        data["origin"] = data.get("origin") or "external"
        data.setdefault("dedup_hash", None)
        data.setdefault("read_at", None)
        for key in ("is_read", "is_starred", "is_archived"):
            data[key] = bool(data[key])
        return data

    async def create_feed_item(
        self,
        title: str,
        summary: str = "",
        content_md: str = "",
        openui_dsl: str | None = None,
        media: list[dict[str, Any]] | None = None,
        source_tag: str = "agent",
        priority: str = "normal",
        topic: str | None = None,
        origin: str = "external",
        dedup_hash: str | None = None,
        source_urls: list[str] | None = None,
        created_at: str | None = None,
    ) -> dict[str, Any]:
        now = created_at or utc_now()
        normalized_topic = normalize_topic(topic)
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                "INSERT INTO feed_items(title, summary, content_md, openui_dsl, media_json, "
                "source_tag, priority, topic, origin, dedup_hash, source_urls_json, "
                "created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (
                    title,
                    summary,
                    content_md,
                    openui_dsl,
                    _json(media, []),
                    source_tag,
                    priority,
                    normalized_topic,
                    origin,
                    dedup_hash,
                    _json(source_urls or [], []),
                    now,
                    now,
                ),
            )
            item_id = int(cur.lastrowid)
        item = await self.get_feed_item(item_id)
        assert item is not None
        return item

    async def get_feed_item(self, item_id: int) -> dict[str, Any] | None:
        row = await self.db.fetchone("SELECT * FROM feed_items WHERE id = ?", (item_id,))
        return self._decode_feed(row) if row else None

    async def list_feed(
        self,
        include_archived: bool = False,
        include_disliked: bool = False,
    ) -> list[dict[str, Any]]:
        clauses: list[str] = []
        if not include_archived:
            clauses.append("is_archived = 0")
        if not include_disliked:
            clauses.append("(feedback IS NULL OR feedback != 'dislike')")
        where = f"WHERE {' AND '.join(clauses)} " if clauses else ""
        rows = await self.db.fetchall(
            f"SELECT * FROM feed_items {where}ORDER BY created_at DESC, id DESC"
        )
        return [self._decode_feed(r) for r in rows]

    async def list_feed_feedback(
        self,
        *,
        limit: int = 20,
        feedback: str | None = None,
    ) -> list[dict[str, Any]]:
        clamped = max(1, min(int(limit), 100))
        order_sql = "ORDER BY COALESCE(feedback_updated_at, updated_at) DESC, id DESC LIMIT ?"
        if feedback in {"like", "dislike"}:
            rows = await self.db.fetchall(
                f"SELECT * FROM feed_items WHERE feedback = ? {order_sql}",
                (feedback, clamped),
            )
        else:
            rows = await self.db.fetchall(
                f"SELECT * FROM feed_items WHERE feedback IS NOT NULL {order_sql}",
                (clamped,),
            )
        return [self._decode_feed(r) for r in rows]

    async def feedback_by_topic(self) -> list[dict[str, Any]]:
        rows = await self.db.fetchall(
            """
            SELECT topic, feedback,
                   COALESCE(feedback_updated_at, updated_at, created_at) AS last_feedback_at
            FROM feed_items
            WHERE feedback IN ('like', 'dislike')
            """
        )
        aggregates: dict[str | None, dict[str, Any]] = {}
        for row in rows:
            topic = normalize_topic(row["topic"])
            entry = aggregates.setdefault(
                topic,
                {
                    "topic": topic,
                    "like_count": 0,
                    "dislike_count": 0,
                    "last_feedback_at": None,
                },
            )
            if row["feedback"] == "like":
                entry["like_count"] += 1
            else:
                entry["dislike_count"] += 1
            ts = row["last_feedback_at"]
            if ts is not None and (
                entry["last_feedback_at"] is None or str(ts) > str(entry["last_feedback_at"])
            ):
                entry["last_feedback_at"] = ts
        return sorted(
            aggregates.values(),
            key=lambda item: (
                str(item["last_feedback_at"] or ""),
                item["topic"] is not None,
                item["topic"] or "",
            ),
            reverse=True,
        )

    async def mark_feed_read_batch(
        self, item_ids: list[int], *, read_at: str | None = None
    ) -> list[int]:
        ids = [int(item_id) for item_id in dict.fromkeys(item_ids) if int(item_id) > 0]
        if not ids:
            return []
        now = read_at or utc_now()
        placeholders = ",".join("?" for _ in ids)
        async with self.db.transaction() as conn:
            async with conn.execute(
                f"SELECT id FROM feed_items WHERE id IN ({placeholders}) AND is_read = 0 "
                "ORDER BY id ASC",
                tuple(ids),
            ) as cur:
                updated = [int(row["id"]) for row in await cur.fetchall()]
            if not updated:
                return []
            update_placeholders = ",".join("?" for _ in updated)
            await conn.execute(
                f"UPDATE feed_items SET is_read = 1, read_at = COALESCE(read_at, ?), "
                f"updated_at = ? WHERE id IN ({update_placeholders})",
                (now, now, *updated),
            )
            return updated

    async def mark_all_feed_read(self, *, read_at: str | None = None) -> list[int]:
        now = read_at or utc_now()
        async with self.db.transaction() as conn:
            async with conn.execute(
                "SELECT id FROM feed_items WHERE is_read = 0 ORDER BY id ASC"
            ) as cur:
                updated = [int(row["id"]) for row in await cur.fetchall()]
            if not updated:
                return []
            await conn.execute(
                "UPDATE feed_items SET is_read = 1, read_at = COALESCE(read_at, ?), "
                "updated_at = ? WHERE is_read = 0",
                (now, now),
            )
            return updated

    async def unread_feed_count(self) -> int:
        row = await self.db.fetchone(
            "SELECT COUNT(*) AS n FROM feed_items "
            "WHERE is_read = 0 AND is_archived = 0 AND (feedback IS NULL OR feedback != 'dislike')"
        )
        return int(row["n"]) if row else 0

    async def update_feed_item(
        self,
        item_id: int,
        changes: dict[str, Any],
        *,
        expected_feedback_rev: int | None = None,
        client_id: str | None = None,
        client_seq: int | None = None,
    ) -> dict[str, Any] | None:
        item, _, _ = await self.update_feed_item_checked(
            item_id,
            changes,
            expected_feedback_rev=expected_feedback_rev,
            client_id=client_id,
            client_seq=client_seq,
        )
        return item

    async def update_feed_item_checked(
        self,
        item_id: int,
        changes: dict[str, Any],
        *,
        expected_feedback_rev: int | None = None,
        client_id: str | None = None,
        client_seq: int | None = None,
    ) -> tuple[dict[str, Any] | None, bool, bool]:
        now = utc_now()
        bool_allowed = {"is_read", "is_starred", "is_archived"}
        fields: dict[str, Any] = {
            k: int(bool(v)) for k, v in changes.items() if k in bool_allowed and v is not None
        }
        has_feedback = "feedback" in changes
        if has_feedback:
            fb = changes["feedback"]
            if fb is not None and fb not in {"like", "dislike"}:
                raise ValueError("feedback must be 'like', 'dislike', or null")
            fields["feedback"] = fb
            fields["feedback_updated_at"] = now if fb is not None else None
            if fb == "dislike" and "is_read" not in fields:
                fields["is_read"] = 1
        if "is_read" in changes and changes.get("is_read") is not None:
            fields["read_at"] = now if int(bool(changes.get("is_read"))) else None
        if fields.get("is_read") == 1 and "read_at" not in fields:
            fields["read_at"] = now
        if not fields:
            existing = await self.get_feed_item(item_id)
            return existing, False, False
        async with self.db.transaction() as conn:
            cur_row = await (
                await conn.execute(
                    "SELECT feedback_rev, feedback_client_id, feedback_client_seq, "
                    "feedback_client_seqs_json FROM feed_items WHERE id = ?",
                    (item_id,),
                )
            ).fetchone()
            if cur_row is None:
                return None, False, False
            cur_rev = int(cur_row["feedback_rev"] or 0)
            if has_feedback:
                raw_client_seqs = _loads(cur_row["feedback_client_seqs_json"], {})
                client_seqs: dict[str, int] = {}
                if isinstance(raw_client_seqs, dict):
                    for k, v in raw_client_seqs.items():
                        try:
                            client_seqs[str(k)] = int(v)
                        except (TypeError, ValueError):
                            continue
                prev_client_id = cur_row["feedback_client_id"]
                prev_client_seq = cur_row["feedback_client_seq"]
                if prev_client_id is not None and prev_client_seq is not None:
                    client_seqs.setdefault(str(prev_client_id), int(prev_client_seq))

                # 1. Per-client sequence guard (survives intervening writes by other devices).
                if client_id is not None and client_seq is not None:
                    seen_seq = client_seqs.get(client_id)
                    if seen_seq is not None and int(client_seq) <= seen_seq:
                        return await self.get_feed_item(item_id), False, True

                # 2. Per-item server revision conditional write (detects cross-device &
                #    cross-session stale writes while allowing same-session post-timeout progression).
                if expected_feedback_rev is not None and int(expected_feedback_rev) != cur_rev:
                    same_session_continuation = (
                        int(expected_feedback_rev) < cur_rev
                        and client_id is not None
                        and client_seq is not None
                        and prev_client_id == client_id
                        and prev_client_seq is not None
                        and int(client_seq) > int(prev_client_seq)
                    )
                    if not same_session_continuation:
                        return await self.get_feed_item(item_id), False, True

                fields["feedback_rev"] = cur_rev + 1
                if client_id is not None and client_seq is not None:
                    fields["feedback_client_id"] = client_id
                    fields["feedback_client_seq"] = int(client_seq)
                    client_seqs.pop(client_id, None)
                    client_seqs[client_id] = int(client_seq)
                    if len(client_seqs) > 64:
                        for oldest in list(client_seqs.keys())[:-64]:
                            client_seqs.pop(oldest, None)
                    fields["feedback_client_seqs_json"] = _json(client_seqs, {})
                else:
                    fields["feedback_client_id"] = None
                    fields["feedback_client_seq"] = None
            fields["updated_at"] = now
            assignments = ", ".join(f"{k} = ?" for k in fields)
            if has_feedback:
                cur = await conn.execute(
                    f"UPDATE feed_items SET {assignments} WHERE id = ? AND feedback_rev = ?",
                    (*fields.values(), item_id, cur_rev),
                )
            else:
                cur = await conn.execute(
                    f"UPDATE feed_items SET {assignments} WHERE id = ?",
                    (*fields.values(), item_id),
                )
            if cur.rowcount == 0:
                latest = await self.get_feed_item(item_id)
                if latest is None:
                    return None, False, False
                return latest, False, True
            return await self.get_feed_item(item_id), True, False

    # --------------------------------------------------------------------- goals
    @staticmethod
    def _decode_goal(row: Any) -> dict[str, Any]:
        data = dict(row)
        data["allow_proactive"] = bool(data.get("allow_proactive", 1))
        return data

    @staticmethod
    def _decode_goal_log(row: Any) -> dict[str, Any]:
        data = dict(row)
        title = data.pop("_goal_title", None)
        if title is not None:
            data["goal_title"] = title
        return data

    async def create_goal(
        self,
        *,
        title: str,
        description: str = "",
        parent_id: int | None = None,
        status: str = "active",
        progress: float | None = None,
        allow_proactive: bool = True,
        category: str = "custom",
    ) -> dict[str, Any]:
        now = utc_now()
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                "INSERT INTO goals(parent_id, category, title, description, status, progress, "
                "allow_proactive, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (
                    parent_id,
                    category,
                    title,
                    description,
                    status,
                    progress,
                    int(bool(allow_proactive)),
                    now,
                    now,
                ),
            )
            goal_id = int(cur.lastrowid)
        goal = await self.get_goal(goal_id)
        assert goal is not None
        return goal

    async def get_goal(self, goal_id: int) -> dict[str, Any] | None:
        row = await self.db.fetchone("SELECT * FROM goals WHERE id = ?", (goal_id,))
        return self._decode_goal(row) if row else None

    async def list_all_goals(self) -> list[dict[str, Any]]:
        rows = await self.db.fetchall("SELECT * FROM goals ORDER BY id ASC")
        return [self._decode_goal(row) for row in rows]

    async def list_goal_children(self, parent_id: int) -> list[dict[str, Any]]:
        rows = await self.db.fetchall(
            "SELECT * FROM goals WHERE parent_id = ? ORDER BY id ASC", (parent_id,)
        )
        return [self._decode_goal(row) for row in rows]

    async def update_goal(self, goal_id: int, changes: dict[str, Any]) -> dict[str, Any] | None:
        fields: dict[str, Any] = {}
        for key in ("title", "description", "status", "progress", "parent_id", "category"):
            if key in changes:
                fields[key] = changes[key]
        if "allow_proactive" in changes:
            fields["allow_proactive"] = int(bool(changes["allow_proactive"]))
        if not fields:
            return await self.get_goal(goal_id)
        fields["updated_at"] = utc_now()
        assignments = ", ".join(f"{key} = ?" for key in fields)
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                f"UPDATE goals SET {assignments} WHERE id = ?",
                (*fields.values(), goal_id),
            )
            if cur.rowcount == 0:
                return None
        return await self.get_goal(goal_id)

    async def touch_goal(self, goal_id: int) -> None:
        async with self.db.transaction() as conn:
            await conn.execute(
                "UPDATE goals SET updated_at = ? WHERE id = ?", (utc_now(), goal_id)
            )

    async def delete_goal(self, goal_id: int) -> list[int]:
        async with self.db.transaction() as conn:
            async with conn.execute("SELECT id FROM goals WHERE id = ?", (goal_id,)) as cur:
                row = await cur.fetchone()
            if row is None:
                return []
            async with conn.execute(
                "SELECT id FROM goals WHERE parent_id = ? ORDER BY id ASC", (goal_id,)
            ) as cur:
                child_ids = [int(r["id"]) for r in await cur.fetchall()]
            ids = [goal_id, *child_ids]
            placeholders = ",".join("?" for _ in ids)
            await conn.execute(
                f"DELETE FROM goal_logs WHERE goal_id IN ({placeholders})", tuple(ids)
            )
            # Delete children before the parent so ON DELETE SET NULL never leaves orphans.
            for child_id in child_ids:
                await conn.execute("DELETE FROM goals WHERE id = ?", (child_id,))
            await conn.execute("DELETE FROM goals WHERE id = ?", (goal_id,))
            return ids

    async def add_goal_log(
        self,
        goal_id: int,
        content_md: str,
        *,
        author: str = "user",
        entry_type: str = "note",
    ) -> dict[str, Any]:
        now = utc_now()
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                "INSERT INTO goal_logs(goal_id, content_md, author, entry_type, created_at) "
                "VALUES (?, ?, ?, ?, ?)",
                (goal_id, content_md, author, entry_type, now),
            )
            log_id = int(cur.lastrowid)
            await conn.execute(
                "UPDATE goals SET updated_at = ? WHERE id = ?", (now, goal_id)
            )
        log = await self.get_goal_log(goal_id, log_id)
        assert log is not None
        return log

    async def get_goal_log(self, goal_id: int, log_id: int) -> dict[str, Any] | None:
        row = await self.db.fetchone(
            "SELECT gl.*, g.title AS _goal_title FROM goal_logs gl "
            "JOIN goals g ON g.id = gl.goal_id WHERE gl.id = ? AND gl.goal_id = ?",
            (log_id, goal_id),
        )
        return self._decode_goal_log(row) if row else None

    async def list_goal_logs(
        self,
        goal_ids: list[int],
        *,
        limit: int = 30,
        before_id: int | None = None,
        before_created_at: str | None = None,
    ) -> list[dict[str, Any]]:
        if not goal_ids:
            return []
        placeholders = ",".join("?" for _ in goal_ids)
        params: list[Any] = [*goal_ids]
        before_sql = ""
        if before_id is not None:
            if before_created_at is not None:
                before_sql = " AND (gl.created_at, gl.id) < (?, ?)"
                params.extend([before_created_at, before_id])
            else:
                # Older clients send only an ID. If its row was deleted,
                # fall back to the legacy ID boundary instead of an empty page.
                before_sql = (
                    " AND COALESCE((gl.created_at, gl.id) < "
                    "(SELECT created_at, id FROM goal_logs WHERE id = ?), gl.id < ?)"
                )
                params.extend([before_id, before_id])
        params.append(max(1, min(int(limit), 200)))
        rows = await self.db.fetchall(
            "SELECT gl.*, g.title AS _goal_title FROM goal_logs gl "
            f"JOIN goals g ON g.id = gl.goal_id "
            f"WHERE gl.goal_id IN ({placeholders}){before_sql} "
            "ORDER BY gl.created_at DESC, gl.id DESC LIMIT ?",
            tuple(params),
        )
        return [self._decode_goal_log(row) for row in rows]

    async def recent_goal_logs(self) -> dict[int, list[dict[str, Any]]]:
        rows = await self.db.fetchall(
            "WITH ranked AS ("
            " SELECT gl.*, COALESCE(g.parent_id, g.id) AS root_id, "
            " ROW_NUMBER() OVER (PARTITION BY COALESCE(g.parent_id, g.id) "
            " ORDER BY gl.created_at DESC, gl.id DESC) AS position "
            " FROM goal_logs gl JOIN goals g ON g.id = gl.goal_id"
            ") SELECT * FROM ranked WHERE position <= 2 ORDER BY root_id, position"
        )
        result: dict[int, list[dict[str, Any]]] = {}
        for row in rows:
            log = dict(row)
            log.pop("position")
            result.setdefault(log.pop("root_id"), []).append(log)
        return result

    async def count_goal_logs(self, goal_ids: list[int]) -> int:
        if not goal_ids:
            return 0
        placeholders = ",".join("?" for _ in goal_ids)
        row = await self.db.fetchone(
            f"SELECT COUNT(*) AS n FROM goal_logs WHERE goal_id IN ({placeholders})",
            tuple(goal_ids),
        )
        return int(row["n"]) if row else 0

    async def goal_log_stats(self) -> dict[int, dict[str, Any]]:
        rows = await self.db.fetchall(
            "SELECT goal_id, COUNT(*) AS log_count, "
            "(SELECT id FROM goal_logs newer WHERE newer.goal_id = logs.goal_id "
            " ORDER BY created_at DESC, id DESC LIMIT 1) AS latest_log_id, "
            "MAX(created_at) AS last_log_at FROM goal_logs logs GROUP BY goal_id"
        )
        return {
            int(row["goal_id"]): {
                "log_count": int(row["log_count"] or 0),
                "latest_log_id": int(row["latest_log_id"])
                if row["latest_log_id"] is not None
                else None,
                "last_log_at": row["last_log_at"],
            }
            for row in rows
        }

    async def get_goal_logs_by_ids(self, log_ids: list[int]) -> dict[int, dict[str, Any]]:
        ids = [int(log_id) for log_id in dict.fromkeys(log_ids) if log_id is not None]
        if not ids:
            return {}
        placeholders = ",".join("?" for _ in ids)
        rows = await self.db.fetchall(
            "SELECT gl.*, g.title AS _goal_title FROM goal_logs gl "
            f"JOIN goals g ON g.id = gl.goal_id WHERE gl.id IN ({placeholders})",
            tuple(ids),
        )
        return {int(row["id"]): self._decode_goal_log(row) for row in rows}

    async def update_goal_log(
        self, goal_id: int, log_id: int, changes: dict[str, Any]
    ) -> dict[str, Any] | None:
        fields: dict[str, Any] = {}
        for key in ("content_md", "entry_type"):
            if key in changes:
                fields[key] = changes[key]
        if not fields:
            return await self.get_goal_log(goal_id, log_id)
        assignments = ", ".join(f"{key} = ?" for key in fields)
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                f"UPDATE goal_logs SET {assignments} WHERE id = ? AND goal_id = ?",
                (*fields.values(), log_id, goal_id),
            )
            if cur.rowcount == 0:
                return None
            await conn.execute(
                "UPDATE goals SET updated_at = ? WHERE id = ?", (utc_now(), goal_id)
            )
        return await self.get_goal_log(goal_id, log_id)

    async def delete_goal_log(self, goal_id: int, log_id: int) -> bool:
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                "DELETE FROM goal_logs WHERE id = ? AND goal_id = ?", (log_id, goal_id)
            )
            if cur.rowcount == 0:
                return False
            await conn.execute(
                "UPDATE goals SET updated_at = ? WHERE id = ?", (utc_now(), goal_id)
            )
            return True

    # ------------------------------------------------------------- interactions
    async def create_interaction(
        self,
        card_id: str,
        message_id: int | None,
        feed_item_id: int | None,
        action_id: str | None,
        payload: dict[str, Any],
    ) -> dict[str, Any]:
        now = utc_now()
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                "INSERT INTO interactions(card_id, message_id, feed_item_id, action_id, "
                "payload_json, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                (card_id, message_id, feed_item_id, action_id, _json(payload, {}), now),
            )
            interaction_id = int(cur.lastrowid)
        return {
            "id": interaction_id,
            "card_id": card_id,
            "message_id": message_id,
            "feed_item_id": feed_item_id,
            "action_id": action_id,
            "payload": payload,
            "created_at": now,
        }

    # ------------------------------------------------------------------ profile
    async def ensure_profile(self, name: str = "Hermes", avatar_url: str | None = None) -> None:
        async with self.db.transaction() as conn:
            await conn.execute(
                "INSERT OR IGNORE INTO profile(id, name, avatar_url, theme_mode, updated_at) "
                "VALUES (1, ?, ?, 'system', ?)",
                (name, avatar_url, utc_now()),
            )

    async def get_profile(self) -> dict[str, Any]:
        row = await self.db.fetchone("SELECT * FROM profile WHERE id = 1")
        if row is None:
            now = utc_now()
            async with self.db.transaction() as conn:
                await conn.execute(
                    "INSERT OR IGNORE INTO profile(id, name, avatar_url, theme_mode, updated_at) "
                    "VALUES (1, 'Hermes', NULL, 'system', ?)",
                    (now,),
                )
            row = await self.db.fetchone("SELECT * FROM profile WHERE id = 1")
        return {
            "assistant": {
                "name": row["name"],
                "avatar_url": row["avatar_url"],
            },
            "theme": {"mode": row["theme_mode"]},
            "updated_at": row["updated_at"],
        }

    async def update_profile(
        self,
        *,
        name: str | None = None,
        avatar_url: str | None = None,
        theme_mode: str | None = None,
        avatar_provided: bool = False,
    ) -> dict[str, Any]:
        profile = await self.get_profile()
        new_name = name if name is not None else profile["assistant"]["name"]
        new_avatar = avatar_url if avatar_provided else profile["assistant"]["avatar_url"]
        new_theme = theme_mode if theme_mode is not None else profile["theme"]["mode"]
        async with self.db.transaction() as conn:
            await conn.execute(
                "UPDATE profile SET name = ?, avatar_url = ?, theme_mode = ?, updated_at = ? WHERE id = 1",
                (new_name, new_avatar, new_theme, utc_now()),
            )
        return await self.get_profile()

    # ------------------------------------------------------------------- spaces
    async def get_or_create_space(self, name: str) -> dict[str, Any]:
        row = await self.db.fetchone("SELECT * FROM spaces WHERE name = ?", (name,))
        if row:
            return dict(row)
        now = utc_now()
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                "INSERT INTO spaces(name, type, created_at, updated_at) VALUES (?, 'openui', ?, ?)",
                (name, now, now),
            )
            space_id = int(cur.lastrowid)
        row = await self.db.fetchone("SELECT * FROM spaces WHERE id = ?", (space_id,))
        return dict(row)

    async def get_space(self, space_id: int) -> dict[str, Any] | None:
        row = await self.db.fetchone("SELECT * FROM spaces WHERE id = ?", (space_id,))
        return dict(row) if row else None

    async def get_space_kv(self, space_id: int, key: str, default: Any = None) -> Any:
        row = await self.db.fetchone(
            "SELECT value_json FROM space_kv WHERE space_id = ? AND key = ?", (space_id, key)
        )
        return _loads(row["value_json"], default) if row else default

    async def set_space_kv(self, space_id: int, key: str, value: Any) -> None:
        now = utc_now()
        async with self.db.transaction() as conn:
            await conn.execute(
                "INSERT INTO space_kv(space_id, key, value_json, updated_at) VALUES (?, ?, ?, ?) "
                "ON CONFLICT(space_id, key) DO UPDATE SET value_json = excluded.value_json, "
                "updated_at = excluded.updated_at",
                (space_id, key, _json(value, None), now),
            )

    # ------------------------------------------------------------- app settings
    async def get_app_setting(self, key: str) -> Any | None:
        row = await self.db.fetchone(
            "SELECT value_json FROM app_settings WHERE key = ?", (key,)
        )
        return _loads(row["value_json"], None) if row else None

    async def set_app_setting(self, key: str, value: Any) -> None:
        now = utc_now()
        async with self.db.transaction() as conn:
            await conn.execute(
                "INSERT INTO app_settings(key, value_json, updated_at) VALUES (?, ?, ?) "
                "ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, "
                "updated_at = excluded.updated_at",
                (key, _json(value, None), now),
            )

    # --------------------------------------------------------- autonomous runs
    @staticmethod
    def _decode_autonomous_run(row: Any) -> dict[str, Any]:
        data = dict(row)
        data["details"] = _loads(data.pop("details_json", "{}"), {})
        return data

    async def create_autonomous_run(
        self,
        *,
        run_id: str,
        job_type: str,
        request_key: str | None,
        trigger_source: str,
        status: str,
        started_at: str,
        finished_at: str | None = None,
        published_count: int = 0,
        outcome: str = "",
        error_code: str | None = None,
        details: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        async with self.db.transaction() as conn:
            await conn.execute(
                "INSERT INTO autonomous_runs("
                "run_id, job_type, request_key, trigger_source, status, started_at, "
                "finished_at, published_count, outcome, error_code, details_json"
                ") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (
                    run_id,
                    job_type,
                    request_key,
                    trigger_source,
                    status,
                    started_at,
                    finished_at,
                    int(published_count),
                    outcome,
                    error_code,
                    _json(details or {}, {}),
                ),
            )
        run = await self.get_autonomous_run(run_id)
        assert run is not None
        return run

    async def get_autonomous_run(self, run_id: str) -> dict[str, Any] | None:
        row = await self.db.fetchone(
            "SELECT * FROM autonomous_runs WHERE run_id = ?", (run_id,)
        )
        return self._decode_autonomous_run(row) if row else None

    async def get_autonomous_run_by_request_key(
        self, request_key: str
    ) -> dict[str, Any] | None:
        row = await self.db.fetchone(
            "SELECT * FROM autonomous_runs WHERE request_key = ?", (request_key,)
        )
        return self._decode_autonomous_run(row) if row else None

    async def update_autonomous_run(
        self, run_id: str, changes: dict[str, Any]
    ) -> dict[str, Any] | None:
        fields: dict[str, Any] = {}
        for key in (
            "status",
            "finished_at",
            "published_count",
            "outcome",
            "error_code",
            "trigger_source",
            "job_type",
        ):
            if key in changes:
                fields[key] = changes[key]
        if "details" in changes:
            fields["details_json"] = _json(changes["details"] or {}, {})
        if not fields:
            return await self.get_autonomous_run(run_id)
        assignments = ", ".join(f"{key} = ?" for key in fields)
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                f"UPDATE autonomous_runs SET {assignments} WHERE run_id = ?",
                (*fields.values(), run_id),
            )
            if cur.rowcount == 0:
                return None
        return await self.get_autonomous_run(run_id)

    async def list_autonomous_runs(self, limit: int = 20) -> list[dict[str, Any]]:
        clamped = max(1, min(int(limit), 500))
        rows = await self.db.fetchall(
            "SELECT * FROM autonomous_runs ORDER BY started_at DESC, run_id DESC LIMIT ?",
            (clamped,),
        )
        return [self._decode_autonomous_run(row) for row in rows]

    async def feed_auto_attempts(self, start: str, end: str) -> list[dict[str, Any]]:
        rows = await self.db.fetchall(
            "SELECT * FROM autonomous_runs WHERE job_type = 'autonomous' "
            "AND status != 'skipped' AND started_at >= ? AND started_at < ? "
            "ORDER BY started_at DESC LIMIT 2",
            (start, end),
        )
        return [self._decode_autonomous_run(row) for row in rows]

    async def recover_running_autonomous_runs(self, *, finished_at: str) -> int:
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                "UPDATE autonomous_runs SET status = 'unknown', outcome = 'unknown', "
                "error_code = 'interrupted_on_startup', finished_at = ? "
                "WHERE status = 'running'",
                (finished_at,),
            )
            return int(cur.rowcount or 0)

    # ------------------------------------------------------------------ wakeup
    async def get_wakeup_request(self, request_id: str) -> dict[str, Any] | None:
        row = await self.db.fetchone(
            "SELECT * FROM wakeup_requests WHERE request_id = ?", (request_id,)
        )
        return dict(row) if row else None

    async def reserve_wakeup_request(self, request_id: str, checked_at: str, force: bool) -> bool:
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                "INSERT INTO wakeup_requests(request_id, checked_at, forced) VALUES (?, ?, ?) "
                "ON CONFLICT(request_id) DO NOTHING",
                (request_id, checked_at, int(force)),
            )
            return cur.rowcount == 1

    async def record_wakeup_send(self, request_id: str, message_id: int) -> None:
        async with self.db.transaction() as conn:
            await conn.execute(
                "UPDATE wakeup_requests SET sent_message_id = ? WHERE request_id = ?",
                (message_id, request_id),
            )

    async def get_wakeup_state(self) -> dict[str, Any] | None:
        row = await self.db.fetchone("SELECT * FROM wakeup_state WHERE id = 1")
        return dict(row) if row else None

    async def save_wakeup_state(self, state: dict[str, Any]) -> None:
        updated_at = str(state.get("updated_at") or utc_now())
        async with self.db.transaction() as conn:
            await conn.execute(
                "INSERT INTO wakeup_state("
                "id, day_key, daily_wakeups, daily_sent, last_wakeup_at, "
                "last_sent_at, last_check_at, updated_at"
                ") VALUES (1, ?, ?, ?, ?, ?, ?, ?) "
                "ON CONFLICT(id) DO UPDATE SET "
                "day_key = excluded.day_key, daily_wakeups = excluded.daily_wakeups, "
                "daily_sent = excluded.daily_sent, "
                "last_wakeup_at = excluded.last_wakeup_at, last_sent_at = excluded.last_sent_at, "
                "last_check_at = excluded.last_check_at, updated_at = excluded.updated_at",
                (
                    str(state["day_key"]),
                    int(state.get("daily_wakeups") or 0),
                    int(state.get("daily_sent") or 0),
                    state.get("last_wakeup_at"),
                    state.get("last_sent_at"),
                    state.get("last_check_at"),
                    updated_at,
                ),
            )

    @staticmethod
    def _decode_wakeup_log(row: Any) -> dict[str, Any]:
        data = dict(row)
        data["triggered"] = bool(data.get("triggered"))
        data["details"] = _loads(data.pop("details_json", "{}"), {})
        return data

    async def add_wakeup_log(
        self,
        *,
        checked_at: str,
        triggered: bool,
        outcome: str,
        reason: str = "",
        sent_message_id: int | None = None,
        details: dict[str, Any] | None = None,
        keep: int = 50,
    ) -> dict[str, Any]:
        keep = max(1, int(keep))
        async with self.db.transaction() as conn:
            cur = await conn.execute(
                "INSERT INTO wakeup_logs("
                "checked_at, triggered, outcome, reason, sent_message_id, details_json"
                ") VALUES (?, ?, ?, ?, ?, ?)",
                (
                    checked_at,
                    int(bool(triggered)),
                    outcome,
                    reason,
                    sent_message_id,
                    _json(details or {}, {}),
                ),
            )
            log_id = int(cur.lastrowid)
            await conn.execute(
                "DELETE FROM wakeup_logs WHERE id NOT IN ("
                "SELECT id FROM wakeup_logs ORDER BY id DESC LIMIT ?"
                ")",
                (keep,),
            )
        row = await self.db.fetchone("SELECT * FROM wakeup_logs WHERE id = ?", (log_id,))
        assert row is not None
        return self._decode_wakeup_log(row)

    async def list_wakeup_logs(self, limit: int = 50) -> list[dict[str, Any]]:
        clamped = max(1, min(int(limit), 50))
        rows = await self.db.fetchall(
            "SELECT * FROM wakeup_logs ORDER BY id DESC LIMIT ?", (clamped,)
        )
        return [self._decode_wakeup_log(row) for row in rows]

    async def latest_chat_message_at(self) -> str | None:
        row = await self.db.fetchone(
            "SELECT MAX(created_at) AS ts FROM messages WHERE role IN ('user', 'assistant')"
        )
        value = row["ts"] if row else None
        return str(value) if value else None

    async def latest_proactive_message_id(self) -> int:
        row = await self.db.fetchone(
            "SELECT COALESCE(MAX(id), 0) AS id FROM messages WHERE source_type = 'proactive'"
        )
        return int(row["id"]) if row else 0
