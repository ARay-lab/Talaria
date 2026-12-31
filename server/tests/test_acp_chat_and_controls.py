import asyncio
import base64
import json
from unittest.mock import AsyncMock

import pytest

from talaria_server.channel_skill import CHAT_CORE, SKILL_VERSION
from talaria_server.runtime.acp_events import prompt_blocks
from talaria_server.turns import Conflict

PNG = b"\x89PNG\r\n\x1a\n" + b"payload" * 30
CARD = '```openui\nroot = Card([Title("状态"), Metric("CPU", "38%", "正常")])\n```'


class Observer:
    """Loopback stdio, including server-initiated JSON-RPC requests."""
    def __init__(self, services):
        self.services = services
        self.stdin = self
        self.stdout = asyncio.StreamReader()
        self.returncode = None
        self.prompts = []
        self.answers = []
        self.cancelled = asyncio.Event()
        self.closed = []
        self.mode = "chat"
        self.reply = "hello"
        self.sid = "session"

    def send(self, **frame):
        self.stdout.feed_data(json.dumps(dict(jsonrpc="2.0", **frame)).encode() + b"\n")

    def update(self, kind, **data):
        self.send(method="session/update", params=dict(
            sessionId=self.sid, update=dict(sessionUpdate=kind, **data)))

    def chunk(self, text, kind="agent_message_chunk"):
        self.update(kind, content=dict(type="text", text=text))

    def permission(self, tool, *ids):
        options = [dict(optionId=i, name=i, kind="allow_always" if i.startswith("allow_")
                        else "reject_once") for i in ids]
        self.send(id=42, method="session/request_permission",
                  params=dict(sessionId=self.sid, toolCall=tool, options=options))

    def finish(self, reason="end_turn"):
        self.send(id=self.pending, result=dict(stopReason=reason))

    def write(self, line):
        frame = json.loads(line)
        method = frame.get("method")
        if not method:
            self.answers.append(frame["result"]["outcome"])
            return
        params = frame["params"]
        result = {}
        if method == "initialize":
            result = dict(protocolVersion=1, agentCapabilities=dict(loadSession=True))
        elif method in {"session/new", "session/load"}:
            marker = params["mcpServers"][0]["headers"][1]["value"]
            self.services.acp_runtime.observe_tools(marker)
            if method == "session/load":
                self.chunk("replayed MEDIA:/tmp/secret")
                self.permission(dict(kind="execute"), "allow_once")
            result = dict(sessionId=self.sid)
        elif method == "session/close":
            self.closed.append(params["sessionId"])
        elif method == "session/cancel":
            self.cancelled.set()
            return
        elif method == "session/prompt":
            self.pending = frame["id"]
            self.prompts.append(params["prompt"])
            if self.mode == "hang":
                return
            if self.mode == "crash":
                self.terminate()
                return
            self.chunk("thinking", "agent_thought_chunk")
            self.update("tool_call", toolCallId="1", title="read", rawInput={"path": "x"})
            self.update("tool_call_update", toolCallId="1", status="failed", rawOutput="missing")
            self.chunk(self.reply)
            self.finish()
            return
        else:
            pytest.fail(method)
        self.send(id=frame["id"], result=result)
        if method in {"session/new", "session/load"}:
            self.update("available_commands_update", availableCommands=[
                dict(name=n, description="native") for n in ["compress", "model", "reset", "retry"]])

    async def drain(self):
        pass

    def terminate(self):
        self.returncode = 1
        self.stdout.feed_eof()

    async def wait(self):
        return self.returncode


@pytest.fixture
async def acp(app, monkeypatch):
    services = app.state.services
    services.settings.hermes_transport = "acp"
    services.acp_runtime.argv = ["fake"]
    stub = Observer(services)
    monkeypatch.setattr(asyncio, "create_subprocess_exec", AsyncMock(return_value=stub))
    stub.segment = (await services.execute_command("/new"))["segment_id"]
    return stub


async def start(stub, **kwargs):
    chat = stub.services.chat
    n = len(stub.prompts)
    tid = (await chat.submit("user", **kwargs))["turn_id"]
    turn = chat._active[tid]
    async with asyncio.timeout(2):
        while len(stub.prompts) == n and not turn.task.done():
            await asyncio.sleep(.001)
    return turn


async def done(stub, turn):
    await asyncio.wait_for(turn.task, 3)
    return await stub.services.chat.status(turn.id)


async def test_chat(acp, settings, tmp_path):
    settings.media_roots = [tmp_path]
    path = tmp_path / "sample.png"
    path.write_bytes(PNG)
    acp.reply = f"hello\n{CARD}\nMEDIA:{path}"
    turn = await start(acp, quote_ref={"text": "quoted"})
    result = (await done(acp, turn))["result"]
    assert "Card" in result["openui_dsl"] and result["attachments"][0]["filename"] == path.name
    assert "MEDIA:" not in result["content_md"]
    assert "quoted" in acp.prompts[0][0]["text"]
    types = [f["type"] for f in turn.frames]
    assert types[-4:] == ["tool.progress", "tool.progress", "message.delta", "message.completed"]
    assert "message.reasoning" in types
    tool, = result["tool_trace"]
    assert tool["status"] == "error" and tool["output"] == "missing" and "path" in tool["arguments"]
    await done(acp, await start(acp))
    assert len(acp.prompts) == 2
    assert all(p[0]["text"].startswith(f"Talaria v{SKILL_VERSION}\n{CHAT_CORE}") for p in acp.prompts)


async def test_replay(acp, monkeypatch):
    s = acp.services
    await s.repo.bind_acp_session(acp.segment, acp.sid)
    await s.repo.add_message(acp.segment, "assistant", "pending", source_type="proactive")
    extract = AsyncMock()
    monkeypatch.setattr(s, "extract_inline_media", extract)
    before = await s.repo.db.fetchall("SELECT * FROM messages")
    await s.acp_runtime.ensure_session(acp.segment)
    assert before == await s.repo.db.fetchall("SELECT * FROM messages")
    assert acp.answers == [{"outcome": "cancelled"}]
    assert not s.acp_runtime.cards
    extract.assert_not_called()


async def test_attachments(acp, settings, tmp_path):
    root = settings.attachments_dir
    root.mkdir(exist_ok=True)
    image = root / "a.png"
    image.write_bytes(PNG)
    item = dict(filename=image.name, path=str(image), mime_type="image/png")
    note = root / "note.txt"
    note.write_text("sample text")
    doc = dict(filename=note.name, path=str(note), mime_type="text/plain")
    await done(acp, await start(acp, attachments=[item, doc]))
    _, block, text = acp.prompts[0]
    assert block == dict(type="image", data=base64.b64encode(PNG).decode(), mimeType="image/png")
    assert "sample text" in text["text"] and str(note) in text["text"]

    def encode(items):
        return prompt_blocks(settings, "", None, None, None, items)

    with pytest.raises(ValueError, match="10"):
        encode([item] * 11)
    image.write_bytes(b"fake")
    with pytest.raises(ValueError, match="签名"):
        encode([item])
    outside = tmp_path / "secret"
    outside.write_bytes(PNG)
    image.unlink()
    image.symlink_to(outside)
    with pytest.raises(ValueError, match="路径"):
        encode([item])
    settings.max_attachment_bytes = 1
    with pytest.raises(ValueError, match="过大"):
        encode([doc])


async def test_cancel(acp):
    acp.mode = "hang"
    turn = await start(acp)
    assert await acp.services.chat.stop_active(turn.id)
    assert (await done(acp, turn))["status"] == "cancelled"
    assert acp.cancelled.is_set()


@pytest.mark.parametrize("mode", ["crash", "hang"])
async def test_unknown(acp, mode, monkeypatch):
    monkeypatch.setattr("talaria_server.runtime.acp.CANCEL_GRACE_SECONDS", .05)
    acp.mode = mode
    s = acp.services
    s.settings.hermes_timeout_seconds = .08
    await s.repo.add_message(acp.segment, "assistant", "pending", source_type="proactive")
    monkeypatch.setattr(s, "goal_index_for_segment", AsyncMock(return_value=("goals", "sig")))
    monkeypatch.setattr(s, "mark_goal_index_injected", AsyncMock())
    monkeypatch.setattr(s.hermes, "get_response", AsyncMock())
    turn = await start(acp)
    status = await done(acp, turn)
    assert status["outcome"] == "outcome_unknown" and status["status"] == "failed"
    if mode == "hang":
        assert acp.cancelled.is_set() and s.acp_runtime.rpc is None and acp.returncode is not None
    assert "未确认" in status["result"]["content_md"]
    await s.chat.recover_pending()
    assert len(acp.prompts) == 1 and "goals" in acp.prompts[0][0]["text"]
    assert await s.repo.list_unconsumed_proactive_messages(acp.segment, before_message_id=turn.id)
    s.mark_goal_index_injected.assert_not_called()
    s.hermes.get_response.assert_not_called()


@pytest.mark.parametrize("kind,decision", [
    ("command", "allow_session"), ("command", "deny"), ("edit", "allow_once"),
    ("clarify", "choice-1"), ("command", "disconnect"),
])
async def test_permissions(acp, client, auth_headers, kind, decision):
    acp.mode = "hang"
    turn = await start(acp)
    if kind == "clarify":
        acp.permission(dict(rawInput={"question": "Which?"}), "choice-0", "choice-1", "skip")
    elif kind == "edit":
        acp.permission(dict(kind="edit", content=[dict(type="diff", newText="new line")]),
                       "allow_once", "deny")
    else:
        acp.permission(dict(kind="execute", rawInput={"command": "run test-token hermes-key"}),
                       "allow_session", "allow_always", "deny")
    async with asyncio.timeout(2):
        while not turn.pending_approval:
            await asyncio.sleep(.001)
    card = turn.pending_approval
    assert card["approval_kind"] == kind
    assert "allow_always" not in card["allowed_decisions"]
    assert "test-token" not in str(card) and "hermes-key" not in str(card)
    assert card["request_id"] != "42"
    url = f"/api/v1/turns/{turn.id}/approval"
    data = dict(request_id=card["request_id"], decision=decision)
    if decision == "disconnect":
        acp.terminate()
        data["decision"] = "deny"
    else:
        assert decision in card["allowed_decisions"]
        response = await client.post(url, headers=auth_headers, json=data)
        assert response.status_code == 200, response.text
        assert acp.answers == [dict(outcome="selected", optionId=decision)]
        acp.finish()
    status = await done(acp, turn)
    assert not status["pending_approval"]
    assert (await client.post(url, headers=auth_headers, json=data)).status_code == 409


async def test_commands(acp):
    s = acp.services
    await s.acp_runtime.ensure_session(acp.segment)
    status = (await s.execute_command("/status"))["message"]["content_md"]
    assert "acp" in status and "MCP" in status
    help_text = (await s.execute_command("/help"))["message"]["content_md"]
    assert "/compact" in help_text and "/model" in help_text and "/reset" not in help_text
    acp.reply = "Nothing to compress"
    result = await s.execute_command("/compact")
    assert result["message"]["source_type"] == "command" and "divider" not in result
    assert result["message"]["content_md"] == acp.reply
    with pytest.raises(Conflict, match="/help"):
        await s.execute_command("/unknown")
    with pytest.raises(Conflict, match="/help"):
        await s.chat.submit("/unknown")
    with pytest.raises(Conflict, match="/retry"):
        await s.execute_command("/retry")
    assert (await s.execute_command("/new"))["segment_id"] != acp.segment
    assert acp.closed == [acp.sid]
    assert acp.prompts == [[dict(type="text", text="/compress")]]


async def test_frame_budget_and_ambiguous_text(settings, monkeypatch):
    from talaria_server.runtime import acp_events

    settings.attachments_dir.mkdir(exist_ok=True)
    path = settings.attachments_dir / "file"
    path.write_bytes(PNG)
    item = dict(filename="file", path=path, mime_type="image/png")
    monkeypatch.setattr(acp_events, "FRAME_LIMIT", len(base64.b64encode(PNG)) + 1)
    with pytest.raises(ValueError, match="帧"):
        prompt_blocks(settings, "", None, None, None, [item, item])
    item["mime_type"] = "text/plain"
    for raw in ("½,200".encode(), b"x" * 65537):
        path.write_bytes(raw)
        blocks = prompt_blocks(settings, "", None, None, None, [item])
        assert str(path) in blocks[1]["text"] and raw.decode() not in blocks[1]["text"]


async def test_restart_expires_old_permission(acp, client, auth_headers):
    s = acp.services
    msg = await s.repo.add_message(acp.segment, "user", "pending")
    tid = msg["id"]
    async with s.repo.db.transaction() as conn:
        await conn.execute("INSERT INTO turns(turn_id, request_id, status) VALUES(?, 'old', 'running')",
                           (tid,))
        await conn.execute(
            "INSERT INTO turn_approvals(turn_id, run_id, request_id, created_at, acp_options_json) "
            "VALUES(?, 'acp-old', 'old-card', '2026-01-01', '{}')", (tid,))
    await s.chat.recover_pending()
    status = await s.chat.status(tid)
    assert status["outcome"] == "outcome_unknown" and status["result_id"]
    assert status["approvals"][0]["status"] in ("expired", "cancelled")
    response = await client.post(f"/api/v1/turns/{tid}/approval", headers=auth_headers,
                                 json=dict(request_id="old-card", decision="allow_once"))
    assert response.status_code == 409 and not acp.prompts


async def test_approval_delivery_failure(acp, client, auth_headers, monkeypatch):
    acp.mode = "hang"
    turn = await start(acp)
    acp.permission(dict(kind="execute", title="Bearer abcdef", toolCallId="perm-check-1"),
                   "allow_once", "deny")
    async with asyncio.timeout(2):
        while not turn.pending_approval:
            await asyncio.sleep(.001)
    card = turn.pending_approval
    assert "abcdef" not in str(card)
    url = f"/api/v1/turns/{turn.id}/approval"
    data = dict(request_id=card["request_id"], decision="allow_session")
    assert (await client.post(url, headers=auth_headers, json=data)).status_code == 422
    assert not acp.answers
    monkeypatch.setattr(acp, "drain", AsyncMock(side_effect=BrokenPipeError("test-token")))
    data["decision"] = "allow_once"
    failed = await client.post(url, headers=auth_headers, json=data)
    assert failed.status_code == 502 and "test-token" not in failed.text
    assert (await client.post(url, headers=auth_headers, json=data)).status_code == 409
    acp.terminate()
    assert (await done(acp, turn))["outcome"] == "outcome_unknown"


@pytest.mark.parametrize("reason,state", [("cancelled", "cancelled"), ("max_tokens", "failed")])
async def test_stop_reasons(acp, reason, state):
    acp.mode = "hang"
    turn = await start(acp)
    acp.finish(reason)
    result = await done(acp, turn)
    assert result["status"] == state and "outcome" not in result


async def test_replayed_updates_ignored_even_with_active_stream(acp):
    acp.mode = "hang"
    turn = await start(acp)
    runtime = acp.services.acp_runtime
    await runtime.handlers["session/update"](dict(sessionId=acp.sid, update=dict(
        sessionUpdate="agent_message_chunk", content=dict(type="text", text="stale"))), True)
    acp.chunk("live")
    acp.finish()
    assert (await done(acp, turn))["result"]["content_md"] == "live"


async def test_mobile_clarify_command(acp):
    from talaria_server.hermes import HermesError

    acp.mode = "hang"
    turn = await start(acp)
    acp.permission(dict(rawInput={"question": "Which?"}), "choice-0", "choice-1", "skip")
    async with asyncio.timeout(2):
        while not turn.pending_approval:
            await asyncio.sleep(.001)
    card = turn.pending_approval
    command = next(line for line in card["command"].splitlines() if line.endswith(" choice-1"))
    assert command.startswith("/answer ")
    with pytest.raises(HermesError):
        await acp.services.execute_command(command.replace("choice-1", "allow_session"))
    await acp.services.execute_command(command)
    with pytest.raises(HermesError):
        await acp.services.execute_command(command)
    assert acp.answers == [dict(outcome="selected", optionId="choice-1")]
    assert len(acp.prompts) == 1
    acp.finish()
    await done(acp, turn)


async def test_cancel_write_failed_is_unconfirmed(acp, monkeypatch):
    acp.mode = "hang"
    turn = await start(acp)
    monkeypatch.setattr(acp, "drain", AsyncMock(side_effect=BrokenPipeError()))
    await acp.services.chat.stop_active(turn.id)
    status = await done(acp, turn)
    assert status["outcome"] == "outcome_unknown" and status["status"] == "failed"


async def test_idle_acp_help_hints_activation(acp):
    help_text = (await acp.services.execute_command("/help"))["message"]["content_md"]
    assert "ACP 当前空闲" in help_text
    assert "/model" in help_text


async def test_compact_uses_extended_timeout(acp, monkeypatch):
    seen_timeouts: list[float] = []
    real_timeout = asyncio.timeout

    def spy_timeout(delay):
        seen_timeouts.append(delay)
        return real_timeout(delay)

    monkeypatch.setattr(asyncio, "timeout", spy_timeout)
    await acp.services.acp_runtime.ensure_session(acp.segment)
    seen_timeouts.clear()
    await acp.services.execute_command("/compact")
    assert seen_timeouts[0] == 60.0
    seen_timeouts.clear()
    await acp.services.execute_command("/status")
    assert seen_timeouts[0] == 15.0


async def test_progress_extends_idle_deadline(acp, settings):
    settings.hermes_timeout_seconds = .15
    settings.acp_max_turn_seconds = 0
    acp.mode = "hang"
    turn = await start(acp)
    for _ in range(6):
        await asyncio.sleep(.05)
        acp.chunk("progress")
    acp.finish()
    assert (await done(acp, turn))["status"] == "completed"
    assert not acp.cancelled.is_set()


@pytest.mark.parametrize("resume", [True, False])
async def test_idle_timer_pauses_and_restarts_after_permission(acp, settings, resume):
    settings.hermes_timeout_seconds = .12
    acp.mode = "hang"
    turn = await start(acp)
    acp.permission(dict(kind="execute"), "allow_once", "deny")
    async with asyncio.timeout(2):
        while not turn.pending_approval:
            await asyncio.sleep(.001)
    await asyncio.sleep(.24)
    assert not acp.cancelled.is_set()
    await acp.services.chat.submit_approval(
        turn.id, request_id=turn.pending_approval["request_id"], decision="allow_once")
    if resume:
        acp.chunk("done")
        acp.finish()
        assert (await done(acp, turn))["status"] == "completed"
    else:
        await asyncio.wait_for(acp.cancelled.wait(), 1)
        acp.finish("cancelled")
        assert "无进展" in (await done(acp, turn))["result"]["content_md"]


@pytest.mark.parametrize("capped", [False, True])
async def test_confirmed_timeout_reuses_session(acp, settings, caplog, capped):
    settings.hermes_timeout_seconds = 1 if capped else .1
    settings.acp_max_turn_seconds = .15 if capped else 10
    acp.mode = "hang"
    turn = await start(acp)
    runtime = acp.services.acp_runtime
    rpc = runtime.rpc
    if capped:
        acp.permission(dict(kind="execute"), "allow_once", "deny")
    await asyncio.wait_for(acp.cancelled.wait(), .8)
    acp.finish("end_turn" if capped else "cancelled")
    status = await done(acp, turn)
    message = status["result"]["content_md"]
    assert status["status"] == "failed" and "已停止本轮" in message and "未确认" not in message
    assert ("最大时长" if capped else "无进展") in message
    assert ("max_turn_timeout" if capped else "idle_timeout") in caplog.text
    assert "session_id=session" in caplog.text
    acp.mode = "chat"
    assert (await done(acp, await start(acp)))["status"] == "completed"
    assert runtime.rpc is rpc and rpc.running and not acp.closed


async def test_silent_compact_uses_command_timeout(acp, settings):
    settings.hermes_timeout_seconds = .05
    acp.mode = "hang"
    command = asyncio.create_task(acp.services.execute_command("/compact"))
    async with asyncio.timeout(2):
        while not acp.prompts:
            await asyncio.sleep(.001)
    await asyncio.sleep(.12)
    acp.chunk("compressed")
    acp.finish()
    assert "compressed" in (await command)["message"]["content_md"]
    assert not acp.cancelled.is_set()


async def test_total_limit_despite_progress(acp, settings):
    settings.hermes_timeout_seconds = .15
    settings.acp_max_turn_seconds = .3
    acp.mode = "hang"
    turn = await start(acp)
    async with asyncio.timeout(1):
        while not acp.cancelled.is_set():
            acp.chunk("working")
            await asyncio.sleep(.03)
    acp.finish("failed")
    assert "最大时长" in (await done(acp, turn))["result"]["content_md"]


async def test_timeout_cancel_write_failure_discards_connection(acp, settings, monkeypatch):
    settings.hermes_timeout_seconds = .1
    acp.mode = "hang"
    turn = await start(acp)
    monkeypatch.setattr(acp, "drain", AsyncMock(side_effect=BrokenPipeError()))
    assert (await done(acp, turn))["outcome"] == "outcome_unknown"
    assert acp.cancelled.is_set() and acp.services.acp_runtime.rpc is None
