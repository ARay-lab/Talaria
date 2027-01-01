"""Lazy Hermes ACP observer. Never retry a submitted RPC or log wire data."""
from __future__ import annotations

import asyncio
import json
import os
import re
import shlex
import shutil
import uuid
from contextlib import nullcontext, suppress
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any, Awaitable, Callable

from ..config import Settings
from ..db import Repository
from . import RuntimeCapabilities
from .acp_events import FRAME_LIMIT, events, prompt_blocks
from .acp_permissions import Permission, preview
from ..hermes import HermesError, HermesApprovalConflict, HermesEvent, HermesStreamInterrupted


Handler = Callable[[dict, bool], Awaitable[Any]]
POLICY = {
    "acp_mcp_policy_conflict": "MCP 绑定冲突，请等待会话空闲并检查控制权限",
    "acp_mcp_policy_unavailable": "Gateway 不支持会话 MCP 策略，请检查版本",
    "acp_policy_unavailable": "Gateway 的 ACP 会话策略不可用",
}


class ACPError(HermesError):
    pass


class ACPUnconfirmed(ACPError):
    """Observation was lost after a possible submission."""


class ACPRejected(ACPError):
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

    def __init__(
        self,
        process: asyncio.subprocess.Process,
        handlers: dict[str, Handler],
        *,
        on_disconnect: Callable[[], None] | None = None,
    ):
        self.process = process
        self.connection_generation = uuid.uuid4().hex
        self.handlers = handlers
        self._on_disconnect = on_disconnect
        self._closing = False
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

    async def request(self, method, params, timeout: float | None = 30):
        self.serial += 1
        key = self.serial
        future = self.pending[key] = asyncio.get_running_loop().create_future()
        try:
            async with asyncio.timeout(timeout) if timeout is not None else nullcontext():
                await self._send(dict(id=key, method=method, params=params))
                return await future
        except TimeoutError:
            raise ACPError("ACP request timed out") from None
        finally:
            self.pending.pop(key, None)
            if future.done() and not future.cancelled():
                future.exception()

    async def _dispatch(self, frame, replay):
        card = None
        handler = self.handlers.get(frame["method"])
        try:
            if handler:
                result = await handler(frame.get("params", {}), replay)
                if isinstance(result, Permission):
                    card = result
                    try:
                        decision = await card.answer
                    except asyncio.CancelledError:
                        card.sent.set()
                        raise
                    outcome = (dict(outcome="selected", optionId=decision)
                               if decision else dict(outcome="cancelled"))
                    result = {"outcome": outcome}
                reply = {"result": result}
            else:
                reply = {"error": {"code": -32601, "message": "Unsupported method"}}
        except Exception:
            reply = {"error": {"code": -32603, "message": "Callback failed"}}
        if "id" in frame:
            try:
                async with asyncio.timeout(5):
                    await self._send({"id": frame["id"], **reply})
                if card:
                    card.delivered = True
            except (TimeoutError, ACPError):
                pass
            finally:
                if card:
                    card.sent.set()

    async def _read(self):
        try:
            while line := await self.process.stdout.readline():
                frame = json.loads(line)
                if frame.get("jsonrpc") != "2.0":
                    break
                if "method" in frame:
                    if not isinstance(frame["method"], str):
                        break
                    if frame["method"] == "session/request_permission" and "id" not in frame:
                        continue
                    sid = (frame.get("params") or {}).get("sessionId")
                    # Queue chunks in wire order, including the last chunk before EOF.
                    # Permission requests wait independently so the reader can progress.
                    if frame["method"] == "session/update" and "id" not in frame:
                        await self._dispatch(frame, sid in self.replaying)
                        continue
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
                    if "outcome_unknown" in raw:
                        future.set_exception(ACPUnconfirmed("ACP 执行结果未确认"))
                    else:
                        future.set_exception(ACPRejected(reason))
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
            if not self._closing and self._on_disconnect is not None:
                with suppress(Exception):
                    self._on_disconnect()

    async def close(self):
        self._closing = True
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
    marker: str = field(default="", repr=False)
    generation: str = field(default_factory=lambda: uuid.uuid4().hex)


class HermesACPBackend:
    def __init__(self, settings: Settings, repo: Repository):
        self.settings = settings
        self.repo = repo
        self.argv = discover(settings.hermes_acp_command)
        # asyncio debug mode may log argv. Credentials belong only on the wire.
        if any(secret and secret in arg for arg in self.argv
               for secret in (settings.talaria_token, settings.mcp_token)):
            self.argv = []
        self.handlers: dict[str, Handler] = {
            "session/update": self._update,
            "session/request_permission": self._permission,
        }
        self.streams: dict[str, tuple[asyncio.Queue[HermesEvent], str | None]] = {}
        self.options = {}
        self.models: dict[str, str] = {}
        self.commands: dict[str, dict[str, str]] = {}
        self.commands_updated = asyncio.Event()
        self.cards: dict[str, tuple[str, Permission]] = {}
        self.rpc: StdioRPC | None = None
        self.agent_capabilities: dict = {}
        self._initialized = False
        self._lock = asyncio.Lock()
        self._sessions: dict[int | None, Session] = {}
        self._probe: str | None = None
        self._workers: set[HermesACPBackend] = set()
        self._seen = False
        self.reason = None
        self.mcp_degraded = None
        self.on_disconnect: Callable[[], None] | None = None

    def _notify_disconnect(self) -> None:
        if self.on_disconnect is not None:
            with suppress(Exception):
                self.on_disconnect()

    def is_session_ready(self, segment_id: int) -> bool:
        current = self._sessions.get(segment_id)
        return bool(
            current
            and not current.mcp_degraded
            and self.rpc
            and self.rpc.running
            and self._initialized
        )

    def observe_tools(self, marker: str):
        for worker in self._workers:
            worker.observe_tools(marker)
        if marker and marker == self._probe:
            self._seen = True

    def matches_chat_session(self, session_id: str | None, marker: str) -> bool:
        return bool(marker) and any(
            s.session_id == session_id and not s.mcp_degraded and s.marker == marker
            for s in self._sessions.values()
        )

    async def capabilities(self):
        return RuntimeCapabilities(dynamic_mcp=True, interactive_approvals=True, isolated_oneshot=True)

    async def diagnostics(self):
        running = bool(self.rpc and self.rpc.running)
        path = self.argv[0] if self.argv else None
        if path and any(t and t in path for t in (self.settings.talaria_token, self.settings.mcp_token, self.settings.runtime_token)):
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
        return {**data, "status": status, "reachable": status in {"idle", "ready"}}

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
                limit=FRAME_LIMIT,
            )
        except (OSError, ValueError):
            raise ACPError("ACP 启动失败，请检查命令和工作目录") from None
        self.rpc = StdioRPC(proc, self.handlers, on_disconnect=self._notify_disconnect)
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
            if current and current.session_id in self.streams and rebind:
                raise ACPError("ACP 回合进行中，无法重新绑定")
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
            dict(name="Authorization", value=f"Bearer {cfg.runtime_token}"),
            dict(name="X-Talaria-Probe", value=self._probe),
        ])
        params = dict(cwd=str(Path(cwd or cfg.acp_cwd).resolve()),
                      mcpServers=[server, *(mcp_servers or [])])
        if sid:
            rpc.replaying.add(sid)
            try:
                result = await rpc.request("session/load", dict(params, sessionId=sid))
            finally:
                rpc.replaying.discard(sid)
        else:
            result = await rpc.request("session/new", params)
            sid = result.get("sessionId") if isinstance(result, dict) else None
            if (not isinstance(sid, str) or not sid
                    or any(t and t in sid for t in (cfg.talaria_token, cfg.mcp_token, cfg.runtime_token))):
                raise ACPError("Invalid ACP session ID")
            if binding["segment_id"] is not None:
                await self.repo.bind_acp_session(binding["segment_id"], sid)
        if not rpc.running:
            raise ACPError("ACP connection lost")
        if isinstance(result, dict):
            mode = (result.get("modes") or {}).get("currentModeId")
            if mode and mode not in {"default", "ask"}:
                raise ACPError("ACP 文件编辑策略必须为 ask，请检查会话配置")
            model = (result.get("models") or {}).get("currentModelId")
            if model:
                self.models[sid] = self.clean(model)
            self.remember_options(sid, result)
        self.mcp_degraded = not self._seen
        self.reason = "未观测到本次 MCP 工具发现，请检查地址、鉴权后重新绑定" if not self._seen else None
        session = Session(sid, self.mcp_degraded, self._probe)
        self._sessions[binding["segment_id"]] = session
        return session

    async def _detach(self, session_id):
        if self.rpc and self.rpc.running:
            await self.rpc.request("session/close", {"sessionId": session_id}, timeout=5)
        self.options.pop(session_id, None)
        self.models.pop(session_id, None)
        self.commands.pop(session_id, None)
        self.commands_updated.clear()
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
        self.options.clear()
        self.models.clear()
        self.commands.clear()
        self.commands_updated.clear()
        self._sessions.clear()
        self.mcp_degraded = None
        if self.rpc:
            await self.rpc.close()
            self.rpc = None

    async def close(self):
        async with self._lock:
            await self._shutdown()

    def clean(self, value):
        text = str(value)
        for secret in (self.settings.talaria_token, self.settings.mcp_token, self.settings.runtime_token):
            if secret:
                text = text.replace(secret, "[redacted]")
        text = re.sub(r"(?i)\b(bearer|basic)\s+[^\s'\"]+", r"\1 [redacted]", text)
        return re.sub(r"(?i)((?:\b[\w-]*token|api[_-]?key|password|secret)[\"']?\s*[:=]\s*[\"']?)[^\s,\"']+",
                      r"\1[redacted]", text)

    def remember_options(self, sid, result):
        if not isinstance(result, dict) or not isinstance(result.get("configOptions"), list):
            return {}
        options = {}
        for row in result["configOptions"]:
            if not isinstance(row, dict) or row.get("id") not in ("model", "reasoning_effort"):
                continue
            current = row.get("currentValue")
            if not isinstance(current, str) or self.clean(current) != current:
                continue
            choices = []
            items = row.get("options")
            for item in items if isinstance(items, list) else []:
                value = item.get("value") if isinstance(item, dict) else None
                if isinstance(value, str) and 0 < len(value) <= 512 and self.clean(value) == value:
                    choices.append(value)
            options[row["id"]] = dict(current=current, choices=choices)
            if row["id"] == "model":
                self.models[sid] = current
        self.options[sid] = options
        return options

    async def _update(self, params, replay):
        sid = params.get("sessionId")
        update = params.get("update") or {}
        if update.get("sessionUpdate") == "config_option_update" and not replay:
            self.remember_options(sid, update)
        elif update.get("sessionUpdate") == "available_commands_update":
            self.commands[sid] = {
                c["name"].lstrip("/"): self.clean(c.get("description", ""))
                for c in update.get("availableCommands", [])
            }
            self.commands_updated.set()
        elif not replay and sid in self.streams:
            queue, stream_id = self.streams[sid]
            for event in events(update):
                if event.kind == "tool_completed":
                    for key, (owner, card) in list(self.cards.items()):
                        if owner == stream_id and event.tool_call_id and card.tool_id == event.tool_call_id:
                            self.dismiss(key)
                            queue.put_nowait(HermesEvent("approval_resolved", approval={
                                "request_id": key, "reason": "upstream_closed",
                            }))
                if event.kind.startswith("tool_"):
                    for attr in ("tool_name", "arguments", "output", "error"):
                        if value := getattr(event, attr):
                            setattr(event, attr, self.clean(value))
                queue.put_nowait(event)

    async def _permission(self, params, replay):
        sid = params.get("sessionId")
        stream = self.streams.get(sid)
        if not replay and stream and stream[1] and self.rpc.running:
            queue, run_id = stream
            data = preview(params, self.clean)
            if data["allowed_decisions"]:
                key = f"acp-{self.rpc.connection_generation}-{uuid.uuid4().hex}"
                card = Permission(data["allowed_decisions"], (params.get("toolCall") or {}).get("toolCallId"))
                self.cards[key] = (run_id, card)
                if data["approval_kind"] == "clarify":
                    # The current mobile dock renders only the three approval buttons.
                    # Keep real choice IDs and provide copyable, card-scoped commands.
                    commands = "\n".join(f"/answer {key[-12:]} {option}" for option in card.options)
                    data["command"] += "\n复制对应指令回答：\n" + commands
                data.update(request_id=key, run_id=run_id)
                queue.put_nowait(HermesEvent("approval_required", approval=data))
                return card
        return {"outcome": {"outcome": "cancelled"}}

    def dismiss(self, key):
        entry = self.cards.pop(key, None)
        if entry and not entry[1].answer.done():
            entry[1].answer.set_result(None)

    async def submit_approval(self, run_id, *, decision, request_id):
        entry = self.cards.get(request_id)
        if (not entry or entry[0] != run_id or entry[1].answer.done()
                or not self.rpc or not self.rpc.running
                or not request_id.startswith(f"acp-{self.rpc.connection_generation}-")):
            raise HermesApprovalConflict("审批已失效")
        card = entry[1]
        if decision not in card.options:
            raise ValueError("当前请求不支持该选项")
        card.answer.set_result(decision)
        await card.sent.wait()
        if not card.delivered:
            self.dismiss(request_id)
            raise ACPError("ACP 审批发送失败，结果未确认")

    async def cancel_turn(self, session_id):
        if not self.rpc or not self.rpc.running or session_id not in self.streams:
            raise ACPUnconfirmed("ACP 连接已断开，停止结果未确认")
        try:
            async with asyncio.timeout(3):
                await self.rpc._send(dict(method="session/cancel", params={"sessionId": session_id}))
        except (TimeoutError, ACPError):
            raise ACPUnconfirmed("ACP 停止结果未确认") from None

    async def stream_turn(self, session_id, text, *, quote=None, attachments=None,
                          proactive_context=None, goal_index=None, command=False, interactive=True):
        blocks = ([dict(type="text", text=text)] if command else
                  await asyncio.to_thread(prompt_blocks, self.settings, text, quote,
                                          proactive_context, goal_index, attachments or []))
        rpc = self.rpc
        if not rpc or not rpc.running or session_id in self.streams:
            raise ACPError("ACP 连接不可用或会话忙")
        if not any(s.session_id == session_id and not s.mcp_degraded for s in self._sessions.values()):
            raise ACPError("ACP 会话未挂载 MCP")
        if (any(block["type"] == "image" for block in blocks)
                and self.agent_capabilities.get("promptCapabilities", {}).get("image") is False):
            raise ValueError("当前 ACP 后端不支持图片，未发送本轮请求")
        params = dict(sessionId=session_id, prompt=blocks)
        if len(json.dumps(params)) + 128 > FRAME_LIMIT:
            raise ValueError("输入及附件编码后超过 ACP 帧大小限制")
        queue = asyncio.Queue()
        run_id = None if command or not interactive else "acp-" + uuid.uuid4().hex
        # Let the consumer persist the local correlation ID before any wire submission.
        yield HermesEvent("started", response_id=run_id)
        if self.rpc is not rpc or not rpc.running or session_id in self.streams:
            raise ACPError("ACP 连接已更换，未发送请求")
        self.streams[session_id] = (queue, run_id)

        async def prompt():
            try:
                result = await rpc.request("session/prompt", params, timeout=None)
                reason = result.get("stopReason") if isinstance(result, dict) else None
                if reason == "end_turn":
                    terminal = HermesEvent("completed")
                elif reason == "cancelled":
                    terminal = HermesEvent("cancelled")
                elif reason:
                    terminal = HermesEvent("failed", error="ACP 未正常完成回复")
                else:
                    terminal = HermesEvent("outcome_unknown")
            except ACPRejected:
                terminal = HermesEvent("failed", error="ACP 拒绝请求")
            except ACPError:
                terminal = HermesEvent("outcome_unknown")
            queue.put_nowait(terminal)
            return terminal.kind

        # Main chat stays attached until a terminal RPC, disconnect or explicit stop.
        task = asyncio.create_task(prompt())
        confirmed = False
        try:
            while True:
                event = await queue.get()
                if event.kind in ("completed", "cancelled", "failed", "outcome_unknown"):
                    confirmed = event.kind != "outcome_unknown"
                    break
                yield event
        except (asyncio.CancelledError, GeneratorExit):
            if not task.done():
                await self.cancel_turn(session_id)
            elif not task.cancelled() and task.result() == "outcome_unknown":
                raise ACPUnconfirmed("ACP 执行结果未确认") from None
            raise
        finally:
            if not task.done():
                task.cancel()
            self.streams.pop(session_id, None)
            for key, (owner, _) in list(self.cards.items()):
                if owner == run_id:
                    self.dismiss(key)
            await asyncio.gather(task, return_exceptions=True)
            # Late chunks cannot be attributed to the next turn on this observer.
            if not confirmed:
                disconnected = False
                async with self._lock:
                    if self.rpc is rpc:
                        await self._shutdown()
                        disconnected = True
                if disconnected:
                    self._notify_disconnect()
        yield event

    async def wakeup_turn(self, prompt, *, conversation, instructions=None):
        return await self._oneshot(prompt, instructions)

    async def feed_generation_turn(self, prompt, *, conversation, instructions=None):
        return await self._oneshot(prompt, instructions)

    async def _oneshot(self, prompt, instructions):
        # A job must never attach to, cancel or drain the main chat observer.
        worker = HermesACPBackend(self.settings, self.repo)
        worker.argv = self.argv
        self._workers.add(worker)
        try:
            rpc = await worker._connect()
            session = await worker._attach(
                rpc, dict(segment_id=None, upstream_session_id=None), None, None
            )
            sid = session.session_id
            if session.mcp_degraded:
                raise ACPError(worker.reason)
            chunks = []
            text = f"{instructions}\n\n{prompt}" if instructions else prompt
            async for event in worker.stream_turn(sid, text, interactive=False):
                if event.kind == "delta":
                    chunks.append(event.text)
                elif event.kind == "outcome_unknown":
                    raise HermesStreamInterrupted("ACP 后台任务结果未确认")
                elif event.kind in {"failed", "cancelled"}:
                    raise ACPError(event.error or "后台任务已停止")
            return "".join(chunks)
        finally:
            self._workers.discard(worker)
            try:
                for session in list(worker._sessions.values()):
                    with suppress(ACPError):
                        await worker.close_session(session.session_id)
            finally:
                await worker.close()
