from __future__ import annotations

import json
from datetime import datetime, timezone

import httpx
import pytest


def _png(width: int = 640, height: int = 360, size: int = 6000) -> bytes:
    data = bytearray(b"\x89PNG\r\n\x1a\n")
    data += b"\x00\x00\x00\rIHDR"
    data += width.to_bytes(4, "big")
    data += height.to_bytes(4, "big")
    data += b"\x08\x06\x00\x00\x00"
    data += b"\x00\x00\x00\x00"
    if len(data) < size:
        data += b"\x00" * (size - len(data))
    return bytes(data)


def _transport(pages=None, images=None, calls=None):
    pages = pages or {}
    images = images or {}

    def handler(request: httpx.Request) -> httpx.Response:
        url = str(request.url)
        if calls is not None:
            calls.append(url)
        if url in pages:
            return httpx.Response(
                200,
                headers={"content-type": "text/html; charset=utf-8"},
                content=pages[url].encode("utf-8"),
            )
        if url in images:
            payload = images[url]
            if isinstance(payload, BaseException):
                raise payload
            if isinstance(payload, httpx.Response):
                return payload
            body, content_type = payload
            return httpx.Response(200, headers={"content-type": content_type}, content=body)
        return httpx.Response(404, headers={"content-type": "text/plain"}, content=b"missing")

    return httpx.MockTransport(handler)


@pytest.mark.asyncio
async def test_feed_publish_auto_extracts_og_image_and_localizes_attachment(app, settings):
    services = app.state.services
    cover = _png()
    html = (
        '<html><head><meta property="og:image" content="/cover.png">'
        '<meta name="twitter:image" content="https://news.example.com/cover.png">'
        "</head><body>story</body></html>"
    )
    services.http_transport = _transport(
        pages={"https://news.example.com/story": html},
        images={"https://news.example.com/cover.png": (cover, "image/png")},
    )

    item, event = await services.publish_feed(
        title="自动抓图动态",
        summary="两句话讲清重点。",
        content_md="更多说明",
        source_urls=["https://news.example.com/story"],
    )
    assert item["source_urls"] == ["https://news.example.com/story"]
    assert len(item["media"]) == 1
    media = item["media"][0]
    assert set(media) >= {"id", "url", "filename", "mime_type", "size", "kind"}
    assert media["kind"] == "image"
    assert media["url"] == f"/api/v1/attachments/{media['id']}"
    assert media["mime_type"] == "image/png"
    assert (settings.attachments_dir / f"{media['id']}.png").is_file()
    assert await services.repo.get_attachment(media["id"]) is not None
    assert event.payload["feed_item"]["media"] == item["media"]
    assert event.payload["feed_item"]["source_urls"] == item["source_urls"]

    # The same media is returned by repository listing and persisted in DB.
    listed = await services.repo.list_feed()
    assert listed[0]["media"] == item["media"]


@pytest.mark.asyncio
async def test_feed_publish_auto_media_failures_degrade_gracefully(app, settings):
    services = app.state.services
    calls: list[str] = []
    cover = _png()
    pages = {
        "https://news.example.com/small": '<meta property="og:image" content="/small.png">',
        "https://news.example.com/nonimg": '<meta property="og:image" content="/doc.png">',
        "https://news.example.com/slow": '<meta property="og:image" content="/slow.png">',
        "https://news.example.com/logo": '<meta property="og:image" content="/logo.png">',
        "https://news.example.com/missing": "no image here",
    }
    images = {
        "https://news.example.com/small.png": (_png(size=1000), "image/png"),
        "https://news.example.com/doc.png": (b"not an image", "text/plain"),
        "https://news.example.com/slow.png": httpx.ReadTimeout("timeout"),
        "https://news.example.com/logo.png": (cover, "image/png"),
    }
    services.http_transport = _transport(pages=pages, images=images, calls=calls)

    for index, url in enumerate(
        [
            "https://news.example.com/small",
            "https://news.example.com/nonimg",
            "https://news.example.com/slow",
            "https://news.example.com/logo",
            "https://news.example.com/missing",
        ]
    ):
        item, _ = await services.publish_feed(
            title=f"降级动态 {index}", summary="优雅降级", source_urls=[url]
        )
        assert item["media"] == []
        assert item["source_urls"] == [url]

    before = len(calls)
    private_item, _ = await services.publish_feed(
        title="私网拒绝", summary="SSRF", source_urls=["http://127.0.0.1/story"]
    )
    assert private_item["media"] == []
    assert len(calls) == before

    private_item2, _ = await services.publish_feed(
        title="私网拒绝 2", summary="SSRF", source_urls=["http://10.0.0.1/story"]
    )
    assert private_item2["media"] == []
    assert len(calls) == before


@pytest.mark.asyncio
async def test_feed_publish_localizes_explicit_external_media_and_keeps_failed_original(
    app, settings
):
    services = app.state.services
    image = _png(size=200)
    services.http_transport = _transport(
        images={"https://cdn.example.com/pic.png": (image, "image/png")}
    )
    item, _ = await services.publish_feed(
        title="显式外链配图",
        summary="摘要",
        media=[
            {"kind": "image", "url": "https://cdn.example.com/pic.png", "alt": "封面"},
            {"kind": "image", "url": "https://cdn.example.com/missing.png"},
            {"kind": "image", "url": "/api/v1/attachments/local-id", "filename": "local.png"},
        ],
    )
    assert len(item["media"]) == 3
    localized, failed, relative = item["media"]
    assert localized["url"] == f"/api/v1/attachments/{localized['id']}"
    assert localized["alt"] == "封面"
    assert localized["kind"] == "image"
    assert failed["url"] == "https://cdn.example.com/missing.png"
    assert relative["url"] == "/api/v1/attachments/local-id"
    assert relative["filename"] == "local.png"


@pytest.mark.asyncio
async def test_feed_source_urls_roundtrip_rest_and_events(app, client, settings, auth_headers):
    settings.media_fetch_enabled = False
    source_urls = ["https://example.com/a?utm_source=x", "https://example.com/b"]
    created = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={
            "title": "来源透传",
            "summary": "短帖",
            "source_urls": source_urls,
        },
    )
    assert created.status_code == 201
    item = created.json()
    assert item["source_urls"] == source_urls

    listing = (await client.get("/api/v1/feed", headers=auth_headers)).json()["items"]
    assert listing[0]["source_urls"] == source_urls

    patched = await client.patch(
        f"/api/v1/feed/{item['id']}", headers=auth_headers, json={"is_read": True}
    )
    assert patched.status_code == 200
    assert patched.json()["source_urls"] == source_urls

    events = (await client.get("/api/v1/events?since=0", headers=auth_headers)).json()["events"]
    created_event = [e for e in events if e["type"] == "feed.created"][-1]
    updated_event = [e for e in events if e["type"] == "feed.updated"][-1]
    assert created_event["payload"]["feed_item"]["source_urls"] == source_urls
    assert updated_event["payload"]["feed_item"]["source_urls"] == source_urls

    invalid = await client.post(
        "/api/v1/feed",
        headers=auth_headers,
        json={"title": "非法来源", "source_urls": ["javascript:alert(1)"]},
    )
    assert invalid.status_code == 422


@pytest.mark.asyncio
async def test_feed_autonomy_prompt_and_finalize_auto_fetch(app, settings):
    services = app.state.services
    prompt = await services.feed_autonomy._build_prompt(max_items=2)
    assert "2-4 句" in prompt
    assert "sources" in prompt
    assert '"media": []' not in prompt
    assert "https://..." in prompt

    cover = _png()
    html = '<meta property="og:image" content="https://img.example.com/cover.png">'
    services.http_transport = _transport(
        pages={"https://story.example.com/a": html},
        images={"https://img.example.com/cover.png": (cover, "image/png")},
    )
    payload = json.dumps(
        {
            "items": [
                {
                    "title": "自动抓图动态",
                    "topic": "ai",
                    "summary": "两句话讲清重点，附带来源。",
                    "content_md": "简短补充",
                    "media": [],
                    "sources": ["https://story.example.com/a"],
                }
            ]
        },
        ensure_ascii=False,
    )

    class FakeFeedHermes:
        async def feed_generation_turn(self, prompt, *, conversation, instructions=None):
            return payload

        async def close(self):
            pass

    services.feed_autonomy.hermes = FakeFeedHermes()
    services.feed_autonomy.clock = lambda: datetime(2026, 12, 30, 4, 0, tzinfo=timezone.utc)
    run = await services.feed_autonomy.run_auto()
    assert run["status"] == "completed"
    assert run["published_count"] == 1
    feed = await services.repo.list_feed()
    assert feed[0]["source_urls"] == ["https://story.example.com/a"]
    assert len(feed[0]["media"]) == 1
    assert feed[0]["media"][0]["url"].startswith("/api/v1/attachments/")
    assert (settings.attachments_dir / f"{feed[0]['media'][0]['id']}.png").is_file()


@pytest.mark.parametrize("mute_during_fetch", [True, False])
async def test_filter_before_fetch_and_recheck_before_commit(app, settings, mute_during_fetch):
    services = app.state.services
    feed = services.feed_autonomy
    url = "https://example.com/story"
    item = dict(title="News", summary="Short news", topic="ai", sources=[url])
    calls = []

    class Hermes:
        async def feed_generation_turn(self, *args, **kwargs):
            return json.dumps({"items": [item, item]})

        async def close(self):
            pass

    async def fetch(request):
        calls.append(request.url.path)
        if request.url.path == "/story":
            return httpx.Response(200, headers={"content-type": "text/html"},
                                  text='<img src="/pic.png">')
        if mute_during_fetch:
            await feed.update_preferences(add_muted=["ai"])
        return httpx.Response(200, headers={"content-type": "image/png"}, content=_png())

    services.http_transport = httpx.MockTransport(fetch)
    feed.hermes = Hermes()
    feed.clock = lambda: datetime(2026, 12, 30, 4, 0, tzinfo=timezone.utc)
    run = await feed.run_auto()
    assert calls == ["/story", "/pic.png"]
    expected = 0 if mute_during_fetch else 1
    assert run["published_count"] == expected
    assert len(list(settings.attachments_dir.iterdir())) == expected
    assert len(await services.repo.db.fetchall("SELECT * FROM attachments")) == expected


async def test_no_more_than_twelve_image_attempts(app):
    services = app.state.services
    url = "https://example.com/story"
    html = "".join(f'<img src="/{i}.png">' for i in range(50))
    calls = []
    services.http_transport = _transport(pages={url: html}, calls=calls)
    assert await services.prepare_feed_media(source_urls=[url]) == []
    assert len(calls) == 13


async def test_autonomy_uses_original_url_for_fetch_and_normalized_key_for_duplicates(app, monkeypatch):
    from talaria_server.feed_autonomy import POLICY_DEFAULTS

    # Allow both candidates through the quota check to exercise URL deduplication.
    monkeypatch.setitem(POLICY_DEFAULTS, "max_items_per_auto_run", 2)
    services = app.state.services
    feed = services.feed_autonomy
    raw = "https://example.com/story/?z=1&b=a%20b&utm_source=test#section"
    duplicate = "https://example.com/story?b=a+b&z=1"
    image = "https://example.com/story/cover.png"
    calls = []
    services.http_transport = _transport(
        pages={raw: '<img src="cover.png">'}, images={image: (_png(), "image/png")}, calls=calls
    )

    class Hermes:
        async def feed_generation_turn(self, *args, **kwargs):
            return json.dumps({"items": [
                {"title": "First", "sources": [raw, duplicate]},
                {"title": "Duplicate", "sources": [duplicate]},
            ]})

        async def close(self):
            pass

    feed.hermes = Hermes()
    feed.clock = lambda: datetime(2026, 12, 30, 4, 0, tzinfo=timezone.utc)
    run = await feed.run_auto()
    assert run["published_count"] == 1
    assert run["details"]["filtered"]["duplicate_url"] == 1
    item, = await services.repo.list_feed()
    assert item["source_urls"] == [raw]
    assert calls == [raw, image]
    assert len(item["media"]) == 1
