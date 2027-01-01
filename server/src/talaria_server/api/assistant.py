import re
import time
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field

from .deps import require_auth
from ..runtime.acp import ACPError
from ..runtime.default_model import binding, default_model

router = APIRouter(prefix="/api/v1/assistant", dependencies=[Depends(require_auth)])


class Change(BaseModel):
    model_config = ConfigDict(extra="forbid", str_max_length=512)
    session: str
    version: str
    key: Literal["model", "reasoning_effort"]
    value: str = Field(min_length=1)
    previous: str


async def snapshot(s):
    rt = s.acp_runtime
    segment = await s.repo.get_or_create_active_segment()
    session = rt._sessions.get(segment["id"]) if rt.is_session_ready(segment["id"]) else None
    sid = session.session_id if session else None
    busy = bool(s.chat._active or s.chat._queue or rt.streams)
    options = rt.options.get(sid, {})
    actions = {}
    for key in ("model", "reasoning_effort", "default"):
        local = key == "default"
        source = options.get("model" if local else key, {})
        choices = source.get("choices", [])
        if local:
            choices = [v for v in choices if re.fullmatch(r"[\w.-]+:[\w./:-]+", v)]
        reason = None
        if not sid:
            reason = "首次对话后可切换当前模型，请确认助手已连接"
        elif s.settings.assistant_read_only:
            reason = "服务端已设为只读"
        elif local and not binding(rt):
            reason = rt.binding_reason
        elif not choices:
            reason = "当前会话未提供可选项"
        elif busy and not local:
            reason = "请等待当前回合结束"
        current = None if local else source.get("current")
        if key == "model" and current is None:
            current = rt.models.get(sid)
        actions[key] = dict(current=current, readable=current is not None, choices=choices,
                            writable=not reason, reason=reason,
                            scope="profile" if local else "session",
                            effective="new_sessions" if local else "next_turn")
    return dict(session=sid, version=session.generation if session else None, actions=actions)


async def inspect_models(s, *, refresh):
    data = await snapshot(s)
    if data["session"] and binding(s.acp_runtime):
        async with s.default_model_lock:
            version, expires, value = s.default_model_cache
            if refresh or version != data["version"] or expires <= time.monotonic():
                value = await default_model(s.acp_runtime)
                s.default_model_cache = (data["version"], time.monotonic() + 10, value)
            # A probe can outlive the ACP process or a complete chat turn.
            latest = await snapshot(s)
            if latest["version"] != data["version"]:
                raise HTTPException(409, "检测期间会话已变化，请刷新")
            data = latest
            action = data["actions"]["default"]
            if not value:
                action.update(writable=False, reason="无法读取或验证默认模型")
            else:
                action.update(current=value, readable=True)
    return data


@router.get("/capabilities")
async def capabilities(request: Request, refresh: bool = False):
    data = await inspect_models(request.app.state.services, refresh=refresh)
    for action in data["actions"].values():
        action.pop("choices")
    return data


@router.get("/models")
async def models(request: Request):
    from .management import instance
    services = request.app.state.services
    data = await inspect_models(services, refresh=True)
    return dict(**data, instance=instance(services))


def validate(data, change, key):
    action = data["actions"][key]
    if (data["session"] != change.session or data["version"] != change.version
            or (key != "default" and action["current"] != change.previous)):
        raise HTTPException(409, "会话已变化，请刷新")
    if not action["writable"]:
        raise HTTPException(409, action["reason"])
    if change.value not in action["choices"]:
        raise HTTPException(422, "无效选项")


@router.put("/models/{scope}")
async def update(scope: Literal["session", "default"], change: Change, request: Request):
    s = request.app.state.services
    rt = s.acp_runtime
    if s.settings.assistant_read_only:
        raise HTTPException(403, "服务端已设为只读")
    if scope == "default":
        if change.key != "model":
            raise HTTPException(422, "仅支持默认模型")
        if s.default_model_lock.locked():
            raise HTTPException(409, "正在处理默认模型，请刷新后重试")
        async with s.default_model_lock:
            validate(await snapshot(s), change, "default")
            s.default_model_cache = (None, 0, None)
            saved = await default_model(rt, change.model_dump(include={"value", "previous"}))
            if saved != change.value:
                raise HTTPException(409, "未确认保存结果，请重新读取默认模型")
            return dict(current=saved)
    if s.chat.admission.locked() or rt._lock.locked():
        raise HTTPException(409, "会话正在更新，请刷新后重试")
    async with s.chat.admission, rt._lock:
        validate(await snapshot(s), change, change.key)
        try:
            result = await rt.rpc.request("session/set_config_option", dict(
                sessionId=change.session, configId=change.key, value=change.value), timeout=12)
        except ACPError:
            raise HTTPException(502, "助手未确认切换，请重新检测") from None
        current = rt.remember_options(change.session, result).get(change.key, {}).get("current")
        normalized = (change.key == "model" and current and ":" not in change.value
                      and current.partition(":")[2] == change.value)
        if (current != change.value and not normalized) or (await snapshot(s))["version"] != change.version:
            raise HTTPException(409, "助手返回的状态已变化，请刷新")
        return dict(current=current)
