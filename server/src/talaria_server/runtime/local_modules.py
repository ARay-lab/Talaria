"""Fixed operations executed by model_helper in the verified Hermes environment."""
import heapq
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


MAX_INLINE = 4_000_000


def large_answer(path, job_id):
    """Skip the counted prompt, never searching it for response-like headings."""
    from cron.scheduler_prompt import _PROMPT_FRAME_RE, _RESPONSE_FRAME_RE
    from cron.scheduler import _is_cron_silence_response

    with path.open(encoding="utf-8") as stream:
        header = stream.read(65536)
        frame = _PROMPT_FRAME_RE.search(header)
        if not frame or "## Prompt" in header[:frame.start()] or f"**Job ID:** {job_id}\n" not in header[:frame.start()]:
            raise ValueError
        stream.seek(0)
        remaining = frame.end() + int(frame.group(1))
        while remaining:
            chunk = stream.read(min(remaining, 65536))
            if not chunk:
                raise ValueError
            remaining -= len(chunk)
        if stream.read(2) != "\n\n":
            raise ValueError
        stamp = stream.readline(128) + stream.read(len("## Response\n\n"))
        response = _RESPONSE_FRAME_RE.fullmatch(stamp)
        if not response:
            raise ValueError
        length = int(response.group(1))
        if length <= MAX_INLINE:
            answer = stream.read(length).strip()
        else:
            # Only retain the edges for Hermes' first/last-line silence check.
            first = last = ""
            remaining = length
            while remaining:
                chunk = stream.read(min(remaining, 65536))
                if not chunk:
                    raise ValueError
                remaining -= len(chunk)
                first = (first + chunk).lstrip()[:65536]
                last = (last + chunk).rstrip()[-65536:]
            answer = first + "\n" + last
        if stream.read(2) != "\n":
            raise ValueError
        if not answer.strip() or _is_cron_silence_response(answer):
            return None
        if length > MAX_INLINE:
            return f"【结果过大，完整内容请查看 Hermes 本地任务归档 {job_id}/{path.name}】"
        return answer


def archives(job_id, seen=(), failures=None, page=None, selected=None):
    from cron.jobs import _job_output_dir
    from cron.scheduler_prompt import _archive_answer, _PROMPT_FRAME_RE

    def failed():
        if failures is not None:
            failures.append(1)

    try:
        directory = _job_output_dir(job_id)
        if selected is not None:
            paths = [directory / (name + ".md") for name in selected
                     if re.fullmatch(r"\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d", name)]
        else:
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
            if path.is_symlink() or not path.is_file():
                continue
            if path.stat().st_size > MAX_INLINE:
                answer = large_answer(path, job_id)
            else:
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


def archive_candidates(req):
    """Round-robin heads and backfill independently, without opening archives."""
    from bisect import bisect_right
    from cron.jobs import _job_output_dir

    keys = sorted(set(req["ids"]))
    state = req.get("cursor") or {}
    before = {k: state["before"][k] for k in keys if k in state.get("before", {})}

    def rotate(lane):
        start = bisect_right(keys, state.get(lane, ""))
        return keys[start:] + keys[:start]

    heads = rotate("head")[:24]
    history = rotate("history")[:32]
    items, queues = [], {}
    failures = 0
    for key in dict.fromkeys(heads + history):
        latest = None

        def eligible():
            nonlocal latest
            for path in _job_output_dir(key).iterdir():
                if not re.fullmatch(r"\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d\.md", path.name):
                    continue
                name = path.stem
                if latest is None or name > latest:
                    latest = name
                if key not in before or name < before[key]:
                    yield name

        try:
            # One spare entry because the head may also lead the history page.
            names = heapq.nlargest(33, eligible())
        except FileNotFoundError:
            continue
        except Exception:
            failures += 1
            continue
        if latest and key in heads:
            items.append(dict(job=key, id=latest))
            if names and names[0] == latest:
                names.pop(0)
        if key in history:
            if names:
                queues[key] = iter(names)
            else:
                before.pop(key, None)

    # Give every eligible job one turn before allocating spare slots. Older
    # names sort below the exclusive cursor even while new results arrive.
    last = history[-1] if history else ""
    while queues and len(items) < 32:
        for key in history:
            if key not in queues:
                continue
            name = next(queues[key], None)
            if name is None:
                del queues[key]
                before.pop(key, None)
                continue
            items.append(dict(job=key, id=name))
            before[key] = name
            last = key
            if len(items) == 32:
                break
    if not queues and history:
        last = history[-1]
    return dict(items=items, failures=failures,
                cursor=dict(head=heads[-1] if heads else "", history=last, before=before))


def collect_archives(req):
    if req.get("action") == "candidates":
        return archive_candidates(req)
    items, failures = [], []
    known = req.get("seen", {})
    page = dict(after=req.get("cursor") or [], remaining=64)
    for key in sorted(req["ids"]):
        if page["after"] and key < page["after"][0]:
            continue
        try:
            for run in archives(key, set(known.get(key, ())), failures, page, req.get("selected", {}).get(key)):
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
    if op in ("collect", "candidates"):
        return collect_archives(req)
    if op == "list":
        rows = store.list_jobs(include_disabled=True, include_paused=True)
        stamps = {}
        for row in rows:
            stamp = row.get("talaria_request")
            if isinstance(stamp, dict) and stamp.get("job") == row["id"] and isinstance(stamp.get("marker"), str):
                stamps[stamp["marker"]] = row["id"]
        return dict(items=[job_view(j) for j in rows], stamps=stamps, scheduler=_builtin_gateway_liveness())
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


def http_target(url):
    import ipaddress
    import socket
    from urllib.parse import urlsplit

    if not re.fullmatch(r"https?://[A-Za-z0-9.-]+(?::[0-9]+)?(?:/[A-Za-z0-9._~%/+:-]*)?", url):
        raise ValueError
    parsed = urlsplit(url)
    if parsed.port == 0:
        raise ValueError
    addresses = socket.getaddrinfo(parsed.hostname, parsed.port or (443 if parsed.scheme == "https" else 80),
                                   type=socket.SOCK_STREAM)
    for entry in addresses:
        ip = ipaddress.ip_address(entry[4][0])
        if not ip.is_global or ip.is_multicast or ip.is_reserved or ip.is_link_local or (ip.version == 6 and (ip.ipv4_mapped or ip.sixtofour or ip.teredo)):
            raise ValueError
    return parsed, addresses[0][4][0]


def profile_values(config):
    from dotenv import dotenv_values

    path = config.get_env_path()
    if path.is_symlink() or path.resolve() != config.get_config_path().resolve().parent / ".env":
        raise ValueError
    return dotenv_values(path, interpolate=False) if path.exists() else {}


def probe_config(cfg, config):
    # Only existing Authorization bindings can reach this point. Never expand process env.
    headers = dict(cfg.get("headers", {}))
    for key, value in headers.items():
        if "$" not in value:
            continue
        match = re.fullmatch(r"Bearer \$\{(MCP_[A-Za-z0-9_]+)\}", value)
        if not match or key.lower() != "authorization":
            raise ValueError
        token = profile_values(config).get(match[1])
        if not token or not re.fullmatch(r"[!-~]{1,4096}", token) or "$" in token:
            raise ValueError
        headers[key] = "Bearer " + token
    return dict(cfg, headers=headers) if headers else cfg


def http_candidate(original, req):
    cfg = dict(original)
    if cfg.get("command") or cfg.get("auth") or cfg.get("transport") == "sse":
        raise ValueError
    url = req.get("url", cfg.get("url"))
    if url != cfg.get("url"):
        # Never move implicit credentials or unknown authentication settings.
        if set(cfg) - {"url", "enabled", "headers", "timeout", "tools", "strict_redirect_headers",
                       "connect_timeout", "description", "transport"}:
            raise ValueError
        cfg.pop("headers", None)
        cfg["url"] = url
    if req.get("clear_auth"):
        cfg.pop("headers", None)
    if "headers" in req or "remove_headers" in req:
        headers = req.get("headers", {}).copy()
        removed = {key.lower() for key in req.get("remove_headers", [])}
        if any(not key.startswith("x-") for key in removed):
            raise ValueError
        if any("$" in value for value in headers.values()):
            raise ValueError
        if any(not re.fullmatch(r"X-[A-Za-z0-9-]{1,60}", k, re.I) or
               k.lower().startswith(("x-forwarded", "x-original", "x-rewrite", "x-http-method"))
               for k in headers):
            raise ValueError
        if len({h.lower() for h in headers}) != len(headers):
            raise ValueError
        for key, value in cfg.get("headers", {}).items():
            if key.lower() not in removed and key.lower() not in {k.lower() for k in headers}:
                headers[key] = value
        cfg["headers"] = headers
    if "bearer" in req:
        if "$" in req["bearer"]:
            raise ValueError
        cfg["headers"] = {k: v for k, v in cfg.get("headers", {}).items() if k.lower() != "authorization"}
        if req["bearer"]:
            cfg["headers"]["Authorization"] = "Bearer " + req["bearer"]
    if cfg.get("headers"):
        if not url.startswith("https://") or any(
                not re.fullmatch(r"(?:authorization|x-[a-z0-9-]+)", key, re.I) for key in cfg["headers"]
        ) or any(not re.fullmatch(r"[ -~]{1,4100}", v)
                                                for v in cfg["headers"].values()):
            raise ValueError
        cfg["strict_redirect_headers"] = True
    if "timeout" in req:
        cfg["timeout"] = req["timeout"]
    return cfg


def probe_http(cfg):
    """One MCP initialization request. Pin the validated address, retain TLS hostname, never redirect."""
    import http.client
    import socket

    target, address = http_target(cfg["url"])
    cls = http.client.HTTPSConnection if target.scheme == "https" else http.client.HTTPConnection
    conn = cls(target.hostname, target.port, timeout=min(7, cfg.get("timeout", 7)))
    conn._create_connection = lambda pair, *args: socket.create_connection((address, pair[1]), *args)
    body = json.dumps(dict(jsonrpc="2.0", id=1, method="initialize", params=dict(
        protocolVersion="2025-03-26", capabilities={}, clientInfo=dict(name="Talaria", version="1"))))
    try:
        conn.request("POST", target.path or "/", body, {**cfg.get("headers", {}),
                     "Content-Type": "application/json", "Accept": "application/json, text/event-stream"})
        res = conn.getresponse()
        if 300 <= res.status < 400:
            raise ValueError
        if res.status != 200:
            return False
        if res.getheader("Content-Type", "").startswith("text/event-stream"):
            for _ in range(32):
                line = res.readline(65536)
                if line.startswith(b"data:"):
                    data = json.loads(line[5:])
                    break
            else:
                return False
        else:
            data = json.loads(res.read(65536))
        return data.get("id") == 1 and isinstance(data.get("result", {}).get("protocolVersion"), str)
    finally:
        conn.close()


def store_bearer(config, candidate, token):
    import secrets

    if not re.fullmatch(r"[!-~]{1,4096}", token) or "$" in token:
        raise ValueError
    # Fresh keys keep shared and previous bindings intact even on partial failure.
    key = "MCP_TALARIA_" + secrets.token_hex(16).upper() + "_API_KEY"
    if key in profile_values(config):
        raise ValueError
    config.save_env_value(key, token)
    if profile_values(config).get(key) != token:
        raise ValueError
    candidate["headers"]["Authorization"] = "Bearer ${" + key + "}"


def display_address(url):
    from urllib.parse import urlsplit

    try:
        parts = urlsplit(url)
        if parts.scheme not in ("http", "https") or not parts.hostname or not re.fullmatch(
                r"[a-z0-9.:-]+", parts.hostname):
            return None
        host = f"[{parts.hostname}]" if ":" in parts.hostname else parts.hostname
        if parts.port:
            host += f":{parts.port}"
        path = []
        mask = False
        for segment in parts.path.split("/"):
            safe = re.fullmatch(r"[a-zA-Z0-9._-]{0,24}", segment)
            if re.search(r"(?:token|secret|password|api[-_]?key|signature)[-_.].+|^(?:sk|ghp|github_pat)[_-]", segment, re.I):
                safe = False
            path.append(segment if safe and not mask else "…")
            mask = bool(re.search(r"token|secret|auth|key|signature|password", segment, re.I))
        return f"{parts.scheme}://{host}" + "/".join(path) + ("?…" if parts.query else "")
    except (TypeError, ValueError):
        return None


def connector_view(name, cfg, plugin):
    local = bool(cfg.get("command"))
    return dict(id=version(["external", name]), version=version([name, cfg, plugin]),
                name=name, kind="external", readonly=bool(plugin), address=display_address(cfg.get("url", "")) if not local else None,
                headerNames=[key for key in (cfg.get("headers") or {}) if re.fullmatch(r"X-[A-Za-z0-9-]{1,60}", key, re.I)],
                authenticated=bool(cfg.get("headers") or cfg.get("auth")), timeout=cfg.get("timeout"),
                enabled=cfg.get("enabled", True), transport="stdio" if local else "HTTP")


def connectors(req):
    import asyncio
    from hermes_cli import config
    from tui_gateway.mcp_rpc_helpers import server_configs_with_sources

    op = req["action"]
    path = config.get_config_path()
    with config.user_config_edit(path) as raw:
        entries = dict(raw.get("mcp_servers") or {})
        servers, plugins = server_configs_with_sources(entries)
        items = [connector_view(n, cfg, plugins[n] or n not in entries) for n, cfg in servers.items()]
        if op == "list":
            return dict(items=items)
        if op == "create" or (op == "test" and not req.get("id")):
            name = req["name"]
            if name in servers or name in entries:
                raise ValueError
            cfg = {"enabled": False}
        else:
            item = next(r for r in items if r["id"] == req["id"])
            name = item["name"]
            if item["readonly"] or item["version"] != req["version"]:
                raise ValueError
            cfg = dict(entries[name])
        if op == "delete":
            del entries[name]
        elif op == "toggle":
            if req["enabled"] and "url" in cfg:
                if not probe_http(probe_config(http_candidate(cfg, {}), config)):
                    raise ValueError
            entries[name] = dict(cfg, enabled=req["enabled"])
        elif op == "test" and cfg.get("command") and "url" not in cfg:
            from hermes_cli.web_routers import mcp
            result = asyncio.run(mcp.test_mcp_server(name, refresh=True))
            return dict(ok=bool(result["ok"]))
        elif op in ("create", "update", "test"):
            candidate = http_candidate(cfg, req)
            if op == "test":
                try:
                    return dict(ok=probe_http(probe_config(candidate, config)))
                except Exception:
                    return dict(ok=False)
            if not probe_http(probe_config(candidate, config)):
                raise ValueError
            if req.get("bearer"):
                store_bearer(config, candidate, req["bearer"])
            entries[name] = candidate
        else:
            raise ValueError
        raw["mcp_servers"] = entries
        config._write_user_config(path, raw)
        if config.require_readable_config_before_write(path).get("mcp_servers", {}) != entries:
            raise ValueError
        return dict(ok=True)
