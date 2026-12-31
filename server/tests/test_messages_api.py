from conftest import use_fake_acp
import asyncio
from contextlib import suppress

import pytest
from conftest import parse_sse_text
from talaria_server.hermes import HermesEvent


class FakeHermes:
    def __init__(self, events=None, fail_with=None, wait_event=None):
        self.events = events or []
        self.fail_with = fail_with
        self.wait_event = wait_event
        self.calls = []
        self.stopped = []

    async def stream_turn(self, text, **kwargs):
        self.calls.append({"text": text, **kwargs})
        if self.wait_event is not None:
            await self.wait_event.wait()
        if self.fail_with:
            raise RuntimeError(self.fail_with)
        for event in self.events:
            yield event

    async def stop(self, response_id):
        self.stopped.append(response_id)
        return True


class BlockingHermes:
    """Yields one delta then never completes, for disconnect/cancel tests."""

    def __init__(self):
        self.started = asyncio.Event()

    async def stream_turn(self, text, **kwargs):
        yield HermesEvent(kind="delta", text="partial")
        self.started.set()
        await asyncio.Event().wait()

    async def stop(self, response_id):
        return True


def happy_events():
    return [
        HermesEvent(kind="delta", text="Hel"),
        HermesEvent(
            kind="tool_started", tool_name="terminal", tool_call_id="c1", arguments='{"cmd":"ls"}'
        ),
        HermesEvent(kind="tool_completed", tool_name="terminal", tool_call_id="c1", output="ok"),
        HermesEvent(kind="delta", text="lo"),
        HermesEvent(kind="completed", text="Hello", response_id="resp_1"),
    ]


@pytest.mark.asyncio
async def test_send_message_streams_events_persists_messages_and_appends_core_events(
    app, client, auth_headers
):
    fake = use_fake_acp(app.state.services, FakeHermes(events=happy_events()))
    r = await client.post("/api/v1/messages", headers=auth_headers, json={"text": "你好"})
    assert r.status_code == 200
    assert r.headers["content-type"].startswith("text/event-stream")
    events = parse_sse_text(r.text)
    types = [e["data"].get("type") for e in events]
    assert types[0] == "message.user"
    assert "message.delta" in types
    assert "tool.progress" in types
    assert types[-1] == "message.completed"
    assert (
        "".join(e["data"].get("delta", "") for e in events if e["data"].get("type") == "message.delta")
        == "Hello"
    )
    completed = events[-1]["data"]["message"]
    assert completed["role"] == "assistant"
    assert completed["content_md"] == "Hello"
    assert any(t.get("name") == "terminal" for t in completed["tool_trace"])

    r = await client.get("/api/v1/messages", headers=auth_headers)
    assert r.status_code == 200
    msgs = r.json()["messages"]
    assert [m["role"] for m in msgs] == ["user", "assistant"]
    assert msgs[0]["content_md"] == "你好"
    assert msgs[1]["content_md"] == "Hello"
    assert msgs[1]["tool_trace"][0]["name"] == "terminal"

    r = await client.get("/api/v1/events?since=0", headers=auth_headers)
    event_types = [e["type"] for e in r.json()["events"]]
    assert "chat.message" in event_types
    assert event_types.count("chat.message") >= 2
    assert fake.calls[0]["session_id"] == str(msgs[0]["segment_id"])


@pytest.mark.asyncio
async def test_failed_hermes_turn_persists_system_error_and_sse_does_not_crash(
    app, client, auth_headers
):
    use_fake_acp(app.state.services, FakeHermes(fail_with="upstream down"))
    r = await client.post("/api/v1/messages", headers=auth_headers, json={"text": "hi"})
    assert r.status_code == 200
    types = [e["data"].get("type") for e in parse_sse_text(r.text)]
    assert types[-1] == "message.failed"

    r = await client.get("/api/v1/messages", headers=auth_headers)
    msgs = r.json()["messages"]
    assert msgs[-1]["role"] == "assistant"
    assert msgs[-1]["source_type"] == "system"
    assert "upstream down" in msgs[-1]["content_md"]

    r = await client.get("/api/v1/events?since=0", headers=auth_headers)
    assert "chat.error" in [e["type"] for e in r.json()["events"]]


@pytest.mark.asyncio
async def test_message_validation_and_auth(client, auth_headers):
    assert (await client.post("/api/v1/messages", json={"text": "x"})).status_code == 401
    r = await client.post("/api/v1/messages", headers=auth_headers, json={"text": "   "})
    assert r.status_code == 422
    r = await client.get("/api/v1/messages", headers=auth_headers)
    assert r.json()["messages"] == []


@pytest.mark.asyncio
async def test_stop_without_active_turn_is_idempotent(client, auth_headers):
    r1 = await client.post("/api/v1/messages/stop", headers=auth_headers)
    assert r1.status_code == 200
    assert r1.json() == {"stopped": False}
    r2 = await client.post("/api/v1/messages/stop", headers=auth_headers)
    assert r2.json() == {"stopped": False}


@pytest.mark.asyncio
async def test_unsupported_attachment_reference_is_rejected(client, auth_headers):
    r = await client.post(
        "/api/v1/messages",
        headers=auth_headers,
        json={"text": "see file", "attachment_ids": ["does-not-exist"]},
    )
    assert r.status_code == 422


@pytest.mark.asyncio
async def test_detached_stream_reconnect_and_idempotency(app, client, auth_headers):
    release = asyncio.Event()
    fake = FakeHermes(events=happy_events(), wait_event=release)
    use_fake_acp(app.state.services, fake)
    chat = app.state.services.chat
    first = await chat.submit("hello", client_request_id="req1")
    stream = chat.stream(first["turn_id"])
    assert (await anext(stream))["type"] == "message.user"
    await stream.aclose()
    duplicate = await chat.submit("hello", client_request_id="req1")
    assert first["turn_id"] == duplicate["turn_id"]
    release.set()
    r = await client.get(f"/api/v1/turns/{first['turn_id']}/stream?since=1", headers=auth_headers)
    assert parse_sse_text(r.text)[-1]["event"] == "message.completed"
    assert len(fake.calls) == 1
    assert len(await app.state.repo.list_messages()) == 2
    assert (await app.state.repo.list_events())[-1].notify["level"] == "normal"


@pytest.mark.asyncio
async def test_targeted_stop_and_queue(app, client, auth_headers):
    fake = BlockingHermes()
    use_fake_acp(app.state.services, fake)
    chat = app.state.services.chat
    first = await chat.submit("hello")
    await asyncio.wait_for(fake.started.wait(), 2)
    next_turn = await chat.submit("next")
    assert (await client.post("/api/v1/messages/stop", headers=auth_headers)).status_code == 409
    fake = use_fake_acp(app.state.services, FakeHermes(events=happy_events()))
    assert await chat.stop_active(first["turn_id"])
    frames = [e async for e in chat.stream(next_turn["turn_id"])]
    assert frames[-1]["type"] == "message.completed"
    stopped = await chat.status(first["turn_id"])
    assert stopped["status"] == "cancelled"
    assert "partial" in stopped["result"]["content_md"]
    assert not await chat.stop_active(first["turn_id"])


@pytest.mark.asyncio
async def test_cancelled_subscription_during_terminal_persist(app):
    use_fake_acp(app.state.services, FakeHermes(events=happy_events()))
    repo = app.state.repo
    original = repo.add_message
    blocked, release = asyncio.Event(), asyncio.Event()

    async def delayed(*args, **kwargs):
        if args[1] == "assistant":
            blocked.set()
            await release.wait()
        return await original(*args, **kwargs)

    repo.add_message = delayed
    chat = app.state.services.chat
    tid = (await chat.submit("hello"))["turn_id"]

    async def consume():
        return [event async for event in chat.stream(tid)]

    task = asyncio.create_task(consume())
    await asyncio.wait_for(blocked.wait(), 2)
    task.cancel()
    release.set()
    with suppress(asyncio.CancelledError):
        await task
    await consume()
    assert (await chat.status(tid))["result"]["content_md"] == "Hello"
    assert len(await repo.list_messages()) == 2


async def test_history_pages_use_physical_ids_before_pairing_replies(app, client, auth_headers):
    repo = app.state.repo
    segment = (await repo.get_or_create_active_segment())["id"]
    for i in range(7):
        await repo.add_message(segment, "assistant" if i == 6 else "user", str(i))
    async with repo.db.transaction() as conn:
        await conn.execute(
            "INSERT INTO turns(turn_id,request_id,status,result_id) VALUES(1,'a','completed',7)"
        )

    async def page(**params):
        r = await client.get("/api/v1/messages", headers=auth_headers, params={"limit": 3, **params})
        assert r.status_code == 200
        data = r.json()
        return [m["id"] for m in data["messages"]], data

    ids, newest = await page()
    assert ids == [7, 5, 6] and newest["has_more"]
    ids, older = await page(before_id=min(ids))
    assert ids == [2, 3, 4] and older["has_more"] and "pending" not in older
    ids, oldest = await page(before_id=min(ids))
    assert ids == [1] and not oldest["has_more"]
    ids, delta = await page(after_id=2)
    assert ids == [3, 4, 5] and delta["has_more"]
    ids, last = await page(after_id=max(ids))
    assert ids == [7, 6] and not last["has_more"]
    r = await client.get("/api/v1/messages?after_id=2&before_id=4", headers=auth_headers)
    assert r.status_code == 422
