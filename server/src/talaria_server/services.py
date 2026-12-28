from __future__ import annotations

import asyncio
import hashlib
import json
import re
import uuid
from contextlib import suppress
from pathlib import Path
from typing import Any

from talaria_server.config import Settings
from talaria_server.db import Event, Repository, utc_now
from talaria_server.events import EventBus
from talaria_server.hermes import HermesError

from .db.repository import public_attachment
from .turns import ChatService, Conflict


class NotFound(LookupError):
    pass


class _SyncVersionConflict(Exception):
    pass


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
        self._hermes_sync_lock = asyncio.Lock()

    async def close(self) -> None:
        await self.chat.close()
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
        type_ = (
            mime_type or __import__("mimetypes").guess_type(safe_name)[0] or "application/octet-stream"
        )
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

    async def update_feed(self, item_id: int, changes: dict[str, Any]) -> tuple[dict[str, Any], Event]:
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

    async def publish_message(
        self, *, text: str, notify_level: str = "normal", openui_dsl: str | None = None
    ) -> dict[str, Any]:
        message, _ = await self.publish_proactive_message(
            text, notify_level=notify_level, openui_dsl=openui_dsl
        )
        return message

    @staticmethod
    def _extract_remote_text(raw_content: Any) -> str:
        if isinstance(raw_content, str):
            return raw_content.strip()
        if isinstance(raw_content, list):
            parts: list[str] = []
            for item in raw_content:
                if isinstance(item, str) and item.strip():
                    parts.append(item.strip())
                elif isinstance(item, dict):
                    text = item.get("text")
                    if isinstance(text, str) and text.strip():
                        parts.append(text.strip())
            return "\n\n".join(parts).strip()
        return ""

    @staticmethod
    def _explicit_conversations(obj: dict[str, Any]) -> set[str]:
        values: set[str] = set()
        for field in ("conversation", "conversation_id"):
            val = obj.get(field)
            if isinstance(val, str) and val.strip():
                values.add(val.strip())
        return values

    @classmethod
    def _match_hermes_session_id(cls, sessions: list[dict[str, Any]], conversation_id: str) -> str | None:
        # First pass: strict match on explicit conversation / conversation_id fields;
        # reject any session carrying a conflicting conversation value.
        for sess in sessions:
            convs = cls._explicit_conversations(sess)
            if convs:
                if convs == {conversation_id}:
                    sid = sess.get("session_id") or sess.get("id") or conversation_id
                    if isinstance(sid, str) and sid.strip():
                        return sid.strip()
                continue
        # Second pass: fallback to id / session_id / external_id ONLY when no explicit conversation field exists.
        for sess in sessions:
            if cls._explicit_conversations(sess):
                continue
            for field in ("session_id", "id", "external_id"):
                val = sess.get(field)
                if isinstance(val, str) and val.strip() == conversation_id:
                    sid = sess.get("session_id") or sess.get("id") or val
                    if isinstance(sid, str) and sid.strip():
                        return sid.strip()
        return None

    @staticmethod
    def _strip_talaria_attachments(text: str) -> str:
        return re.sub(
            r"(?:\n\n)?--- 附件 [^\n]+ 开始 ---\n.*?\n--- 附件结束 ---",
            "",
            text,
            flags=re.DOTALL,
        ).strip()

    @classmethod
    def _content_matches_local(cls, role: str, remote_text: str, local_text: str) -> bool:
        r = remote_text.strip()
        l = local_text.strip()
        if not l:
            return False
        if r == l:
            return True
        if role == "user":
            without_attachments = cls._strip_talaria_attachments(r)
            if without_attachments == l:
                return True
            if (
                without_attachments.startswith("[引用的上下文:")
                or without_attachments.startswith("[系统主动推送，非用户发言")
            ) and without_attachments.endswith(f"\n\n{l}"):
                return True
        return False

    @staticmethod
    def _content_fingerprint(role: str, text: str) -> str:
        digest = hashlib.sha256(f"{role}\0{text.strip()}".encode("utf-8")).hexdigest()[:16]
        return f"hash:{digest}"

    @staticmethod
    def _window_entry_aligns(
        prev_entry: dict[str, Any],
        curr_entry: dict[str, Any],
        known_id_map: dict[str, int],
    ) -> bool:
        if prev_entry.get("role") != curr_entry["role"]:
            return False
        if prev_entry.get("fp") != curr_entry["fp"]:
            return False
        prev_id = prev_entry.get("explicit_id")
        curr_id = curr_entry["explicit_id"]
        if prev_id and curr_id:
            return prev_id == curr_id
        if prev_id and not curr_id:
            return False
        if not prev_id and curr_id:
            # Allow in-place ID upgrade only if curr_id is not already bound to a different local message.
            existing_mid = known_id_map.get(f"id:{curr_id}")
            if existing_mid is not None and existing_mid != prev_entry.get("message_id"):
                return False
            return True
        return True

    @staticmethod
    def _window_entry_aligns(
        prev_entry: dict[str, Any],
        curr_entry: dict[str, Any],
        known_id_map: dict[str, int],
    ) -> bool:
        if prev_entry.get("role") != curr_entry["role"]:
            return False
        if prev_entry.get("fp") != curr_entry["fp"]:
            return False
        prev_ts = prev_entry.get("created_at")
        curr_ts = curr_entry.get("created_at")
        if prev_ts and curr_ts and prev_ts != curr_ts:
            return False
        prev_id = prev_entry.get("explicit_id")
        curr_id = curr_entry["explicit_id"]
        if prev_id and curr_id:
            return prev_id == curr_id
        if prev_id and not curr_id:
            return False
        if not prev_id and curr_id:
            # Allow in-place ID upgrade only if curr_id is not already bound to a different local message.
            existing_mid = known_id_map.get(f"id:{curr_id}")
            if existing_mid is not None and existing_mid != prev_entry.get("message_id"):
                return False
            return True
        return True

    @classmethod
    def _compute_window_overlap(
        cls,
        prev_window: list[dict[str, Any]],
        curr_entries: list[dict[str, Any]],
        known_id_map: dict[str, int],
    ) -> int:
        max_len = min(len(prev_window), len(curr_entries))
        for overlap in range(max_len, 0, -1):
            offset = len(prev_window) - overlap
            if not all(
                cls._window_entry_aligns(prev_window[offset + i], curr_entries[i], known_id_map)
                for i in range(overlap)
            ):
                continue
            # If any position in the overlap upgrades an ID-less entry to a brand-new explicit ID,
            # require verifiable identity evidence (never window length or text alone):
            #   1) At least one strong ID anchor in the overlap (prev_id == curr_id), OR
            #   2) Matching explicit timestamps (or response_id/idempotency_key) on every upgraded entry.
            has_upgrade = any(
                not prev_window[offset + i].get("explicit_id") and curr_entries[i]["explicit_id"]
                for i in range(overlap)
            )
            if has_upgrade:
                has_strong_id_anchor = any(
                    bool(prev_window[offset + i].get("explicit_id"))
                    and prev_window[offset + i].get("explicit_id") == curr_entries[i]["explicit_id"]
                    for i in range(overlap)
                )
                has_identity_match = all(
                    (
                        (
                            bool(prev_window[offset + i].get("created_at"))
                            and prev_window[offset + i].get("created_at") == curr_entries[i].get("created_at")
                        )
                        or (
                            bool(prev_window[offset + i].get("response_id"))
                            and prev_window[offset + i].get("response_id") == curr_entries[i].get("response_id")
                        )
                        or (
                            bool(prev_window[offset + i].get("idempotency_key"))
                            and prev_window[offset + i].get("idempotency_key")
                            == curr_entries[i].get("idempotency_key")
                        )
                    )
                    for i in range(overlap)
                    if not prev_window[offset + i].get("explicit_id") and curr_entries[i]["explicit_id"]
                )
                if not (has_strong_id_anchor or has_identity_match):
                    continue
            return overlap
        return 0

    @classmethod
    def _is_stale_prefix_snapshot(
        cls,
        prev_window: list[dict[str, Any]],
        curr_entries: list[dict[str, Any]],
        known_id_map: dict[str, int],
    ) -> bool:
        if not prev_window or len(curr_entries) >= len(prev_window):
            return False
        return all(
            cls._window_entry_aligns(prev_window[i], curr_entries[i], known_id_map)
            for i in range(len(curr_entries))
        )

    def _normalize_remote_entries(
        self, remote_messages: list[dict[str, Any]], conversation_id: str
    ) -> list[dict[str, Any]]:
        entries: list[dict[str, Any]] = []
        for item in remote_messages:
            msg_convs = self._explicit_conversations(item)
            if msg_convs and msg_convs != {conversation_id}:
                continue
            role = str(item.get("role") or "").strip().lower()
            if role not in ("user", "assistant"):
                continue
            text = self._extract_remote_text(item.get("content"))
            if not text:
                continue
            raw_id = item.get("id") or item.get("message_id")
            explicit_id = str(raw_id).strip() if raw_id not in (None, "") else None
            raw_resp_id = item.get("response_id")
            response_id = str(raw_resp_id).strip() if raw_resp_id not in (None, "") else None
            raw_idem = item.get("idempotency_key")
            idempotency_key = str(raw_idem).strip() if raw_idem not in (None, "") else None
            raw_ts = item.get("created_at") or item.get("timestamp")
            created_at = str(raw_ts).strip() if raw_ts not in (None, "") else None
            entries.append(
                {
                    "role": role,
                    "text": text,
                    "fp": self._content_fingerprint(role, text),
                    "explicit_id": explicit_id,
                    "response_id": response_id,
                    "idempotency_key": idempotency_key,
                    "created_at": created_at,
                }
            )
        return entries

    async def capture_hermes_turn_baseline(self, segment: dict[str, Any]) -> dict[str, Any] | None:
        """Capture existing remote message IDs before a Talaria turn starts."""
        if not (
            hasattr(self.hermes, "list_sessions")
            and hasattr(self.hermes, "get_session_messages")
        ):
            return None
        conversation_id = f"talaria-{segment['external_id']}"
        try:
            sessions = await self.hermes.list_sessions(limit=100)
        except Exception:
            return None
        session_id = self._match_hermes_session_id(sessions, conversation_id)
        if not session_id:
            return {"session_id": None, "baseline_ids": set(), "baseline_len": 0}
        try:
            remote_messages = await self.hermes.get_session_messages(session_id)
        except Exception:
            return None
        entries = self._normalize_remote_entries(remote_messages, conversation_id)
        baseline_ids = {e["explicit_id"] for e in entries if e["explicit_id"]}
        return {
            "session_id": session_id,
            "baseline_ids": baseline_ids,
            "baseline_len": len(entries),
        }

    def _find_turn_echo_pair(
        self,
        entries: list[dict[str, Any]],
        *,
        user_content: str,
        assistant_content: str,
        sent_input: str,
        response_id: str | None,
        baseline_ids: set[str],
        baseline_len: int,
        already_bound_keys: set[str] | None = None,
    ) -> tuple[tuple[dict[str, Any], dict[str, Any]] | None, bool]:
        """Locate the remote (user, assistant) pair for a Talaria turn.

        Returns `(pair, ambiguous)`:
        - `(pair, False)` when a single unambiguous match is found (by exact `response_id`,
          unique exact `sent_input`, or unique content match);
        - `(None, True)` when multiple indistinguishable candidates exist without verifiable
          upstream linkage (caller must keep pending state and never write a speculative bind);
        - `(None, False)` when no matching candidate exists.
        """
        bound = already_bound_keys or set()
        candidates = [
            e
            for idx, e in enumerate(entries)
            if (
                e["explicit_id"]
                and e["explicit_id"] not in baseline_ids
                and f"id:{e['explicit_id']}" not in bound
            )
            or (not e["explicit_id"] and idx >= baseline_len)
        ]
        if len(candidates) < 2:
            return None, False

        exact_rid_pairs: list[tuple[dict[str, Any], dict[str, Any]]] = []
        exact_input_pairs: list[tuple[dict[str, Any], dict[str, Any]]] = []
        content_pairs: list[tuple[dict[str, Any], dict[str, Any]]] = []
        norm_sent = sent_input.strip()
        for i in range(len(candidates) - 1):
            u, a = candidates[i], candidates[i + 1]
            if u["role"] != "user" or a["role"] != "assistant":
                continue
            if not (u["explicit_id"] and a["explicit_id"]):
                continue
            if response_id and a["response_id"] and a["response_id"] != response_id:
                continue
            if not (
                self._content_matches_local("user", u["text"], user_content)
                and self._content_matches_local("assistant", a["text"], assistant_content)
            ):
                continue
            if response_id and (a["response_id"] == response_id or a["explicit_id"] == response_id):
                exact_rid_pairs.append((u, a))
            elif norm_sent and u["text"].strip() == norm_sent:
                exact_input_pairs.append((u, a))
            else:
                content_pairs.append((u, a))

        for bucket in (exact_rid_pairs, exact_input_pairs, content_pairs):
            if len(bucket) == 1:
                return bucket[0], False
            if len(bucket) > 1:
                return None, True
        return None, False

    async def bind_completed_turn_remote_ids(
        self,
        segment: dict[str, Any],
        user_msg: dict[str, Any],
        assistant_msg: dict[str, Any],
        *,
        turn_id: int,
        response_id: str | None,
        sent_input: str = "",
        baseline: dict[str, Any] | None,
    ) -> None:
        """Persist upstream session message IDs produced by a just-completed Talaria turn.

        If Hermes session endpoints are transiently unavailable (e.g. HTTP 503), save a
        pending bind record so the next successful `sync_hermes_session()` retries binding
        before importing any messages.
        """
        if baseline is None or not (
            hasattr(self.hermes, "list_sessions")
            and hasattr(self.hermes, "get_session_messages")
        ):
            return
        conversation_id = f"talaria-{segment['external_id']}"
        baseline_ids: set[str] = set(baseline.get("baseline_ids") or ())
        baseline_len = int(baseline.get("baseline_len") or 0)
        baseline_session_id = baseline.get("session_id")
        now = utc_now()

        async def _save_pending() -> None:
            async with self.repo.db.transaction() as conn:
                await conn.execute(
                    "INSERT OR REPLACE INTO hermes_pending_turn_binds"
                    "(turn_id, segment_id, result_id, response_id, sent_input, "
                    "baseline_session_id, baseline_ids_json, baseline_len, created_at) "
                    "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                    (
                        turn_id,
                        segment["id"],
                        assistant_msg["id"],
                        response_id,
                        sent_input or user_msg["content_md"],
                        baseline_session_id,
                        json.dumps(sorted(baseline_ids), ensure_ascii=False),
                        baseline_len,
                        now,
                    ),
                )

        try:
            sessions = await self.hermes.list_sessions(limit=100, raise_on_error=True)
        except TypeError:
            try:
                sessions = await self.hermes.list_sessions(limit=100)
            except Exception:
                await _save_pending()
                return
        except Exception:
            await _save_pending()
            return

        session_id = self._match_hermes_session_id(sessions, conversation_id)
        if not session_id:
            return
        if baseline_session_id and baseline_session_id != session_id:
            return

        try:
            remote_messages = await self.hermes.get_session_messages(
                session_id, raise_on_error=True
            )
        except TypeError:
            try:
                remote_messages = await self.hermes.get_session_messages(session_id)
            except Exception:
                await _save_pending()
                return
        except Exception:
            await _save_pending()
            return

        entries = self._normalize_remote_entries(remote_messages, conversation_id)
        if not entries:
            return

        matched_pair, ambiguous = self._find_turn_echo_pair(
            entries,
            user_content=user_msg["content_md"],
            assistant_content=assistant_msg["content_md"],
            sent_input=sent_input or user_msg["content_md"],
            response_id=response_id,
            baseline_ids=baseline_ids,
            baseline_len=baseline_len,
        )
        if ambiguous:
            # Multiple indistinguishable candidates exist without verifiable upstream linkage:
            # keep pending state and never write a speculative permanent ID mapping.
            await _save_pending()
            return
        if matched_pair is None:
            return

        u_entry, a_entry = matched_pair
        async with self.repo.db.transaction() as conn:
            await conn.execute(
                "INSERT OR IGNORE INTO hermes_sync_entries"
                "(segment_id, hermes_session_id, remote_key, message_id, created_at) "
                "VALUES (?, ?, ?, ?, ?)",
                (segment["id"], session_id, f"id:{u_entry['explicit_id']}", user_msg["id"], now),
            )
            await conn.execute(
                "INSERT OR IGNORE INTO hermes_sync_entries"
                "(segment_id, hermes_session_id, remote_key, message_id, created_at) "
                "VALUES (?, ?, ?, ?, ?)",
                (segment["id"], session_id, f"id:{a_entry['explicit_id']}", assistant_msg["id"], now),
            )
            await conn.execute(
                "DELETE FROM hermes_pending_turn_binds WHERE turn_id = ?",
                (turn_id,),
            )

    async def sync_hermes_session(self) -> int:
        """Pull externally added Hermes messages for the active segment into Talaria."""
        if not (
            hasattr(self.hermes, "list_sessions")
            and hasattr(self.hermes, "get_session_messages")
        ):
            return 0
        if self.chat.execution.locked() or self._hermes_sync_lock.locked():
            return 0
        async with self._hermes_sync_lock:
            if self.chat.execution.locked():
                return 0
            segment = await self.repo.get_or_create_active_segment()
            conversation_id = f"talaria-{segment['external_id']}"

            # Retry full fetch + atomic commit when a concurrent sync advances `version`
            # between pre-fetch version capture and commit, preventing stale HTTP responses
            # (including equal-length sliding windows) from overwriting newer state.
            for _attempt in range(3):
                try:
                    sessions = await self.hermes.list_sessions(limit=100)
                except Exception:
                    return 0

                # Always verify session ownership against the live session list; if unavailable or reassigned, skip.
                matched_session_id = self._match_hermes_session_id(sessions, conversation_id)
                if not matched_session_id:
                    return 0

                cached = await self.repo.db.fetchone(
                    "SELECT hermes_session_id FROM hermes_sync_entries WHERE segment_id = ? LIMIT 1",
                    (segment["id"],),
                )
                if cached and cached["hermes_session_id"] != matched_session_id:
                    return 0
                session_id = matched_session_id

                # Capture state version BEFORE fetching remote messages so any concurrent commit
                # during the HTTP round-trip invalidates this response and forces a fresh fetch.
                pre_now = utc_now()
                async with self.repo.db.transaction() as conn:
                    await conn.execute(
                        "INSERT OR IGNORE INTO hermes_sync_state"
                        "(segment_id, hermes_session_id, last_window_json, next_seq, version, updated_at) "
                        "VALUES (?, ?, '[]', 1, 0, ?)",
                        (segment["id"], session_id, pre_now),
                    )
                    async with conn.execute(
                        "SELECT version FROM hermes_sync_state "
                        "WHERE segment_id = ? AND hermes_session_id = ?",
                        (segment["id"], session_id),
                    ) as cur:
                        pre_row = await cur.fetchone()
                    pre_fetch_version = int(pre_row["version"])

                try:
                    remote_messages = await self.hermes.get_session_messages(session_id)
                except Exception:
                    return 0
                if not remote_messages:
                    return 0

                # Normalize valid remote entries first so window overlap alignment operates cleanly.
                curr_entries: list[dict[str, Any]] = []
                for item in remote_messages:
                    msg_convs = self._explicit_conversations(item)
                    if msg_convs and msg_convs != {conversation_id}:
                        continue
                    role = str(item.get("role") or "").strip().lower()
                    if role not in ("user", "assistant"):
                        continue
                    text = self._extract_remote_text(item.get("content"))
                    if not text:
                        continue
                    raw_id = item.get("id") or item.get("message_id")
                    explicit_id = str(raw_id).strip() if raw_id not in (None, "") else None
                    raw_resp_id = item.get("response_id")
                    response_id = str(raw_resp_id).strip() if raw_resp_id not in (None, "") else None
                    raw_idem = item.get("idempotency_key")
                    idempotency_key = str(raw_idem).strip() if raw_idem not in (None, "") else None
                    raw_ts = item.get("created_at") or item.get("timestamp")
                    created_at = str(raw_ts).strip() if raw_ts not in (None, "") else None
                    curr_entries.append(
                        {
                            "role": role,
                            "text": text,
                            "fp": self._content_fingerprint(role, text),
                            "explicit_id": explicit_id,
                            "response_id": response_id,
                            "idempotency_key": idempotency_key,
                            "created_at": created_at,
                        }
                    )
                if not curr_entries:
                    return 0

                emitted_messages: list[dict[str, Any]] = []
                now = utc_now()
                try:
                    async with self.repo.db.transaction() as conn:
                        async with conn.execute(
                            "SELECT last_window_json, next_seq, version FROM hermes_sync_state "
                            "WHERE segment_id = ? AND hermes_session_id = ?",
                            (segment["id"], session_id),
                        ) as cur:
                            state_row = await cur.fetchone()
                        current_version = int(state_row["version"])
                        if current_version != pre_fetch_version:
                            raise _SyncVersionConflict()
                        prev_window: list[dict[str, Any]] = []
                        try:
                            loaded = json.loads(state_row["last_window_json"] or "[]")
                            if isinstance(loaded, list):
                                prev_window = [e for e in loaded if isinstance(e, dict)]
                        except (TypeError, ValueError):
                            prev_window = []
                        next_seq = max(1, int(state_row["next_seq"] or 1))

                        async with conn.execute(
                            "SELECT remote_key, message_id FROM hermes_sync_entries "
                            "WHERE segment_id = ? AND hermes_session_id = ?",
                            (segment["id"], session_id),
                        ) as cur:
                            sync_rows = list(await cur.fetchall())
                        existing_keys = {row["remote_key"] for row in sync_rows}
                        known_id_map = {
                            str(row["remote_key"]): int(row["message_id"])
                            for row in sync_rows
                            if row["message_id"] is not None
                        }
                        mapped_local_ids = set(known_id_map.values())

                        # Retry any turns whose post-turn remote ID binding previously failed
                        # due to transient Hermes errors (e.g. HTTP 503) before importing messages.
                        async with conn.execute(
                            "SELECT p.*, mu.content_md AS user_content, ma.content_md AS assistant_content "
                            "FROM hermes_pending_turn_binds p "
                            "JOIN messages mu ON mu.id = p.turn_id "
                            "JOIN messages ma ON ma.id = p.result_id "
                            "WHERE p.segment_id = ? ORDER BY p.turn_id ASC",
                            (segment["id"],),
                        ) as cur:
                            pending_binds = list(await cur.fetchall())
                        for pb in pending_binds:
                            pb_sid = pb["baseline_session_id"]
                            if pb_sid and pb_sid != session_id:
                                continue
                            try:
                                pb_base_ids = set(json.loads(pb["baseline_ids_json"] or "[]"))
                            except (TypeError, ValueError):
                                pb_base_ids = set()
                            pair, ambiguous = self._find_turn_echo_pair(
                                curr_entries,
                                user_content=pb["user_content"],
                                assistant_content=pb["assistant_content"],
                                sent_input=pb["sent_input"] or pb["user_content"],
                                response_id=pb["response_id"],
                                baseline_ids=pb_base_ids,
                                baseline_len=int(pb["baseline_len"] or 0),
                                already_bound_keys=existing_keys,
                            )
                            if ambiguous:
                                # Still ambiguous without verifiable upstream linkage: keep pending
                                # and never write a speculative permanent mapping.
                                continue
                            if pair is not None:
                                u_entry, a_entry = pair
                                u_key = f"id:{u_entry['explicit_id']}"
                                a_key = f"id:{a_entry['explicit_id']}"
                                await conn.execute(
                                    "INSERT OR IGNORE INTO hermes_sync_entries"
                                    "(segment_id, hermes_session_id, remote_key, message_id, created_at) "
                                    "VALUES (?, ?, ?, ?, ?)",
                                    (segment["id"], session_id, u_key, int(pb["turn_id"]), now),
                                )
                                await conn.execute(
                                    "INSERT OR IGNORE INTO hermes_sync_entries"
                                    "(segment_id, hermes_session_id, remote_key, message_id, created_at) "
                                    "VALUES (?, ?, ?, ?, ?)",
                                    (segment["id"], session_id, a_key, int(pb["result_id"]), now),
                                )
                                existing_keys.add(u_key)
                                existing_keys.add(a_key)
                                known_id_map[u_key] = int(pb["turn_id"])
                                known_id_map[a_key] = int(pb["result_id"])
                                mapped_local_ids.add(int(pb["turn_id"]))
                                mapped_local_ids.add(int(pb["result_id"]))
                            await conn.execute(
                                "DELETE FROM hermes_pending_turn_binds WHERE turn_id = ?",
                                (int(pb["turn_id"]),),
                            )

                        # Reject stale shorter prefix snapshots so a slow concurrent sync never
                        # rolls `last_window_json` backward.
                        if self._is_stale_prefix_snapshot(prev_window, curr_entries, known_id_map):
                            return 0

                        # Only Talaria-originated turns (user inputs and agent replies linked in `turns`)
                        # are eligible as local echo candidates.
                        async with conn.execute(
                            "SELECT m.id, m.role, m.content_md, "
                            "COALESCE(tu.turn_id, ta.turn_id) AS turn_id, "
                            "COALESCE(tu.response_id, ta.response_id) AS response_id "
                            "FROM messages m "
                            "LEFT JOIN turns tu ON tu.turn_id = m.id "
                            "LEFT JOIN turns ta ON ta.result_id = m.id "
                            "WHERE m.segment_id = ? AND ("
                            "  (m.role = 'user' AND tu.turn_id IS NOT NULL) OR "
                            "  (m.role = 'assistant' AND m.source_type = 'agent' AND ta.result_id IS NOT NULL)"
                            ") ORDER BY m.id ASC",
                            (segment["id"],),
                        ) as cur:
                            local_rows = list(await cur.fetchall())
                        local_turn_by_msg_id = {
                            int(r["id"]): int(r["turn_id"]) for r in local_rows if r["turn_id"] is not None
                        }
                        unmatched_local = [
                            {
                                "id": int(r["id"]),
                                "role": r["role"],
                                "content_md": r["content_md"],
                                "turn_id": int(r["turn_id"]) if r["turn_id"] is not None else None,
                                "response_id": str(r["response_id"]).strip() if r["response_id"] else None,
                            }
                            for r in local_rows
                            if int(r["id"]) not in mapped_local_ids
                        ]

                        overlap = self._compute_window_overlap(prev_window, curr_entries, known_id_map)
                        overlap_offset = len(prev_window) - overlap
                        new_window: list[dict[str, Any]] = []
                        prev_matched_user_turn_id: int | None = None

                        # 1. Process overlapped prefix (handles verified in-place ID upgrade without duplication).
                        for i in range(overlap):
                            prev_entry = prev_window[overlap_offset + i]
                            curr = curr_entries[i]
                            mid = prev_entry.get("message_id")
                            prev_id = prev_entry.get("explicit_id")
                            curr_id = curr["explicit_id"]
                            if not prev_id and curr_id:
                                remote_key = f"id:{curr_id}"
                                if remote_key not in existing_keys and mid is not None:
                                    await conn.execute(
                                        "INSERT OR IGNORE INTO hermes_sync_entries"
                                        "(segment_id, hermes_session_id, remote_key, message_id, created_at) "
                                        "VALUES (?, ?, ?, ?, ?)",
                                        (segment["id"], session_id, remote_key, mid, now),
                                    )
                                    existing_keys.add(remote_key)
                                    known_id_map[remote_key] = int(mid)
                            prev_matched_user_turn_id = (
                                local_turn_by_msg_id.get(int(mid))
                                if curr["role"] == "user" and mid is not None
                                else None
                            )
                            new_window.append(
                                {
                                    "role": curr["role"],
                                    "fp": curr["fp"],
                                    "explicit_id": curr_id or prev_id,
                                    "created_at": curr["created_at"] or prev_entry.get("created_at"),
                                    "response_id": curr["response_id"] or prev_entry.get("response_id"),
                                    "idempotency_key": curr["idempotency_key"] or prev_entry.get("idempotency_key"),
                                    "message_id": mid,
                                }
                            )

                        # 2. Process new entries after the overlapped prefix.
                        tail_entries = curr_entries[overlap:]
                        for idx, curr in enumerate(tail_entries):
                            role = curr["role"]
                            text = curr["text"]
                            fp = curr["fp"]
                            explicit_id = curr["explicit_id"]
                            response_id = curr["response_id"]
                            idempotency_key = curr["idempotency_key"]
                            next_entry = tail_entries[idx + 1] if idx + 1 < len(tail_entries) else None

                            if explicit_id:
                                remote_key = f"id:{explicit_id}"
                                if remote_key in existing_keys:
                                    existing_mid = known_id_map.get(remote_key)
                                    prev_matched_user_turn_id = (
                                        local_turn_by_msg_id.get(existing_mid)
                                        if role == "user" and existing_mid is not None
                                        else None
                                    )
                                    new_window.append(
                                        {
                                            "role": role,
                                            "fp": fp,
                                            "explicit_id": explicit_id,
                                            "created_at": curr["created_at"],
                                            "response_id": response_id,
                                            "idempotency_key": idempotency_key,
                                            "message_id": existing_mid,
                                        }
                                    )
                                    continue
                            else:
                                remote_key = f"seq:{next_seq}:{fp}"
                                next_seq += 1

                            # Match Talaria-originated local echo ONLY via verifiable upstream turn/message
                            # identity (never by text markers, missing IDs, or adjacency alone):
                            # - Assistant: exact upstream `response_id` (or `id == response_id`), OR
                            #   paired with a user message that was matched via exact `idempotency_key`
                            #   when the local turn has no `response_id`.
                            # - User: exact `idempotency_key == f"{conversation_id}-{turn_id}"`, OR
                            #   immediately paired with the assistant reply carrying the exact
                            #   `response_id` of that local turn.
                            matched_idx = None
                            if role == "assistant":
                                if response_id or explicit_id:
                                    candidate_rid = response_id or explicit_id
                                    matched_idx = next(
                                        (
                                            i
                                            for i, loc in enumerate(unmatched_local)
                                            if loc["role"] == "assistant"
                                            and loc["response_id"]
                                            and loc["response_id"] == candidate_rid
                                        ),
                                        None,
                                    )
                                if matched_idx is None and prev_matched_user_turn_id is not None:
                                    matched_idx = next(
                                        (
                                            i
                                            for i, loc in enumerate(unmatched_local)
                                            if loc["role"] == "assistant"
                                            and loc["turn_id"] == prev_matched_user_turn_id
                                            and not loc["response_id"]
                                            and self._content_matches_local(role, text, loc["content_md"])
                                        ),
                                        None,
                                    )
                            else:
                                if idempotency_key:
                                    matched_idx = next(
                                        (
                                            i
                                            for i, loc in enumerate(unmatched_local)
                                            if loc["role"] == "user"
                                            and loc["turn_id"] is not None
                                            and idempotency_key == f"{conversation_id}-{loc['turn_id']}"
                                        ),
                                        None,
                                    )
                                if matched_idx is None:
                                    next_rid = (
                                        (next_entry["response_id"] or next_entry["explicit_id"])
                                        if next_entry and next_entry["role"] == "assistant"
                                        else None
                                    )
                                    if next_rid:
                                        matched_idx = next(
                                            (
                                                i
                                                for i, loc in enumerate(unmatched_local)
                                                if loc["role"] == "user"
                                                and loc["response_id"]
                                                and next_rid == loc["response_id"]
                                                and self._content_matches_local("user", text, loc["content_md"])
                                            ),
                                            None,
                                        )

                            if matched_idx is not None:
                                local_msg = unmatched_local.pop(matched_idx)
                                await conn.execute(
                                    "INSERT OR IGNORE INTO hermes_sync_entries"
                                    "(segment_id, hermes_session_id, remote_key, message_id, created_at) "
                                    "VALUES (?, ?, ?, ?, ?)",
                                    (segment["id"], session_id, remote_key, local_msg["id"], now),
                                )
                                existing_keys.add(remote_key)
                                known_id_map[remote_key] = local_msg["id"]
                                prev_matched_user_turn_id = (
                                    local_msg["turn_id"] if role == "user" else None
                                )
                                new_window.append(
                                    {
                                        "role": role,
                                        "fp": fp,
                                        "explicit_id": explicit_id,
                                        "created_at": curr["created_at"],
                                        "response_id": response_id,
                                        "idempotency_key": idempotency_key,
                                        "message_id": local_msg["id"],
                                    }
                                )
                                continue

                            prev_matched_user_turn_id = None
                            cur = await conn.execute(
                                "INSERT OR IGNORE INTO hermes_sync_entries"
                                "(segment_id, hermes_session_id, remote_key, message_id, created_at) "
                                "VALUES (?, ?, ?, NULL, ?)",
                                (segment["id"], session_id, remote_key, now),
                            )
                            if cur.rowcount == 0:
                                existing_keys.add(remote_key)
                                new_window.append(
                                    {
                                        "role": role,
                                        "fp": fp,
                                        "explicit_id": explicit_id,
                                        "created_at": curr["created_at"],
                                        "response_id": response_id,
                                        "idempotency_key": idempotency_key,
                                        "message_id": known_id_map.get(remote_key),
                                    }
                                )
                                continue
                            new_msg = await self.repo.add_message(
                                segment["id"],
                                role,
                                text,
                                source_type="hermes",
                            )
                            await conn.execute(
                                "UPDATE hermes_sync_entries SET message_id = ? "
                                "WHERE segment_id = ? AND hermes_session_id = ? AND remote_key = ?",
                                (new_msg["id"], segment["id"], session_id, remote_key),
                            )
                            existing_keys.add(remote_key)
                            known_id_map[remote_key] = new_msg["id"]
                            new_window.append(
                                {
                                    "role": role,
                                    "fp": fp,
                                    "explicit_id": explicit_id,
                                    "created_at": curr["created_at"],
                                    "response_id": response_id,
                                    "idempotency_key": idempotency_key,
                                    "message_id": new_msg["id"],
                                }
                            )
                            emitted_messages.append(new_msg)

                        # Atomic CAS update against pre_fetch_version so any concurrent sync that
                        # committed during HTTP fetch triggers a clean rollback and fresh re-fetch.
                        cur = await conn.execute(
                            "UPDATE hermes_sync_state "
                            "SET last_window_json = ?, next_seq = ?, version = version + 1, updated_at = ? "
                            "WHERE segment_id = ? AND hermes_session_id = ? AND version = ?",
                            (
                                json.dumps(new_window, ensure_ascii=False),
                                next_seq,
                                now,
                                segment["id"],
                                session_id,
                                pre_fetch_version,
                            ),
                        )
                        if cur.rowcount == 0:
                            raise _SyncVersionConflict()
                except _SyncVersionConflict:
                    continue
                for msg in emitted_messages:
                    await self.emit(
                        "chat.message",
                        {"message": msg, "message_id": msg["id"]},
                        notify=None,
                    )
                return len(emitted_messages)
            return 0

    async def create_interaction(self, payload: dict[str, Any]) -> dict[str, Any]:
        action = {
            field: payload.get(field) for field in ("card_id", "message_id", "feed_item_id", "action_id")
        }
        action["payload"] = payload.get("payload") or {}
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
        context = (source.get("content_md") or source.get("title") or "")[:500]
        text = f"卡片回复 · {context}\n\n" + json.dumps(action, ensure_ascii=False)
        turn = await self.chat.submit(
            text,
            source_type="interaction",
            interaction=action,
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

        if target not in {"feed", "space"}:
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

            if target == "feed":
                title = text.strip().partition("\n")[0] or (note or "").strip() or (url or "").strip()
                item = await self.repo.create_feed_item(
                    title=(title or "分享内容")[:80],
                    summary=(note or text or url or "")[:200],
                    content_md=combined,
                    openui_dsl=None,
                    media=media + ([{"type": "url", "url": url}] if url else []),
                    source_tag="share",
                    priority="normal",
                )
                event = await self.repo.append_event(
                    "feed.created", {"feed_item": item, "feed_item_id": item["id"]}
                )
                result = {"target": target, "feed_item": item}
            else:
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
