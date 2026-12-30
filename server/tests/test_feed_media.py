import pytest


@pytest.mark.asyncio
async def test_feed_create_resolves_attachment_ids_into_media_and_stays_backward_compatible(
    app, client, auth_headers
):
    upload = await client.post(
        "/api/v1/attachments",
        headers=auth_headers,
        files={"file": ("cover.png", b"\x89PNG\r\n\x1a\ncover", "image/png")},
    )
    assert upload.status_code == 201
    att = upload.json()

    created = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={
            "title": "带托管配图",
            "summary": "配图来自附件",
            "attachment_ids": [att["id"]],
            "topic": "reading",
        },
    )
    assert created.status_code == 201
    body = created.json()
    assert body["topic"] == "reading"
    assert len(body["media"]) == 1
    media = body["media"][0]
    assert media == {
        "id": att["id"],
        "url": f"/api/v1/attachments/{att['id']}",
        "filename": "cover.png",
        "mime_type": "image/png",
        "size": len(b"\x89PNG\r\n\x1a\ncover"),
        "kind": "image",
    }

    listed = (await client.get("/api/v1/feed", headers=auth_headers)).json()
    assert listed["items"][0]["media"] == body["media"]

    legacy = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={"title": "无配图旧请求"},
    )
    assert legacy.status_code == 201
    assert legacy.json()["media"] == []


@pytest.mark.asyncio
async def test_feed_create_accepts_safe_external_and_site_relative_media(
    app, client, auth_headers
):
    media = [
        {"kind": "image", "url": "https://cdn.example.com/photo.jpg", "alt": "山景"},
        {"kind": "image", "url": "http://example.com/photo.png"},
        {
            "kind": "image",
            "url": "/api/v1/attachments/abc-123",
            "filename": "local.png",
        },
    ]
    created = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={"title": "外链配图", "media": media},
    )
    assert created.status_code == 201
    stored = created.json()["media"]
    assert [item["url"] for item in stored] == [item["url"] for item in media]
    assert stored[0]["alt"] == "山景"
    assert stored[2]["filename"] == "local.png"


@pytest.mark.asyncio
@pytest.mark.parametrize(
    "bad_url",
    [
        "javascript:alert(1)",
        "file:///etc/passwd",
        "data:image/png;base64,AAAA",
        "//evil.example.com/a.png",
        "/api/v1/other/thing",
        "ftp://example.com/a.png",
    ],
)
async def test_feed_create_rejects_unsafe_media_urls(app, client, auth_headers, bad_url):
    created = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={
            "title": "非法配图",
            "media": [{"kind": "image", "url": bad_url}],
        },
    )
    assert created.status_code == 422
    assert (await app.state.repo.list_feed()) == []


@pytest.mark.asyncio
async def test_feed_create_rejects_unknown_attachment_id(app, client, auth_headers):
    created = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={
            "title": "附件不存在",
            "attachment_ids": ["does-not-exist"],
        },
    )
    assert created.status_code == 422
    assert "Unknown attachment" in created.json()["detail"]
    assert (await app.state.repo.list_feed()) == []


@pytest.mark.asyncio
async def test_mcp_publish_feed_resolves_attachments_and_validates_media(app, client, auth_headers):
    from talaria_server.mcp.tools import publish_feed_tool

    upload = await client.post(
        "/api/v1/attachments",
        headers=auth_headers,
        files={"file": ("chart.png", b"\x89PNG\r\n\x1a\nchart", "image/png")},
    )
    assert upload.status_code == 201
    att = upload.json()

    item = await publish_feed_tool(
        app.state.services,
        title="MCP 配图",
        summary="带附件与外链",
        topic="ai",
        attachment_ids=[att["id"], att["id"]],
        media=[{"kind": "image", "url": "https://example.com/arch.png", "alt": "架构"}],
    )
    assert [m["url"] for m in item["media"]] == [
        "https://example.com/arch.png",
        f"/api/v1/attachments/{att['id']}",
    ]
    assert item["media"][1]["filename"] == "chart.png"
    assert item["media"][1]["kind"] == "image"

    plain = await publish_feed_tool(app.state.services, title="MCP 无配图")
    assert plain["media"] == []

    with pytest.raises(ValueError):
        await publish_feed_tool(
            app.state.services, title="MCP 非法外链", media=[{"url": "javascript:alert(1)"}]
        )
    with pytest.raises(ValueError):
        await publish_feed_tool(
            app.state.services, title="MCP 缺失附件", attachment_ids=["missing-att"]
        )


@pytest.mark.asyncio
async def test_mcp_publish_feed_schema_exposes_media_parameters(app):
    tools = {tool.name: tool for tool in await app.state.mcp.list_tools()}
    schema = tools["talaria_publish_feed"].input_schema
    properties = schema.get("properties", {})
    assert "attachment_ids" in properties
    assert "media" in properties


@pytest.mark.asyncio
async def test_external_media_id_does_not_replace_attachment_lookup(app, client, auth_headers):
    external = {"id": "missing", "url": "https://example.com/image.jpg"}
    payload = {"title": "同名媒体", "media": [external], "attachment_ids": ["missing"]}
    response = await client.post("/api/v1/feed", headers=auth_headers, json=payload)
    assert response.status_code == 422
    assert await app.state.repo.list_feed() == []

    upload = await client.post(
        "/api/v1/attachments",
        headers=auth_headers,
        files={"file": ("cover.png", b"\x89PNG\r\n\x1a\ncover", "image/png")},
    )
    attachment_id = upload.json()["id"]
    external["id"] = attachment_id
    payload["attachment_ids"] = [attachment_id, attachment_id]
    response = await client.post("/api/v1/feed", headers=auth_headers, json=payload)
    assert response.status_code == 201
    assert [item["url"] for item in response.json()["media"]] == [
        external["url"], f"/api/v1/attachments/{attachment_id}"
    ]
