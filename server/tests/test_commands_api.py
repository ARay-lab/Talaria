import pytest
from conftest import parse_sse_text

from test_messages_api import FakeHermes, happy_events


@pytest.mark.asyncio
async def test_list_commands_and_unknown_command_passthrough(app, client, auth_headers):
    fake = FakeHermes(events=happy_events())
    app.state.services.hermes = fake
    r = await client.get("/api/v1/commands", headers=auth_headers)
    assert r.status_code == 200
    names = {c["name"] for c in r.json()["commands"]}
    assert {"new", "compact", "model", "status"}.issubset(names)

    r = await client.post(
        "/api/v1/commands/exec",
        headers=auth_headers,
        json={"command": "/totally-unknown --flag 值"},
    )
    assert r.status_code == 200
    body = r.json()
    assert body["message"]["role"] == "system"
    assert body["message"]["content_md"] == "Hello"
    assert "divider" not in body or body["divider"] is None
    assert fake.calls[-1]["text"] == "/totally-unknown --flag 值"


@pytest.mark.asyncio
async def test_new_creates_new_segment_and_divider_without_clearing_history(app, client, auth_headers):
    app.state.services.hermes = FakeHermes(events=happy_events())
    await client.post("/api/v1/messages", headers=auth_headers, json={"text": "first"})
    before = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    old_segment = before[0]["segment_id"]

    r = await client.post(
        "/api/v1/commands/exec", headers=auth_headers, json={"command": "/new"}
    )
    assert r.status_code == 200
    body = r.json()
    assert body["divider"]["kind"] == "new"
    assert body["divider"]["label"] == "── 新对话段落 ──"
    assert body["segment_id"] != old_segment

    after = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert len(after) == len(before) + 1
    assert after[-1]["content_md"] == "── 新对话段落 ──"
    assert after[-1]["role"] == "system"
    # next message uses the new segment
    await client.post("/api/v1/messages", headers=auth_headers, json={"text": "second"})
    messages = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert messages[-2]["segment_id"] != old_segment


@pytest.mark.asyncio
async def test_compact_forwards_command_to_hermes_and_inserts_divider(app, client, auth_headers):
    fake = FakeHermes(events=happy_events())
    app.state.services.hermes = fake
    r = await client.post(
        "/api/v1/commands/exec", headers=auth_headers, json={"command": "/compact focus"}
    )
    assert r.status_code == 200
    body = r.json()
    assert fake.calls[-1]["text"] == "/compact focus"
    assert body["divider"] == {"kind": "compact", "label": "── 上下文已压缩 ──"}


@pytest.mark.asyncio
async def test_command_requires_slash_and_nonempty(client, auth_headers):
    assert (
        await client.post("/api/v1/commands/exec", headers=auth_headers, json={"command": "hi"})
    ).status_code == 422
    assert (
        await client.post("/api/v1/commands/exec", headers=auth_headers, json={"command": "/"})
    ).status_code == 422
