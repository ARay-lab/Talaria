import pytest
from test_messages_api import FakeHermes, happy_events


@pytest.mark.asyncio
async def test_attachment_upload_download_auth_and_size_limit(app, client, auth_headers, settings):
    r = await client.post(
        "/api/v1/attachments",
        headers=auth_headers,
        files={"file": ("note.txt", b"hello attachment", "text/plain")},
    )
    assert r.status_code == 201
    meta = r.json()
    assert meta["filename"] == "note.txt"
    assert meta["mime_type"] == "text/plain"
    assert meta["size"] == 16
    assert meta["url"] == f"/api/v1/attachments/{meta['id']}"

    assert (await client.get(meta["url"])).status_code == 401
    download = await client.get(meta["url"], headers=auth_headers)
    assert download.status_code == 200
    assert download.content == b"hello attachment"
    assert "attachment" in download.headers.get("content-disposition", "")

    settings.max_attachment_bytes = 4
    too_big = await client.post(
        "/api/v1/attachments",
        headers=auth_headers,
        files={"file": ("big.bin", b"12345", "application/octet-stream")},
    )
    assert too_big.status_code == 413


@pytest.mark.asyncio
async def test_attachment_defaults_to_5mb_and_guesses_mime_for_octet_stream(
    app, client, auth_headers
):
    from talaria_server.config import Settings

    assert Settings().max_attachment_bytes == 5 * 1024 * 1024

    r = await client.post(
        "/api/v1/attachments",
        headers=auth_headers,
        files={"file": ("alipay.csv", "时间,金额\n2026-12-28,12.5\n".encode("gb18030"), "application/octet-stream")},
    )
    assert r.status_code == 201
    meta = r.json()
    assert meta["mime_type"] == "text/csv"
    assert meta["kind"] == "file"

    xlsx = await client.post(
        "/api/v1/attachments",
        headers=auth_headers,
        files={"file": ("wechat.xlsx", b"PK\x03\x04fake-xlsx", "application/octet-stream")},
    )
    assert xlsx.status_code == 201
    assert xlsx.json()["kind"] == "file"

    gz = await client.post(
        "/api/v1/attachments",
        headers=auth_headers,
        files={"file": ("report.csv.gz", b"\x1f\x8b\x08\x00fake-gzip", "application/octet-stream")},
    )
    assert gz.status_code == 201
    assert gz.json()["mime_type"] == "application/gzip"
    assert gz.json()["kind"] == "file"

    gbk_bytes = "时间,金额\n2026-12-28,12.5\n".encode("gb18030")
    gbk = await client.post(
        "/api/v1/attachments",
        headers=auth_headers,
        files={"file": ("bill.csv", gbk_bytes, "text/csv; charset=gb18030")},
    )
    assert gbk.status_code == 201
    gbk_meta = gbk.json()
    assert gbk_meta["mime_type"] == "text/csv; charset=gb18030"
    dl = await client.get(gbk_meta["url"], headers=auth_headers)
    assert dl.status_code == 200
    assert dl.content == gbk_bytes
    assert "charset=gb18030" in dl.headers.get("content-type", "").lower()
    assert "charset=utf-8" not in dl.headers.get("content-type", "").lower()


@pytest.mark.asyncio
async def test_share_to_chat_saves_message_and_runs_background_turn(app, client, auth_headers):
    fake = FakeHermes(events=happy_events())
    app.state.services.hermes = fake
    r = await client.post(
        "/api/v1/share",
        headers=auth_headers,
        json={"target": "chat", "text": "看这个链接", "url": "https://example.com", "note": "稍后读"},
    )
    assert r.status_code == 202
    body = r.json()
    assert body["target"] == "chat"
    assert "https://example.com" in body["message"]["content_md"]
    assert "稍后读" in body["message"]["content_md"]
    assert body["message"]["source_type"] == "share"

    assert [e async for e in app.state.services.chat.stream(body["turn_id"])]
    msgs = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assert msgs[-1]["content_md"] == "Hello"
    assert fake.calls


@pytest.mark.asyncio
async def test_share_to_feed_and_unknown_target(app, client, auth_headers):
    r = await client.post(
        "/api/v1/share",
        headers=auth_headers,
        json={"target": "feed", "text": "值得收藏", "url": "https://example.org/a"},
    )
    assert r.status_code == 202
    item = r.json()["feed_item"]
    assert "example.org" in item["content_md"]

    r = await client.post("/api/v1/share", headers=auth_headers, json={"target": "bogus", "text": "x"})
    assert r.status_code == 422


@pytest.mark.asyncio
async def test_share_dedupes_url_already_contained_in_text(app, client, auth_headers):
    r = await client.post(
        "/api/v1/share",
        headers=auth_headers,
        json={
            "target": "feed",
            "text": "值得读的文章 https://example.com/post",
            "url": "https://example.com/post",
        },
    )
    assert r.status_code == 202
    content = r.json()["feed_item"]["content_md"]
    assert content.count("https://example.com/post") == 1


@pytest.mark.asyncio
async def test_interactions_record_and_dispatch_event(app, client, auth_headers):
    r = await client.post(
        "/api/v1/interactions",
        headers=auth_headers,
        json={"card_id": "card-1", "action_id": "restart", "payload": {"service": "jellyfin"}},
    )
    assert r.status_code == 201
    body = r.json()
    assert body["card_id"] == "card-1"
    assert body["action_id"] == "restart"
    assert body["id"]

    events = (await client.get("/api/v1/events?since=0", headers=auth_headers)).json()["events"]
    assert events[-1]["type"] == "interaction.created"
    assert events[-1]["payload"]["payload"]["service"] == "jellyfin"

    r = await client.post("/api/v1/interactions", headers=auth_headers, json={"card_id": "card-1"})
    assert r.status_code == 422


@pytest.mark.asyncio
async def test_profile_get_and_patch(app, client, auth_headers):
    await client.post("/api/v1/feed", headers=auth_headers, json={"title": "unread"})
    r = await client.get("/api/v1/profile", headers=auth_headers)
    assert r.status_code == 200
    profile = r.json()
    assert profile["assistant"]["name"]
    assert profile["unread_feed_count"] == 1
    assert profile["theme"]["mode"] in {"system", "light", "dark"}

    r = await client.patch(
        "/api/v1/profile",
        headers=auth_headers,
        json={"assistant": {"name": "飞鞋", "avatar_url": "https://example.com/a.png"}},
    )
    assert r.status_code == 200
    assert r.json()["assistant"]["name"] == "飞鞋"
    r = await client.get("/api/v1/profile", headers=auth_headers)
    assert r.json()["assistant"]["avatar_url"] == "https://example.com/a.png"
