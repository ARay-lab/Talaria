from __future__ import annotations

import asyncio
import base64
import codecs
import logging
from pathlib import Path
from typing import Any, AsyncIterator

import httpx

from talaria_server.config import Settings
from talaria_server.runtime import RuntimeCapabilities

from .parser import HermesEvent, HermesParserState, iter_hermes_events, normalize_approval_request


logger = logging.getLogger(__name__)


class HermesError(RuntimeError):
    """Upstream Hermes API error safe to show in logs/UI."""


class HermesApprovalConflict(HermesError):
    """Hermes reported the approval is no longer pending or active (HTTP 404/409)."""


class HermesStreamInterrupted(HermesError):
    """SSE stream ended or failed before a terminal completion event."""


_DECISION_TO_HERMES_CHOICE: dict[str, str] = {
    "allow_once": "once",
    "allow_session": "session",
    "deny": "deny",
}


TEXT_ATTACHMENT_SUFFIXES = frozenset(
    {
        ".md",
        ".txt",
        ".csv",
        ".tsv",
        ".json",
        ".yaml",
        ".yml",
        ".xml",
        ".log",
        ".ini",
        ".cfg",
        ".conf",
        ".toml",
        ".py",
        ".js",
        ".ts",
        ".sh",
        ".sql",
        ".html",
        ".css",
    }
)

TEXT_APPLICATION_MIMES = frozenset(
    {
        "application/json",
        "application/xml",
        "application/javascript",
        "application/x-javascript",
        "application/yaml",
        "application/x-yaml",
        "application/toml",
        "application/sql",
        "application/x-sh",
        "application/xhtml+xml",
    }
)

COMPRESSED_SUFFIXES = frozenset(
    {
        ".gz",
        ".gzip",
        ".bz2",
        ".xz",
        ".zst",
        ".zip",
        ".7z",
        ".rar",
        ".tar",
        ".tgz",
        ".tbz2",
        ".txz",
        ".br",
    }
)

_BINARY_MAGIC_PREFIXES = (
    b"\x1f\x8b",  # gzip
    b"PK\x03\x04",  # zip / xlsx / docx
    b"PK\x05\x06",  # empty zip
    b"BZh",  # bzip2
    b"\xfd7zXZ\x00",  # xz
    b"%PDF-",  # pdf
    b"\x89PNG\r\n\x1a\n",  # png
    b"\xff\xd8\xff",  # jpeg
)


def _should_inline_text(mime: str, path: Path) -> bool:
    suffix = path.suffix.lower()
    if suffix in COMPRESSED_SUFFIXES:
        return False
    if mime.startswith("text/") or mime in TEXT_APPLICATION_MIMES:
        return True
    if mime == "application/octet-stream" and suffix in TEXT_ATTACHMENT_SUFFIXES:
        return True
    return False


def _extract_charset(mime_type: str | None) -> str | None:
    if not mime_type or ";" not in mime_type:
        return None
    for param in mime_type.split(";")[1:]:
        key, sep, value = param.partition("=")
        if not sep or key.strip().lower() != "charset":
            continue
        charset = value.strip().strip('"').strip("'").strip()
        if not charset:
            return None
        try:
            normalized = codecs.lookup(charset).name
        except LookupError:
            return None
        return "utf-8-sig" if normalized == "utf-8" else normalized
    return None


def _decode_strict(chunk: bytes, encoding: str, *, final: bool) -> str | None:
    try:
        decoder = codecs.getincrementaldecoder(encoding)("strict")
    except LookupError:
        return None
    try:
        return decoder.decode(chunk, final=final)
    except UnicodeDecodeError:
        return None


def _decode_text_preview(
    raw: bytes,
    *,
    truncated: bool,
    preferred_charset: str | None = None,
) -> str | None:
    chunk = raw[:65536]
    if not chunk:
        return ""
    if b"\x00" in chunk or chunk.startswith(_BINARY_MAGIC_PREFIXES):
        return None
    final = not truncated

    # Explicit charset parameter in MIME type (e.g. text/csv; charset=gb18030 or charset=utf-8).
    if preferred_charset:
        return _decode_strict(chunk, preferred_charset, final=final)

    # UTF-8 BOM is an explicit, unambiguous encoding signal.
    if chunk.startswith(b"\xef\xbb\xbf"):
        return _decode_strict(chunk, "utf-8-sig", final=final)

    # Without an encoding signal, decode strictly under both UTF-8 and GB18030.
    # Only inline when unambiguous (single valid decoding, or identical text such as ASCII).
    # When both succeed with different text (e.g. GB18030 "陆,200" vs UTF-8 "½,200"),
    # return None so Hermes receives the file metadata + path and inspects the raw file.
    utf8_text = _decode_strict(chunk, "utf-8-sig", final=final)
    gb_text = _decode_strict(chunk, "gb18030", final=final)
    if utf8_text is not None and gb_text is not None:
        return utf8_text if utf8_text == gb_text else None
    return utf8_text if utf8_text is not None else gb_text


def _extract_error(body: bytes, status: int) -> str:
    try:
        data = body.decode("utf-8", errors="replace")
        parsed = __import__("json").loads(data)
        if isinstance(parsed, dict):
            err = parsed.get("error")
            if isinstance(err, dict) and err.get("message"):
                return str(err["message"])
            if isinstance(err, str) and err:
                return err
            if parsed.get("detail"):
                return str(parsed["detail"])
        if data:
            return data[:300]
    except Exception:
        pass
    return f"Hermes API HTTP {status}"


class HermesClient:
    def __init__(
        self,
        settings: Settings,
        *,
        transport: httpx.AsyncBaseTransport | None = None,
        client: httpx.AsyncClient | None = None,
    ) -> None:
        self.settings = settings
        headers = {}
        if settings.hermes_api_key:
            headers["Authorization"] = f"Bearer {settings.hermes_api_key}"
        self._owns_client = client is None
        self._capabilities_cache: dict[str, Any] | None = None
        self._supports_runs_cache: bool | None = None
        self._client = client or httpx.AsyncClient(
            base_url=settings.hermes_base_url.rstrip("/"),
            headers=headers,
            transport=transport,
            timeout=httpx.Timeout(settings.hermes_timeout_seconds, connect=10.0),
            trust_env=False,
        )

    @property
    def http(self) -> httpx.AsyncClient:
        return self._client

    @staticmethod
    def select_proactive_context(
        proactive_context: list[dict[str, Any]] | None,
        *,
        per_item_limit: int = 4000,
        total_limit: int = 8000,
    ) -> tuple[list[str], list[int]]:
        blocks: list[str] = []
        included_ids: list[int] = []
        remaining = total_limit
        for item in proactive_context or []:
            content = str(item.get("content_md") or "").strip()
            if not content or remaining <= 0:
                continue
            cap = min(per_item_limit, remaining)
            if len(content) > cap:
                content = content[:cap] + "…（内容已截断）"
            remaining -= len(content)
            ts = str(item.get("created_at") or "").strip()
            header = f"[系统主动推送，非用户发言 | {ts}]" if ts else "[系统主动推送，非用户发言]"
            blocks.append(f"{header}\n{content}")
            if item.get("id") is not None:
                included_ids.append(int(item["id"]))
        return blocks, included_ids

    def _hermes_attachment_path(self, path: Path) -> Path:
        if self.settings.host_attachments_dir:
            return self.settings.host_attachments_dir / path.name
        return path.resolve()

    @staticmethod
    def context_text(text, quote, proactive_context, goal_index, channel_hint=None):
        parts: list[str] = []
        if channel_hint and channel_hint.strip():
            parts.append(channel_hint.strip())
        proactive_blocks, _ = HermesClient.select_proactive_context(proactive_context)
        if proactive_blocks:
            parts.append("\n\n".join(proactive_blocks))
        if goal_index and goal_index.strip():
            parts.append(goal_index.strip())
        if quote:
            q_text = quote.get("content_md") or quote.get("summary") or quote.get("text") or ""
            if quote.get("goal_id") is not None:
                goal_id = quote.get("goal_id")
                title = str(quote.get("title") or "").strip()
                label = f"引用目标上下文: #{goal_id}" + (f" {title}" if title else "")
                block = f"[{label}]"
            else:
                q = quote.get("title") or quote.get("message_id") or quote.get("feed_item_id") or ""
                block = f"[引用的上下文: {q}]"
            if q_text:
                block += f"\n{q_text}"
            parts.append(block)
        if text:
            parts.append(text)
        return "\n\n".join(parts)

    def _build_input(
        self,
        text: str,
        quote: dict[str, Any] | None,
        attachments: list[dict] | None,
        proactive_context: list[dict[str, Any]] | None = None,
        goal_index: str | None = None,
        channel_hint: str | None = None,
    ) -> str | list[dict]:
        context = self.context_text(text, quote, proactive_context, goal_index, channel_hint)
        parts = [context] if context else []
        images = []
        total = 0
        for item in attachments or []:
            name = item["filename"]
            mime = item["mime_type"].partition(";")[0].strip().lower() or "application/octet-stream"
            path = Path(item["path"])
            size = path.stat().st_size
            total += size
            if total > self.settings.max_attachment_bytes:
                limit_mb = self.settings.max_attachment_bytes / (1024 * 1024)
                label = f"{limit_mb:g} MB" if self.settings.max_attachment_bytes >= 1024 * 1024 else f"{self.settings.max_attachment_bytes} B"
                raise HermesError(f"附件已保存，单轮文件过大（上限 {label}），请分开发送")
            hermes_path = self._hermes_attachment_path(path)
            if mime in {"image/png", "image/jpeg", "image/gif", "image/webp"}:
                data = path.read_bytes()
                valid = {
                    "image/png": data.startswith(b"\x89PNG\r\n\x1a\n"),
                    "image/jpeg": data.startswith(b"\xff\xd8\xff"),
                    "image/gif": data.startswith((b"GIF87a", b"GIF89a")),
                    "image/webp": data.startswith(b"RIFF") and data[8:12] == b"WEBP",
                }
                if valid[mime]:
                    encoded = base64.b64encode(data).decode("ascii")
                    images.append({"type": "input_image", "image_url": f"data:{mime};base64,{encoded}"})
                    continue
            if _should_inline_text(mime, path):
                with path.open("rb") as f:
                    raw = f.read(65537)
                truncated = len(raw) > 65536
                decoded = _decode_text_preview(
                    raw,
                    truncated=truncated,
                    preferred_charset=_extract_charset(item.get("mime_type")),
                )
                if decoded is not None:
                    if truncated:
                        decoded += f"\n（内联预览已截断至 64 KiB；完整文件位于 {hermes_path}，如需完整内容请直接读取该路径）"
                    parts.append(f"--- 附件 {name} (路径: {hermes_path}) 开始 ---\n{decoded}\n--- 附件结束 ---")
                    continue
            parts.append(
                f"--- 附件文件 {name} ---\n"
                f"类型: {mime}\n"
                f"大小: {size} bytes\n"
                f"本地路径: {hermes_path}\n"
                "请自行判断是否可使用工具读取该文件；如果无法读取，请直接回复用户说明无法读取。"
            )
        prompt = "\n\n".join(parts)
        if not images:
            return prompt
        return [
            {
                "role": "user",
                "content": [{"type": "input_text", "text": prompt or "请查看所附图片。"}, *images],
            }
        ]

    def _build_runs_input(
        self,
        text: str,
        quote: dict[str, Any] | None,
        attachments: list[dict] | None,
        proactive_context: list[dict[str, Any]] | None = None,
        goal_index: str | None = None,
        channel_hint: str | None = None,
    ) -> str | list[dict[str, Any]]:
        built = self._build_input(
            text, quote, attachments, proactive_context, goal_index, channel_hint
        )
        if isinstance(built, str):
            return built
        converted_messages: list[dict[str, Any]] = []
        for msg in built:
            raw_content = msg.get("content")
            if not isinstance(raw_content, list):
                converted_messages.append(msg)
                continue
            parts: list[dict[str, Any]] = []
            for part in raw_content:
                if not isinstance(part, dict):
                    continue
                if part.get("type") == "input_text":
                    parts.append({"type": "text", "text": str(part.get("text") or "")})
                elif part.get("type") == "input_image":
                    parts.append(
                        {
                            "type": "image_url",
                            "image_url": {"url": str(part.get("image_url") or "")},
                        }
                    )
                else:
                    parts.append(part)
            converted_messages.append({"role": msg.get("role", "user"), "content": parts})
        return converted_messages

    async def get_capabilities(self) -> dict[str, Any] | None:
        if self._capabilities_cache is None:
            try:
                response = await self._client.get("/v1/capabilities", timeout=4.0)
                if response.status_code in {404, 405, 501}:
                    self._supports_runs_cache = False
                    return None
                response.raise_for_status()
                data = response.json()
            except (httpx.HTTPError, ValueError):
                return None
            if isinstance(data, dict):
                self._capabilities_cache = data
        return self._capabilities_cache

    async def list_skills(self) -> list[str] | None:
        try:
            response = await self._client.get("/v1/skills", timeout=4.0)
            response.raise_for_status()
            data = response.json()
        except (httpx.HTTPError, ValueError):
            return None
        items = data.get("data", data.get("skills")) if isinstance(data, dict) else data
        if not isinstance(items, list):
            return None
        names = [item.get("name", item.get("id")) if isinstance(item, dict) else item
                 for item in items]
        return [name for name in names if isinstance(name, str)]

    async def supports_interactive_runs(self) -> bool:
        if self._supports_runs_cache is None:
            data = await self.get_capabilities()
            if data is None:
                return False
            features = data.get("features")
            self._supports_runs_cache = bool(
                isinstance(features, dict)
                and features.get("run_approval_response")
                and features.get("run_events_sse")
            )
        return self._supports_runs_cache

    async def capabilities(self) -> RuntimeCapabilities:
        return RuntimeCapabilities(
            reliable_recovery=True, native_system_instructions=True,
            interactive_approvals=await self.supports_interactive_runs(),
            isolated_oneshot=True,
        )

    async def _pending_run_prompts(
        self, run_id: str, state: HermesParserState
    ) -> AsyncIterator[HermesEvent]:
        """Restore prompts lost from the retained prefix of an SSE replay."""
        snapshot = await self.get_response(run_id)
        if (not isinstance(snapshot, dict) or snapshot.get("run_id", run_id) != run_id
                or snapshot.get("status") != "waiting_for_approval"):
            return
        controls = snapshot.get("pending_controls")
        if not isinstance(controls, list):
            controls = [snapshot.get("approval")]
        for prompt in controls:
            if not isinstance(prompt, dict) or prompt.get("kind", "approval") != "approval":
                continue
            approval = normalize_approval_request({**prompt, "run_id": run_id}, state)
            if approval["request_id"]:
                yield HermesEvent(kind="approval_required", response_id=run_id, approval=approval)

    async def _stream_interactive_run(
        self,
        text: str,
        *,
        segment_external_id: str,
        message_id: str | int,
        quote: dict[str, Any] | None = None,
        attachments: list[dict] | None = None,
        proactive_context: list[dict[str, Any]] | None = None,
        goal_index: str | None = None,
        channel_hint: str | None = None,
        session_key: str | None = None,
        instructions: str | None = None,
    ) -> AsyncIterator[HermesEvent]:
        run_input = await asyncio.to_thread(
            self._build_runs_input,
            text,
            quote,
            attachments,
            proactive_context,
            goal_index,
            channel_hint,
        )
        payload = {
            "model": self.settings.hermes_model,
            "input": run_input,
            # /runs loads the transcript declared by X-Hermes-Session-Key.
            # An explicit session_id would bypass existing /responses sessions.
        }
        if instructions:
            payload["instructions"] = instructions
        headers = {
            "X-Hermes-Session-Key": session_key or self.settings.hermes_session_key,
            "Idempotency-Key": f"talaria-{segment_external_id}-{message_id}",
        }
        # A cancelled HTTP observer does not cancel an admitted Hermes run.
        # Wait for its ID even when Stop races the creation response.
        start = asyncio.create_task(self._client.post(
            "/v1/runs", json=payload, headers=headers, timeout=20.0
        ))
        try:
            start_resp = await asyncio.shield(start)
        except asyncio.CancelledError:
            try:
                result = (await start).json()
                if isinstance(result, dict):
                    await self.stop_run(str(result.get("run_id") or ""))
            except (httpx.HTTPError, ValueError):
                pass
            raise
        if start_resp.status_code in {404, 405, 501}:
            # Only an unsupported creation endpoint is safe to downgrade.
            # A timeout or an events error can mean this very run is executing.
            self._supports_runs_cache = False
            async for event in self.stream_turn(
                text, segment_external_id=segment_external_id, message_id=message_id,
                quote=quote, attachments=attachments, proactive_context=proactive_context,
                instructions=instructions,
                goal_index=goal_index, channel_hint=channel_hint, session_key=session_key,
            ):
                yield event
            return
        if start_resp.status_code >= 400:
            raise HermesError(
                f"Hermes API {start_resp.status_code}: "
                f"{_extract_error(start_resp.content, start_resp.status_code)}"
            )
        try:
            start_data = start_resp.json()
        except ValueError as exc:
            raise HermesError("Hermes /v1/runs 返回了无效的 JSON") from exc
        run_id = str(start_data.get("run_id") or "").strip() if isinstance(start_data, dict) else ""
        if not run_id:
            raise HermesError("Hermes /v1/runs 未返回 run_id")
        yield HermesEvent(kind="created", response_id=run_id)

        stream_timeout = httpx.Timeout(
            max(360.0, float(self.settings.hermes_timeout_seconds)),
            connect=10.0,
        )
        state = HermesParserState(run_id)
        attempt = 0
        while attempt < 3:
            previous_seq = state.last_seq
            if attempt:
                await asyncio.sleep(0.25 * attempt)
            stream_headers = {"Accept": "text/event-stream"}
            if state.last_seq >= 0:
                stream_headers["Last-Event-ID"] = str(state.last_seq)
            try:
                async with self._client.stream(
                    "GET", f"/v1/runs/{run_id}/events",
                    headers=stream_headers, timeout=stream_timeout,
                ) as response:
                    response.raise_for_status()
                    async for event in iter_hermes_events(response.aiter_lines(), state=state):
                        if event.response_id and event.response_id != run_id:
                            continue
                        if event.kind == "replay_truncated":
                            async for prompt in self._pending_run_prompts(run_id, state):
                                yield prompt
                            continue
                        yield event
                        if event.kind in {"completed", "failed", "cancelled"}:
                            return
            except httpx.HTTPStatusError as exc:
                if exc.response.status_code < 500:
                    break
            except (httpx.HTTPError, ValueError):
                pass
            if not state.replay_safe:
                # Reopening an unsequenced stream would append duplicate text.
                break
            attempt = 1 if state.last_seq > previous_seq else attempt + 1
        # ChatService reconciles a lost terminal event via GET /v1/runs/{id}.

    async def stream_turn(
        self,
        text: str,
        *,
        segment_external_id: str,
        message_id: str | int,
        quote: dict[str, Any] | None = None,
        attachments: list[dict] | None = None,
        proactive_context: list[dict[str, Any]] | None = None,
        goal_index: str | None = None,
        channel_hint: str | None = None,
        session_key: str | None = None,
        interactive_approvals: bool = False,
        instructions: str | None = None,
    ) -> AsyncIterator[HermesEvent]:
        if interactive_approvals and await self.supports_interactive_runs():
            async for event in self._stream_interactive_run(
                text,
                segment_external_id=segment_external_id,
                message_id=message_id,
                quote=quote,
                attachments=attachments,
                proactive_context=proactive_context,
                goal_index=goal_index,
                channel_hint=channel_hint,
                session_key=session_key,
                instructions=instructions,
            ):
                yield event
            return

        payload = {
            "model": self.settings.hermes_model,
            "input": await asyncio.to_thread(
                self._build_input,
                text,
                quote,
                attachments,
                proactive_context,
                goal_index,
                channel_hint,
            ),
            "stream": True,
            "store": True,
            "conversation": f"talaria-{segment_external_id}",
        }
        if instructions:
            payload["instructions"] = instructions
        headers = {
            "Accept": "text/event-stream",
            "X-Hermes-Session-Key": session_key or self.settings.hermes_session_key,
            "Idempotency-Key": f"talaria-{segment_external_id}-{message_id}",
        }
        async with self._client.stream(
            "POST", "/v1/responses", json=payload, headers=headers
        ) as response:
            if response.status_code >= 400:
                body = await response.aread()
                raise HermesError(
                    f"Hermes API {response.status_code}: {_extract_error(body, response.status_code)}"
                )
            async for event in iter_hermes_events(response.aiter_lines()):
                yield event

    async def submit_approval(
        self,
        run_id: str,
        *,
        decision: str,
        request_id: str | None = None,
        execution_generation: int | None = None,
    ) -> dict[str, Any]:
        choice = _DECISION_TO_HERMES_CHOICE.get(decision)
        if not choice:
            raise ValueError(f"Unsupported approval decision: {decision}")
        if execution_generation is not None:
            if not request_id:
                raise ValueError("request_id is required when execution_generation is set")
            body: dict[str, Any] = {
                "request_id": request_id,
                "execution_generation": int(execution_generation),
                "choice": choice,
            }
        else:
            body = {"choice": choice}
            if request_id:
                body["request_id"] = request_id
        try:
            response = await self._client.post(
                f"/v1/runs/{run_id}/approval", json=body, timeout=15.0
            )
        except httpx.HTTPError as exc:
            raise HermesError("未确认 Hermes 审批结果，请刷新后核对") from exc
        if response.status_code in {404, 409}:
            raise HermesApprovalConflict(
                _extract_error(response.content, response.status_code)
            )
        if response.status_code >= 400:
            raise HermesError(
                f"Hermes API {response.status_code}: "
                f"{_extract_error(response.content, response.status_code)}"
            )
        try:
            data = response.json()
        except ValueError as exc:
            raise HermesError("未确认 Hermes 审批结果") from exc
        if not isinstance(data, dict):
            raise HermesError("未确认 Hermes 审批结果")
        if data.get("status") == "already_resolved" or data.get("resolved") == 0:
            raise HermesApprovalConflict("Approval was already resolved")
        if (
            data.get("status", "resolved") != "resolved"
            or data.get("resolved", 1) != 1
            or not ("status" in data or "resolved" in data)
            or data.get("prompt_id", request_id) != request_id
            or data.get("request_id", request_id) != request_id
            or data.get("run_id", run_id) != run_id
            or data.get("choice", choice) != choice
        ):
            raise HermesError("未确认 Hermes 审批结果")
        return data

    async def stop_run(self, run_id: str) -> None:
        if not run_id or not run_id.startswith("run_"):
            return
        for attempt in range(2):
            try:
                response = await self._client.post(f"/v1/runs/{run_id}/stop", json={}, timeout=5.0)
                if response.status_code in {404, 409} or response.is_success:
                    return
                response.raise_for_status()
            except httpx.HTTPError as exc:
                if attempt:
                    logger.warning("Hermes stop unconfirmed for %s: %s", run_id, exc)

    async def wakeup_turn(
        self,
        prompt: str,
        *,
        conversation: str,
        session_key: str,
        instructions: str | None = None,
    ) -> str:
        """Run a one-off lightweight Hermes session for autonomous wakeups.

        This never writes to Talaria's chat history; Hermes may still call the
        Talaria MCP tools (e.g. ``talaria_send_wakeup_message``) during the run.
        """
        payload = {
            "model": self.settings.hermes_model,
            "input": prompt,
            "stream": True,
            "store": False,
            "conversation": conversation,
        }
        if instructions:
            payload["instructions"] = instructions
        headers = {
            "Accept": "text/event-stream",
            "X-Hermes-Session-Key": session_key,
        }
        text = ""
        async with self._client.stream(
            "POST", "/v1/responses", json=payload, headers=headers
        ) as response:
            if response.status_code >= 400:
                body = await response.aread()
                raise HermesError(
                    f"Hermes API {response.status_code}: {_extract_error(body, response.status_code)}"
                )
            async for event in iter_hermes_events(response.aiter_lines()):
                if event.kind == "delta":
                    text += event.text
                elif event.kind == "completed":
                    return event.text or text
                elif event.kind in {"failed", "cancelled"}:
                    raise HermesError(event.error or "Hermes 唤醒失败")
        raise HermesError("Hermes 唤醒流结束，未收到完成事件")

    async def feed_generation_turn(
        self,
        prompt: str,
        *,
        conversation: str,
        session_key: str,
        instructions: str | None = None,
    ) -> str:
        """Run an isolated silent session that returns candidate Feed JSON."""
        payload = {
            "model": self.settings.hermes_model,
            "input": prompt,
            "stream": True,
            "store": False,
            "conversation": conversation,
        }
        if instructions:
            payload["instructions"] = instructions
        headers = {
            "Accept": "text/event-stream",
            "X-Hermes-Session-Key": session_key,
        }
        text = ""
        timeout = httpx.Timeout(
            max(0.001, float(self.settings.feed_autonomy_timeout_seconds)),
            connect=10.0,
        )
        async with self._client.stream(
            "POST", "/v1/responses", json=payload, headers=headers, timeout=timeout
        ) as response:
            if response.status_code >= 400:
                body = await response.aread()
                raise HermesError(
                    f"Hermes API {response.status_code}: {_extract_error(body, response.status_code)}"
                )
            try:
                async for event in iter_hermes_events(response.aiter_lines()):
                    if event.kind == "delta":
                        text += event.text
                    elif event.kind == "completed":
                        return event.text or text
                    elif event.kind in {"failed", "cancelled"}:
                        raise HermesStreamInterrupted(
                            event.error or "Hermes 动态生成流中断"
                        )
            except httpx.TimeoutException:
                raise
            except HermesStreamInterrupted:
                raise
            except httpx.HTTPError as exc:
                raise HermesStreamInterrupted(str(exc) or "Hermes 动态生成流中断") from exc
        raise HermesStreamInterrupted("Hermes 动态生成流结束，未收到完成事件")

    async def get_commands(self) -> list[dict[str, Any]]:
        try:
            response = await self._client.get("/api/commands", timeout=4.0)
        except httpx.HTTPError:
            return []
        if response.status_code != 200:
            return []
        try:
            data = response.json()
        except ValueError:
            return []
        items = data.get("commands") if isinstance(data, dict) else data
        return [c for c in (items or []) if isinstance(c, dict)]

    async def health(self) -> dict[str, Any]:
        try:
            response = await self._client.get("/health", timeout=5.0)
            if response.status_code == 200:
                try:
                    body = response.json()
                except ValueError:
                    body = {"status": "ok"}
                status = body.get("status", "ok") if isinstance(body, dict) else "ok"
                return {"status": status, "reachable": True}
            return {"status": f"http_{response.status_code}", "reachable": False}
        except (httpx.HTTPError, OSError) as exc:
            return {"status": "unreachable", "reachable": False, "error": str(exc)}

    async def list_models(self) -> list[str]:
        response = await self._client.get("/v1/models")
        response.raise_for_status()
        data = response.json()
        items = data.get("data") if isinstance(data, dict) else data
        models: list[str] = []
        for item in items or []:
            if isinstance(item, dict) and item.get("id"):
                models.append(str(item["id"]))
            elif isinstance(item, str):
                models.append(item)
        return models

    async def get_response(self, response_id: str) -> dict:
        path = (
            f"/v1/runs/{response_id}"
            if response_id.startswith("run_")
            else f"/v1/responses/{response_id}"
        )
        response = await self._client.get(path, timeout=5.0)
        response.raise_for_status()
        return response.json()

    async def close(self) -> None:
        if self._owns_client:
            await self._client.aclose()
