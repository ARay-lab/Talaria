from __future__ import annotations

import asyncio

import aiosqlite
import pytest

from talaria_server.db import Database
from talaria_server.hermes.parser import HermesEvent


async def _collect(app, turn_id: int):
    return [frame async for frame in app.state.services.chat.stream(turn_id)]


class RecordingHermes:
    def __init__(self, *, first_gate: asyncio.Event | None = None):
        self.calls: list[str] = []
        self.started = asyncio.Event()
        self.gate = first_gate or asyncio.Event()

    async def stream_turn(self, text, **kwargs):
        self.calls.append(text)
        if text == "first":
            self.started.set()
            await self.gate.wait()
        yield HermesEvent(kind="completed", text=f"reply-{text}", response_id=f"resp-{text}")

    async def close(self):
        pass


@pytest.mark.asyncio
async def test_turns_queue_order_column_migrates_and_backfills_turn_id(tmp_path):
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
            INSERT INTO context_segments(id, external_id, status, created_at)
            VALUES (1, 'seg-1', 'active', '2026-01-01T00:00:00Z');
            INSERT INTO messages(id, segment_id, role, content_md, created_at)
            VALUES (7, 1, 'user', 'legacy', '2026-01-01T00:00:01Z');
            INSERT INTO turns(turn_id, request_id, status)
            VALUES (7, 'req-legacy', 'queued');
            """
        )
        await conn.commit()

    for _ in range(2):
        db = Database(db_path)
        await db.connect()
        try:
            cols = {row["name"] for row in await db.fetchall("PRAGMA table_info(turns)")}
            assert "queue_order" in cols
            row = await db.fetchone("SELECT queue_order FROM turns WHERE turn_id = 7")
            assert row["queue_order"] == 7
            assert await db.fetchall("PRAGMA foreign_key_check") == []
        finally:
            await db.close()


@pytest.mark.asyncio
async def test_reorder_changes_execution_order_updates_db_event_and_pending(
    app, client, auth_headers
):
    services = app.state.services
    fake = RecordingHermes()
    services.hermes = fake
    first = await services.chat.submit("first")
    await asyncio.wait_for(fake.started.wait(), 2)
    second = await services.chat.submit("second")
    third = await services.chat.submit("third")
    fourth = await services.chat.submit("fourth")

    initial_page = (await client.get("/api/v1/messages", headers=auth_headers)).json()
    assert initial_page["queue_controls"] is True
    assert [item["turn_id"] for item in initial_page["pending"]] == [
        first["turn_id"],
        second["turn_id"],
        third["turn_id"],
        fourth["turn_id"],
    ]
    assert all("queue_order" in item for item in initial_page["pending"])

    reordered = await client.post(
        "/api/v1/turns/reorder",
        headers=auth_headers,
        json={
            "turn_ids": [
                first["turn_id"],  # running: ignored
                999999,  # nonexistent: ignored
                fourth["turn_id"],
                second["turn_id"],
                fourth["turn_id"],  # duplicate: deduped
            ]
        },
    )
    assert reordered.status_code == 200
    body = reordered.json()
    assert body["active_turn_id"] == first["turn_id"]
    assert body["queued_turn_ids"] == [
        fourth["turn_id"],
        second["turn_id"],
        third["turn_id"],  # unspecified queued item appended in relative order
    ]
    assert [item["turn_id"] for item in body["pending"]] == [
        first["turn_id"],
        fourth["turn_id"],
        second["turn_id"],
        third["turn_id"],
    ]
    assert [item["status"] for item in body["pending"]] == [
        "running",
        "queued",
        "queued",
        "queued",
    ]

    page = (await client.get("/api/v1/messages", headers=auth_headers)).json()
    assert [item["turn_id"] for item in page["pending"]] == [
        first["turn_id"],
        fourth["turn_id"],
        second["turn_id"],
        third["turn_id"],
    ]
    rows = await services.repo.db.fetchall(
        "SELECT turn_id, queue_order FROM turns WHERE turn_id IN (?, ?, ?) "
        "ORDER BY queue_order ASC",
        (second["turn_id"], third["turn_id"], fourth["turn_id"]),
    )
    assert [int(row["turn_id"]) for row in rows] == [
        fourth["turn_id"],
        second["turn_id"],
        third["turn_id"],
    ]

    events = await services.repo.list_events(0)
    reorder_events = [event for event in events if event.type == "chat.queue_reordered"]
    assert reorder_events
    assert reorder_events[-1].payload == {
        "active_turn_id": first["turn_id"],
        "queued_turn_ids": [fourth["turn_id"], second["turn_id"], third["turn_id"]],
    }

    fake.gate.set()
    streams = await asyncio.wait_for(
        asyncio.gather(
            _collect(app, first["turn_id"]),
            _collect(app, second["turn_id"]),
            _collect(app, third["turn_id"]),
            _collect(app, fourth["turn_id"]),
        ),
        timeout=3,
    )
    assert all(stream[-1]["type"] == "message.completed" for stream in streams)
    assert fake.calls == ["first", "fourth", "second", "third"]


@pytest.mark.asyncio
async def test_send_now_interrupts_active_turn_and_preserves_remaining_queue_order(
    app, client, auth_headers
):
    services = app.state.services
    fake = RecordingHermes()
    services.hermes = fake
    first = await services.chat.submit("first")
    await asyncio.wait_for(fake.started.wait(), 2)
    second = await services.chat.submit("second")
    third = await services.chat.submit("third")

    promoted = await client.post(
        f"/api/v1/turns/{third['turn_id']}/send-now", headers=auth_headers
    )
    assert promoted.status_code == 200
    body = promoted.json()
    assert body == {
        "turn_id": third["turn_id"],
        "interrupted_turn_id": first["turn_id"],
        "queued_turn_ids": [third["turn_id"], second["turn_id"]],
        "status": "promoted",
    }
    events = await services.repo.list_events(0)
    last_reorder = [event for event in events if event.type == "chat.queue_reordered"][-1]
    assert last_reorder.payload == {
        "active_turn_id": first["turn_id"],
        "queued_turn_ids": [third["turn_id"], second["turn_id"]],
    }
    pending = (await client.get("/api/v1/messages", headers=auth_headers)).json()["pending"]
    pending_ids = [item["turn_id"] for item in pending]
    assert pending_ids.index(third["turn_id"]) < pending_ids.index(second["turn_id"])

    streams = await asyncio.wait_for(
        asyncio.gather(
            _collect(app, first["turn_id"]),
            _collect(app, second["turn_id"]),
            _collect(app, third["turn_id"]),
        ),
        timeout=3,
    )
    assert streams[0][-1]["type"] == "message.cancelled"
    assert streams[1][-1]["type"] == "message.completed"
    assert streams[2][-1]["type"] == "message.completed"
    assert fake.calls == ["first", "third", "second"]
    assert [
        (await services.chat.status(second["turn_id"]))["status"],
        (await services.chat.status(third["turn_id"]))["status"],
    ] == ["completed", "completed"]


@pytest.mark.asyncio
async def test_send_now_and_reorder_boundary_errors_and_running_idempotency(
    app, client, auth_headers
):
    services = app.state.services
    fake = RecordingHermes()
    services.hermes = fake
    first = await services.chat.submit("first")
    await asyncio.wait_for(fake.started.wait(), 2)

    # Running target is idempotent and reports the current queue.
    second = await services.chat.submit("second")
    running_result = await client.post(
        f"/api/v1/turns/{first['turn_id']}/send-now", headers=auth_headers
    )
    assert running_result.status_code == 200
    assert running_result.json() == {
        "turn_id": first["turn_id"],
        "interrupted_turn_id": None,
        "queued_turn_ids": [second["turn_id"]],
        "status": "running",
    }

    missing = await client.post("/api/v1/turns/999999/send-now", headers=auth_headers)
    assert missing.status_code == 404

    for bad_payload in (
        {"turn_ids": [0]},
        {"turn_ids": [-1]},
        {"turn_ids": [True]},
        {"turn_ids": ["1"]},
        {"turn_ids": "not-a-list"},
    ):
        response = await client.post(
            "/api/v1/turns/reorder", headers=auth_headers, json=bad_payload
        )
        assert response.status_code == 422, bad_payload

    fake.gate.set()
    await asyncio.wait_for(
        asyncio.gather(
            _collect(app, first["turn_id"]),
            _collect(app, second["turn_id"]),
        ),
        timeout=3,
    )
    finished = await client.post(
        f"/api/v1/turns/{first['turn_id']}/send-now", headers=auth_headers
    )
    assert finished.status_code == 409
    assert (await client.post("/api/v1/turns/999999/send-now", headers=auth_headers)).status_code == 404


@pytest.mark.parametrize("promote", [True, False])
async def test_cancel_during_media_processing(app, settings, monkeypatch, promote):
    services = app.state.services
    chat = services.chat
    services.hermes = RecordingHermes()
    started = asyncio.Event()
    original = services.extract_inline_media

    async def slow_media(text):
        if text == "reply-slow":
            await services.save_attachment("part.png", "image/png", b"partial")
            started.set()
            await asyncio.Event().wait()
        return await original(text)

    monkeypatch.setattr(services, "extract_inline_media", slow_media)
    first = (await chat.submit("slow"))["turn_id"]
    await asyncio.wait_for(started.wait(), 2)
    second = (await chat.submit("next"))["turn_id"]
    done = chat._active[second].task
    if promote:
        assert (await chat.send_now(second))["interrupted_turn_id"] == first
    else:
        assert await chat.stop_active(first)
    await asyncio.wait_for(done, 2)
    assert (await chat.status(first))["status"] == "cancelled"
    assert (await chat.status(second))["status"] == "completed"
    assert not list(settings.attachments_dir.iterdir())
    assert not await services.repo.db.fetchall("SELECT * FROM attachments")


@pytest.mark.parametrize("promote", [True, False])
async def test_order_write_failure_keeps_queue(app, monkeypatch, promote):
    services = app.state.services
    chat = services.chat
    services.hermes = RecordingHermes()
    await chat.submit("first")
    await asyncio.wait_for(services.hermes.started.wait(), 2)
    await chat.submit("second")
    last = (await chat.submit("third"))["turn_id"]
    before = await chat.pending_turns()
    done = chat._active[last].task
    write = chat._write_queue_orders

    async def fail(*args, **kwargs):
        await write(*args, **kwargs)
        raise RuntimeError("rollback")

    monkeypatch.setattr(chat, "_write_queue_orders", fail)
    with pytest.raises(RuntimeError, match="rollback"):
        if promote:
            await chat.send_now(last)
        else:
            await chat.reorder_turns([last])
    assert await chat.pending_turns() == before
    services.hermes.gate.set()
    await asyncio.wait_for(done, 2)
    assert services.hermes.calls == ["first", "second", "third"]


async def test_send_now_target_cancelled_during_event_keeps_running_turn(app, monkeypatch):
    from talaria_server.turns import Conflict

    services = app.state.services
    chat = services.chat
    services.hermes = RecordingHermes()
    first = (await chat.submit("first"))["turn_id"]
    await asyncio.wait_for(services.hermes.started.wait(), 2)
    second = (await chat.submit("second"))["turn_id"]
    first_done = chat._active[first].task
    second_done = chat._active[second].task
    publish = services.bus.publish

    async def cancel_during_publish(event):
        await publish(event)
        if event.type == "chat.queue_reordered":
            assert await chat.stop_active(second)
            await asyncio.wait_for(second_done, 2)

    monkeypatch.setattr(services.bus, "publish", cancel_during_publish)
    with pytest.raises(Conflict, match="停止"):
        await asyncio.wait_for(chat.send_now(second), 3)
    assert not chat._active[first].stop.is_set()
    services.hermes.gate.set()
    await asyncio.wait_for(first_done, 2)
    assert (await chat.status(first))["status"] == "completed"
    assert (await chat.status(second))["status"] == "cancelled"
    assert services.hermes.calls == ["first"]


async def test_cancel_reorder_during_commit_preserves_execution_order(app, monkeypatch):
    services = app.state.services
    chat = services.chat
    services.hermes = RecordingHermes()
    first = (await chat.submit("first"))["turn_id"]
    await asyncio.wait_for(services.hermes.started.wait(), 2)
    second = (await chat.submit("second"))["turn_id"]
    third = (await chat.submit("third"))["turn_id"]
    done = [turn.task for turn in chat._active.values()]
    live = await services.bus.subscribe()
    conn = services.repo.db.conn
    execute = conn.execute
    committing = asyncio.Event()
    release = asyncio.Event()

    async def paused_commit():
        committing.set()
        await release.wait()
        return await execute("COMMIT")

    def intercept(sql, *args, **kwargs):
        if sql == "COMMIT":
            return paused_commit()
        return execute(sql, *args, **kwargs)

    with monkeypatch.context() as patch:
        patch.setattr(conn, "execute", intercept)
        request = asyncio.create_task(chat.reorder_turns([third]))
        try:
            await asyncio.wait_for(committing.wait(), 2)
            request.cancel()
            await asyncio.sleep(0)
            request.cancel()
        finally:
            release.set()
        with pytest.raises(asyncio.CancelledError):
            await asyncio.wait_for(request, 2)

    event = await asyncio.wait_for(live.get(), 2)
    services.bus.unsubscribe(live)
    assert event.type == "chat.queue_reordered"
    assert event.payload["queued_turn_ids"] == [third, second]
    assert [row["turn_id"] for row in await chat.pending_turns()] == [first, third, second]
    services.hermes.gate.set()
    await asyncio.wait_for(asyncio.gather(*done), 2)
    assert services.hermes.calls == ["first", "third", "second"]
