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
    files = [await save(f"{i}.txt", "text/plain", data)
             for i, data in enumerate((b"a", b"b", b"a"))]
    await repo.add_message(sid, "user", "", attachments=files + [missing])
    queued = await save("queued.txt", "text/plain", b"queued")
    msg = await repo.add_message(sid, "user", "", attachments=[queued])
    async with repo.db.transaction() as conn:
        await conn.execute("INSERT INTO turns(turn_id,request_id,status) VALUES(?, 'q','queued')",
                           (msg["id"],))
    page = await library.search(limit=1)
    second = await library.search(limit=1, before=page["next_cursor"])
    assert second["next_cursor"] is None
    assert len({page["items"][0]["id"], second["items"][0]["id"]}) == 2
    digest = (await library.search(q="0.txt"))["items"][0]["id"]
    refs = await library.search(digest=digest, limit=1)
    more = await library.search(digest=digest, limit=1, before=refs["next_cursor"])
    assert refs["items"][0]["attachment"]["id"] != more["items"][0]["attachment"]["id"]
    async with repo.db.transaction() as conn:
        await conn.execute("UPDATE turns SET status='completed' WHERE turn_id=?", (msg["id"],))
    assert len((await library.search())["items"]) == 3


async def test_cancelled_queue_and_system_messages_never_enter_library(app):
    repo = app.state.repo
    sid = (await repo.get_or_create_active_segment())["id"]
    file = await app.state.services.save_attachment("private.txt", "text/plain", b"private")
    msg = await repo.add_message(sid, "user", "cancel", attachments=[file])
    receipt = await repo.add_message(sid, "system", "cancelled", attachments=[file],
                                     source_type="cancelled_queued")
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
