from unittest.mock import AsyncMock
from talaria_server.api import management


async def test_offline_replay_deduplicates(app, monkeypatch):
    s = app.state.services
    async with s.repo.db.transaction() as conn:
        await conn.execute("INSERT INTO assistant_jobs VALUES ('profile','job')")
    monkeypatch.setattr(management, "instance", lambda s: "profile")
    result = {"items": [dict(job="job", id="run1", text="first"), dict(job="job", id="run2", text="second")]}
    monkeypatch.setattr(management, "invoke", AsyncMock(return_value=result))
    await management.collect(s)
    await management.prepare(s)
    await management.collect(s)
    assert len(await s.repo.db.fetchall("SELECT * FROM assistant_runs")) == 2
    assert len(await s.repo.db.fetchall("SELECT * FROM events WHERE type='chat.proactive'")) == 2
    assert len(await s.repo.db.fetchall("SELECT * FROM messages WHERE role='assistant'")) == 2


async def test_unbound_jobs(client, auth_headers):
    assert (await client.get("/api/v1/assistant/jobs", headers=auth_headers)).status_code == 409
    assert (await client.put("/api/v1/assistant/jobs", headers=auth_headers, json={
        "instance": "fake", "action": "create", "script": "bad"})).status_code == 422


async def test_skill_list_and_readonly(app, client, auth_headers, monkeypatch):
    monkeypatch.setattr(management, "instance", lambda s: "profile")
    call = AsyncMock(return_value={"items": []})
    monkeypatch.setattr(management, "invoke", call)
    app.state.settings.assistant_read_only = True
    url = "/api/v1/assistant/skills"
    assert (await client.get(url, headers=auth_headers)).json()["readonly"]
    body = dict(instance="profile", id="id", version="v", action="toggle", enabled=True)
    assert (await client.put(url, json=body, headers=auth_headers)).status_code == 403
    assert (await client.put(url, json={**body, "path": "x"}, headers=auth_headers)).status_code == 422
    call.assert_awaited_once()


async def test_connector_rejects_tool_selection(app, client, auth_headers, monkeypatch):
    monkeypatch.setattr(management, "instance", lambda s: "profile")
    call = AsyncMock(return_value={"ok": True})
    monkeypatch.setattr(management, "invoke", call)
    url = "/api/v1/assistant/connectors"
    body = dict(instance="profile", id="id", version="v", action="tools", include=["ping"])
    assert (await client.put(url, json=body, headers=auth_headers)).status_code == 422
    body.pop("include")
    body["action"] = "test"
    assert (await client.put(url, json=body, headers=auth_headers)).status_code == 200
    assert (await client.put(url, json={**body, "command":"x"}, headers=auth_headers)).status_code == 422
    assert call.await_count == 1


def test_job_metadata_does_not_invalidate_configuration():
    from talaria_server.runtime.local_modules import job_view
    job = dict(id="demo", name="task", deliver="local")
    listed = job_view(dict(job, latest_execution={"id": "previous"}, live_execution={"id": "live"}))
    assert listed["running"]
    assert listed["version"] == job_view(job)["version"]
    assert listed["version"] != job_view(dict(job, name="changed"))["version"]
    assert not job_view(dict(job, script="example"))["editable"]


async def test_restart_between_subscription_and_delivery(settings, monkeypatch):
    from talaria_server.main import create_app

    monkeypatch.setattr(management, "instance", lambda s: "profile")
    result = dict(items=[dict(job="job", id="2027-01-01_10-00-00", text="offline result")])
    monkeypatch.setattr(management, "invoke", AsyncMock(return_value=result))
    for phase in ("subscribe", "recover", "replay"):
        application = create_app(settings)
        async with application.router.lifespan_context(application):
            s = application.state.services
            if phase == "subscribe":
                async with s.repo.db.transaction() as conn:
                    await conn.execute("INSERT INTO assistant_jobs VALUES ('profile','job')")
                continue
            await management.collect(s)
            messages = await s.repo.db.fetchall("SELECT content_md FROM messages WHERE role='assistant'")
            assert [r[0] for r in messages] == ["offline result"]
            events = await s.repo.db.fetchall("SELECT payload_json FROM events WHERE type='chat.proactive'")
            assert len(events) == 1 and "offline result" in events[0][0]


def test_archive_isolation_late_arrival_and_truncation(tmp_path, monkeypatch):
    import re
    import sys
    from pathlib import Path
    from types import SimpleNamespace
    from talaria_server.runtime.local_modules import collect_archives

    monkeypatch.setitem(sys.modules, "cron.jobs", SimpleNamespace(_job_output_dir=lambda key: tmp_path / key))
    monkeypatch.setitem(sys.modules, "cron.scheduler_prompt", SimpleNamespace(
        _archive_answer=lambda doc: doc.split("FRAME")[1], _PROMPT_FRAME_RE=re.compile("FRAME")))
    for key in ("bad", "good"):
        (tmp_path / key).mkdir()
    bad = tmp_path / "bad/2027-01-01_10-00-00.md"
    bad.write_bytes(b"\xff")
    good = tmp_path / "good" / bad.name
    good.write_text("**Job ID:** good\nFRAME" + "a" * 64001)
    req = dict(ids=["bad", "good"])
    result = collect_archives(req)
    assert result["failures"] == 1
    answer, = result["items"]
    assert "已截断" in answer["text"] and good.name in answer["text"]
    req["seen"] = {"good": [good.stem]}
    original = Path.read_text

    def read(path, **kwargs):
        assert path != good
        if path == bad:
            raise PermissionError
        return original(path, **kwargs)

    late = good.with_name("2026-12-01_10-00-00.md")
    late.write_text("**Job ID:** good\nFRAMElate")
    with monkeypatch.context() as patch:
        patch.setattr(Path, "read_text", read)
        assert collect_archives(req)["items"][0]["text"] == "late"
    bad.write_text("**Job ID:** bad\nFRAMErecovered")
    assert collect_archives(req)["items"][0]["text"] == "recovered"
    for i in range(64):
        (bad.parent / f"2025-01-01_00-{i // 60:02}-{i % 60:02}.md").write_bytes(b"\xff")
    first = collect_archives(req)
    assert first["failures"] == 64 and not first["items"]
    second = collect_archives(dict(req, cursor=first["cursor"]))
    assert [r["text"] for r in second["items"]] == ["recovered", "late"]


def test_warning_throttle(app, caplog, monkeypatch):
    from types import SimpleNamespace
    clock = SimpleNamespace(monotonic=lambda: 1)
    monkeypatch.setattr(management, "time", clock)
    s = app.state.services
    management.warn(s, "scan failed")
    management.warn(s, "scan failed")
    clock.monotonic = lambda: 302
    management.warn(s, "scan failed")
    assert caplog.text.count("Assistant Cron recovery") == 2


async def test_create_interrupted_before_registration(app, client, auth_headers, monkeypatch):
    from fastapi import HTTPException
    from talaria_server.runtime.local_modules import matched_jobs
    from types import SimpleNamespace

    s = app.state.services
    monkeypatch.setattr(management, "instance", lambda s: "profile")
    rows = [dict(id="unrelated", name="same")]
    store = SimpleNamespace(load_jobs=lambda: rows)

    async def helper(s, key, payload):
        if payload["action"] == "create":
            stamp = dict(marker=payload["marker"], job="original")
            rows.extend([dict(id="original", talaria_request=stamp), dict(id="copy", talaria_request=stamp)])
            raise HTTPException(409, "lost reply")
        if payload["action"] == "recover":
            return dict(matches=matched_jobs(store, payload["markers"]))
        return dict(items=[])

    monkeypatch.setattr(management, "invoke", helper)
    body = dict(instance="profile", action="create", name="same", prompt="task", schedule="0 9 * * *",
                chat=True, request_id="retry")
    url = "/api/v1/assistant/jobs"
    assert (await client.put(url, headers=auth_headers, json=body)).status_code == 409
    assert not await management.subscriptions(s, "profile")
    await management.collect(s)
    assert await management.subscriptions(s, "profile") == ["original"]
    assert (await client.put(url, headers=auth_headers, json=body)).json()["id"] == "original"
    assert len(rows) == 3
    assert (await client.put(url, headers=auth_headers, json={**body, "name": "other"})).status_code == 409


async def test_old_intents_expire_and_late_success_recovers(app, monkeypatch):
    s = app.state.services
    db = s.repo.db
    async with db.transaction() as conn:
        await conn.execute("DROP TABLE assistant_creates")
        await conn.execute("""CREATE TABLE assistant_creates(instance TEXT, request TEXT, digest TEXT,
            marker TEXT UNIQUE, chat INTEGER, job TEXT, PRIMARY KEY(instance,request))""")
        await conn.execute("INSERT INTO assistant_creates VALUES ('p','old','d','marker',1,NULL)")
        await conn.execute("INSERT INTO assistant_creates VALUES ('p','done','d','saved',1,'ok')")
    await management.prepare(s)
    await management.prepare(s)
    monkeypatch.setattr(management, "instance", lambda _: "p")
    probe = AsyncMock(return_value={"matches": {}})
    monkeypatch.setattr(management, "invoke", probe)
    for _ in range(50):
        await management.recover(s, "p")
    assert probe.await_count == 48
    probe.return_value = {"items": [{"id": "late"}], "stamps": {"marker": "late", "saved": "wrong"}}
    from types import SimpleNamespace
    listing = await management.list_jobs(SimpleNamespace(app=app))
    assert "stamps" not in listing
    assert await management.subscriptions(s, "p") == ["late"]
    assert (await db.fetchone("SELECT job FROM assistant_creates WHERE request='done'"))[0] == "ok"


async def test_candidate_queries_ignore_large_history(app, monkeypatch):
    s = app.state.services
    async with s.repo.db.transaction() as conn:
        await conn.execute("INSERT INTO assistant_jobs VALUES ('p','job')")
        await conn.executemany("INSERT INTO assistant_runs VALUES ('p','job',?)",
                               [(str(i),) for i in range(20000)])
    monkeypatch.setattr(management, "instance", lambda _: "p")
    calls = []

    async def probe(s, key, payload):
        calls.append(payload)
        assert len(str(payload)) < 500
        if payload["action"] == "candidates":
            return {"items": [dict(job="job", id=i) for i in ("19999", "late")]}
        assert payload["selected"] == {"job": ["late"]}
        return {"items": [dict(job="job", id="late", text="delivered")]}

    monkeypatch.setattr(management, "invoke", probe)
    await management.collect(s)
    await management.collect(s)
    assert [p["action"] for p in calls] == ["candidates", "collect", "candidates"]
    assert len(await s.repo.db.fetchall("SELECT id FROM messages WHERE role='assistant'")) == 1


def test_archive_size_boundaries_and_silent_results(tmp_path, monkeypatch):
    import re
    import sys
    from types import SimpleNamespace
    from talaria_server.runtime.local_modules import collect_archives, MAX_INLINE

    prompt = re.compile(r"(?m)^\*\*Prompt Characters:\*\* (\d+)\n## Prompt\n\n")
    response = re.compile(r"\*\*Response Characters:\*\* (\d+)\n## Response\n\n")
    monkeypatch.setitem(sys.modules, "cron.jobs", SimpleNamespace(_job_output_dir=lambda _: tmp_path))
    monkeypatch.setitem(sys.modules, "cron.scheduler_prompt", SimpleNamespace(
        _archive_answer=lambda d: d.split("## Response\n\n")[-1].strip(),
        _PROMPT_FRAME_RE=prompt, _RESPONSE_FRAME_RE=response))
    monkeypatch.setitem(sys.modules, "cron.scheduler", SimpleNamespace(
        _is_cron_silence_response=lambda s: s.strip().endswith("[SILENT]")))
    path = tmp_path / "2027-01-01_10-00-00.md"

    def read(body, answer):
        doc = (f"**Job ID:** job\n**Prompt Characters:** {len(body)}\n## Prompt\n\n{body}\n\n"
               f"**Response Characters:** {len(answer)}\n## Response\n\n{answer}\n")
        path.write_text(doc)
        page = collect_archives(dict(action="candidates", ids=["job"]))
        assert page["items"] == [{"job": "job", "id": path.stem}]
        return collect_archives(dict(action="collect", ids=["job"], selected={"job": [path.stem]}))["items"]

    for size in (2_000_000, 2_000_001):
        read("x"*size, "answer")
        padding = size - (path.stat().st_size - size)
        assert read("x"*padding, "answer")[0]["text"] == "answer"
        assert path.stat().st_size == size
    secret = "private\n## Response\n\n" + "x"*MAX_INLINE
    assert read(secret, "safe")[0]["text"] == "safe"
    assert not read(secret, "[SILENT]")
    huge = "z"*(MAX_INLINE+1)
    notice = read("private", huge)[0]["text"]
    assert "private" not in notice and "结果过大" in notice and path.name in notice
    assert not read("private", huge+"\n[SILENT]")


def test_real_candidate_rounds_and_continuous_arrivals(tmp_path, monkeypatch):
    from datetime import datetime, timedelta
    import sys
    from types import SimpleNamespace
    from talaria_server.runtime.local_modules import collect_archives

    monkeypatch.setitem(sys.modules, "cron.jobs", SimpleNamespace(_job_output_dir=lambda key: tmp_path / key))

    def add(job, index):
        stamp = (datetime(2026, 1, 1) + timedelta(seconds=index)).strftime("%Y-%m-%d_%H-%M-%S")
        (tmp_path / job).mkdir(exist_ok=True)
        (tmp_path / job / (stamp + ".md")).touch()
        return job, stamp

    def scan(ids, cursor=None):
        page = collect_archives(dict(action="candidates", ids=ids, cursor=cursor))
        assert not page["failures"]
        found = {(r["job"], r["id"]) for r in page["items"]}
        assert len(found) == len(page["items"]) <= 32
        return found, page["cursor"]

    ids = [f"job{i:02}" for i in range(20)]
    backlog = {add(job, i) for job in ids for i in range(50)}
    found, cursor = scan(ids)
    assert {add(job, 49) for job in ids} <= found
    backlog -= found
    # Even under a new result per job per tick, history has a reserved budget.
    for tick in range(50, 140):
        latest = {add(job, tick) for job in ids}
        found, cursor = scan(ids, cursor)
        assert latest <= found
        backlog -= found
        if not backlog:
            break
    assert not backlog

    for i in range(3200):
        add("a", i)
    newest = add("z", 1)
    found, cursor = scan(["a", "z"])
    assert newest in found
    assert len(found) == 32
    late = add("a", 3190)
    assert late in found
    # A timestamp inside an already scanned range must return after wrap.
    (tmp_path / "a" / (late[1] + ".md")).unlink()
    found, cursor = scan(["a", "z"], cursor)
    add("a", 3190)
    for _ in range(110):
        found, cursor = scan(["a", "z"], cursor)
        if late in found:
            break
    assert late in found

    many = [f"wide{i:02}" for i in range(60)]
    pending = {add(job, 1) for job in many}
    cursor = None
    for _ in range(3):
        found, cursor = scan(many, cursor)
        pending -= found
    assert not pending


async def test_slow_default_model_does_not_hold_module_reads(app, client, auth_headers, monkeypatch):
    import asyncio

    monkeypatch.setattr(management, "instance", lambda s: "profile")
    monkeypatch.setattr(management, "invoke", AsyncMock(side_effect=lambda *args: {"items": []}))
    async with app.state.services.default_model_lock:
        async with asyncio.timeout(3):
            for path in ("skills", "connectors", "jobs"):
                response = await client.get(f"/api/v1/assistant/{path}", headers=auth_headers)
                assert response.status_code == 200
