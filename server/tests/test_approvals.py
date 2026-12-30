from __future__ import annotations

import asyncio
import json
from datetime import datetime, timedelta, timezone

import aiosqlite
import httpx
import pytest

from talaria_server.db import Database
from talaria_server.hermes.client import HermesApprovalConflict, HermesClient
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
async def test_hermes_client_submit_approval_409_raises_conflict(settings):
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(409, json={"error": {"message": "Run has no pending approval"}})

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
    turn = services.chat._active.get(turn_id)
    if turn is not None and turn.task is not None:
        await turn.task
    await asyncio.sleep(0.02)

    assert "run_once_only" in stopped_runs
    final_status = (await client.get(f"/api/v1/turns/{turn_id}", headers=auth_headers)).json()
    assert final_status["pending_approval"] is None
    assert final_status["approvals"][0]["status"] == "cancelled"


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
