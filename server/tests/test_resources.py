from pathlib import Path

from talaria_server.resources import ResourceLibrary


async def test_chat_library_dedup_search_and_references(app, client, auth_headers):
    repo = app.state.repo
    save = app.state.services.save_attachment
    sid = (await repo.get_or_create_active_segment())["id"]
    url = "/api/v1/resources"
    assert (await client.get(url)).status_code == 401

    async def get(path=url, **params):
        response = await client.get(path, headers=auth_headers, params=params)
        assert response.status_code == 200, response.text
        return response.json()

    first = await save("first.txt", "text/plain", b"same")
    other = await save("first.txt", "text/plain", b"other")
    copy = await save("copy.txt", "text/plain", b"same")
    await save("unsent.png", "image/png", b"unsent")
    assert not (await get())["items"]
    msg = await repo.add_message(sid, "user", "预算", attachments=[first, other])
    await repo.add_message(sid, "assistant", "交付", attachments=[copy])
    items = (await get())["items"]
    assert len(items) == 2
    assert items[0]["attachment"]["filename"] == "copy.txt"
    assert "path" not in items[0]["attachment"]
    assert (await get(q="预算", sender="user"))["items"] == items
    assert (await get(q="FIRST"))["items"] == items
    assert not (await get(kind="image"))["items"]
    refs = (await get(url + "/" + items[0]["id"]))["items"]
    assert [r["sender"] for r in refs] == ["assistant", "user"]
    assert refs[1]["message_id"] == msg["id"]
    paths = [Path((await repo.get_attachment(a["id"]))["path"]) for a in (first, copy)]
    assert paths[0].samefile(paths[1])
    for a in (first, copy):
        assert (await client.get(a["url"], headers=auth_headers)).content == b"same"


async def test_backfill_missing_queued_and_same_message_pagination(app):
    repo = app.state.repo
    save = app.state.services.save_attachment
    sid = (await repo.get_or_create_active_segment())["id"]
    library = ResourceLibrary(repo.db, app.state.settings.attachments_dir)
    missing = await save("lost.txt", "text/plain", b"lost")
    Path((await repo.get_attachment(missing["id"]))["path"]).unlink()
    files = [
        await save(f"{i}.txt", "text/plain", data)
        for i, data in enumerate((b"a", b"b", b"a"))
    ]
    await repo.add_message(sid, "user", "", attachments=files + [missing])
    queued = await save("queued.txt", "text/plain", b"queued")
    msg = await repo.add_message(sid, "user", "", attachments=[queued])
    async with repo.db.transaction() as conn:
        await conn.execute(
            "INSERT INTO turns(turn_id,request_id,status) VALUES(?, 'q','queued')",
            (msg["id"],),
        )
    page = await library.search(limit=1)
    second = await library.search(limit=1, before=page["next_cursor"])
    assert second["next_cursor"] is None
    assert len({page["items"][0]["id"], second["items"][0]["id"]}) == 2
    digest = (await library.search(q="0.txt"))["items"][0]["id"]
    refs = await library.search(digest=digest, limit=1)
    more = await library.search(digest=digest, limit=1, before=refs["next_cursor"])
    assert refs["items"][0]["attachment"]["id"] != more["items"][0]["attachment"]["id"]
    async with repo.db.transaction() as conn:
        await conn.execute(
            "UPDATE turns SET status='completed' WHERE turn_id=?", (msg["id"],)
        )
    assert len((await library.search())["items"]) == 3


async def test_cancelled_queue_and_system_messages_never_enter_library(app):
    repo = app.state.repo
    sid = (await repo.get_or_create_active_segment())["id"]
    file = await app.state.services.save_attachment(
        "private.txt", "text/plain", b"private"
    )
    msg = await repo.add_message(sid, "user", "cancel", attachments=[file])
    receipt = await repo.add_message(
        sid, "system", "cancelled", attachments=[file], source_type="cancelled_queued"
    )
    async with repo.db.transaction() as conn:
        await conn.execute(
            "INSERT INTO turns(turn_id,request_id,status,result_id) VALUES(?,'c','cancelled',?)",
            (msg["id"], receipt["id"]),
        )
    assert (await app.state.resources.search())["items"] == []


async def test_backfill_can_restart_without_duplicating_links(app):
    repo = app.state.repo
    sid = (await repo.get_or_create_active_segment())["id"]
    file = await app.state.services.save_attachment("photo.png", "image/png", b"image")
    await repo.add_message(sid, "user", "分享", attachments=[file], source_type="share")
    first = await app.state.resources.search(kind="image")
    assert len(first["items"]) == 1
    async with repo.db.transaction() as conn:
        await conn.execute("DELETE FROM resource_cursor")
    fresh = ResourceLibrary(repo.db, app.state.settings.attachments_dir)
    assert await fresh.search(digest=first["items"][0]["id"]) == first


async def test_resource_lifecycle_stats_and_tombstone(app, client, auth_headers):
    repo = app.state.repo
    sid = (await repo.get_or_create_active_segment())["id"]
    files = [
        await app.state.services.save_attachment(name, "text/plain", b"one")
        for name in ("one.txt", "two.txt")
    ]
    msg = await repo.add_message(sid, "user", "test", attachments=files)
    lib = app.state.resources
    digest = (await lib.search())["items"][0]["id"]
    url = f"/api/v1/resources/{digest}"
    assert (await client.post(url + "/trash")).status_code == 401
    assert (await client.post(url + "/purge", headers=auth_headers)).status_code == 409
    assert (await client.post(url + "/trash", headers=auth_headers)).is_success
    assert not (await lib.search())["items"]
    assert len((await lib.search(trash=True))["items"]) == 1
    assert await lib.stats() == dict(
        count=1, total=3, image=0, file=3, saved=3, trash=3
    )
    await lib.cleanup()
    assert (await client.post(url + "/restore", headers=auth_headers)).is_success
    assert (await lib.detail(digest))["message_id"] == msg["id"]
    await lib.change(digest, "trash")
    async with repo.db.transaction() as conn:
        await conn.execute("UPDATE resource_state SET trashed_at='2000-01-01'")
    await lib.cleanup()
    assert not (await lib.search(trash=True))["items"]
    assert (await repo.get_message(msg["id"]))["attachments"][0]["kind"] == "deleted"
    for item in files:
        assert (await client.get(item["url"], headers=auth_headers)).status_code == 404
    assert (await lib.stats())["count"] == 0


async def test_mcp_resources_approval_and_resend(app, client, auth_headers):
    import asyncio
    from talaria_server.turns import Turn

    services = app.state.services
    repo = app.state.repo
    sid = (await repo.get_or_create_active_segment())["id"]
    file = await services.save_attachment("invoice.txt", "text/plain", b"invoice")
    msg = await repo.add_message(sid, "user", "file", attachments=[file])
    lib = app.state.resources
    digest = (await lib.search())["items"][0]["id"]
    args = {"resource_id": digest}
    call = app.state.mcp.call_tool
    assert not (
        await call("talaria_describe_resource", dict(args, description="发票"))
    ).is_error
    assert (await lib.search(q="发票"))["items"]
    assert not (await call("talaria_get_resource", args)).is_error
    assert not (await call("talaria_send_resource", args)).is_error
    assert len((await lib.search(digest=digest))["items"]) == 2
    tid = msg["id"]
    async with repo.db.transaction() as conn:
        await conn.execute(
            "INSERT INTO turns(turn_id,request_id,response_id,status) VALUES(?, 'abc','run','running')",
            (tid,),
        )
    turn = Turn(tid, sid, response_id="run", state="running")
    services.chat._active[tid] = turn
    try:
        for decision in ["deny", "allow_once"]:
            task = asyncio.create_task(call("talaria_delete_resource", args))
            async with asyncio.timeout(3):
                while turn.pending_approval is None and not task.done():
                    await asyncio.sleep(0.01)
            assert turn.pending_approval
            key = turn.pending_approval["approval_id"]
            assert not turn.pending_approval["allow_session"]
            response = await client.post(
                f"/api/v1/turns/{tid}/approval",
                headers=auth_headers,
                json={"decision": decision, "approval_id": key},
            )
            assert response.status_code == 200, response.text
            assert not (await asyncio.wait_for(task, 3)).is_error
            assert bool((await lib.search(trash=True))["items"]) == (
                decision == "allow_once"
            )
    finally:
        services.chat._active.pop(tid)


async def test_thumbnail_auth_and_bounds(app, client, auth_headers):
    from PIL import Image
    from io import BytesIO

    data = BytesIO()
    Image.new("RGB", (800, 600)).save(data, format="PNG")
    image = await app.state.services.save_attachment(
        "pic.png", "image/png", data.getvalue()
    )
    path = image["url"] + "/thumbnail"
    assert (await client.get(path)).status_code == 401
    response = await client.get(path, headers=auth_headers)
    assert Image.open(BytesIO(response.content)).size == (384, 288)


async def test_purge_preserves_feed_and_legacy_inbox_without_importing_them(
    app, client, auth_headers
):
    repo = app.state.repo
    lib = app.state.resources
    media = [
        await app.state.services.save_attachment(name, "text/plain", name.encode())
        for name in ("feed.txt", "legacy.txt", "unrelated.txt")
    ]
    await repo.create_feed_item("feed", media=[media[0], media[2]])
    space = await repo.get_or_create_space("收件箱")
    await repo.set_space_kv(space["id"], "inbox", [{"attachments": [media[1]]}])
    assert not (await lib.search())["items"]
    sid = (await repo.get_or_create_active_segment())["id"]
    await repo.add_message(sid, "assistant", "shared", attachments=media[:2])
    resources = (await lib.search())["items"]
    assert len(resources) == 2
    for resource in resources:
        await lib.change(resource["id"], "trash")
        await lib.change(resource["id"], "purge")
    for item in media:
        assert (await client.get(item["url"], headers=auth_headers)).content == item[
            "filename"
        ].encode()
    assert not (await lib.search())["items"]


async def test_new_delivery_restores_trashed_content_and_cancels_old_expiry(app):
    lib = app.state.resources
    repo = app.state.repo
    sid = (await repo.get_or_create_active_segment())["id"]
    for name in ("first.txt", "second.txt"):
        file = await app.state.services.save_attachment(name, "text/plain", b"same")
        await repo.add_message(sid, "user", "receipt", attachments=[file])
        result = (await lib.search())["items"]
        assert len(result) == 1 and result[0]["attachment"]["filename"] == name
        await lib.change(result[0]["id"], "trash")
        if name == "first.txt":
            async with repo.db.transaction() as conn:
                await conn.execute("UPDATE resource_state SET trashed_at='2001-01-01'")
    await lib.cleanup()
    assert len((await lib.search(trash=True))["items"]) == 1
