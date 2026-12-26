from __future__ import annotations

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

    def _build_input(
        self,
        text: str,
        quote: dict[str, Any] | None,
        attachment_names: list[str] | None,
    ) -> str:
        parts: list[str] = []
        if quote:
            q = quote.get("title") or quote.get("message_id") or quote.get("feed_item_id") or ""
            q_text = quote.get("content_md") or quote.get("summary") or quote.get("text") or ""
            block = f"[引用的上下文: {q}]"
            if q_text:
                block += f"\n{q_text}"
            parts.append(block)
        if attachment_names:
            parts.append("[附件: " + ", ".join(attachment_names) + "]")
        parts.append(text)
        return "\n\n".join(parts)

    async def stream_turn(
        self,
        text: str,
        *,
        segment_external_id: str,
        message_id: str | int,
        quote: dict[str, Any] | None = None,
        attachment_names: list[str] | None = None,
    ) -> AsyncIterator[HermesEvent]:
        payload = {
            "model": self.settings.hermes_model,
            "input": self._build_input(text, quote, attachment_names),
            "stream": True,
            "store": True,
            "conversation": f"talaria-{segment_external_id}",
        }
        headers = {
            "Accept": "text/event-stream",
            "X-Hermes-Session-Key": self.settings.hermes_session_key,
            "Idempotency-Key": str(message_id),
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

    async def stop(self, response_id: str) -> bool:
        if not response_id:
            return False
        try:
            response = await self._client.delete(f"/v1/responses/{response_id}")
            return response.status_code in {200, 202, 204}
        except httpx.HTTPError:
            return False

    async def close(self) -> None:
        if self._owns_client:
            await self._client.aclose()
