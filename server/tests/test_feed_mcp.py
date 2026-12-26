import json

import pytest


@pytest.mark.asyncio
async def test_feed_create_list_update_read_and_events(app, client, auth_headers):
    r = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={
            "title": "晨间简报",
            "summary": "今日重点",
            "content_md": "## 三条\n- A\n- B",
            "openui_dsl": 'root = Callout("info", "提示")',
            "source_tag": "cron",
            "priority": "important",
        },
    )
    assert r.status_code == 201
    item = r.json()
    assert item["title"] == "晨间简报"
    assert item["is_read"] is False
    feed_id = item["id"]

    r = await client.get("/api/v1/feed", headers=auth_headers)
    assert r.status_code == 200
    body = r.json()
    assert body["unread_count"] == 1
    assert len(body["items"]) == 1

    r = await client.patch(
        f"/api/v1/feed/{feed_id}",
        headers=auth_headers,
        json={"is_read": True, "is_starred": True},
    )
    assert r.status_code == 200
    assert r.json()["is_read"] is True and r.json()["is_starred"] is True

    r = await client.post(f"/api/v1/feed/{feed_id}/read", headers=auth_headers)
    assert r.status_code == 200 and r.json()["is_read"] is True

    r = await client.patch(
        f"/api/v1/feed/{feed_id}", headers=auth_headers, json={"is_archived": True}
    )
    assert r.json()["is_archived"] is True
    r = await client.get("/api/v1/feed", headers=auth_headers)
    assert r.json()["unread_count"] == 0 and r.json()["items"] == []
    r = await client.get("/api/v1/feed?include_archived=true", headers=auth_headers)
    assert len(r.json()["items"]) == 1

    events = (await client.get("/api/v1/events?since=0", headers=auth_headers)).json()["events"]
    feed_types = [e["type"] for e in events if e["type"].startswith("feed.")]
    assert "feed.created" in feed_types
    assert "feed.updated" in feed_types


@pytest.mark.asyncio
async def test_feed_not_found_and_validation(client, auth_headers):
    assert (
        await client.patch("/api/v1/feed/999", headers=auth_headers, json={"is_read": True})
    ).status_code == 404
    r = await client.post("/api/v1/feed", headers=auth_headers, json={"title": ""})
    assert r.status_code == 422


@pytest.mark.asyncio
async def test_mcp_tools_persist_message_and_feed_and_emit_events(app):
    from talaria_server.mcp.tools import publish_feed_tool, send_message_tool

    feed = await publish_feed_tool(
        app.state.services,
        title="监控告警",
        summary="CPU 92%",
        content_md="持续 5 分钟",
        source_tag="monitor",
        priority="important",
        notify_level="important",
    )
    assert feed["id"]
    assert (await app.state.services.repo.list_feed())[0]["title"] == "监控告警"

    msg = await send_message_tool(
        app.state.services,
        text="记得备份",
        notify_level="urgent",
        openui_dsl='root = Card([Title("备份提醒")])',
    )
    assert msg["role"] == "assistant"
    assert msg["source_type"] == "proactive"

    events = await app.state.services.repo.list_events(0)
    assert [e.type for e in events] == ["feed.created", "chat.proactive"]
    assert events[0].notify["level"] == "important"
    assert events[1].notify["level"] == "urgent"
    assert events[1].payload["message_id"] == msg["id"]


@pytest.mark.asyncio
async def test_mcp_endpoint_requires_bearer_token(client, auth_headers):
    r = await client.post(
        "/mcp",
        json={"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
        headers={"Accept": "application/json, text/event-stream"},
    )
    assert r.status_code == 401
