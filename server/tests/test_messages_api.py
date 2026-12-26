import asyncio
import json
from contextlib import suppress

import pytest
from conftest import parse_sse_text

from talaria_server.hermes.parser import HermesEvent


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
        HermesEvent(kind="tool_started", tool_name="terminal", tool_call_id="c1", arguments='{"cmd":"ls"}'),
        HermesEvent(kind="tool_completed", tool_name="terminal", tool_call_id="c1", output="ok"),
        HermesEvent(kind="delta", text="lo"),
        HermesEvent(kind="completed", text="Hello", response_id="resp_1"),
    ]


@pytest.mark.asyncio
async def test_send_message_streams_events_persists_messages_and_appends_core_events(app, client, auth_headers):
    app.state.services.hermes = FakeHermes(events=happy_events())
    r = await client.post("/api/v1/messages", headers=auth_headers, json={"text": "你好"})
    assert r.status_code == 200
    assert r.headers["content-type"].startswith("text/event-stream")
    events = parse_sse_text(r.text)
    types = [e["data"].get("type") for e in events]
    assert types[0] == "message.user"
    assert "message.delta" in types
    assert "tool.progress" in types
    assert types[-1] == "message.completed"
    assert "".join(e["data"].get("delta", "") for e in events if e["data"].get("type") == "message.delta") == "Hello"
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
    assert app.state.services.hermes.calls[0]["message_id"] == str(msgs[0]["id"])
    assert app.state.services.hermes.calls[0]["segment_external_id"]


@pytest.mark.asyncio
async def test_failed_hermes_turn_persists_system_error_and_sse_does_not_crash(app, client, auth_headers):
    app.state.services.hermes = FakeHermes(fail_with="upstream down")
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
async def test_disconnected_sse_client_persists_terminal_error(app):
    hermes = BlockingHermes()
    app.state.services.hermes = hermes
    gen = app.state.services.chat.stream_new_message("hello")
    first = await gen.__anext__()
    second = await gen.__anext__()
    assert first["type"] == "message.user"
    assert second["type"] == "message.delta"
    await gen.aclose()

    msgs = await app.state.repo.list_messages()
    assert [m["role"] for m in msgs] == ["user", "assistant"]
    assert msgs[-1]["source_type"] == "system"
    assert "Hermes" in msgs[-1]["content_md"]
    assert not app.state.services.chat._active
    events = await app.state.repo.list_events(since=0)
    assert "chat.error" in [e.type for e in events]


@pytest.mark.asyncio
async def test_cancelled_turn_persists_terminal_error(app):
    hermes = BlockingHermes()
    app.state.services.hermes = hermes

    async def consume():
        async for _ in app.state.services.chat.stream_new_message("hello"):
            pass

    task = asyncio.create_task(consume())
    await asyncio.wait_for(hermes.started.wait(), timeout=2)
    await asyncio.sleep(0)
    task.cancel()
    with suppress(asyncio.CancelledError):
        await task

    msgs = await app.state.repo.list_messages()
    assert [m["role"] for m in msgs] == ["user", "assistant"]
    assert msgs[-1]["source_type"] == "system"
    assert "Hermes" in msgs[-1]["content_md"]
    assert not app.state.services.chat._active
    events = await app.state.repo.list_events(since=0)
    assert "chat.error" in [e.type for e in events]


@pytest.mark.asyncio
async def test_disconnected_before_turn_starts_persists_terminal_error(app):
    hermes = BlockingHermes()
    app.state.services.hermes = hermes
    gen = app.state.services.chat.stream_new_message("hello")
    first = await gen.__anext__()
    assert first["type"] == "message.user"
    await gen.aclose()

    msgs = await app.state.repo.list_messages()
    assert [m["role"] for m in msgs] == ["user", "assistant"]
    assert msgs[-1]["source_type"] == "system"
    assert "Hermes" in msgs[-1]["content_md"]
    assert not app.state.services.chat._active
    assert not hermes.started.is_set()
    events = await app.state.repo.list_events(since=0)
    assert "chat.error" in [e.type for e in events]


@pytest.mark.asyncio
async def test_cancelled_during_terminal_persist_still_saves_assistant(app):
    app.state.services.hermes = FakeHermes(
        events=[HermesEvent(kind="completed", text="done", response_id="r1")]
    )
    repo = app.state.repo
    original_add_message = repo.add_message
    blocked = asyncio.Event()
    release = asyncio.Event()
    calls = 0

    async def delayed_add_message(*args, **kwargs):
        nonlocal calls
        calls += 1
        if calls == 2:
            blocked.set()
            await release.wait()
        return await original_add_message(*args, **kwargs)

    repo.add_message = delayed_add_message

    async def consume():
        async for _ in app.state.services.chat.stream_new_message("hello"):
            pass

    task = asyncio.create_task(consume())
    await asyncio.wait_for(blocked.wait(), timeout=2)
    task.cancel()
    release.set()
    with suppress(asyncio.CancelledError):
        await task

    msgs = await repo.list_messages()
    assert [m["role"] for m in msgs] == ["user", "assistant"]
    assert msgs[-1]["content_md"] == "done"
    assert msgs[-1]["source_type"] == "agent"
    events = await repo.list_events(since=0)
    assert "chat.message" in [e.type for e in events]
    assert not app.state.services.chat._active
