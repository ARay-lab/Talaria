import asyncio

import pytest

from talaria_server.compression import JsonCompression


async def test_search_is_global_paginated_literal_and_hides_queue(app, client, auth_headers):
    repo = app.state.repo
    first = (await repo.get_or_create_active_segment())["id"]
    await repo.add_message(first, "user", "ß" * 500 + "往事%_Straße")
    segment = (await app.state.services.execute_command("/new"))["segment_id"]
    for _ in range(60):
        await repo.add_message(segment, "assistant", "往事AB")
    newest = await repo.add_message(segment, "user", "往事%_STRASSE")
    pending = await repo.add_message(segment, "user", "往事%_STRASSE")
    hidden = await repo.add_message(segment, "user", "往事%_STRASSE")
    receipt = await repo.add_message(segment, "system", "往事%_STRASSE", source_type="cancelled_queued")
    async with repo.db.transaction() as conn:
        await conn.execute(
            "INSERT INTO turns(turn_id,request_id,status,result_id) VALUES"
            "(?,'pending','queued',NULL),(?,'cancel','cancelled',?)",
            (pending["id"], hidden["id"], receipt["id"]),
        )
    url = "/api/v1/messages/search"
    search = {"query": "  往事%_strasse ", "limit": 1}
    assert (await client.post(url, json=search)).status_code == 401
    for invalid in ({"query": " "}, {"query": "a" * 201}, {**search, "limit": 51}):
        assert (await client.post(url, headers=auth_headers, json=invalid)).status_code == 422
    first_page = (await client.post(url, headers=auth_headers, json=search)).json()
    assert first_page["has_more"] and first_page["matches"][0]["id"] == newest["id"]
    page = (await client.post(url, headers=auth_headers,
                              json={**search, "before_id": newest["id"]})).json()
    assert not page["has_more"] and page["matches"][0]["id"] == 1
    assert "往事%_Straße" in page["matches"][0]["snippet"]
    assert len(page["matches"][0]["snippet"]) < 100
    context = f"/api/v1/messages/{newest['id']}/context"
    assert (await client.get(context)).status_code == 401
    rows = (await client.get(context, headers=auth_headers)).json()["messages"]
    assert [m["id"] for m in rows] == list(range(newest["id"] - 5, newest["id"] + 1))
    r = await client.get("/api/v1/messages/20/context", headers=auth_headers)
    assert [m["id"] for m in r.json()["messages"]] == list(range(15, 26))
    for mid in (pending["id"], hidden["id"], receipt["id"], 99999):
        assert (await client.get(f"/api/v1/messages/{mid}/context", headers=auth_headers)).status_code == 404


async def test_json_gzip_negotiation(app, client, auth_headers):
    repo = app.state.repo
    sid = (await repo.get_or_create_active_segment())["id"]
    await repo.add_message(sid, "assistant", "hello" * 2000)
    for accept, gzip in [("gzip", True), ("br, GZip;q=0.7", True), ("gzip;q=0", False), ("identity", False)]:
        r = await client.get("/api/v1/messages", headers={**auth_headers, "Accept-Encoding": accept})
        assert (r.headers.get("content-encoding") == "gzip") == gzip
        assert "Accept-Encoding" in r.headers["vary"]
        assert r.json()["messages"][0]["content_md"] == "hello" * 2000
        if gzip:
            assert int(r.headers["content-length"]) < len(r.content)
    assert "content-encoding" not in (await client.get("/health")).headers


@pytest.mark.parametrize("media", [b"text/event-stream; charset=utf-8", b"application/octet-stream"])
async def test_stream_start_and_first_frame_delivered_before_eof(media):
    sent = []
    async def emit(message):
        sent.append(message)

    async def stream(scope, receive, send):
        await send({"type": "http.response.start", "status": 200, "headers": [(b"content-type", media)]})
        assert len(sent) == 1
        chunk = b"data: test\n\n" * 250
        await send({"type": "http.response.body", "body": chunk, "more_body": True})
        await asyncio.sleep(0)
        assert sent[-1]["body"] == chunk
        await send({"type": "http.response.body", "body": b""})

    await JsonCompression(stream)(
        {"type": "http", "method": "GET", "headers": [(b"accept-encoding", b"gzip")]}, None, emit
    )
    assert sent[0]["headers"] == [(b"content-type", media)]


async def test_json_attachment_is_not_compressed(client, auth_headers):
    body = b'{"notes":"' + b'a' * 5000 + b'"}'
    upload = await client.post(
        "/api/v1/attachments", headers=auth_headers,
        files={"file": ("sample.json", body, "application/json")},
    )
    assert upload.status_code == 201
    r = await client.get(
        "/api/v1/attachments/" + upload.json()["id"],
        headers={**auth_headers, "Accept-Encoding": "gzip"},
    )
    assert r.content == body and "content-encoding" not in r.headers
