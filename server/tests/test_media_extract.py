from __future__ import annotations

from conftest import use_fake_acp
import asyncio
import json
import os
from datetime import datetime
from pathlib import Path

import httpx
import pytest

from talaria_server.hermes import HermesEvent
from talaria_server.media_extract import fetch_url_limited, find_media_markers
from test_messages_api import FakeHermes
from test_wakeup import SHANGHAI, _configure, _setup


PNG_BYTES = b"\x89PNG\r\n\x1a\n" + b"payload" * 64


def _prepare_root(settings, tmp_path: Path) -> Path:
    allowed = tmp_path / "allowed"
    allowed.mkdir(exist_ok=True)
    settings.media_roots = [allowed]
    return allowed


def test_media_parser_skips_fenced_and_inline_code():
    text = (
        "第一张 MEDIA:/tmp/a.png\n"
        "```\n"
        "MEDIA:/tmp/ignored-fence.png\n"
        "```\n"
        "行内示例 `MEDIA:/tmp/ignored-inline.png` 结束\n"
        "~~~\n"
        "MEDIA:/tmp/ignored-tilde.png\n"
        "~~~\n"
        "最后 MEDIA:/tmp/b.png"
    )
    assert [marker.target for marker in find_media_markers(text)] == [
        "/tmp/a.png",
        "/tmp/b.png",
    ]
    assert find_media_markers("`MEDIA:/tmp/only-inline.png`") == []


@pytest.mark.asyncio
async def test_media_local_whitelist_success_traversal_and_symlink_blocked(
    app, settings, tmp_path
):
    services = app.state.services
    allowed = _prepare_root(settings, tmp_path)
    image = allowed / "photo.png"
    image.write_bytes(PNG_BYTES)
    outside = tmp_path / "secret.png"
    outside.write_bytes(PNG_BYTES)
    link = allowed / "link.png"
    os.symlink(outside, link)

    result = await services.extract_inline_media(f"看这张图：\nMEDIA:{image}\n\n\n补充说明")
    assert result.attachments and result.removed == 1
    attachment = result.attachments[0]
    assert attachment["kind"] == "image"
    assert attachment["filename"] == "photo.png"
    assert attachment["url"] == f"/api/v1/attachments/{attachment['id']}"
    assert "MEDIA:" not in result.content_md
    assert "看这张图：" in result.content_md and "补充说明" in result.content_md
    assert "\n\n\n" not in result.content_md
    assert await services.repo.get_attachment(attachment["id"]) is not None
    assert (settings.attachments_dir / f"{attachment['id']}.png").is_file()

    traversal = await services.extract_inline_media(f"MEDIA:{allowed}/../secret.png")
    assert traversal.attachments == []
    assert f"MEDIA:{allowed}/../secret.png" in traversal.content_md

    symlink = await services.extract_inline_media(f"MEDIA:{link}")
    assert symlink.attachments == []
    assert "MEDIA:" in symlink.content_md

    missing = await services.extract_inline_media(f"MEDIA:{allowed}/missing.png")
    assert missing.attachments == []
    assert "MEDIA:" in missing.content_md


@pytest.mark.asyncio
async def test_media_code_blocks_are_left_untouched(app, settings, tmp_path):
    services = app.state.services
    allowed = _prepare_root(settings, tmp_path)
    image = allowed / "photo.png"
    image.write_bytes(PNG_BYTES)
    text = (
        "示例：\n```\nMEDIA:" + str(image) + "\n```\n"
        "行内 `MEDIA:" + str(image) + "` 不解析\n"
        f"真实 MEDIA:{image}"
    )
    result = await services.extract_inline_media(text)
    assert result.removed == 1
    assert len(result.attachments) == 1
    assert "```" in result.content_md
    assert "MEDIA:" in result.content_md  # fenced + inline examples stay
    assert result.content_md.count("MEDIA:") == 2
    assert f"MEDIA:{image}" in result.content_md
    assert "真实" in result.content_md


@pytest.mark.asyncio
async def test_proactive_message_image_attachment_and_notification_body(
    app, settings, tmp_path
):
    services = app.state.services
    allowed = _prepare_root(settings, tmp_path)
    image = allowed / "photo.png"
    image.write_bytes(PNG_BYTES)
    note = allowed / "report.txt"
    note.write_text("hello", encoding="utf-8")

    message, event = await services.publish_proactive_message(f"MEDIA:{image}")
    assert message["content_md"] == ""
    assert len(message["attachments"]) == 1
    assert message["attachments"][0]["kind"] == "image"
    assert event.notify["body"] == "[图片]"
    assert event.payload["message"]["attachments"][0]["url"].startswith(
        "/api/v1/attachments/"
    )

    note_message, note_event = await services.publish_proactive_message(f"MEDIA:{note}")
    assert note_message["content_md"] == ""
    assert note_message["attachments"][0]["kind"] == "file"
    assert note_event.notify["body"] == "[附件]"

    mixed_message, mixed_event = await services.publish_proactive_message(
        f"这是说明 MEDIA:{image}"
    )
    assert "MEDIA:" not in mixed_message["content_md"]
    assert "这是说明" in mixed_message["content_md"]
    assert mixed_event.notify["body"].startswith("这是说明")
    assert mixed_event.notify["body"].find("MEDIA") == -1


@pytest.mark.asyncio
@pytest.mark.parametrize("via_json", [False, True])
async def test_wakeup_message_path_receives_extracted_attachments(
    app, settings, tmp_path, via_json
):
    services = app.state.services
    allowed = _prepare_root(settings, tmp_path)
    image = allowed / "photo.png"
    image.write_bytes(PNG_BYTES)
    fake = _setup(services, datetime(2026, 12, 29, 10, tzinfo=SHANGHAI))
    await _configure(services)
    captured = []

    async def turn(prompt, *, conversation, instructions=None):
        if via_json:
            return json.dumps({"action": "send", "text": f"MEDIA:{image}"})
        captured.append(await services.publish_proactive_message(
            f"MEDIA:{image}", wakeup_id=conversation
        ))

    fake.wakeup_turn = turn
    log = await services.wakeup.check_and_wake()
    assert log["outcome"] == "woken_sent"
    if via_json:
        message = await services.repo.get_message(log["sent_message_id"])
        event, = await services.repo.list_events(0)
    else:
        message, event = captured[0]
    assert message["id"] == log["sent_message_id"]
    assert message["content_md"] == ""
    attachment = message["attachments"][0]
    assert attachment["kind"] == "image"
    saved = await services.repo.get_attachment(attachment["id"])
    assert Path(saved["path"]).read_bytes() == PNG_BYTES
    assert event.notify["body"] == "[图片]"


@pytest.mark.asyncio
async def test_chat_completion_extracts_media_before_persisting(
    app, settings, client, auth_headers, tmp_path
):
    services = app.state.services
    allowed = _prepare_root(settings, tmp_path)
    image = allowed / "photo.png"
    image.write_bytes(PNG_BYTES)
    use_fake_acp(services, FakeHermes(
        events=[HermesEvent(kind="completed", text=f"MEDIA:{image}", response_id="r-media")]
    ))
    response = await client.post(
        "/api/v1/messages", headers=auth_headers, json={"text": "发我图"}
    )
    assert response.status_code == 200
    messages = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assistant = [m for m in messages if m["role"] == "assistant"][-1]
    assert assistant["content_md"] == ""
    assert len(assistant["attachments"]) == 1
    assert assistant["attachments"][0]["kind"] == "image"
    assert assistant["attachments"][0]["url"].startswith("/api/v1/attachments/")
    events = (await client.get("/api/v1/events?since=0", headers=auth_headers)).json()["events"]
    completed_events = [
        event for event in events if event["type"] == "chat.message" and event["notify"]
    ]
    assert completed_events[-1]["notify"]["body"] == "[图片]"

    use_fake_acp(services, FakeHermes(
        events=[HermesEvent(kind="completed", text="图如下：\n\nMEDIA:{}\n\n".format(image))]
    ))
    response2 = await client.post(
        "/api/v1/messages", headers=auth_headers, json={"text": "再来一张"}
    )
    assert response2.status_code == 200
    messages2 = (await client.get("/api/v1/messages", headers=auth_headers)).json()["messages"]
    assistant2 = [m for m in messages2 if m["role"] == "assistant"][-1]
    assert "MEDIA:" not in assistant2["content_md"]
    assert assistant2["content_md"] == "图如下："
    assert len(assistant2["attachments"]) == 1


@pytest.mark.asyncio
async def test_media_remote_url_download_ssrf_reject_and_timeout(app, settings):
    services = app.state.services
    calls: list[str] = []

    def handler(request: httpx.Request) -> httpx.Response:
        calls.append(str(request.url))
        if "pic.png" in str(request.url):
            return httpx.Response(
                200, headers={"content-type": "image/png"}, content=PNG_BYTES
            )
        raise httpx.ReadTimeout("slow", request=request)

    services.http_transport = httpx.MockTransport(handler)

    success = await services.extract_inline_media(
        "MEDIA:https://cdn.example.com/pic.png"
    )
    assert success.content_md == ""
    assert len(success.attachments) == 1
    assert success.attachments[0]["kind"] == "image"
    assert (settings.attachments_dir / f"{success.attachments[0]['id']}.png").is_file()

    before = list(calls)
    blocked = await services.extract_inline_media("MEDIA:http://127.0.0.1/private.png")
    assert blocked.attachments == []
    assert "MEDIA:http://127.0.0.1/private.png" in blocked.content_md
    assert calls == before

    blocked_private = await services.extract_inline_media("MEDIA:http://10.0.0.8/a.png")
    assert blocked_private.attachments == []

    slow = await services.extract_inline_media("MEDIA:https://cdn.example.com/slow.png")
    assert slow.attachments == []
    assert "MEDIA:https://cdn.example.com/slow.png" in slow.content_md


async def test_media_stream_limits_and_total_deadline(app):
    services = app.state.services
    chunks = []

    class Body(httpx.AsyncByteStream):
        async def __aiter__(self):
            for index in range(8):
                chunks.append(index)
                yield b"x" * 1024
            await asyncio.Event().wait()

    services.http_transport = httpx.MockTransport(lambda _: httpx.Response(200, stream=Body()))
    url = "https://example.com/image"
    with pytest.raises(ValueError, match="上限"):
        await fetch_url_limited(services, url, max_bytes=1024)
    assert chunks == [0, 1]
    with pytest.raises(TimeoutError):
        await fetch_url_limited(services, url, max_bytes=9000, timeout=0.05)


async def test_media_dns_fails_closed_and_pins_each_hop(app, monkeypatch):
    services = app.state.services
    seen = []

    class Transport(httpx.AsyncBaseTransport):
        async def handle_async_request(self, request):
            seen.append((request.url.host, request.headers["host"], request.extensions["sni_hostname"]))
            return httpx.Response(302, headers={"Location": "https://next.example.com/image"})

    async def resolve(host, port):
        if host == "next.example.com":
            raise OSError("unresolved")
        return [(None, None, None, None, ("1.1.1.1", port))]

    services.http_transport = Transport()
    monkeypatch.setattr(asyncio.get_running_loop(), "getaddrinfo", resolve)
    with pytest.raises(ValueError, match="解析失败"):
        await fetch_url_limited(services, "https://example.com/image", max_bytes=1024)
    assert seen == [("1.1.1.1", "example.com", "example.com")]


async def test_wakeup_rejected_before_fetch_and_after_staging(app, settings, monkeypatch):
    services = app.state.services
    calls = []

    def handler(request):
        calls.append(request.url)
        return httpx.Response(200, headers={"content-type": "image/png"}, content=PNG_BYTES)

    services.http_transport = httpx.MockTransport(handler)
    marker = "MEDIA:https://example.com/pic.png"
    with pytest.raises(ValueError, match="wakeup_id"):
        await services.publish_proactive_message(marker, wakeup_id="expired")
    assert not calls
    checks = []

    async def check(wakeup_id):
        checks.append(wakeup_id)
        if len(checks) == 2:
            raise ValueError("expired")

    monkeypatch.setattr(services.wakeup, "validate_send", check)
    with pytest.raises(ValueError, match="expired"):
        await services.publish_proactive_message(marker, wakeup_id="late")
    assert len(calls) == 1
    assert not list(settings.attachments_dir.iterdir())
    assert not await services.repo.db.fetchall("SELECT * FROM attachments")


async def test_hermes_home_needs_explicit_media_directory(app, settings, tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    root = tmp_path / ".hermes"
    output = root / "exports"
    output.mkdir(parents=True)
    image = output / "photo.png"
    image.write_bytes(PNG_BYTES)
    extract = app.state.services.extract_inline_media
    assert not (await extract(f"MEDIA:{image}")).attachments
    settings.media_roots = [output]
    assert (await extract(f"MEDIA:{image}")).attachments
    note = root / "private.txt"
    note.write_text("private")
    assert not (await extract(f"MEDIA:{note}")).attachments
