from conftest import use_fake_acp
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
async def test_attachment_defaults_to_100mb_and_guesses_mime_for_octet_stream(
    app, client, auth_headers
):
    from talaria_server.config import Settings

    assert Settings().max_attachment_bytes == 100 * 1024 * 1024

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
    use_fake_acp(app.state.services, fake)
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
async def test_share_rejects_feed_space_and_unknown_target(app, client, auth_headers):
    rejected_feed = await client.post(
        "/api/v1/share",
        headers=auth_headers,
        json={"target": "feed", "text": "不应进入动态", "url": "https://example.org/a"},
    )
    assert rejected_feed.status_code == 422
    assert await app.state.repo.list_feed() == []

    space_resp = await client.post(
        "/api/v1/share",
        headers=auth_headers,
        json={"target": "space", "text": "值得稍后阅读", "url": "https://example.org/a", "note": "存一下"},
    )
    assert space_resp.status_code == 422
    r = await client.post("/api/v1/share", headers=auth_headers, json={"target": "bogus", "text": "x"})
    assert r.status_code == 422


@pytest.mark.asyncio
async def test_share_dedupes_url_already_contained_in_text(app, client, auth_headers):
    use_fake_acp(app.state.services, FakeHermes(events=happy_events()))
    r = await client.post(
        "/api/v1/share",
        headers=auth_headers,
        json={
            "target": "chat",
            "text": "值得读的文章 https://example.com/post",
            "url": "https://example.com/post",
        },
    )
    assert r.status_code == 202
    content = r.json()["message"]["content_md"]
    assert content.count("https://example.com/post") == 1
    assert [e async for e in app.state.services.chat.stream(r.json()["turn_id"])]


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


@pytest.mark.asyncio
async def test_docker_data_migration_preserves_history_downloads_and_hermes_host_read(
    tmp_path, auth_headers
):
    import re
    import shutil
    from pathlib import Path

    import httpx
    from httpx import ASGITransport

    from talaria_server.config import Settings
    from talaria_server.main import create_app

    old_volume = tmp_path / "talaria-data-volume"
    old_volume.mkdir()
    container_data = tmp_path / "container-data-mount"
    container_data.symlink_to(old_volume)

    legacy_xlsx = b"PK\x03\x04legacy-bill-bytes-2026"

    # Phase 1: existing named-volume container stores a message and an attachment under /data.
    old_settings = Settings(
        talaria_token="test-token",
        database_path=container_data / "talaria.db",
        attachments_dir=container_data / "attachments",
    )
    old_app = create_app(old_settings)
    async with old_app.router.lifespan_context(old_app):
        use_fake_acp(old_app.state.services, FakeHermes(events=happy_events()))
        async with httpx.AsyncClient(
            transport=ASGITransport(app=old_app), base_url="http://test"
        ) as old_client:
            up = await old_client.post(
                "/api/v1/attachments",
                headers=auth_headers,
                files={
                    "file": (
                        "legacy_bill.xlsx",
                        legacy_xlsx,
                        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                    )
                },
            )
            assert up.status_code == 201
            old_att_id = up.json()["id"]

            shared = await old_client.post(
                "/api/v1/share",
                headers=auth_headers,
                json={
                    "target": "chat",
                    "text": "旧账单记录",
                    "attachment_ids": [old_att_id],
                },
            )
            assert shared.status_code == 202
            assert [e async for e in old_app.state.services.chat.stream(shared.json()["turn_id"])]

    # Phase 2: migrate complete /data contents to a host directory, preserving the original volume.
    host_data = tmp_path / "host-talaria-data"
    shutil.copytree(old_volume, host_data)
    container_data.unlink()
    container_data.symlink_to(host_data)

    # Phase 3: recreated container mounts migrated host directory and configures TALARIA_HOST_ATTACHMENTS_DIR.
    opened_by_hermes: list[tuple[Path, bytes]] = []

    class InspectACP:
        async def stream_turn(self, text, **kwargs):
            from talaria_server.runtime.acp_events import prompt_blocks
            blocks = prompt_blocks(new_settings, text, None, None, None, kwargs["attachments"])
            inspect_path(blocks[-1]["text"])
            yield happy_events()[-1]

    def inspect_path(prompt):
        match = re.search(rf"本地路径:\s*(.+{re.escape(old_att_id)}\.xlsx)", prompt)
        assert match is not None, prompt
        host_path = Path(match.group(1).strip())
        assert str(host_path).startswith(str(host_data / "attachments"))
        opened_by_hermes.append((host_path, host_path.read_bytes()))

    new_settings = Settings(
        talaria_token="test-token",
        database_path=container_data / "talaria.db",
        attachments_dir=container_data / "attachments",
        host_attachments_dir=host_data / "attachments",
    )
    new_app = create_app(new_settings)
    async with new_app.router.lifespan_context(new_app):
        use_fake_acp(new_app.state.services, InspectACP())
        async with httpx.AsyncClient(
            transport=ASGITransport(app=new_app), base_url="http://test"
        ) as new_client:
            # 1) Old chat history is still visible.
            history = await new_client.get("/api/v1/messages", headers=auth_headers)
            assert history.status_code == 200
            messages = history.json()["messages"]
            assert any("旧账单记录" in m["content_md"] for m in messages)

            # 2) Old attachment still downloads with identical bytes.
            dl = await new_client.get(f"/api/v1/attachments/{old_att_id}", headers=auth_headers)
            assert dl.status_code == 200
            assert dl.content == legacy_xlsx

            # 3) Host-installed Hermes opens the migrated old attachment via TALARIA_HOST_ATTACHMENTS_DIR.
            turn = await new_client.post(
                "/api/v1/share",
                headers=auth_headers,
                json={
                    "target": "chat",
                    "text": "请复核旧账单",
                    "attachment_ids": [old_att_id],
                },
            )
            assert turn.status_code == 202
            assert [e async for e in new_app.state.services.chat.stream(turn.json()["turn_id"])]


    assert len(opened_by_hermes) == 1
    assert opened_by_hermes[0][1] == legacy_xlsx
    # Original named-volume data remains intact until the operator explicitly removes it.
    assert (old_volume / "talaria.db").is_file()


async def test_chat_limits_before_submission(app, client, auth_headers, settings):
    settings.max_attachment_bytes = 12
    settings.max_turn_attachment_bytes = 20
    settings.max_turn_attachments = 2
    ids = [(await app.state.services.save_attachment(f"{i}.txt", "text/plain", b"x" * 11))["id"]
           for i in range(3)]
    for endpoint in ("turns", "share"):
        for count in (2, 3):
            result = await client.post("/api/v1/" + endpoint, headers=auth_headers,
                                       json={"attachment_ids": ids[:count]})
            assert result.status_code == 413
    assert not await app.state.db.fetchall("SELECT id FROM messages")


async def test_large_upload_and_preview_preserve_original(app, client, auth_headers):
    import io
    from PIL import Image
    from talaria_server.runtime.acp_events import prompt_blocks

    buf = io.BytesIO()
    Image.new("RGB", (2300, 1100), "blue").save(buf, format="PNG", compress_level=0)
    original = buf.getvalue()
    assert len(original) > 5 * 1024**2
    result = await client.post("/api/v1/attachments", headers=auth_headers,
                               files={"file": ("large.png", original, "image/png")})
    assert result.status_code == 201
    data = result.json()
    assert data["size"] == len(original)
    item = await app.state.repo.get_attachment(data["id"])
    blocks = prompt_blocks(app.state.settings, "", None, None, None, [item])
    assert blocks[1]["mimeType"] == "image/jpeg"
    assert len(blocks[1]["data"]) < len(original)
    preview = await client.get(data["url"] + "?preview=true", headers=auth_headers)
    assert preview.headers["content-type"] == "image/jpeg"
    assert (await client.get(data["url"], headers=auth_headers)).content == original


async def test_stream_limits_cleanup(app, settings):
    import io
    settings.max_attachment_bytes = 1024 * 1024
    with pytest.raises(ValueError, match="too large"):
        await app.state.services.save_attachment("oversize.bin", None, io.BytesIO(b"x" * (1024**2+1)))
    assert not list(settings.attachments_dir.iterdir())
    assert not await app.state.db.fetchall("SELECT id FROM attachments")
