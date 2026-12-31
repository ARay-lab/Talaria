from __future__ import annotations

import asyncio
import json
import logging
import random
import re
import uuid
from contextlib import suppress
from datetime import datetime, timedelta, timezone
from typing import Any, Callable, TypedDict
from zoneinfo import ZoneInfo

from .channel_skill import wakeup_instructions
from .db.repository import WakeupQuota
from .runtime import AgentRuntime
from .schemas import VALID_NOTIFY_LEVELS

logger = logging.getLogger("talaria.wakeup")

CONFIG_KEY = "wakeup"
LOG_RETENTION = 50
MIN_CHECK_INTERVAL_SECONDS = 25 * 60
MAX_CHECK_INTERVAL_SECONDS = 45 * 60

DEFAULT_CONFIG: dict[str, Any] = {
    "enabled": True,
    "timezone": "Asia/Shanghai",
    "quiet_start": "23:00",
    "quiet_end": "08:30",
    "max_wakeups_per_day": 4,
    "max_messages_per_day": 4,
    "cooldown_hours": 3.0,
    "probability": 0.2,
    "recent_chat_grace_minutes": 30,
    "custom_prompt": "",
}

LEGACY_MAX_WAKEUPS_KEY = "max_wakeups_per_half_day"

_WEEKDAYS = "一二三四五六日"
_HHMM_RE = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")

_CONFIG_LIMITS = {
    "max_wakeups_per_day": (1, 20),
    "max_messages_per_day": (1, 20),
    "recent_chat_grace_minutes": (0, 240),
}
_FLOAT_LIMITS = {
    "cooldown_hours": (0.5, 24.0),
    "probability": (0.05, 1.0),
}


def _as_utc(value: datetime) -> datetime:
    if value.tzinfo is None:
        return value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc)


def _iso(value: datetime) -> str:
    return _as_utc(value).isoformat(timespec="milliseconds")


def _parse_iso(raw: str | None) -> datetime | None:
    if not raw:
        return None
    try:
        parsed = datetime.fromisoformat(str(raw).replace("Z", "+00:00"))
    except ValueError:
        return None
    return _as_utc(parsed)


def _validate_hhmm(key: str, value: Any) -> str:
    if not isinstance(value, str) or not _HHMM_RE.match(value):
        raise ValueError(f"{key} 必须为 HH:MM 格式")
    return value


def _validate_timezone(value: Any) -> str:
    if not isinstance(value, str) or not value.strip():
        raise ValueError("timezone 必须为有效的 IANA 时区")
    cleaned = value.strip()
    try:
        ZoneInfo(cleaned)
    except Exception as exc:  # noqa: BLE001 - ZoneInfo raises several error types
        raise ValueError(f"无效的时区: {cleaned}") from exc
    return cleaned


def validate_config(config: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(config, dict):
        raise ValueError("配置必须为对象")
    unknown = set(config) - set(DEFAULT_CONFIG)
    if unknown:
        raise ValueError(f"未知配置项: {', '.join(sorted(unknown))}")
    if not isinstance(config.get("enabled"), bool):
        raise ValueError("enabled 必须为布尔值")
    timezone_name = _validate_timezone(config.get("timezone"))
    quiet_start = _validate_hhmm("quiet_start", config.get("quiet_start"))
    quiet_end = _validate_hhmm("quiet_end", config.get("quiet_end"))
    normalized: dict[str, Any] = {
        "enabled": config["enabled"],
        "timezone": timezone_name,
        "quiet_start": quiet_start,
        "quiet_end": quiet_end,
    }
    for key, (low, high) in _CONFIG_LIMITS.items():
        value = config.get(key)
        if isinstance(value, bool) or not isinstance(value, int):
            raise ValueError(f"{key} 必须为整数")
        if value < low or value > high:
            raise ValueError(f"{key} 必须在 {low}-{high} 之间")
        normalized[key] = value
    for key, (low, high) in _FLOAT_LIMITS.items():
        value = config.get(key)
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise ValueError(f"{key} 必须为数值")
        number = float(value)
        if number < low or number > high:
            raise ValueError(f"{key} 必须在 {low:g}-{high:g} 之间")
        normalized[key] = number
    custom_prompt = config.get("custom_prompt", "")
    if not isinstance(custom_prompt, str):
        raise ValueError("custom_prompt 必须为字符串")
    if len(custom_prompt) > 4000:
        raise ValueError("custom_prompt 最多 4000 字符")
    normalized["custom_prompt"] = custom_prompt
    return normalized


def legacy_daily_wakeups(value: Any) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValueError("max_wakeups_per_half_day 必须为整数")
    return min(20, value * 2)


def _normalize_legacy_config(raw: Any) -> tuple[dict[str, Any], bool]:
    if not isinstance(raw, dict):
        return {}, False
    stored = dict(raw)
    changed = False
    if LEGACY_MAX_WAKEUPS_KEY in stored:
        legacy = stored.pop(LEGACY_MAX_WAKEUPS_KEY)
        changed = True
        if "max_wakeups_per_day" not in stored:
            stored["max_wakeups_per_day"] = legacy_daily_wakeups(legacy)
    return stored, changed


def merge_config(raw: Any) -> dict[str, Any]:
    stored, _ = _normalize_legacy_config(raw)
    merged = {key: stored.get(key, value) for key, value in DEFAULT_CONFIG.items()}
    return validate_config(merged)


def _minutes(hhmm: str) -> int:
    hour, minute = hhmm.split(":", 1)
    return int(hour) * 60 + int(minute)


def in_quiet_hours(local: datetime, quiet_start: str, quiet_end: str) -> bool:
    start = _minutes(quiet_start)
    end = _minutes(quiet_end)
    if start == end:
        return False
    current = local.hour * 60 + local.minute
    if start < end:
        return start <= current < end
    # Crosses midnight, e.g. 23:00-08:30.
    return current >= start or current < end


class WakeupMessage(TypedDict):
    text: str
    notify_level: str
    openui_dsl: str | None


class WakeupAlreadySent(ValueError):
    """Another delivery channel won the race for this wakeup."""


def _unique_fields(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("唤醒 JSON 包含重复字段")
    return fields


def parse_wakeup_reply(raw: str) -> WakeupMessage | None:
    if not isinstance(raw, str):
        raise ValueError("唤醒回复缺少 JSON")
    fence = re.fullmatch(r"\s*```(?:json)?\s*(.*?)\s*```\s*", raw, re.I | re.S)
    try:
        data = json.loads(fence.group(1) if fence else raw, object_pairs_hook=_unique_fields)
    except json.JSONDecodeError as exc:
        raise ValueError(f"唤醒 JSON 格式错误（位置 {exc.pos}）") from exc
    if not isinstance(data, dict) or data.get("action") not in ("send", "silent"):
        raise ValueError("唤醒 action 必须为 send 或 silent")
    if data["action"] == "silent":
        return None
    text = data.get("text")
    level = data.get("notify_level", "normal")
    dsl = data.get("openui_dsl")
    if not isinstance(text, str) or not text.strip():
        raise ValueError("唤醒 text 必须为非空字符串")
    if not isinstance(level, str) or level not in VALID_NOTIFY_LEVELS:
        raise ValueError("唤醒 notify_level 无效")
    if dsl is not None and not isinstance(dsl, str):
        raise ValueError("唤醒 openui_dsl 必须为字符串或 null")
    return {"text": text, "notify_level": level, "openui_dsl": dsl}


def build_wakeup_prompt(
    local: datetime,
    custom_prompt: str = "",
    *,
    wakeup_id: str | None = None,
    goals_context: str | None = None,
) -> str:
    weekday = f"周{_WEEKDAYS[local.weekday()]}"
    header = f"[自主查看窗口 · {local.strftime('%Y-%m-%d %H:%M')} {weekday}]"
    prompt = (
        f"{header}\n\n"
        '自然判断是否值得主动联系，只返回 JSON。发送时回复\n'
        '{"action":"send","text":"消息正文","notify_level":"normal","openui_dsl":null}\n'
        '不打扰时回复 {"action":"silent"}。不要提及触发本身。'
    )
    if wakeup_id:
        prompt += (
            f"\n\n若使用旧工具 talaria_send_wakeup_message，必须传入 wakeup_id={wakeup_id}。"
            "只发一条，不要在正文中包含该标识。"
        )
    goal_extra = goals_context.strip() if isinstance(goals_context, str) else ""
    if goal_extra:
        prompt += (
            "\n\n待跟进目标近况：\n"
            f"{goal_extra}\n"
            "请结合记忆自然判断是否发起温和的跟进或复盘问候；不强制，也不要机械催打卡。"
        )
    extra = custom_prompt.strip() if isinstance(custom_prompt, str) else ""
    if extra:
        prompt += f"\n\n补充指引：\n{extra}"
    return prompt


class WakeupConflict(Exception):
    pass


class WakeupService:
    """Randomized autonomous wakeup checks backed by SQLite state."""

    def __init__(
        self,
        services: Any,
        *,
        clock: Callable[[], datetime] | None = None,
        rng: Callable[[], float] | None = None,
        hermes: AgentRuntime | None = None,
    ) -> None:
        self.services = services
        self.repo = services.repo
        self.settings = services.settings
        self.clock: Callable[[], datetime] = clock or (
            lambda: datetime.now(timezone.utc)
        )
        self.rng: Callable[[], float] = rng or random.random
        self._hermes = hermes
        self._lock = asyncio.Lock()
        # MCP callbacks run in separate tasks while check_and_wake holds _lock.
        self._send_lock = asyncio.Lock()
        self._active_id: str | None = None
        self._request_id: str | None = None
        self._sent_ids: list[int] = []
        self._forced = False
        self._chat_count = 0
        self._scheduler_task: asyncio.Task | None = None
        self._reschedule_event = asyncio.Event()

    @property
    def hermes(self) -> AgentRuntime:
        if self._hermes is not None:
            return self._hermes
        return self.services.hermes

    @hermes.setter
    def hermes(self, value: AgentRuntime) -> None:
        self._hermes = value

    def _now(self) -> datetime:
        return _as_utc(self.clock())

    def _local_now(self, config: dict[str, Any]) -> datetime:
        return self._now().astimezone(ZoneInfo(config["timezone"]))

    async def load_config(self) -> dict[str, Any]:
        raw = await self.repo.get_app_setting(CONFIG_KEY)
        config = merge_config(raw)
        if isinstance(raw, dict) and LEGACY_MAX_WAKEUPS_KEY in raw:
            await self.repo.set_app_setting(CONFIG_KEY, config)
        return config

    async def update_config(self, patch: dict[str, Any]) -> dict[str, Any]:
        if not isinstance(patch, dict):
            raise ValueError("配置必须为对象")
        patch = dict(patch)
        if LEGACY_MAX_WAKEUPS_KEY in patch:
            legacy = patch.pop(LEGACY_MAX_WAKEUPS_KEY)
            if legacy is None:
                raise ValueError(f"{LEGACY_MAX_WAKEUPS_KEY} 不能为空")
            if "max_wakeups_per_day" not in patch:
                patch["max_wakeups_per_day"] = legacy_daily_wakeups(legacy)
        unknown = set(patch) - set(DEFAULT_CONFIG)
        if unknown:
            raise ValueError(f"未知配置项: {', '.join(sorted(unknown))}")
        # Only explicitly provided fields participate; None is rejected as invalid.
        for key in patch:
            if patch[key] is None:
                raise ValueError(f"{key} 不能为空")
        async with self.repo.db.transaction():
            current = await self.load_config()
            config = validate_config({**current, **patch})
            await self.repo.set_app_setting(CONFIG_KEY, config)
        self.reschedule_scheduler()
        return config

    async def _effective_state(self, today: str) -> dict[str, Any]:
        row = await self.repo.get_wakeup_state()
        if row is None:
            return {
                "day_key": today,
                "daily_wakeups": 0,
                "daily_sent": 0,
                "last_wakeup_at": None,
                "last_sent_at": None,
                "last_check_at": None,
                "updated_at": None,
            }
        state = dict(row)
        if state.get("day_key") != today:
            # Natural-day rollover resets counters while keeping last timestamps
            # so cooldown still bridges midnight.
            state["day_key"] = today
            state["daily_wakeups"] = 0
            state["daily_sent"] = 0
        return state

    @staticmethod
    def _public_state(
        state: dict[str, Any], local: datetime, timezone_name: str
    ) -> dict[str, Any]:
        return {
            "day_key": state["day_key"],
            "daily_wakeups": int(state.get("daily_wakeups") or 0),
            "daily_sent": int(state.get("daily_sent") or 0),
            "last_wakeup_at": state.get("last_wakeup_at"),
            "last_sent_at": state.get("last_sent_at"),
            "last_check_at": state.get("last_check_at"),
            "updated_at": state.get("updated_at"),
            "timezone": timezone_name,
        }

    async def get_payload(self) -> dict[str, Any]:
        config = await self.load_config()
        local = self._local_now(config)
        today = local.date().isoformat()
        state = await self._effective_state(today)
        public_state = self._public_state(state, local, config["timezone"])
        logs = await self.repo.list_wakeup_logs(LOG_RETENTION)
        return {
            "configured": True,
            "config": config,
            "state": public_state,
            "recent_logs": logs,
        }

    def _has_active_turn(self) -> bool:
        chat = getattr(self.services, "chat", None)
        active = getattr(chat, "_active", None)
        return bool(active)

    async def _recent_chat(self, now: datetime, grace_minutes: int) -> bool:
        if grace_minutes <= 0:
            return False
        raw = await self.repo.latest_chat_message_at()
        latest = _parse_iso(raw)
        if latest is None:
            return False
        return (now - latest) < timedelta(minutes=grace_minutes)

    async def _write_log(
        self,
        checked_at: str,
        *,
        triggered: bool,
        outcome: str,
        reason: str = "",
        sent_message_id: int | None = None,
        details: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        return await self.repo.add_wakeup_log(
            checked_at=checked_at,
            triggered=triggered,
            outcome=outcome,
            reason=reason,
            sent_message_id=sent_message_id,
            details=details or {},
            keep=LOG_RETENTION,
        )

    async def validate_send(self, wakeup_id: str) -> WakeupQuota:
        if not wakeup_id or wakeup_id != self._active_id:
            raise ValueError("无效或已过期的 wakeup_id")
        config = await self.load_config()
        now = self._now()
        local = now.astimezone(ZoneInfo(config["timezone"]))
        day = local.date().isoformat()
        if not config["enabled"]:
            raise ValueError("随机唤醒已关闭")
        if (
            self._has_active_turn()
            or self.services.chat.admission_count != self._chat_count
            or await self._recent_chat(now, config["recent_chat_grace_minutes"])
        ):
            raise ValueError("已有聊天活动，取消唤醒消息")
        # A single wakeup window may emit at most one message, whether natural
        # or manually forced. Enforced inside the serialized/send-locked
        # transaction so concurrent MCP callbacks cannot bypass it.
        if self._sent_ids:
            raise WakeupAlreadySent("本次唤醒最多发送一条消息")
        limit = config["max_messages_per_day"]
        state = await self._effective_state(day)
        if self._forced:
            limit = max(limit, state["daily_sent"] + 1)
        elif state["daily_sent"] >= limit:
            raise ValueError("唤醒已过期或今日主动消息已达上限")
        elif in_quiet_hours(local, config["quiet_start"], config["quiet_end"]):
            raise ValueError("当前处于静默时段")
        # The stream can time out while the callback awaits database reads.
        if wakeup_id != self._active_id:
            raise ValueError("唤醒已结束")
        return WakeupQuota(day, _iso(now), limit)

    async def add_message(
        self,
        wakeup_id: str,
        segment_id: int,
        text: str,
        openui_dsl: str | None,
        *,
        attachments: list[dict[str, Any]] | None = None,
    ) -> dict[str, Any]:
        async with self._send_lock, self.services.chat.admission, self.repo.db.transaction():
            await self.services.persist_media(attachments)
            quota = await self.validate_send(wakeup_id)
            message = await self.repo.add_message(
                segment_id, "assistant", text, openui_dsl=openui_dsl,
                attachments=attachments,
                source_type="proactive", wakeup_quota=quota,
            )
            if self._request_id:
                await self.repo.record_wakeup_send(self._request_id, message["id"])
            self._sent_ids.append(message["id"])
            return message

    async def check_and_wake(
        self,
        *,
        dry_run: bool = False,
        force: bool = False,
        source: str = "scheduler",
        client_request_id: str | None = None,
    ) -> dict[str, Any]:
        if source == "manual" and self._lock.locked():
            raise WakeupConflict("已有唤醒正在执行，请稍后重试")
        async with self._lock:
            if client_request_id:
                for log in await self.repo.list_wakeup_logs(LOG_RETENTION):
                    details = log["details"]
                    if details.get("client_request_id") == client_request_id:
                        if details["force"] != force or details["dry_run"] != dry_run:
                            raise WakeupConflict("请求编号已用于其他操作")
                        return log
                # The request outlives the 50-entry log and interrupted streams.
                prior = await self.repo.get_wakeup_request(client_request_id)
                if prior:
                    if dry_run or bool(prior["forced"]) != force:
                        raise WakeupConflict("请求编号已用于其他操作")
                    sent_id = prior["sent_message_id"]
                    return await self._write_log(
                        prior["checked_at"], triggered=True,
                        outcome="woken_sent" if sent_id else "woken_error",
                        reason="已发送，未重复执行" if sent_id else "上次执行结果不可用，未重复执行",
                        sent_message_id=sent_id,
                        details={"client_request_id": client_request_id, "source": source,
                                 "force": force, "dry_run": False, "replayed": True},
                    )
            return await self._check_and_wake_locked(
                dry_run=dry_run, force=force, source=source, client_request_id=client_request_id
            )

    async def _check_and_wake_locked(
        self,
        *,
        dry_run: bool,
        force: bool,
        source: str,
        client_request_id: str | None,
    ) -> dict[str, Any]:
        chat = self.services.chat
        chat_count = chat.admission_count
        now = self._now()
        config = await self.load_config()
        local = now.astimezone(ZoneInfo(config["timezone"]))
        today = local.date().isoformat()
        state = await self._effective_state(today)
        state["last_check_at"] = _iso(now)
        state["updated_at"] = _iso(now)
        details_base = {
            "day_key": today,
            "timezone": config["timezone"],
            "local_time": local.strftime("%Y-%m-%d %H:%M"),
            "force": bool(force),
            "dry_run": bool(dry_run),
            "source": source,
        }

        if client_request_id:
            details_base["client_request_id"] = client_request_id

        async def skip(outcome: str, reason: str) -> dict[str, Any]:
            await self.repo.save_wakeup_state(state)
            return await self._write_log(
                _iso(now),
                triggered=False,
                outcome=outcome,
                reason=reason,
                details=details_base,
            )

        if not config["enabled"]:
            return await skip("skipped_disabled", "随机唤醒已关闭")
        if self._has_active_turn():
            return await skip("skipped_active_chat", "当前有活跃生成回合")
        if await self._recent_chat(now, config["recent_chat_grace_minutes"]):
            return await skip(
                "skipped_active_chat",
                f"最近 {config['recent_chat_grace_minutes']} 分钟内有聊天消息",
            )

        if not force:
            if in_quiet_hours(local, config["quiet_start"], config["quiet_end"]):
                return await skip(
                    "skipped_quiet_hours",
                    f"当前处于静默时段 {config['quiet_start']}–{config['quiet_end']}",
                )
            if state["daily_sent"] >= config["max_messages_per_day"]:
                return await skip(
                    "skipped_daily_limit",
                    f"今日主动消息已达上限 {config['max_messages_per_day']}",
                )
            if state["daily_wakeups"] >= config["max_wakeups_per_day"]:
                return await skip(
                    "skipped_daily_wakeup_limit",
                    f"今日唤醒已达上限 {config['max_wakeups_per_day']}",
                )
            last_wake = _parse_iso(state.get("last_wakeup_at"))
            if last_wake is not None:
                elapsed = (now - last_wake).total_seconds()
                if elapsed < config["cooldown_hours"] * 3600:
                    return await skip(
                        "skipped_cooldown",
                        f"距离上次唤醒不足 {config['cooldown_hours']:g} 小时",
                    )
            if self.rng() >= config["probability"]:
                percent = round(config["probability"] * 100)
                return await skip(
                    "skipped_probability", f"未命中放行概率 {percent}%"
                )

        if dry_run:
            await self.repo.save_wakeup_state(state)
            return await self._write_log(
                _iso(now),
                triggered=False,
                outcome="dry_run_ready",
                reason="预检通过（试跑，未调用 Hermes）",
                details=details_base,
            )

        # Serialize the final check and reservation with ChatService.submit.
        # Never hold admission while waiting for Hermes.
        async with chat.admission, self.repo.db.transaction():
            current = await self.load_config()
            if not current["enabled"]:
                return await skip("skipped_disabled", "随机唤醒已关闭")
            if current != config:
                return await skip("skipped_config_changed", "预检期间配置已变更，请重新预检")
            if (
                self._has_active_turn()
                or chat.admission_count != chat_count
                or await self._recent_chat(self._now(), config["recent_chat_grace_minutes"])
            ):
                return await skip("skipped_active_chat", "预检期间有聊天活动")
            if client_request_id and not await self.repo.reserve_wakeup_request(
                client_request_id, _iso(now), force
            ):
                raise WakeupConflict("请求已经执行")
            self._chat_count = chat_count
            state["daily_wakeups"] = int(state.get("daily_wakeups") or 0) + 1
            state["last_wakeup_at"] = _iso(now)
            await self.repo.save_wakeup_state(state)

        conversation = f"talaria-wakeup-{today}-{uuid.uuid4().hex}"
        goals_context = None
        if hasattr(self.services, "active_goal_followup_context"):
            goals_context = await self.services.active_goal_followup_context()
        prompt = build_wakeup_prompt(
            local,
            config.get("custom_prompt", ""),
            wakeup_id=conversation,
            goals_context=goals_context or None,
        )
        session_key = f"{self.settings.hermes_session_key}:wakeup"
        self._active_id = conversation
        self._request_id = client_request_id
        self._sent_ids = []
        self._forced = force
        error: str | None = None
        try:
            timeout = max(0.001, float(self.settings.hermes_timeout_seconds))
            if source == "manual":
                # Leave room for the response before the mobile 150s deadline.
                timeout = min(timeout, 120.0)
            async with asyncio.timeout(timeout):
                reply = await self.hermes.wakeup_turn(
                    prompt,
                    conversation=conversation,
                    session_key=session_key,
                    instructions=wakeup_instructions(),
                )
                # Drain any MCP insert. add_message rechecks under the same lock
                # after media extraction, so a racing callback cannot double-send.
                async with self._send_lock:
                    pending = None if self._sent_ids else parse_wakeup_reply(reply)
                if pending:
                    with suppress(WakeupAlreadySent):
                        await self.services.publish_proactive_message(
                            wakeup_id=conversation, **pending
                        )
        except TimeoutError:
            error = "Hermes 唤醒超时"
        except Exception as exc:  # noqa: BLE001 - a failed wake must not break the loop
            error = str(exc) or type(exc).__name__
            logger.warning("wakeup call failed: %s", error)
        finally:
            self._active_id = None
            # Drain any insert that started before the stream ended.
            async with self._send_lock:
                sent_ids = list(self._sent_ids)
                self._request_id = None

        details = {**details_base, "conversation": conversation, "sent_message_ids": sent_ids}
        if error is not None:
            details["error"] = error
            outcome, reason = "woken_error", error
        elif sent_ids:
            outcome, reason = "woken_sent", "已主动发送消息"
        else:
            outcome, reason = "woken_silent", "未发送消息，保持静默"
        return await self._write_log(
            _iso(now),
            triggered=True,
            outcome=outcome,
            reason=reason,
            sent_message_id=sent_ids[-1] if sent_ids else None,
            details=details,
        )

    # --------------------------------------------------------------- scheduler
    def start_scheduler(self) -> None:
        if self._scheduler_task is not None and not self._scheduler_task.done():
            return
        self._scheduler_task = asyncio.create_task(
            self._scheduler_loop(), name="talaria-wakeup-scheduler"
        )

    def reschedule_scheduler(self) -> None:
        if self._scheduler_task is not None and not self._scheduler_task.done():
            self._reschedule_event.set()

    async def _scheduler_loop(self) -> None:
        logger.info("wakeup scheduler started")
        while True:
            delay = random.uniform(
                MIN_CHECK_INTERVAL_SECONDS, MAX_CHECK_INTERVAL_SECONDS
            )
            self._reschedule_event.clear()
            try:
                await asyncio.wait_for(self._reschedule_event.wait(), timeout=delay)
                # Config changed: recompute the next randomized check time.
                continue
            except TimeoutError:
                pass
            try:
                await self.check_and_wake(source="scheduler")
            except asyncio.CancelledError:
                raise
            except Exception:  # noqa: BLE001 - keep the scheduler alive
                logger.exception("wakeup scheduler check failed")

    async def close(self) -> None:
        task = self._scheduler_task
        self._scheduler_task = None
        if task is not None and not task.done():
            task.cancel()
            with suppress(asyncio.CancelledError, Exception):
                await task
