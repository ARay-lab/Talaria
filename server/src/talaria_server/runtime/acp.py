"""Lazy Hermes ACP observer. Never retry a submitted RPC or log wire data."""
from __future__ import annotations

import asyncio
import json
import os
import shlex
import shutil
import uuid
from contextlib import suppress
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any, Awaitable, Callable

from ..config import Settings
from ..db import Repository
from . import RuntimeCapabilities

Handler = Callable[[dict, bool], Awaitable[Any]]
POLICY = {
    "acp_mcp_policy_conflict": "MCP 绑定冲突，请等待会话空闲并检查控制权限",
    "acp_mcp_policy_unavailable": "Gateway 不支持会话 MCP 策略，请检查版本",
    "acp_policy_unavailable": "Gateway 的 ACP 会话策略不可用",
}


class ACPError(RuntimeError):
    pass


def discover(command: str | None) -> list[str]:
    try:
        if command:
            args = shlex.split(command)
            if args and (exe := shutil.which(os.path.expanduser(args[0]))):
                return [os.path.abspath(exe), *args[1:]]
            return []
        for directory in ("", "~/.local/bin", "~/.hermes/hermes-agent/venv/bin",
                          "~/.hermes/hermes-agent/.hermes/bin"):
            for name in ("hermes-acp", "hermes"):
                exe = shutil.which(str(Path(directory).expanduser() / name))
                if exe:
                    return [os.path.abspath(exe)] + (["acp"] if name == "hermes" else [])
    except (ValueError, OSError):
        pass
    return []


class StdioRPC:
    """One process generation. Callbacks never write into a replacement process."""

    def __init__(self, process: asyncio.subprocess.Process, handlers: dict[str, Handler]):
        self.process = process
        self.handlers = handlers
        self.pending: dict[int, asyncio.Future] = {}
        self.serial = 0
        self.replaying: set[str] = set()
        self.tasks: set[asyncio.Task] = set()
        self.reader = asyncio.create_task(self._read())

    @property
    def running(self):
        return self.process.returncode is None and not self.reader.done()

    async def _send(self, data):
        if not self.running:
            raise ACPError("ACP connection closed")
        try:
            self.process.stdin.write(json.dumps({"jsonrpc": "2.0", **data}).encode() + b"\n")
            await self.process.stdin.drain()
        except (OSError, ValueError, TypeError, RuntimeError):
            raise ACPError("ACP write failed") from None

    async def request(self, method, params, timeout=30):
        self.serial += 1
        key = self.serial
        future = self.pending[key] = asyncio.get_running_loop().create_future()
        try:
            async with asyncio.timeout(timeout):
                await self._send(dict(id=key, method=method, params=params))
                return await future
        except TimeoutError:
            raise ACPError("ACP request timed out") from None
        finally:
            self.pending.pop(key, None)
            if future.done() and not future.cancelled():
                future.exception()

    async def _dispatch(self, frame, replay):
        handler = self.handlers.get(frame["method"])
        try:
            if handler:
                result = await handler(frame.get("params", {}), replay)
                reply = {"result": result}
            else:
                reply = {"error": {"code": -32601, "message": "Unsupported method"}}
        except Exception:
            reply = {"error": {"code": -32603, "message": "Callback failed"}}
        if "id" in frame:
            with suppress(ACPError):
                await self._send({"id": frame["id"], **reply})

    async def _read(self):
        try:
            while line := await self.process.stdout.readline():
                frame = json.loads(line)
                if frame.get("jsonrpc") != "2.0":
                    break
                if "method" in frame:
                    if not isinstance(frame["method"], str):
                        break
                    sid = (frame.get("params") or {}).get("sessionId")
                    # Capture at receipt, before a load response can clear replay.
                    task = asyncio.create_task(self._dispatch(frame, sid in self.replaying))
                    self.tasks.add(task)
                    task.add_done_callback(self.tasks.discard)
                    continue
                future = self.pending.get(frame.get("id"))
                if not future or future.done():
                    continue
                if "error" in frame:
                    raw = json.dumps(frame["error"])
                    reason = next((f"{k} {v}" for k, v in POLICY.items() if k in raw),
                                  "ACP request rejected")
                    future.set_exception(ACPError(reason))
                elif "result" in frame:
                    future.set_result(frame["result"])
                else:
                    future.set_exception(ACPError("Malformed ACP response"))
        except (OSError, ValueError, TypeError, AttributeError, RecursionError):
            pass
        finally:
            for future in self.pending.values():
                if not future.done():
                    future.set_exception(ACPError("ACP connection lost"))
            for task in self.tasks:
                task.cancel()
            if self.process.returncode is None:
                with suppress(ProcessLookupError):
                    self.process.terminate()

    async def close(self):
        proc = self.process
        if proc.returncode is None:
            with suppress(ProcessLookupError):
                proc.terminate()
            try:
                await asyncio.wait_for(proc.wait(), 3)
            except TimeoutError:
                with suppress(ProcessLookupError):
                    proc.kill()
                await proc.wait()
        self.reader.cancel()
        await asyncio.gather(self.reader, *self.tasks, return_exceptions=True)


@dataclass(frozen=True)
class Session:
    session_id: str
    mcp_degraded: bool


class HermesACPBackend:
    def __init__(self, settings: Settings, repo: Repository):
        self.settings = settings
        self.repo = repo
        self.argv = discover(settings.hermes_acp_command)
        # asyncio debug mode may log argv. Credentials belong only on the wire.
        if any(secret and secret in arg for arg in self.argv
               for secret in (settings.talaria_token, settings.mcp_token)):
            self.argv = []
        self.handlers: dict[str, Handler] = {}
        self.rpc: StdioRPC | None = None
        self.agent_capabilities: dict = {}
        self._initialized = False
        self._lock = asyncio.Lock()
        self._sessions: dict[int, Session] = {}
        self._probe: str | None = None
        self._seen = False
        self.reason = None
        self.mcp_degraded = None

    def observe_tools(self, marker: str):
        if marker and marker == self._probe:
            self._seen = True

    async def capabilities(self):
        return RuntimeCapabilities(dynamic_mcp=True)

    async def diagnostics(self):
        running = bool(self.rpc and self.rpc.running)
        path = self.argv[0] if self.argv else None
        if path and any(t and t in path for t in (self.settings.talaria_token, self.settings.mcp_token)):
            path = "[redacted]"
        lost = self.rpc is not None and not running
        return dict(available=bool(self.argv), executable=path, running=running,
                    initialized=running and bool(self._initialized),
                    capabilities=asdict(await self.capabilities()),
                    load_session=self.agent_capabilities.get("loadSession") is True,
                    mcp_degraded=self.mcp_degraded if running else None,
                    reason="ACP connection lost" if lost else self.reason)

    async def health(self):
        data = await self.diagnostics()
        if data["mcp_degraded"]:
            status = "degraded"
        elif not data["available"] or data["reason"]:
            status = "unavailable"
        else:
            status = "ready" if data["initialized"] else "idle"
        return {**data, "status": status}

    async def _connect(self):
        if self.rpc and self.rpc.running and self._initialized:
            return self.rpc
        await self._shutdown()
        if not self.argv:
            raise ACPError("未找到 Hermes ACP 可执行文件")
        env = {k: v for k, v in os.environ.items() if k not in {"TALARIA_TOKEN", "TALARIA_MCP_TOKEN"}}
        try:
            proc = await asyncio.create_subprocess_exec(
                *self.argv, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.DEVNULL, env=env, cwd=self.settings.acp_cwd,
                limit=16 * 1024 * 1024,
            )
        except (OSError, ValueError):
            raise ACPError("ACP 启动失败，请检查命令和工作目录") from None
        self.rpc = StdioRPC(proc, self.handlers)
        result = await self.rpc.request("initialize", {
            "protocolVersion": 1, "clientCapabilities": {},
            "clientInfo": {"name": "talaria", "version": "0.1.0"},
        })
        if (not isinstance(result, dict) or result.get("protocolVersion") != 1
                or not isinstance(result.get("agentCapabilities"), dict)):
            raise ACPError("Invalid ACP handshake")
        self.agent_capabilities = result["agentCapabilities"]
        self._initialized = True
        return self.rpc

    async def ensure_session(self, segment_id: int, *, cwd=None, mcp_servers=None, rebind=False):
        async with self._lock:
            binding = await self.repo.segment_binding(segment_id)
            if binding["runtime_backend"] != "acp":
                raise ACPError("当前段未绑定 ACP")
            current = self._sessions.get(segment_id)
            try:
                rpc = await self._connect()
                if current and segment_id in self._sessions:
                    if not rebind and not current.mcp_degraded:
                        return current
                    await self._detach(current.session_id)
                return await self._attach(rpc, binding, cwd, mcp_servers)
            except (ACPError, asyncio.CancelledError) as exc:
                self.reason = str(exc) if isinstance(exc, ACPError) else "ACP cancelled"
                await self._shutdown()
                raise
            finally:
                self._probe = None

    async def _attach(self, rpc, binding, cwd, mcp_servers):
        cfg = self.settings
        sid = binding["upstream_session_id"]
        if sid and not self.agent_capabilities.get("loadSession"):
            raise ACPError("ACP 不支持恢复会话")
        # A fresh header also changes Hermes' manifest fingerprint on rebind.
        self._probe = uuid.uuid4().hex
        self._seen = False
        server = dict(type="http", name="talaria", url=cfg.mcp_internal_url, headers=[
            dict(name="Authorization", value=f"Bearer {cfg.mcp_token or cfg.talaria_token}"),
            dict(name="X-Talaria-Probe", value=self._probe),
        ])
        params = dict(cwd=str(Path(cwd or cfg.acp_cwd).resolve()),
                      mcpServers=[server, *(mcp_servers or [])])
        if sid:
            rpc.replaying.add(sid)
            try:
                await rpc.request("session/load", dict(params, sessionId=sid))
            finally:
                rpc.replaying.discard(sid)
        else:
            result = await rpc.request("session/new", params)
            sid = result.get("sessionId") if isinstance(result, dict) else None
            if (not isinstance(sid, str) or not sid
                    or any(t and t in sid for t in (cfg.talaria_token, cfg.mcp_token))):
                raise ACPError("Invalid ACP session ID")
            await self.repo.bind_acp_session(binding["segment_id"], sid)
        if not rpc.running:
            raise ACPError("ACP connection lost")
        self.mcp_degraded = not self._seen
        self.reason = "未观测到本次 MCP 工具发现，请检查地址、鉴权后重新绑定" if not self._seen else None
        session = Session(sid, self.mcp_degraded)
        self._sessions[binding["segment_id"]] = session
        return session

    async def _detach(self, session_id):
        if self.rpc and self.rpc.running:
            await self.rpc.request("session/close", {"sessionId": session_id}, timeout=5)
        self._sessions = {k: v for k, v in self._sessions.items() if v.session_id != session_id}
        if not self._sessions:
            self.mcp_degraded = None
            self.reason = None

    async def close_session(self, session_id):
        async with self._lock:
            try:
                await self._detach(session_id)
            except ACPError as exc:
                self.reason = str(exc)
                await self._shutdown()
                raise

    async def _shutdown(self):
        self._initialized = False
        self.agent_capabilities = {}
        self._sessions.clear()
        self.mcp_degraded = None
        if self.rpc:
            await self.rpc.close()
            self.rpc = None

    async def close(self):
        async with self._lock:
            await self._shutdown()
