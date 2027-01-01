import asyncio
import secrets
import logging
import time
import hashlib
import json
from typing import Literal

from fastapi import HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field

from .assistant import router
from ..runtime.default_model import binding, local_call


class Action(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    instance: str
    action: Literal["create", "pause", "resume", "trigger", "delete", "cancel", "update", "runs", "preview"]
    id: str | None = Field(None, max_length=256)
    version: str | None = Field(None, max_length=64)
    name: str | None = Field(None, min_length=1, max_length=100)
    prompt: str | None = Field(None, min_length=1, max_length=16000)
    schedule: str | None = Field(None, min_length=1, max_length=128)
    chat: bool = False
    request_id: str | None = Field(None, min_length=1, max_length=128)


def instance(s):
    bound = binding(s.acp_runtime)
    if bound:
        python, env = bound
        return hashlib.sha256(json.dumps([env["HERMES_HOME"], env.get("TALARIA_ROOT", python)]).encode()).hexdigest()
    return None


async def invoke(s, key, payload):
    rt = s.acp_runtime
    if not key or instance(s) != key:
        raise HTTPException(409, "无法确认 Hermes 实例，请重新检测")
    result = await local_call(rt, payload)
    if not isinstance(result, dict) or instance(s) != key:
        raise HTTPException(409, "操作结果待确认，请刷新核对。请勿重复提交")
    def clean(value):
        if isinstance(value, dict):
            return {k: clean(v) for k, v in value.items()}
        if isinstance(value, list):
            return [clean(v) for v in value]
        return rt.clean(value) if isinstance(value, str) else value

    return clean(result)


async def finish_create(s, key, marker, job):
    async with s.repo.db.transaction() as conn:
        await conn.execute("UPDATE assistant_creates SET job=? WHERE instance=? AND marker=? AND job IS NULL",
                           (job, key, marker))
        await conn.execute("""INSERT OR IGNORE INTO assistant_jobs SELECT instance,job FROM assistant_creates
                             WHERE instance=? AND marker=? AND job=? AND chat=1""", (key, marker, job))


async def create_once(s, body, payload):
    key = body.instance
    if not body.request_id or not all((body.name, body.prompt, body.schedule)):
        raise HTTPException(422, "缺少创建请求标识或任务内容")
    if instance(s) != key:
        raise HTTPException(409, "实例已变化，请刷新")
    digest = hashlib.sha256(json.dumps(payload, sort_keys=True).encode()).hexdigest()
    async with s.repo.db.transaction() as conn:
        await conn.execute("INSERT OR IGNORE INTO assistant_creates(instance,request,digest,marker,chat,job) VALUES (?,?,?,?,?,NULL)",
                           (key, body.request_id, digest, secrets.token_hex(24), body.chat))
        entry = await s.repo.db.fetchone(
            "SELECT digest,marker,job FROM assistant_creates WHERE instance=? AND request=?",
            (key, body.request_id))
    if entry["digest"] != digest:
        raise HTTPException(409, "请求标识已用于其他任务")
    if entry["job"]:
        return dict(id=entry["job"], replayed=True)
    async with s.repo.db.transaction() as conn:
        await conn.execute("UPDATE assistant_creates SET misses=0 WHERE marker=? AND job IS NULL", (entry["marker"],))
    result = await invoke(s, key, dict(module="jobs", marker=entry["marker"], **payload))
    await finish_create(s, key, entry["marker"], result["id"])
    return result


async def recover(s, key):
    markers = [r[0] for r in await s.repo.db.fetchall(
        """SELECT marker FROM assistant_creates WHERE instance=? AND job IS NULL
           AND misses<48 ORDER BY misses,marker LIMIT 64""", (key,))]
    if markers:
        data = await invoke(s, key, dict(module="jobs", action="recover", markers=markers))
        async with s.repo.db.transaction() as conn:
            await conn.executemany("UPDATE assistant_creates SET misses=misses+1 WHERE marker=? AND job IS NULL",
                                   [(m,) for m in markers if m not in data["matches"]])
        for marker, job in data["matches"].items():
            if marker in markers:
                await finish_create(s, key, marker, job)


@router.get("/jobs")
async def list_jobs(request: Request):
    s = request.app.state.services
    key = instance(s)
    async with s.management_lock:
        data = await invoke(s, key, dict(module="jobs", action="list"))
        # A late success can surface after automatic reconciliation has stopped.
        for marker, job in data.pop("stamps", {}).items():
            pending = await s.repo.db.fetchone(
                "SELECT 1 FROM assistant_creates WHERE marker=? AND instance=? AND job IS NULL", (marker, key))
            if pending:
                await finish_create(s, key, marker, job)
        ids = await subscriptions(s, key)
        for row in data["items"]:
            if row["id"] in ids:
                row["delivery"] = "Talaria 主对话"
        return dict(**data, instance=key, readonly=s.settings.assistant_read_only)


@router.put("/jobs")
async def change_job(request: Request, body: Action):
    s = request.app.state.services
    if s.settings.assistant_read_only and body.action not in ("runs", "preview"):
        raise HTTPException(403, "服务端已设为只读")
    if s.management_lock.locked():
        raise HTTPException(409, "管理操作进行中，请稍后重试")
    async with s.management_lock:
        payload = body.model_dump(exclude_none=True)
        if body.action == "create":
            return await create_once(s, body, payload)
        result = await invoke(s, body.instance, dict(module="jobs", **payload))
        if body.action == "delete" and result.get("deleted"):
            async with s.repo.db.transaction() as conn:
                await conn.execute("DELETE FROM assistant_jobs WHERE instance=? AND job=?", (body.instance, body.id))
        return result


async def subscriptions(s, key):
    return [r[0] for r in await s.repo.db.fetchall(
        "SELECT job FROM assistant_jobs WHERE instance=?", (key,))]


async def prepare(s):
    async with s.repo.db.transaction() as conn:
        await conn.execute("""CREATE TABLE IF NOT EXISTS assistant_creates(
            instance TEXT, request TEXT, digest TEXT, marker TEXT UNIQUE, chat INTEGER, job TEXT,
            PRIMARY KEY(instance,request))""")
        columns = await s.repo.db.fetchall("PRAGMA table_info(assistant_creates)")
        if not any(c["name"] == "misses" for c in columns):
            await conn.execute("ALTER TABLE assistant_creates ADD COLUMN misses INTEGER NOT NULL DEFAULT 0")
        await conn.execute("""CREATE INDEX IF NOT EXISTS pending_creates
                            ON assistant_creates(instance,misses,marker) WHERE job IS NULL AND misses<48""")
        await conn.execute("CREATE TABLE IF NOT EXISTS assistant_jobs(instance TEXT, job TEXT, PRIMARY KEY(instance,job))")
        await conn.execute("CREATE TABLE IF NOT EXISTS assistant_runs(instance TEXT, job TEXT, run TEXT, PRIMARY KEY(instance,job,run))")


def warn(s, category):
    now = time.monotonic()
    times = vars(s).setdefault("_collector_warnings", {})
    if now >= times.get(category, 0):
        times[category] = now + 300
        logging.getLogger(__name__).warning("Assistant Cron recovery: %s; retry on next scan", category)


async def collect(s):
    key = instance(s)
    if not key or s.management_lock.locked():
        return
    async with s.management_lock:
        try:
            await recover(s, key)
        except HTTPException:
            warn(s, "subscription recovery failed")
    ids = await subscriptions(s, key)
    if not ids:
        return
    async with s.management_lock:
        cursors = vars(s).setdefault("_archive_cursors", {})
        page = await invoke(s, key, dict(module="jobs", action="candidates", ids=ids, cursor=cursors.get(key)))
        selected = {}
        for candidate in page["items"]:
            job, run_id = candidate["job"], candidate["id"]
            if job in ids and not await s.repo.db.fetchone(
                "SELECT 1 FROM assistant_runs WHERE instance=? AND job=? AND run=?", (key, job, run_id)
            ):
                selected.setdefault(job, []).append(run_id)
        data = await invoke(s, key, dict(module="jobs", action="collect", ids=list(selected),
                                         selected=selected)) if selected else {"items": []}
        if page.get("failures") or data.get("failures"):
            warn(s, "archive unavailable")
    for run in sorted(data["items"], key=lambda row: row["id"]):
        if run["id"] not in selected.get(run["job"], ()):
            continue
        async with s.repo.db.transaction() as conn:
            cur = await conn.execute("INSERT OR IGNORE INTO assistant_runs VALUES (?,?,?)",
                                     (key, run["job"], run["id"]))
            if not cur.rowcount:
                continue
            segment = await s.repo.get_or_create_active_segment()
            message = await s.repo.add_message(segment["id"], "assistant", run["text"], source_type="proactive")
            event = await s.repo.append_event("chat.proactive", {"message_id": message["id"], "message": message},
                                              notify={"level": "normal", "title": "定时任务", "body": run["text"][:100]})
        await s.bus.publish(event)
    cursors[key] = page.get("cursor")


async def poll(s):
    while True:
        await asyncio.sleep(30)
        try:
            await collect(s)
        except Exception:
            warn(s, "scan failed")


class ResourceAction(BaseModel):
    model_config = ConfigDict(extra="forbid")
    instance: str
    id: str = Field(max_length=128)
    version: str = Field(max_length=64)
    action: Literal["toggle", "detail"]
    enabled: bool | None = None


async def resources(s, module, body=None):
    key = instance(s)
    payload = dict(module=module, action="list")
    if body:
        if body.instance != key:
            raise HTTPException(409, "实例已变更，请刷新")
        if body.action != "detail" and s.settings.assistant_read_only:
            raise HTTPException(403, "服务端已设为只读")
        payload.update(body.model_dump(exclude_none=True))
    async with s.management_lock:
        result = await invoke(s, key, payload)
    return dict(**result, instance=key, readonly=s.settings.assistant_read_only)


@router.get("/skills")
async def list_skills(request: Request):
    return await resources(request.app.state.services, "skills")


@router.put("/skills")
async def skill_action(body: ResourceAction, request: Request):
    return await resources(request.app.state.services, "skills", body)


class ConnectorAction(ResourceAction):
    id: str | None = Field(None, max_length=128)
    version: str | None = Field(None, max_length=64)
    action: Literal["toggle", "test", "create", "update", "delete"]
    name: str | None = Field(None, pattern=r"^[a-zA-Z0-9_-]{1,64}$")
    url: str | None = Field(None, max_length=2048)
    bearer: str | None = Field(None, max_length=4096, repr=False)
    remove_headers: list[str] | None = Field(None, max_length=64)
    headers: dict[str, str] | None = Field(None, max_length=12, repr=False)
    timeout: int | None = Field(None, ge=1, le=300)
    clear_auth: bool = False


@router.get("/connectors")
async def list_connectors(request: Request):
    s = request.app.state.services
    data = await resources(s, "connectors")
    for row in data["items"]:
        if row["kind"] == "external":
            row["probe"] = s.connector_tests.get((data["instance"], row["id"], row["version"]))
    segment = await s.repo.get_or_create_active_segment()
    if s.acp_runtime.is_session_ready(segment["id"]):
        data["items"].insert(0, dict(kind="system", name="Talaria", enabled=True, readonly=True))
    return data


@router.put("/connectors")
async def connector_action(request: Request):
    # FastAPI's default validation response echoes rejected inputs, including credentials.
    try:
        body = ConnectorAction.model_validate_json(await request.body())
        if body.action == "toggle" and body.enabled is None:
            raise ValueError
        new = body.action == "create" or (body.action == "test" and body.id is None)
        if new and (not body.name or not body.url or body.id or body.version):
            raise ValueError
        if not new and (not body.id or not body.version or body.name is not None):
            raise ValueError
    except ValueError:
        raise HTTPException(422, "连接器参数无效") from None
    s = request.app.state.services
    key = (body.instance, body.id, body.version)
    result = await resources(s, "connectors", body)
    if body.action == "test" and not body.model_fields_set.intersection({"url", "headers", "remove_headers", "bearer", "clear_auth", "timeout"}):
        s.connector_tests[key] = dict(ok=result["ok"])
    elif body.action != "test":
        s.connector_tests.pop(key, None)
    return result
