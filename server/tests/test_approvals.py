from __future__ import annotations

import asyncio
import json
from datetime import datetime, timedelta, timezone

import aiosqlite
import httpx
import pytest

from talaria_server.db import Database
from talaria_server.hermes.client import HermesApprovalConflict, HermesClient, HermesError
from talaria_server.hermes.parser import HermesEvent, iter_hermes_events


async def _aiter(lines):
    for line in lines:
        yield line


def _sse(event: str | None, payload: dict) -> list[str]:
    lines = []
    if event:
        lines.append(f"event: {event}")
    lines.append(f"data: {json.dumps(payload, ensure_ascii=False)}")
    lines.append("")
    return lines


@pytest.mark.asyncio
async def test_parser_handles_runs_lifecycle_and_approval_events():
    lines: list[str] = []
    lines += _sse(
        None,
        {
            "event": "tool.started",
            "run_id": "run_1",
            "tool": "execute_code",
            "preview": "print(1)",
            "tool_call_id": "call_1",
        },
    )
    lines += _sse(
        "approval.request",
        {
            "event": "approval.request",
            "run_id": "run_1",
            "prompt_id": "prompt_abc",
            "execution_generation": 7,
            "command": "import os; os.remove('/tmp/test')",
            "description": "Arbitrary code execution",
            "why": "execute_code requires explicit approval",
            "pattern_key": "execute_code",
            "timeout_s": 120,
            "choices": ["once", "session", "deny"],
        },
    )
    lines += _sse(
        None,
        {
            "event": "approval.responded",
            "run_id": "run_1",
            "request_id": "prompt_abc",
            "choice": "once",
            "resolved": 1,
        },
    )
    lines += _sse(
        None,
        {
            "event": "tool.completed",
            "run_id": "run_1",
            "tool": "execute_code",
            "tool_call_id": "call_1",
            "preview": "ok",
            "error": False,
        },
    )
    lines += _sse(None, {"event": "message.delta", "run_id": "run_1", "delta": "执行完成"})
    lines += _sse(None, {"event": "run.completed", "run_id": "run_1", "output": "执行完成"})

    events = [e async for e in iter_hermes_events(_aiter(lines))]
    assert [e.kind for e in events] == [
        "tool_started",
        "approval_required",
        "approval_resolved",
        "tool_completed",
        "delta",
        "completed",
    ]
    req = events[1]
    assert req.response_id == "run_1"
    assert req.approval is not None
    assert req.approval["request_id"] == "prompt_abc"
    assert req.approval["execution_generation"] == 7
    assert req.approval["tool_name"] == "execute_code"
    assert req.approval["allow_session"] is True
    assert req.approval["timeout_seconds"] == 120

    res = events[2]
    assert res.approval is not None
    assert res.approval["decision"] == "allow_once"
    assert events[-1].text == "执行完成"


@pytest.mark.asyncio
async def test_hermes_client_uses_v1_runs_for_interactive_chat_and_responses_for_wakeup(
    settings,
):
    requests: list[tuple[str, str, dict | None]] = []

    def handler(request: httpx.Request) -> httpx.Response:
        body = json.loads(request.content) if request.content else None
        requests.append((request.method, request.url.path, body))
        if request.url.path == "/v1/capabilities":
            return httpx.Response(
                200,
                json={
                    "features": {
                        "run_approval_response": True,
                        "run_events_sse": True,
                    }
                },
            )
        if request.method == "POST" and request.url.path == "/v1/runs":
            return httpx.Response(202, json={"run_id": "run_99", "status": "started"})
        if request.method == "GET" and request.url.path == "/v1/runs/run_99/events":
            sse = "\n".join(
                [
                    'data: {"event":"approval.request","run_id":"run_99","request_id":"req_1","command":"rm -rf /tmp/x","description":"Danger","choices":["once","deny"],"timeout_s":90}',
                    "",
                    'data: {"event":"run.completed","run_id":"run_99","output":"done"}',
                    "",
                ]
            )
            return httpx.Response(
                200, headers={"content-type": "text/event-stream"}, content=sse.encode()
            )
        if request.method == "POST" and request.url.path == "/v1/runs/run_99/approval":
            return httpx.Response(200, json={"run_id": "run_99", "choice": body["choice"], "resolved": 1})
        if request.method == "POST" and request.url.path == "/v1/responses":
            sse = (
                'event: response.completed\n'
                'data: {"type":"response.completed","response":{"id":"resp_bg","status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"quiet"}]}]}}\n\n'
            )
            return httpx.Response(
                200, headers={"content-type": "text/event-stream"}, content=sse.encode()
            )
        return httpx.Response(404)

    client = HermesClient(settings, transport=httpx.MockTransport(handler))
    try:
        events = [
            e
            async for e in client.stream_turn(
                "run code",
                segment_external_id="seg-1",
                message_id="10",
                interactive_approvals=True,
            )
        ]
        assert [e.kind for e in events] == ["created", "approval_required", "completed"]
        assert events[1].approval["allow_session"] is False

        # Non-authority submit_approval payload
        await client.submit_approval("run_99", decision="allow_once", request_id="req_1")
        assert requests[-1] == (
            "POST",
            "/v1/runs/run_99/approval",
            {"choice": "once", "request_id": "req_1"},
        )

        # Authority-mode submit_approval payload strictly includes execution_generation
        await client.submit_approval(
            "run_99",
            decision="allow_session",
            request_id="req_2",
            execution_generation=3,
        )
        assert requests[-1] == (
            "POST",
            "/v1/runs/run_99/approval",
            {"request_id": "req_2", "execution_generation": 3, "choice": "session"},
        )

        # Wakeup turns remain strictly on unattended /v1/responses (store: False)
        out = await client.wakeup_turn("check in", conversation="wakeup-1", session_key="wk")
        assert out == "quiet"
        assert requests[-1][1] == "/v1/responses"
        assert requests[-1][2]["store"] is False
    finally:
        await client.close()


@pytest.mark.asyncio
@pytest.mark.parametrize("status", [404, 409])
async def test_hermes_client_submit_approval_missing_or_stale(settings, status):
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(status, text="Run has no pending approval")

    client = HermesClient(settings, transport=httpx.MockTransport(handler))
    try:
        with pytest.raises(HermesApprovalConflict):
            await client.submit_approval("run_1", decision="deny", request_id="req_1")
    finally:
        await client.close()


@pytest.mark.asyncio
async def test_end_to_end_approval_flow_recovery_and_duplicate_rejection(
    app, client, auth_headers
):
    services = app.state.services
    approval_gate = asyncio.Event()
    submitted: list[dict] = []

    class FakeApprovalHermes:
        async def stream_turn(self, text, **kwargs):
            assert kwargs.get("interactive_approvals") is True
            yield HermesEvent(kind="created", response_id="run_live_1")
            yield HermesEvent(
                kind="tool_started",
                tool_name="execute_code",
                tool_call_id="tc_1",
                arguments="print('hi')",
            )
            yield HermesEvent(
                kind="approval_required",
                response_id="run_live_1",
                approval={
                    "request_id": "req_live_1",
                    "run_id": "run_live_1",
                    "execution_generation": 2,
                    "tool_name": "execute_code",
                    "command": "import pathlib\nprint(list(pathlib.Path('.').iterdir()))",
                    "description": "Arbitrary Python execution",
                    "why": "execute_code requires user approval",
                    "pattern_key": "execute_code",
                    "allow_session": True,
                    "timeout_seconds": 120,
                },
            )
            await approval_gate.wait()
            yield HermesEvent(
                kind="tool_completed",
                tool_name="execute_code",
                tool_call_id="tc_1",
                output="['a.py']",
            )
            yield HermesEvent(kind="completed", response_id="run_live_1", text="代码执行完毕。")

        async def submit_approval(self, run_id, *, decision, request_id=None, execution_generation=None):
            submitted.append(
                {
                    "run_id": run_id,
                    "decision": decision,
                    "request_id": request_id,
                    "execution_generation": execution_generation,
                }
            )
            approval_gate.set()
            return {"run_id": run_id, "choice": decision, "resolved": 1}

        async def close(self):
            pass

    services.hermes = FakeApprovalHermes()

    turn_resp = await client.post(
        "/api/v1/turns", headers=auth_headers, json={"text": "帮我跑一段代码"}
    )
    assert turn_resp.status_code == 202
    turn_id = turn_resp.json()["turn_id"]

    # Wait until the approval is persisted and exposed on GET /api/v1/turns/{id}
    pending = None
    for _ in range(50):
        status = (await client.get(f"/api/v1/turns/{turn_id}", headers=auth_headers)).json()
        if status.get("pending_approval") is not None:
            pending = status["pending_approval"]
            break
        await asyncio.sleep(0.02)
    assert pending is not None
    assert pending["approval_id"] == "req_live_1"
    assert pending["tool_name"] == "execute_code"
    assert pending["status"] == "pending"
    assert pending["allow_session"] is True
    assert "execution_generation" not in pending

    # /api/v1/messages also exposes pending_approval for cold-start / reconnect recovery
    msgs_resp = (await client.get("/api/v1/messages", headers=auth_headers)).json()
    assert msgs_resp["pending"][0]["pending_approval"]["approval_id"] == "req_live_1"

    # Event bus recorded turn.approval_required with important notify level
    events = await services.repo.list_events()
    req_events = [e for e in events if e.type == "turn.approval_required"]
    assert len(req_events) == 1
    assert req_events[0].notify is not None
    assert req_events[0].notify["level"] == "important"
    assert "execute_code" in req_events[0].notify["body"]

    # Submit approval decision
    approve_resp = await client.post(
        f"/api/v1/turns/{turn_id}/approval",
        headers=auth_headers,
        json={"decision": "allow_once", "approval_id": "req_live_1"},
    )
    assert approve_resp.status_code == 200
    assert approve_resp.json()["approval"]["status"] == "resolved"
    assert approve_resp.json()["approval"]["decision"] == "allow_once"
    assert submitted == [
        {
            "run_id": "run_live_1",
            "decision": "allow_once",
            "request_id": "req_live_1",
            "execution_generation": 2,
        }
    ]

    # Wait for turn to finish
    turn = services.chat._active.get(turn_id)
    if turn is not None and turn.task is not None:
        await turn.task

    # Duplicate submission after resolution/completion returns 409 and never re-calls Hermes
    dup_resp = await client.post(
        f"/api/v1/turns/{turn_id}/approval",
        headers=auth_headers,
        json={"decision": "allow_once", "approval_id": "req_live_1"},
    )
    assert dup_resp.status_code == 409
    assert len(submitted) == 1

    final_status = (await client.get(f"/api/v1/turns/{turn_id}", headers=auth_headers)).json()
    assert final_status["status"] == "completed"
    assert final_status["pending_approval"] is None
    assert final_status["result"]["content_md"] == "代码执行完毕。"

    resolved_events = [
        e for e in await services.repo.list_events() if e.type == "turn.approval_resolved"
    ]
    assert len(resolved_events) == 1
    assert resolved_events[0].payload["approval"]["decision"] == "allow_once"


@pytest.mark.asyncio
async def test_approval_timeout_expires_and_rejects_late_submission(
    app, client, auth_headers
):
    services = app.state.services
    hold = asyncio.Event()

    class ExpiringHermes:
        async def stream_turn(self, text, **kwargs):
            yield HermesEvent(kind="created", response_id="run_exp")
            past_soon = (datetime.now(timezone.utc) + timedelta(milliseconds=80)).isoformat(
                timespec="milliseconds"
            )
            yield HermesEvent(
                kind="approval_required",
                response_id="run_exp",
                approval={
                    "request_id": "req_exp",
                    "run_id": "run_exp",
                    "tool_name": "terminal",
                    "command": "rm -rf /tmp/demo",
                    "description": "Recursive delete",
                    "allow_session": False,
                    "timeout_seconds": 1,
                    "expires_at": past_soon,
                },
            )
            await hold.wait()
            yield HermesEvent(kind="completed", response_id="run_exp", text="已取消执行")

        async def submit_approval(self, run_id, **kwargs):
            raise AssertionError("Should not forward expired approval")

        async def close(self):
            pass

    services.hermes = ExpiringHermes()
    turn_id = (
        await client.post("/api/v1/turns", headers=auth_headers, json={"text": "删掉临时目录"})
    ).json()["turn_id"]

    # Wait until expiry triggers
    for _ in range(40):
        events = [
            e for e in await services.repo.list_events() if e.type == "turn.approval_resolved"
        ]
        if events:
            break
        await asyncio.sleep(0.03)

    resolved_events = [
        e for e in await services.repo.list_events() if e.type == "turn.approval_resolved"
    ]
    assert len(resolved_events) == 1
    assert resolved_events[0].payload["approval"]["status"] == "expired"

    late = await client.post(
        f"/api/v1/turns/{turn_id}/approval",
        headers=auth_headers,
        json={"decision": "allow_once", "approval_id": "req_exp"},
    )
    assert late.status_code == 409

    hold.set()
    turn = services.chat._active.get(turn_id)
    if turn is not None and turn.task is not None:
        await turn.task


@pytest.mark.asyncio
async def test_approval_rejects_allow_session_when_disallowed_and_supports_stop(
    app, client, auth_headers
):
    services = app.state.services
    stopped_runs: list[str] = []

    class OnceOnlyHermes:
        async def stream_turn(self, text, **kwargs):
            yield HermesEvent(kind="created", response_id="run_once_only")
            yield HermesEvent(
                kind="approval_required",
                response_id="run_once_only",
                approval={
                    "request_id": "req_once",
                    "run_id": "run_once_only",
                    "tool_name": "terminal",
                    "command": "chmod 777 /tmp/a",
                    "description": "Smart-denied command",
                    "allow_session": False,
                    "timeout_seconds": 60,
                },
            )
            await asyncio.sleep(30)
            yield HermesEvent(kind="completed", response_id="run_once_only", text="done")

        async def stop_run(self, run_id: str) -> None:
            stopped_runs.append(run_id)

        async def submit_approval(self, run_id, **kwargs):
            return {"ok": True}

        async def close(self):
            pass

    services.hermes = OnceOnlyHermes()
    turn_id = (
        await client.post("/api/v1/turns", headers=auth_headers, json={"text": "改权限"})
    ).json()["turn_id"]

    for _ in range(40):
        status = (await client.get(f"/api/v1/turns/{turn_id}", headers=auth_headers)).json()
        if status.get("pending_approval") is not None:
            break
        await asyncio.sleep(0.02)

    bad = await client.post(
        f"/api/v1/turns/{turn_id}/approval",
        headers=auth_headers,
        json={"decision": "allow_session", "approval_id": "req_once"},
    )
    assert bad.status_code == 422

    # Stopping the turn cancels the pending approval and notifies Hermes /stop
    stop_resp = await client.post(f"/api/v1/messages/stop?turn_id={turn_id}", headers=auth_headers)
    assert stop_resp.status_code == 200
    assert stop_resp.json()["turn"]["pending_approval"] is None
    turn = services.chat._active.get(turn_id)
    if turn is not None and turn.task is not None:
        await turn.task
    await asyncio.sleep(0.02)

    assert "run_once_only" in stopped_runs
    final_status = (await client.get(f"/api/v1/turns/{turn_id}", headers=auth_headers)).json()
    assert final_status["pending_approval"] is None
    assert final_status["approvals"][0]["status"] == "cancelled"
    events = await services.repo.list_events()
    assert len([e for e in events if e.type == "turn.approval_resolved"]) == 1


@pytest.mark.asyncio
async def test_database_migration_creates_turn_approvals_table(tmp_path):
    db_path = tmp_path / "legacy_turns.db"
    async with aiosqlite.connect(db_path) as conn:
        await conn.executescript(
            """
            CREATE TABLE context_segments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                external_id TEXT NOT NULL UNIQUE,
                title TEXT,
                status TEXT NOT NULL DEFAULT 'active',
                created_at TEXT NOT NULL
            );
            CREATE TABLE messages (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                segment_id INTEGER NOT NULL REFERENCES context_segments(id),
                role TEXT NOT NULL CHECK(role IN ('user','assistant','system')),
                content_md TEXT NOT NULL DEFAULT '',
                openui_dsl TEXT,
                tool_trace_json TEXT NOT NULL DEFAULT '[]',
                quote_ref_json TEXT,
                attachments_json TEXT NOT NULL DEFAULT '[]',
                source_type TEXT NOT NULL DEFAULT 'user',
                created_at TEXT NOT NULL
            );
            CREATE TABLE turns (
                turn_id INTEGER PRIMARY KEY REFERENCES messages(id),
                request_id TEXT NOT NULL UNIQUE,
                status TEXT NOT NULL,
                response_id TEXT,
                result_id INTEGER REFERENCES messages(id),
                interaction_id INTEGER,
                card_id TEXT UNIQUE
            );
            INSERT INTO context_segments(id, external_id, created_at) VALUES (1, 'legacy', 'now');
            INSERT INTO messages(segment_id, role, content_md, created_at)
                VALUES (1, 'user', '历史', 'now'), (1, 'assistant', '保留', 'now');
            INSERT INTO turns(turn_id, request_id, status, result_id)
                VALUES (1, 'legacy-turn', 'completed', 2);
            """
        )
        await conn.commit()

    db = Database(db_path)
    await db.connect()
    try:
        tables = {
            row["name"]
            for row in await db.fetchall("SELECT name FROM sqlite_master WHERE type='table'")
        }
        assert "turn_approvals" in tables
        await db.close()
        await db.connect()
        row = await db.fetchone(
            "SELECT * FROM turns JOIN messages ON messages.id=turns.result_id WHERE turn_id=1"
        )
        assert row["content_md"] == "保留"
        assert row["content_blocks_json"] is row["injected_context_json"] is None
        assert row["queue_order"] == 1
        assert await db.fetchall("PRAGMA foreign_key_check") == []
    finally:
        await db.close()


@pytest.mark.asyncio
async def test_parser_handles_authority_deadline_at_and_effect_payload():
    deadline_ts = 1800000000.5
    lines = _sse(
        "approval.request",
        {
            "event": "approval.request",
            "run_id": "run_auth_1",
            "prompt_id": "prompt_auth_1",
            "execution_generation": 4,
            "approval_kind": "mcp",
            "effect": {"server": "github", "action": "delete_branch"},
            "description": "Delete remote branch",
            "choices": ["once", "deny"],
            "remaining_s": 85.2,
            "deadline_at": deadline_ts,
        },
    )
    events = [e async for e in iter_hermes_events(_aiter(lines))]
    assert len(events) == 1
    approval = events[0].approval
    assert approval is not None
    assert approval["request_id"] == "prompt_auth_1"
    assert approval["tool_name"] == "mcp"
    assert "delete_branch" in approval["command"]
    assert approval["allow_session"] is False
    assert approval["timeout_seconds"] == 85
    assert approval["expires_at"] is not None
    assert approval["expires_at"].startswith("2027-01-15T08:00:00.500")


@pytest.mark.asyncio
async def test_hermes_client_submit_approval_already_resolved_raises_conflict(settings):
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            200,
            json={"run_id": "run_1", "status": "already_resolved", "prompt_id": "req_1"},
        )

    client = HermesClient(settings, transport=httpx.MockTransport(handler))
    try:
        with pytest.raises(HermesApprovalConflict):
            await client.submit_approval(
                "run_1",
                decision="allow_once",
                request_id="req_1",
                execution_generation=1,
            )
    finally:
        await client.close()


@pytest.mark.asyncio
async def test_runs_resume_exact_cursor_and_keep_session_multimodal_context(settings, tmp_path):
    image = tmp_path / "test.png"
    image.write_bytes(b"\x89PNG\r\n\x1a\n")
    file = tmp_path / "data.txt"
    file.write_text("附件正文")
    headers = []

    def handle(req):
        if req.url.path == "/v1/capabilities":
            return httpx.Response(200, json={"features": {
                "run_approval_response": True, "run_events_sse": True,
            }})
        if req.url.path == "/v1/runs":
            assert req.headers["X-Hermes-Session-Key"] == "session-original"
            assert req.headers["Idempotency-Key"] == "talaria-segment-12"
            body = json.loads(req.content)
            assert set(body) == {"input", "model"}
            assert body["model"] == settings.hermes_model
            assert body["input"][0]["role"] == "user"
            text, media = body["input"][0]["content"]
            assert text["type"] == "text"
            for item in ("hint", "提醒内容", "goal", "提问", "附件正文"):
                assert text["text"].count(item) == 1
            assert media == {"type": "image_url", "image_url": {"url": "data:image/png;base64,iVBORw0KGgo="}}
            return httpx.Response(202, json={"run_id": "run_resume"})
        assert req.url.path == "/v1/runs/run_resume/events"
        headers.append(req.headers.get("Last-Event-ID"))
        frames = [
            {"event": "tool.started", "tool": "terminal", "tool_call_id": "c"},
            {"event": "message.delta", "delta": "first"},
            {"event": "approval.request", "prompt_id": "p", "execution_generation": 3},
            {"event": "approval.settled", "prompt_id": "p"},
            {"event": "tool.completed", "tool_call_id": "c"},
            {"event": "run.completed", "output": "ok"},
        ]
        indexes = [[0, 1], [1, 2], [2, 3], [3, 4, 5]][len(headers) - 1]
        data = ": keepalive\n\n" + "".join(
            f"id: {i}\ndata: {json.dumps(dict(frames[i], run_id='run_resume'))}\n\n"
            for i in indexes
        )
        data += 'id: 999\ndata: {"event":"tool.started","seq":999,"run_id":"run_other","tool":"wrong"}\n\n'
        return httpx.Response(200, text=data)

    hermes = HermesClient(settings, transport=httpx.MockTransport(handle))
    try:
        events = [event async for event in hermes.stream_turn(
            "提问", segment_external_id="segment", message_id=12, session_key="session-original",
            interactive_approvals=True, channel_hint="hint", goal_index="goal",
            proactive_context=[{"id": 5, "content_md": "提醒内容"}],
            attachments=[{"path": str(path), "filename": path.name, "mime_type": mime}
                         for path, mime in ((image, "image/png"), (file, "text/plain; charset=utf-8"))],
        )]
        assert headers == [None, "1", "2", "3"]
        assert [e.kind for e in events] == [
            "created", "tool_started", "delta", "approval_required", "approval_resolved",
            "tool_completed", "completed",
        ]
        assert events[3].approval["tool_name"] == events[5].tool_name == "terminal"
        assert events[4].approval["request_id"] == "p"
    finally:
        await hermes.close()


@pytest.mark.asyncio
@pytest.mark.parametrize("status", [405, 503])
async def test_only_unsupported_run_creation_falls_back(settings, status):
    calls = []

    def handle(req):
        calls.append(req.url.path)
        if req.url.path == "/v1/capabilities":
            return httpx.Response(200, json={"features": {
                "run_approval_response": True, "run_events_sse": True,
            }})
        if req.url.path == "/v1/runs":
            assert json.loads(req.content)["input"] == "hello"
            return httpx.Response(status)
        assert json.loads(req.content)["conversation"] == "talaria-abc"
        return httpx.Response(200, text='data: {"type":"response.completed","response":{"output":"ok"}}\n\n')

    hermes = HermesClient(settings, transport=httpx.MockTransport(handle))
    try:
        stream = hermes.stream_turn("hello", segment_external_id="abc", message_id=1, interactive_approvals=True)
        if status == 405:
            assert [e.text async for e in stream] == ["ok"]
            assert calls[-1] == "/v1/responses"
        else:
            with pytest.raises(HermesError):
                await anext(stream)
            assert calls[-1] == "/v1/runs"
    finally:
        await hermes.close()


@pytest.mark.asyncio
async def test_concurrent_approvals_are_bound_to_displayed_request(app, client, auth_headers):
    svc = app.state.services
    ready = asyncio.Event()
    posted = []

    class Parallel:
        async def stream_turn(self, *args, **kwargs):
            yield HermesEvent(kind="created", response_id="run_parallel")
            for request_id in ("first", "second"):
                yield HermesEvent(kind="approval_required", approval={"request_id": request_id})
            ready.set()
            await asyncio.Event().wait()

        async def submit_approval(self, run_id, **kwargs):
            posted.append(kwargs["request_id"])
            await asyncio.sleep(0)
            if kwargs["request_id"] == "first":
                raise HermesApprovalConflict("already_resolved")

        async def stop_run(self, run_id):
            pass

        async def close(self):
            pass

    svc.hermes = Parallel()
    tid = (await svc.chat.submit("test"))["turn_id"]
    await asyncio.wait_for(ready.wait(), 2)
    turn = svc.chat._active[tid]
    assert len(turn.approval_timers) == 2

    async def post(**ids):
        return await client.post(f"/api/v1/turns/{tid}/approval", headers=auth_headers,
                                 json={"decision": "allow_once", **ids})

    assert (await post()).status_code == 422
    assert (await post(approval_id="first", request_id="second")).status_code == 422
    replies = await asyncio.gather(post(approval_id="second"), post(request_id="second"))
    assert sorted(r.status_code for r in replies) == [200, 409]
    assert posted == ["second"]
    assert turn.pending_approval["request_id"] == "first"
    assert list(turn.approval_timers) == ["first"]
    assert (await post(approval_id="first")).status_code == 409
    assert turn.pending_approval is None
    assert not turn.approval_timers
    resolved = [e.payload for e in await svc.repo.list_events() if e.type == "turn.approval_resolved"]
    assert len(resolved) == 2
    assert resolved[0]["pending_approval"]["request_id"] == "first"
    assert resolved[1]["approval"]["reason"] == "upstream_not_pending"
    await svc.chat.stop_active(tid)
    await turn.task


@pytest.mark.asyncio
async def test_restart_orphans_stopped_and_completed_context_consumed_once(app):
    svc = app.state.services
    segment = await svc.repo.get_or_create_active_segment()
    sid = segment["id"]
    stopped = []

    class Recovery:
        async def get_response(self, rid):
            if rid == "run_pending":
                return {"status": "waiting_for_approval"}
            return {"status": "completed", "output": "ok"}

        async def stop_run(self, rid):
            stopped.append(rid)

        async def close(self):
            pass

    svc.hermes = Recovery()
    _, hint = await svc.channel_hint_for_segment(sid)
    for rid in ("run_pending", "run_done"):
        msg = await svc.repo.add_message(sid, "user", rid)
        async with svc.repo.db.transaction() as conn:
            await conn.execute(
                "INSERT INTO turns(turn_id, request_id, status, response_id, injected_context_json) "
                "VALUES(?, ?, 'running', ?, ?)",
                (msg["id"], rid, rid, json.dumps({"channel_hint": hint})),
            )
            await conn.execute(
                "INSERT INTO turn_approvals(turn_id, run_id, request_id, created_at) VALUES(?,?,?,?)",
                (msg["id"], rid, rid, "now"),
            )
    await svc.chat.recover_pending()
    await svc.chat.recover_pending()
    assert stopped == ["run_pending"]
    assert await svc.channel_hint_for_segment(sid) is None
    assert await svc.repo.db.fetchall("SELECT * FROM turn_approvals WHERE status='pending'") == []
    assert len([e for e in await svc.repo.list_events() if e.type == "turn.approval_resolved"]) == 2


@pytest.mark.asyncio
async def test_run_creation_racing_stop_waits_for_id_and_stops_once(settings):
    started = asyncio.Event()
    release = asyncio.Event()
    calls = []

    async def handle(req):
        calls.append(req.url.path)
        if req.url.path == "/v1/capabilities":
            return httpx.Response(200, json={"features": {
                "run_approval_response": True, "run_events_sse": True,
            }})
        if req.url.path == "/v1/runs":
            started.set()
            await release.wait()
            return httpx.Response(202, json={"run_id": "run_stop"})
        return httpx.Response(200, json={"status": "stopping"})

    hermes = HermesClient(settings, transport=httpx.MockTransport(handle))
    try:
        stream = hermes.stream_turn("hello", segment_external_id="seg", message_id=1, interactive_approvals=True)
        task = asyncio.create_task(anext(stream))
        await asyncio.wait_for(started.wait(), 2)
        task.cancel()
        release.set()
        with pytest.raises(asyncio.CancelledError):
            await task
        assert calls == ["/v1/capabilities", "/v1/runs", "/v1/runs/run_stop/stop"]
    finally:
        await hermes.close()


@pytest.mark.asyncio
@pytest.mark.parametrize("body", [
    "invalid", '{"status":"failed","resolved":1}',
    '{"status":"resolved","prompt_id":"req","request_id":"other"}',
])
async def test_approval_replay_does_not_reset_timeout_and_bad_ack_is_not_success(settings, body):
    events = [e async for e in iter_hermes_events(_aiter(_sse(None, {
        "event": "approval.request", "run_id": "run_1", "request_id": "req",
        "timestamp": 1800000000.5, "timeout_s": 60, "choices": ["once", "deny"],
    })))]
    assert events[0].approval["expires_at"].startswith("2027-01-15T08:01:00.500")

    def handle(req):
        return httpx.Response(200, text=body)

    hermes = HermesClient(settings, transport=httpx.MockTransport(handle))
    try:
        with pytest.raises(HermesError, match="未确认"):
            await hermes.submit_approval("run_1", decision="deny", request_id="req")
    finally:
        await hermes.close()


@pytest.mark.asyncio
@pytest.mark.parametrize("shutdown", [False, True])
async def test_stop_preempts_blocked_approval_post_and_cleans_up(app, client, auth_headers, shutdown):
    svc = app.state.services
    ready, posting = asyncio.Event(), asyncio.Event()
    stopped = []

    class Blocked:
        async def stream_turn(self, *args, **kwargs):
            yield HermesEvent(kind="created", response_id="run_blocked")
            for request_id in ("one", "two"):
                yield HermesEvent(kind="approval_required", approval={"request_id": request_id})
            ready.set()
            await asyncio.Event().wait()

        async def submit_approval(self, run_id, **kwargs):
            posting.set()
            await asyncio.Event().wait()

        async def stop_run(self, run_id):
            stopped.append(run_id)

        async def close(self):
            pass

    svc.hermes = Blocked()
    tid = (await svc.chat.submit("stop"))["turn_id"]
    await asyncio.wait_for(ready.wait(), 2)
    turn = svc.chat._active[tid]
    timers = list(turn.approval_timers.values())
    post = asyncio.create_task(client.post(
        f"/api/v1/turns/{tid}/approval", headers=auth_headers,
        json={"decision": "allow_once", "approval_id": "one"},
    ))
    await asyncio.wait_for(posting.wait(), 2)
    # A slow ACK for one prompt cannot block a different prompt's timeout.
    await asyncio.wait_for(svc.chat._settle_approval(tid, "two", status="expired"), 1)
    if shutdown:
        await asyncio.wait_for(svc.chat.close(), 2)
    else:
        response = await asyncio.wait_for(client.post(
            "/api/v1/messages/stop", headers=auth_headers, json={"turn_id": tid},
        ), 2)
        assert response.is_success
    assert (await asyncio.wait_for(post, 1)).status_code == 409
    await asyncio.wait_for(turn.task, 1)
    assert stopped == ["run_blocked"]
    assert all(t.done() for t in timers)
    assert not turn.approval_posts and not turn.approval_timers
    assert (await svc.chat.status(tid))["pending_approval"] is None
    settled = [e.payload["approval"] for e in await svc.repo.list_events()
               if e.type == "turn.approval_resolved"]
    assert [(p["approval_id"], p["status"]) for p in settled] == [
        ("two", "expired"), ("one", "cancelled"),
    ]


@pytest.mark.asyncio
@pytest.mark.parametrize("authority", [False, True])
async def test_truncated_replay_recovers_waiting_prompt_and_filters_duplicate_commentary(settings, authority):
    def handler(req):
        if req.url.path == "/v1/capabilities":
            return httpx.Response(200, json={"features": {
                "run_approval_response": True, "run_events_sse": True,
            }})
        if req.url.path == "/v1/runs":
            return httpx.Response(202, json={"run_id": "run_gap"})
        if req.url.path == "/v1/runs/run_gap":
            control = {"pending_controls": [
                {"kind": "clarify", "prompt_id": "skip"},
                {"kind": "approval", "prompt_id": "p", "execution_generation": 7},
            ]} if authority else {"approval": {"request_id": "p"}}
            return httpx.Response(200, json={"status": "waiting_for_approval", **control})
        assert req.url.path == "/v1/runs/run_gap/events"
        return httpx.Response(200, text="".join(
            f"data: {json.dumps(dict(frame, run_id='run_gap'))}\n\n"
            for frame in [
                {"event": "replay.truncated", "oldest_retained_seq": 7},
                {"event": "message.delta", "delta": "", "seq": 7},
                {"event": "message.delta", "delta": "text", "seq": 8},
                {"event": "message.delta", "delta": "duplicate", "seq": 8},
                {"event": "message.interim", "text": "text", "already_streamed": True, "seq": 9},
                {"event": "run.completed", "output": "done", "seq": 10},
            ]
        ))

    hermes = HermesClient(settings, transport=httpx.MockTransport(handler))
    try:
        events = [event async for event in hermes.stream_turn(
            "query", segment_external_id="segment", message_id="12", interactive_approvals=True,
        )]
        assert [e.kind for e in events] == ["created", "approval_required", "delta", "completed"]
        assert events[1].approval["request_id"] == "p"
        assert events[1].approval["execution_generation"] == (7 if authority else None)
    finally:
        await hermes.close()


@pytest.mark.asyncio
async def test_external_legacy_batch_resolves_only_the_fifo_requests(app):
    svc = app.state.services
    ready = asyncio.Event()

    class Legacy:
        async def stream_turn(self, *args, **kwargs):
            yield HermesEvent(kind="created", response_id="run_batch")
            for rid in ("first", "second", "third"):
                yield HermesEvent(kind="approval_required", approval={"request_id": rid})
            for data in [
                {"event": "approval.settled"},  # malformed authority event
                {"event": "approval.responded", "resolved": 0},
                {"event": "approval.responded", "choice": "deny", "resolved": 2},
            ]:
                async for event in iter_hermes_events(_aiter(_sse(None, data))):
                    yield event
            ready.set()
            await asyncio.Event().wait()

        async def stop_run(self, run_id):
            pass

        async def close(self):
            pass

    svc.hermes = Legacy()
    tid = (await svc.chat.submit("batch"))["turn_id"]
    await asyncio.wait_for(ready.wait(), 2)
    turn = svc.chat._active[tid]
    status = await svc.chat.status(tid)
    assert [a["decision"] for a in status["approvals"]] == ["deny", "deny", None]
    assert status["pending_approval"]["approval_id"] == "third"
    assert list(turn.approval_timers) == ["third"]
    await svc.chat.stop_active(tid)
    await turn.task


@pytest.mark.asyncio
async def test_unanswerable_prompt_stops_upstream_and_fails_turn(app):
    svc = app.state.services
    stopped = []

    class MissingId:
        async def stream_turn(self, *args, **kwargs):
            yield HermesEvent(kind="created", response_id="run_invalid")
            yield HermesEvent(kind="approval_required", approval={})

        async def stop_run(self, run_id):
            stopped.append(run_id)

        async def close(self):
            pass

    svc.hermes = MissingId()
    tid = (await svc.chat.submit("test"))["turn_id"]
    await asyncio.wait_for(svc.chat._active[tid].task, 2)
    assert stopped == ["run_invalid"]
    assert (await svc.chat.status(tid))["status"] == "failed"


@pytest.mark.asyncio
async def test_unsequenced_delta_eof_does_not_append_duplicate_text(settings):
    attempts = []

    def handler(req):
        if req.url.path == "/v1/runs":
            return httpx.Response(202, json={"run_id": "run_old"})
        attempts.append(req.url.path)
        return httpx.Response(200, text=(
            'id: 0\ndata: {"event":"run.started","run_id":"run_old"}\n\n'
            'data: {"event":"message.delta","delta":"once"}\n\n'
        ))

    hermes = HermesClient(settings, transport=httpx.MockTransport(handler))
    try:
        hermes._supports_runs_cache = True
        events = [event async for event in hermes.stream_turn(
            "query", segment_external_id="segment", message_id=12, interactive_approvals=True,
        )]
        assert attempts == ["/v1/runs/run_old/events"]
        assert [event.text for event in events if event.kind == "delta"] == ["once"]
    finally:
        await hermes.close()
