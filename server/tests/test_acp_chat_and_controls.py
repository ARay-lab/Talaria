import asyncio
import base64
import json
from unittest.mock import AsyncMock

import pytest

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
        self.model = "demo:a"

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
            result = dict(sessionId=self.sid, configOptions=self.options())
        elif method == "session/set_config_option":
            assert params["sessionId"] == self.sid and params["configId"] == "model"
            self.model = params["value"]
            result = dict(configOptions=self.options())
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
            self.chunk(self.model if self.mode == "echo_model" else self.reply)
            self.finish()
            return
        else:
            pytest.fail(method)
        self.send(id=frame["id"], result=result)
        if method in {"session/new", "session/load"}:
            self.update("available_commands_update", availableCommands=[
                dict(name=n, description="native") for n in ["compress", "model", "reset", "retry"]])

    def options(self):
        return [dict(id="model", currentValue=self.model,
                     options=[dict(value="demo:a"), dict(value="demo:b")])]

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
    assert acp.prompts[1] == [{"type": "text", "text": "user"}]
    assert "openui" not in acp.prompts[0][0]["text"]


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

    with pytest.raises(ValueError, match="20"):
        encode([item] * 21)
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


async def test_unknown(acp, monkeypatch):
    acp.mode = "crash"
    s = acp.services
    await s.repo.add_message(acp.segment, "assistant", "pending", source_type="proactive")
    monkeypatch.setattr(s, "goal_index_for_segment", AsyncMock(return_value=("goals", "sig")))
    monkeypatch.setattr(s, "mark_goal_index_injected", AsyncMock())
    turn = await start(acp)
    status = await done(acp, turn)
    assert status["outcome"] == "outcome_unknown" and status["status"] == "failed"
    assert "未确认" in status["result"]["content_md"]
    await s.chat.recover_pending()
    assert len(acp.prompts) == 1 and "goals" in acp.prompts[0][0]["text"]
    assert await s.repo.list_unconsumed_proactive_messages(acp.segment, before_message_id=turn.id)
    s.mark_goal_index_injected.assert_not_called()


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
        acp.permission(dict(kind="execute", rawInput={"command": "run test-token password=secret123"}),
                       "allow_session", "allow_always", "deny")
    async with asyncio.timeout(2):
        while not turn.pending_approval:
            await asyncio.sleep(.001)
    card = turn.pending_approval
    assert card["approval_kind"] == kind
    assert "allow_always" not in card["allowed_decisions"]
    assert "test-token" not in str(card) and "secret123" not in str(card)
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


async def test_silent_compact_uses_command_timeout(acp, settings):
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


async def test_silent_turn_has_no_deadline(acp, monkeypatch):
    acp.mode = "hang"
    turn = await start(acp)
    loop = asyncio.get_running_loop()
    now = loop.time
    with monkeypatch.context() as patch:
        patch.setattr(loop, "time", lambda: now() + 86400)
        for _ in range(10):
            await asyncio.sleep(0)
        assert not turn.task.done() and not acp.cancelled.is_set()
    acp.chunk("late result")
    acp.finish()
    assert (await done(acp, turn))["result"]["content_md"] == "late result"


@pytest.mark.parametrize("method", ["wakeup_turn", "feed_generation_turn"])
async def test_background_isolation(acp, monkeypatch, method):
    acp.mode = "hang"
    turn = await start(acp)
    runtime = acp.services.acp_runtime
    worker = Observer(acp.services)
    worker.sid = "private"
    worker.reply = '{"items":[]}'
    monkeypatch.setattr(asyncio, "create_subprocess_exec", AsyncMock(return_value=worker))
    result = await getattr(runtime, method)("prompt", conversation="one", instructions="job")
    assert result == worker.reply and worker.closed == ["private"]
    assert worker.prompts == [[dict(type="text", text="job\n\nprompt")]]
    assert worker.returncode is not None and not runtime._workers
    assert not acp.cancelled.is_set() and not turn.task.done()
    assert (await acp.services.repo.segment_binding(acp.segment))["upstream_session_id"] == acp.sid
    acp.finish()
    assert (await done(acp, turn))["status"] == "completed"


async def test_cancelling_stalled_background_job_leaves_chat_running(acp, monkeypatch):
    acp.mode = "hang"
    turn = await start(acp)
    runtime = acp.services.acp_runtime
    worker = Observer(acp.services)
    worker.sid, worker.mode = "isolated", "hang"
    monkeypatch.setattr(asyncio, "create_subprocess_exec", AsyncMock(return_value=worker))
    job = asyncio.create_task(runtime.wakeup_turn("check", conversation="private"))
    async with asyncio.timeout(2):
        while not worker.prompts:
            await asyncio.sleep(0)
        job.cancel()
        with pytest.raises(asyncio.CancelledError):
            await job
    assert worker.cancelled.is_set() and worker.returncode is not None
    assert not runtime._workers and not acp.cancelled.is_set()
    acp.finish()
    assert (await done(acp, turn))["status"] == "completed"


def test_edit_permission_preview_formats_diff_instead_of_raw_json():
    from talaria_server.runtime.acp_permissions import preview

    # New file creation (oldText is None): renders readable source, not escaped JSON.
    new_file_card = preview(
        {
            "toolCall": {
                "toolCallId": "edit-approval-1",
                "title": "Approve edit: /home/user/.hermes/cache/scratch/scan_all2.py",
                "kind": "edit",
                "content": [
                    {
                        "type": "diff",
                        "path": "/home/user/.hermes/cache/scratch/scan_all2.py",
                        "oldText": None,
                        "newText": 'with open("hits.json", "w") as f:\n    print("DONE")\n',
                    }
                ],
                "rawInput": {"tool": "write_file", "arguments": {}},
            },
            "options": [
                {"optionId": "allow_once", "name": "Allow edit"},
                {"optionId": "deny", "name": "Deny"},
            ],
        },
        str,
    )
    assert new_file_card["approval_kind"] == "edit"
    assert new_file_card["tool_name"] == "write_file"
    assert new_file_card["description"] == "新建文件：/home/user/.hermes/cache/scratch/scan_all2.py"
    assert new_file_card["command"] == 'with open("hits.json", "w") as f:\n    print("DONE")\n'
    assert '"type": "diff"' not in new_file_card["command"]

    # Existing file modification (oldText present): renders unified diff.
    patch_card = preview(
        {
            "toolCall": {
                "toolCallId": "edit-approval-2",
                "title": "Approve edit: /tmp/demo.py",
                "kind": "edit",
                "content": [
                    {
                        "type": "diff",
                        "path": "/tmp/demo.py",
                        "oldText": "a = 1\nb = 2\n",
                        "newText": "a = 1\nb = 3\n",
                    }
                ],
                "rawInput": {"tool": "patch", "arguments": {}},
            },
            "options": [
                {"optionId": "allow_once", "name": "Allow edit"},
                {"optionId": "deny", "name": "Deny"},
            ],
        },
        str,
    )
    assert patch_card["description"] == "编辑文件：/tmp/demo.py"
    assert "-b = 2" in patch_card["command"]
    assert "+b = 3" in patch_card["command"]
    assert '"type": "diff"' not in patch_card["command"]


async def test_submit_returns_immediately_while_acp_connects_and_supports_stop(
    acp, client, auth_headers, monkeypatch
):
    services = acp.services
    runtime = services.acp_runtime
    real_ensure = runtime.ensure_session
    connecting = asyncio.Event()
    release = asyncio.Event()

    async def slow_ensure(segment_id, **kwargs):
        connecting.set()
        await release.wait()
        return await real_ensure(segment_id, **kwargs)

    monkeypatch.setattr(runtime, "ensure_session", slow_ensure)

    # 1. POST /api/v1/turns returns 202 immediately without waiting for slow ACP connect.
    resp = await asyncio.wait_for(
        client.post("/api/v1/turns", headers=auth_headers, json={"text": "slow connect"}),
        timeout=1.0,
    )
    assert resp.status_code == 202
    tid = resp.json()["turn_id"]
    await asyncio.wait_for(connecting.wait(), timeout=2.0)

    # Stopping while ACP is still connecting cancels the turn cleanly.
    stop_resp = await client.post(f"/api/v1/messages/stop?turn_id={tid}", headers=auth_headers)
    assert stop_resp.status_code == 200
    turn = services.chat._active.get(tid)
    if turn is not None and turn.task is not None:
        await asyncio.wait_for(turn.task, timeout=2.0)
    stopped_status = await services.chat.status(tid)
    assert stopped_status["status"] == "cancelled"
    assert not acp.prompts

    # 2. A subsequent turn submitted while ensure_session is gated returns 202 immediately
    #    and completes once ACP finishes connecting.
    connecting.clear()
    resp2 = await asyncio.wait_for(
        client.post("/api/v1/turns", headers=auth_headers, json={"text": "after connect"}),
        timeout=1.0,
    )
    assert resp2.status_code == 202
    tid2 = resp2.json()["turn_id"]
    await asyncio.wait_for(connecting.wait(), timeout=2.0)
    release.set()
    turn2 = services.chat._active.get(tid2)
    if turn2 is not None and turn2.task is not None:
        await asyncio.wait_for(turn2.task, timeout=3.0)
    done_status = await services.chat.status(tid2)
    assert done_status["status"] == "completed"
    assert done_status["result"]["content_md"] == acp.reply


async def test_next_prompt_after_assistant_switch(acp, client, auth_headers):
    acp.mode = "echo_model"
    await acp.services.probe_acp()
    url = "/api/v1/assistant/models"
    state = (await client.get(url, headers=auth_headers)).json()
    assert state["actions"]["model"]["current"] == "demo:a"
    response = await client.put(url + "/session", headers=auth_headers, json=dict(
        session=state["session"], version=state["version"], previous="demo:a",
        value="demo:b", key="model"))
    assert response.status_code == 200 and not acp.prompts
    result = await done(acp, await start(acp))
    assert result["result"]["content_md"] == "demo:b"
    assert len(acp.prompts) == 1 and not acp.closed
