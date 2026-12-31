from __future__ import annotations

from conftest import use_fake_acp
import asyncio
from datetime import datetime, timedelta, timezone

import aiosqlite
import pytest

from talaria_server.db import Database
from talaria_server.hermes import HermesApprovalConflict
from talaria_server.hermes import HermesEvent

@pytest.mark.asyncio
async def test_end_to_end_approval_flow_recovery_and_duplicate_rejection(
    app, client, auth_headers
):
    services = app.state.services
    approval_gate = asyncio.Event()
    submitted: list[dict] = []

    class FakeApprovalHermes:
        async def stream_turn(self, text, **kwargs):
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

        async def submit_approval(self, run_id, *, decision, request_id=None):
            submitted.append(
                {
                    "run_id": run_id,
                    "decision": decision,
                    "request_id": request_id,
                }
            )
            approval_gate.set()
            return {"run_id": run_id, "choice": decision, "resolved": 1}

        async def close(self):
            pass

    use_fake_acp(services, FakeApprovalHermes())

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

    use_fake_acp(services, ExpiringHermes())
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


        async def submit_approval(self, run_id, **kwargs):
            return {"ok": True}

        async def close(self):
            pass

    use_fake_acp(services, OnceOnlyHermes())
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

    # Stopping the turn cancels the pending approval
    stop_resp = await client.post(f"/api/v1/messages/stop?turn_id={turn_id}", headers=auth_headers)
    assert stop_resp.status_code == 200
    assert stop_resp.json()["turn"]["pending_approval"] is None
    turn = services.chat._active.get(turn_id)
    if turn is not None and turn.task is not None:
        await turn.task
    await asyncio.sleep(0.02)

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

            pass

        async def close(self):
            pass

    use_fake_acp(svc, Parallel())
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
@pytest.mark.parametrize("shutdown", [False, True])
async def test_stop_preempts_blocked_approval_post_and_cleans_up(app, client, auth_headers, shutdown):
    svc = app.state.services
    ready, posting = asyncio.Event(), asyncio.Event()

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


        async def close(self):
            pass

    use_fake_acp(svc, Blocked())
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
    assert all(t.done() for t in timers)
    assert not turn.approval_posts and not turn.approval_timers
    assert (await svc.chat.status(tid))["pending_approval"] is None
    settled = [e.payload["approval"] for e in await svc.repo.list_events()
               if e.type == "turn.approval_resolved"]
    assert [(p["approval_id"], p["status"]) for p in settled] == [
        ("two", "expired"), ("one", "cancelled"),
    ]
