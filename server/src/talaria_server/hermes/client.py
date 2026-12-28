from __future__ import annotations

import asyncio
import base64
from pathlib import Path
from typing import Any, AsyncIterator

import httpx

from talaria_server.config import Settings

from .parser import HermesEvent, iter_hermes_events


class HermesError(RuntimeError):
    """Upstream Hermes API error safe to show in logs/UI."""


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

    def _build_input(
        self,
        text: str,
        quote: dict[str, Any] | None,
        attachments: list[dict] | None,
        proactive_context: list[dict[str, Any]] | None = None,
    ) -> str | list[dict]:
        parts: list[str] = []
        proactive_blocks, _ = self.select_proactive_context(proactive_context)
        if proactive_blocks:
            parts.append("\n\n".join(proactive_blocks))
        if quote:
            q = quote.get("title") or quote.get("message_id") or quote.get("feed_item_id") or ""
            q_text = quote.get("content_md") or quote.get("summary") or quote.get("text") or ""
            block = f"[引用的上下文: {q}]"
            if q_text:
                block += f"\n{q_text}"
            parts.append(block)
        if text:
            parts.append(text)
        images = []
        total = 0
        for item in attachments or []:
            name = item["filename"]
            mime = item["mime_type"].partition(";")[0].lower()
            path = Path(item["path"])
            total += path.stat().st_size
            if total > self.settings.max_attachment_bytes:
                raise HermesError("附件已保存，单轮文件过大，请分开发送")
            if mime.startswith("text/") or path.suffix.lower() in {".md", ".txt"}:
                with path.open("rb") as f:
                    raw = f.read(65537)
                try:
                    data = raw[:65536].decode(
                        "utf-8-sig", errors="strict" if len(raw) <= 65536 else "replace"
                    )
                except UnicodeDecodeError as exc:
                    raise HermesError(f"{name} 已保存，请使用 UTF-8 文本") from exc
                if len(raw) > 65536:
                    data += "\n（内容已截断至 64 KiB）"
                parts.append(f"--- 附件 {name} 开始 ---\n{data}\n--- 附件结束 ---")
                continue
            if mime not in {"image/png", "image/jpeg", "image/gif", "image/webp"}:
                raise HermesError(f"{name} 已保存，助手尚不能读取此格式")
            data = path.read_bytes()
            valid = {
                "image/png": data.startswith(b"\x89PNG\r\n\x1a\n"),
                "image/jpeg": data.startswith(b"\xff\xd8\xff"),
                "image/gif": data.startswith((b"GIF87a", b"GIF89a")),
                "image/webp": data.startswith(b"RIFF") and data[8:12] == b"WEBP",
            }
            if not valid[mime]:
                raise HermesError(f"{name} 图片格式不匹配")
            encoded = base64.b64encode(data).decode("ascii")
            images.append({"type": "input_image", "image_url": f"data:{mime};base64,{encoded}"})
        prompt = "\n\n".join(parts)
        if not images:
            return prompt
        return [
            {
                "role": "user",
                "content": [{"type": "input_text", "text": prompt or "请查看所附图片。"}, *images],
            }
        ]

    async def stream_turn(
        self,
        text: str,
        *,
        segment_external_id: str,
        message_id: str | int,
        quote: dict[str, Any] | None = None,
        attachments: list[dict] | None = None,
        proactive_context: list[dict[str, Any]] | None = None,
        session_key: str | None = None,
    ) -> AsyncIterator[HermesEvent]:
        payload = {
            "model": self.settings.hermes_model,
            "input": await asyncio.to_thread(
                self._build_input, text, quote, attachments, proactive_context
            ),
            "stream": True,
            "store": True,
            "conversation": f"talaria-{segment_external_id}",
        }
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

    async def list_sessions(
        self, limit: int = 50, *, raise_on_error: bool = False
    ) -> list[dict[str, Any]]:
        try:
            response = await self._client.get(
                "/api/sessions", params={"limit": limit}, timeout=4.0
            )
        except httpx.HTTPError:
            if raise_on_error:
                raise
            return []
        if response.status_code != 200:
            if raise_on_error:
                raise HermesError(f"Hermes /api/sessions returned {response.status_code}")
            return []
        try:
            data = response.json()
        except ValueError:
            if raise_on_error:
                raise
            return []
        items = data.get("sessions") if isinstance(data, dict) else data
        return [s for s in (items or []) if isinstance(s, dict)]

    async def get_session_messages(
        self, session_id: str, *, raise_on_error: bool = False
    ) -> list[dict[str, Any]]:
        if not session_id:
            return []
        try:
            response = await self._client.get(
                f"/api/sessions/{session_id}/messages", timeout=5.0
            )
        except httpx.HTTPError:
            if raise_on_error:
                raise
            return []
        if response.status_code != 200:
            if raise_on_error:
                raise HermesError(
                    f"Hermes /api/sessions/{session_id}/messages returned {response.status_code}"
                )
            return []
        try:
            data = response.json()
        except ValueError:
            if raise_on_error:
                raise
            return []
        items = data.get("messages") if isinstance(data, dict) else data
        return [m for m in (items or []) if isinstance(m, dict)]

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
        response = await self._client.get(f"/v1/responses/{response_id}", timeout=5.0)
        response.raise_for_status()
        return response.json()

    async def close(self) -> None:
        if self._owns_client:
            await self._client.aclose()
