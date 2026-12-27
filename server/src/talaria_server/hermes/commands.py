from __future__ import annotations

import json
import time
from pathlib import Path
from typing import Any

import httpx

from talaria_server.config import Settings

from .client import HermesClient

BASELINE_COMMANDS: list[dict[str, Any]] = [
    {"name": "new", "description": "开启新对话段落（保留长期记忆）", "args": "", "source": "builtin"},
    {"name": "compact", "description": "压缩当前对话上下文", "args": "", "source": "builtin"},
    {"name": "model", "description": "查看或切换模型", "args": "[name]", "source": "builtin"},
    {"name": "status", "description": "查看 Hermes 运行状态", "args": "", "source": "builtin"},
    {"name": "help", "description": "查看全部指令", "args": "", "source": "builtin"},
    {"name": "skills", "description": "列出可用 Skills", "args": "", "source": "builtin"},
    {"name": "memory", "description": "查看或管理长期记忆", "args": "", "source": "builtin"},
]


def _normalize_command(raw: dict[str, Any], source: str) -> dict[str, Any] | None:
    name = raw.get("name") or raw.get("command")
    if not isinstance(name, str) or not name.strip():
        return None
    name = name.strip().lstrip("/")
    if not name:
        return None
    args = raw.get("args", raw.get("arg_hint", ""))
    if isinstance(args, list):
        args = " ".join(str(a) for a in args)
    return {
        "name": name,
        "description": str(raw.get("description") or raw.get("desc") or raw.get("summary") or ""),
        "args": str(args or ""),
        "source": str(raw.get("source") or source),
    }


def _items_from_payload(payload: Any) -> list[dict[str, Any]]:
    if isinstance(payload, dict):
        payload = payload.get("commands") or payload.get("items") or []
    if not isinstance(payload, list):
        return []
    return [item for item in payload if isinstance(item, dict)]


class CommandService:
    def __init__(
        self,
        settings: Settings,
        *,
        hermes_client: Any | None = None,
        bridge_client: httpx.AsyncClient | None = None,
    ) -> None:
        self.settings = settings
        self._registry = []
        self._expires = 0.0
        self._owns_hermes = hermes_client is None and bridge_client is None
        self.hermes_client = hermes_client or HermesClient(settings)
        self._owns_bridge = bridge_client is None and bool(settings.hermes_command_bridge_url)
        self.bridge_client = bridge_client or (
            httpx.AsyncClient(
                base_url=settings.hermes_command_bridge_url.rstrip("/"),
                timeout=httpx.Timeout(settings.hermes_timeout_seconds, connect=10.0),
                trust_env=False,
            )
            if settings.hermes_command_bridge_url
            else None
        )

    async def _remote_commands(self, client_override: Any | None = None) -> list[dict[str, Any]]:
        client = client_override or self.hermes_client
        if hasattr(client, "get_commands"):
            try:
                result = await client.get_commands()
                return [c for c in result if isinstance(c, dict)]
            except Exception:
                return []
        if isinstance(client, httpx.AsyncClient):
            headers = {}
            if client is not self.bridge_client and self.settings.hermes_api_key:
                headers["Authorization"] = f"Bearer {self.settings.hermes_api_key}"
            try:
                response = await client.get("/api/commands", headers=headers, timeout=4.0)
            except httpx.HTTPError:
                return []
            if response.status_code != 200:
                return []
            try:
                return _items_from_payload(response.json())
            except ValueError:
                return []
        return []

    def _file_commands(self) -> list[dict[str, Any]]:
        path: Path | None = self.settings.commands_file
        if not path or not path.exists():
            return []
        try:
            payload = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            return []
        return _items_from_payload(payload)

    async def list_commands(self, hermes_client: Any | None = None) -> list[dict[str, Any]]:
        if time.monotonic() < self._expires:
            return self._registry
        merged: dict[str, dict[str, Any]] = {}
        for raw in BASELINE_COMMANDS:
            item = _normalize_command(raw, "builtin")
            if item:
                merged[item["name"]] = item
        for raw in self._file_commands():
            item = _normalize_command(raw, "file")
            if item:
                item["source"] = str(raw.get("source") or "file")
                merged[item["name"]] = item
        for raw in await self._remote_commands(self.bridge_client or hermes_client):
            item = _normalize_command(raw, "remote")
            if item:
                merged[item["name"]] = item
        self._registry = list(merged.values())
        self._expires = time.monotonic() + 300
        return self._registry

    async def execute(
        self,
        command_text: str,
        *,
        message_id: str | int,
        segment_external_id: str | None = None,
        session_key: str | None = None,
        hermes_client: Any | None = None,
    ) -> dict[str, Any]:
        if self.bridge_client is not None:
            response = await self.bridge_client.post(
                "/api/commands/exec",
                json={
                    "command": command_text,
                    "message_id": str(message_id),
                    "session_key": session_key,
                    "conversation": f"talaria-{segment_external_id}",
                },
            )
            if response.status_code >= 400:
                raise RuntimeError(f"Command bridge HTTP {response.status_code}: {response.text[:200]}")
            data = response.json()
            if isinstance(data, dict):
                if data.get("error") or data.get("success") is False:
                    raise RuntimeError(str(data.get("error") or "指令执行失败"))
                data.setdefault(
                    "reply",
                    (data.get("message") or {}).get("content_md", "")
                    if isinstance(data.get("message"), dict)
                    else "",
                )
                return data
            return {"reply": str(data)}

        raise RuntimeError("当前未配置 Hermes 指令桥，暂不支持该指令")

    async def close(self) -> None:
        if self._owns_hermes and hasattr(self.hermes_client, "close"):
            await self.hermes_client.close()
        if self._owns_bridge and self.bridge_client is not None:
            await self.bridge_client.aclose()
        elif isinstance(self.hermes_client, httpx.AsyncClient):
            await self.hermes_client.aclose()
