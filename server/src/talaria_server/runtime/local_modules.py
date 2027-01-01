"""Fixed operations executed by model_helper in the verified Hermes environment."""
import hashlib
import json
import re


def version(row):
    return hashlib.sha256(json.dumps(row, sort_keys=True, default=str).encode()).hexdigest()


def dispatch(req):
    if req["module"] == "connectors":
        return connectors(req)
    if req["module"] == "skills":
        return skills(req)
    if req["module"] == "jobs":
        return jobs(req)
    raise ValueError


def archives(job_id, seen=(), failures=None, page=None):
    from cron.jobs import _job_output_dir
    from cron.scheduler_prompt import _archive_answer, _PROMPT_FRAME_RE

    def failed():
        if failures is not None:
            failures.append(1)

    try:
        directory = _job_output_dir(job_id)
        paths = sorted(directory.iterdir())
    except FileNotFoundError:
        return  # No output yet.
    except (OSError, ValueError):
        failed()
        return
    for path in paths:
        if not re.fullmatch(r"\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d\.md", path.name) or path.stem in seen:
            continue
        if page is not None:
            position = [job_id, path.stem]
            if position <= page["after"]:
                continue
            if not page["remaining"]:
                return
            page["remaining"] -= 1
            page["last"] = position
        try:
            if path.is_symlink() or not path.is_file() or path.stat().st_size > 2_000_000:
                continue
            doc = path.read_text(encoding="utf-8")
            frame = _PROMPT_FRAME_RE.search(doc)
            if not frame or "## Prompt" in doc[:frame.start()] or f"**Job ID:** {job_id}\n" not in doc[:frame.start()]:
                continue
            answer = _archive_answer(doc)
        except (OSError, ValueError, OverflowError):
            failed()
            continue
        if answer and answer != "(No response generated)":
            if len(answer) > 64000:
                answer = answer[:64000] + f"\n\n【内容已截断，完整结果请查看 Hermes 本地任务归档 {job_id}/{path.name}】"
            yield dict(id=path.stem, text=answer)


def collect_archives(req):
    items, failures = [], []
    known = req.get("seen", {})
    page = dict(after=req.get("cursor") or [], remaining=64)
    for key in sorted(req["ids"]):
        if page["after"] and key < page["after"][0]:
            continue
        try:
            for run in archives(key, set(known.get(key, ())), failures, page):
                items.append(dict(job=key, **run))
                if len(items) >= 32:
                    return dict(items=items, failures=len(failures), cursor=page["last"])
            if not page["remaining"]:
                return dict(items=items, failures=len(failures), cursor=page["last"])
        except Exception:
            # A provider-specific resolution or parser failure must stay job-local.
            failures.append(1)
    return dict(items=items, failures=len(failures))


def job_view(row):
    row = dict(row)
    running = bool(row.pop("live_execution", None))
    row.pop("latest_execution", None)
    keys = ("id", "name", "schedule_display", "timezone", "next_run_at", "enabled", "state",
            "last_status", "last_run_at", "manual_run_at")
    editable = row.get("deliver") == "local" and not any(row.get(k) for k in (
        "script", "monitor_script", "monitor_url", "no_agent", "workdir", "failure_deliver", "skills"))
    return {**{k: row.get(k) for k in keys}, "version": version(row), "editable": editable, "running": running,
            "prompt": row.get("prompt") if editable else None,
            "delivery": "本地" if row.get("deliver") == "local" else "其他投递目标"}


def matched_jobs(store, markers):
    matches = {}
    for job in store.load_jobs():
        stamp = job.get("talaria_request")
        if not isinstance(stamp, dict) or stamp.get("job") != job.get("id"):
            continue
        marker = stamp.get("marker")
        if isinstance(marker, str) and marker in markers:
            matches[marker] = job["id"] if marker not in matches else None
    return matches


def create_marked(store, fields, marker):
    import fcntl
    import os
    from hermes_constants import get_hermes_home

    # A helper may outlive the server that started it. Serialize lookup + create
    # across generations using the profile directory, without a new lock file.
    fd = os.open(get_hermes_home(), os.O_DIRECTORY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        matches = matched_jobs(store, {marker})
        if marker not in matches:
            def stamp(job):
                job["talaria_request"] = dict(marker=marker, job=job["id"])

            store.create_job(**fields, deliver="local", approve=stamp)
            matches = matched_jobs(store, {marker})
        return job_view(store.get_job(matches[marker]))
    finally:
        os.close(fd)


def jobs(req):
    from cron import jobs as store
    from hermes_cli.cron import _builtin_gateway_liveness
    op = req["action"]
    if op == "recover":
        found = matched_jobs(store, set(req["markers"]))
        return dict(matches={m: j for m, j in found.items() if j})
    if op == "collect":
        return collect_archives(req)
    if op == "list":
        return dict(items=[job_view(j) for j in store.list_jobs(include_disabled=True, include_paused=True)],
                    scheduler=_builtin_gateway_liveness())
    fields = {k: req[k] for k in ("name", "prompt", "schedule") if req.get(k)}
    if op == "preview":
        existing = store.get_job(req["id"]) if req.get("id") else None
        parsed = store.parse_schedule(req["schedule"], timezone=existing)
        return dict(next_run_at=store.compute_next_run(parsed, timezone=existing))
    if op == "create":
        if len(fields) != 3:
            raise ValueError
        return create_marked(store, fields, req["marker"])
    key = req["id"]
    row = store.get_job(key)
    if not row or row["id"] != key:
        raise ValueError
    if op == "runs":
        from hermes_cli.web_routers.cron import _list_cron_job_runs_sync
        from fastapi import HTTPException
        try:
            runs = _list_cron_job_runs_sync(key)["runs"]
        except HTTPException as exc:
            if exc.status_code != 503:
                raise
            runs = [dict(title=r["id"], preview=r["text"]) for r in archives(key)]
        return dict(items=[{k: r.get(k) for k in ("started_at", "title", "preview", "status")} for r in runs])
    if job_view(row)["version"] != req["version"] or not job_view(row)["editable"]:
        raise ValueError
    if op == "update" and fields:
        store.update_job(key, fields)
    elif op == "pause":
        store.pause_job(key)
    elif op == "resume":
        store.resume_job(key)
    elif op == "trigger" and not row.get("manual_run_at"):
        if not store.trigger_job(key):
            raise ValueError
    elif op == "cancel":
        if not store.cancel_job_run(key)["cancelled"]:
            raise ValueError
    elif op == "delete":
        if not store.remove_job(key) or store.get_job(key):
            raise ValueError
        return {"deleted": True}
    else:
        raise ValueError
    saved = store.get_job(key)
    if op in ("pause", "resume") and saved["enabled"] != (op == "resume"):
        raise ValueError
    if op == "trigger" and not saved.get("manual_run_at"):
        raise ValueError
    return job_view(saved)


def skills(req):
    import asyncio
    from collections import Counter
    from hermes_cli.web_models import SkillToggle
    from hermes_cli.web_routers import skills as api

    rows = asyncio.run(api.get_skills())
    counts = Counter(r["name"] for r in rows)
    items = []
    for row in rows:
        name = row["name"]
        key = version([name, row.get("path")])
        reason = None
        if counts[name] > 1:
            reason = "同名技能共享启停状态"
        elif row.get("revoked") or row.get("locked") or not row.get("path"):
            reason = "受限或锁定的技能"
        item = dict(id=key, name=name, description=row.get("description"), source=row.get("provenance"),
                    enabled=row["enabled"], reason=reason, version=version([key, row["enabled"], reason]))
        items.append(item)
        if req.get("id") != key or req.get("version") != item["version"]:
            continue
        if req["action"] == "detail":
            body = asyncio.run(api.get_skill_content(name, path=row["path"]))
            return {"content": body["content"][:128000]}
        if req["action"] == "toggle" and not reason:
            asyncio.run(api.toggle_skill(SkillToggle(name=name, path=row["path"], enabled=req["enabled"])))
            fresh = skills({"action": "list"})["items"]
            return next(r for r in fresh if r["id"] == key and r["enabled"] == req["enabled"])
    if req["action"] != "list":
        raise ValueError
    return dict(items=items)


def connectors(req):
    import asyncio
    from hermes_cli.web_models import MCPEnabledToggle, MCPServerToolsUpdate
    from hermes_cli.web_routers import mcp

    op = req["action"]
    items = []
    rows = asyncio.run(mcp.list_mcp_servers())["servers"]
    for row in rows:
        name = row["name"]
        key = version(["external", name])
        filters = row.get("tools") or {}
        item = dict(id=key, version=version(row), name=name, kind="external",
                    enabled=row["enabled"], transport=row["transport"],
                    include=filters.get("include"), exclude=filters.get("exclude") or [])
        items.append(item)
        if req.get("id") != key or req.get("version") != item["version"]:
            continue
        if op == "test":
            result = asyncio.run(mcp.test_mcp_server(name, refresh=True))
            names = [t.get("name") if isinstance(t, dict) else t for t in result.get("tools", [])]
            return dict(ok=result["ok"], tools=[n for n in names if isinstance(n, str)])
        if op == "toggle":
            asyncio.run(mcp.set_mcp_server_enabled(name, MCPEnabledToggle(enabled=req["enabled"])))
        elif op == "tools":
            asyncio.run(mcp.set_mcp_server_tools(name, MCPServerToolsUpdate(include=req["include"], exclude=[])))
        else:
            raise ValueError
        fresh = next(r for r in connectors({"action": "external"})["items"] if r["id"] == key)
        if op == "toggle" and fresh["enabled"] != req["enabled"]:
            raise ValueError
        if op == "tools" and (set(fresh["include"] or []) != set(req["include"]) or fresh["exclude"]):
            raise ValueError
        return fresh
    if op == "list":
        try:
            from hermes_cli.web_routers.tools import get_toolsets
            for row in asyncio.run(get_toolsets()):
                items.append(dict(kind="builtin", name=row["label"], enabled=row["enabled"],
                                  platform=row["platform"], tools=row["tools"]))
        except Exception:
            return dict(items=items, builtinUnavailable=True)
    elif op != "external":
        raise ValueError
    return dict(items=items)
