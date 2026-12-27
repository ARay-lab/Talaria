import pytest
from test_messages_api import FakeHermes, happy_events


@pytest.mark.asyncio
async def test_local_commands_do_not_invoke_model(app, client, auth_headers):
    fake = FakeHermes(events=happy_events())
    app.state.services.hermes = fake
    r = await client.get("/api/v1/commands", headers=auth_headers)
    assert r.status_code == 200
    names = {c["name"] for c in r.json()["commands"]}
    assert names == {"new", "status", "help"}
    for cmd in ["/foo", "/compact", "/status\n/foo"]:
        r = await client.post("/api/v1/commands/exec", headers=auth_headers, json={"command": cmd})
        assert r.status_code in (422, 502)
    for cmd in ["/status", "/help"]:
        r = await client.post("/api/v1/commands/exec", headers=auth_headers, json={"command": cmd})
        assert "Talaria" in r.json()["message"]["content_md"]
    assert not fake.calls


@pytest.mark.asyncio
async def test_new_creates_new_segment_and_divider_without_clearing_history(app, client, auth_headers):
    app.state.services.hermes = FakeHermes(events=happy_events())
    await client.post("/api/v1/messages", headers=auth_headers, json={"text": "first"})
    before = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    old_segment = before[0]["segment_id"]

    r = await client.post("/api/v1/commands/exec", headers=auth_headers, json={"command": "/new"})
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
    calls = app.state.services.hermes.calls
    assert calls[0]["session_key"] != calls[1]["session_key"]


@pytest.mark.asyncio
async def test_compact_forwards_command_to_hermes_and_inserts_divider(app, client, auth_headers):
    from unittest.mock import AsyncMock

    app.state.commands.bridge_client = AsyncMock()
    execute = AsyncMock(return_value={"reply": "done", "success": True})
    app.state.commands.execute = execute
    r = await client.post(
        "/api/v1/commands/exec", headers=auth_headers, json={"command": "/compact focus"}
    )
    assert r.status_code == 200
    body = r.json()
    assert execute.call_args.args[0] == "/compact focus"
    assert body["divider"] == {"kind": "compact", "label": "── 上下文已压缩 ──"}


@pytest.mark.asyncio
async def test_command_requires_slash_and_nonempty(client, auth_headers):
    assert (
        await client.post("/api/v1/commands/exec", headers=auth_headers, json={"command": "hi"})
    ).status_code == 422
    assert (
        await client.post("/api/v1/commands/exec", headers=auth_headers, json={"command": "/"})
    ).status_code == 422
