from __future__ import annotations

import asyncio
import hashlib
import json
import logging
import re
import sqlite3
import uuid
from contextlib import suppress
from contextvars import ContextVar
from datetime import datetime, timedelta, timezone
from typing import Any
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit
from zoneinfo import ZoneInfo


from .channel_skill import feed_autonomy_instructions
from .goal_context import parse_iso
from .hermes import HermesError, HermesStreamInterrupted
from .runtime import AgentRuntime
from .schemas import normalize_feed_media, normalize_topic

logger = logging.getLogger("talaria.feed_autonomy")

PREFERENCES_KEY = "feed_preferences"
AUTONOMY_CONFIG_KEY = "feed_autonomy"

DEFAULT_PREFERENCES: dict[str, Any] = {
    "revision": 1,
    "boost_topics": [],
    "muted_topics": [],
    "style_notes": "",
}

POLICY_DEFAULTS: dict[str, Any] = {
    "cooldown_hours": 6,
    "max_unread_backlog": 6,
    "max_auto_runs_per_day": 4,
    "max_auto_items_per_day": 6,
    "max_items_per_auto_run": 2,
    "max_total_items_per_day": 12,
    "max_items_per_chat_trigger": 5,
    "timeout_seconds": 3600,
}

POLICY_DESCRIPTION = (
    "自动生成动态会在固定冷却、未读水位、每日预算与主聊天让路保护下静默生成；"
    "所有动态永不触发推送通知，活跃目标仅作为可选灵感之一。"
)

SCHEDULER_INTERVAL_SECONDS = 15 * 60.0
_IN_BACKGROUND_CONTEXT: ContextVar[bool] = ContextVar(
    "talaria_feed_in_background", default=False
)
_WEEKDAYS = "一二三四五六日"
_URL_RE = re.compile(r"https?://[^\s)\]>\"']+")
_MD_LINK_RE = re.compile(r"!?\[([^\]]*)\]\([^)]*\)")
_TRACKING_QUERY_KEYS = {
    "fbclid",
    "gclid",
    "mc_cid",
    "mc_eid",
    "igshid",
    "ref",
    "ref_src",
}


def _iso(value: datetime) -> str:
    if value.tzinfo is None:
        value = value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc).isoformat(timespec="milliseconds")


def _parse_iso(value: str | None) -> datetime | None:
    parsed = parse_iso(value)
    return parsed


def _clean_topic_list(value: Any, *, field: str) -> list[str]:
    if value is None:
        return []
    if isinstance(value, str):
        value = [value]
    if not isinstance(value, (list, tuple)):
        raise ValueError(f"{field} 必须为字符串列表")
    result: list[str] = []
    for raw in value:
        if not isinstance(raw, str):
            raise ValueError(f"{field} 必须为字符串列表")
        topic = normalize_topic(raw)
        if topic and topic not in result:
            result.append(topic)
    return result


def _merge_topics(
    current: dict[str, Any],
    add_boost: list[str],
    remove_boost: list[str],
    add_muted: list[str],
    remove_muted: list[str],
) -> tuple[list[str], list[str]]:
    """Ignore contradictory additions. Existing mutes require explicit removal."""
    boost = list(current["boost_topics"])
    muted = list(current["muted_topics"])
    conflict = set(add_boost) & set(add_muted)
    if conflict:
        add_boost = [topic for topic in add_boost if topic not in conflict]
        add_muted = [topic for topic in add_muted if topic not in conflict]
    for topic in remove_muted:
        if topic in muted:
            muted.remove(topic)
    for topic in remove_boost:
        if topic in boost:
            boost.remove(topic)
    for topic in add_muted:
        if topic not in muted:
            muted.append(topic)
    for topic in add_boost:
        if topic in muted:
            continue
        if topic not in boost:
            boost.append(topic)
    return [topic for topic in boost if topic not in muted], muted


def _normalize_preferences(raw: Any) -> dict[str, Any]:
    data = raw if isinstance(raw, dict) else {}
    try:
        revision = int(data.get("revision", 1))
    except (TypeError, ValueError):
        revision = 1
    if revision < 1:
        revision = 1
    style_notes = data.get("style_notes", "")
    if not isinstance(style_notes, str):
        style_notes = str(style_notes or "")
    return {
        "revision": revision,
        "boost_topics": _clean_topic_list(
            data.get("boost_topics", []), field="boost_topics"
        ),
        "muted_topics": _clean_topic_list(
            data.get("muted_topics", []), field="muted_topics"
        ),
        "style_notes": style_notes.strip(),
    }


_MAX_BACKGROUND_PREF_TOPICS_PER_RUN = 5


def _clean_optional_topic_list(value: Any, *, limit: int) -> list[str]:
    if value is None:
        return []
    if isinstance(value, str):
        value = [value]
    if not isinstance(value, (list, tuple)):
        return []
    result: list[str] = []
    for raw in value:
        if not isinstance(raw, str):
            continue
        topic = normalize_topic(raw)
        if topic and topic not in result:
            result.append(topic)
            if len(result) >= limit:
                break
    return result


def _parse_preferences_update(raw: Any) -> dict[str, Any] | None:
    """Safely parse an optional incremental preferences_update object from model JSON."""
    if not isinstance(raw, dict):
        return None
    add_boost = _clean_optional_topic_list(
        raw.get("add_boost"), limit=_MAX_BACKGROUND_PREF_TOPICS_PER_RUN
    )
    remove_boost = _clean_optional_topic_list(
        raw.get("remove_boost"), limit=_MAX_BACKGROUND_PREF_TOPICS_PER_RUN
    )
    add_muted = _clean_optional_topic_list(
        raw.get("add_muted"), limit=_MAX_BACKGROUND_PREF_TOPICS_PER_RUN
    )
    remove_muted = _clean_optional_topic_list(
        raw.get("remove_muted"), limit=_MAX_BACKGROUND_PREF_TOPICS_PER_RUN
    )
    raw_style = raw.get("style_notes")
    style_notes: str | None = None
    if isinstance(raw_style, str):
        cleaned = raw_style.strip()
        if cleaned:
            style_notes = cleaned[:4000]
    if not (add_boost or remove_boost or add_muted or remove_muted or style_notes is not None):
        return None
    return {
        "add_boost": add_boost,
        "remove_boost": remove_boost,
        "add_muted": add_muted,
        "remove_muted": remove_muted,
        "style_notes": style_notes,
    }


def parse_feed_response(
    text: str,
) -> tuple[list[dict[str, Any]], dict[str, Any] | None]:
    """Extract candidate Feed items and optional preferences_update from JSON."""
    if not isinstance(text, str) or not text.strip():
        return [], None
    stripped = text.strip()
    attempts: list[str] = [stripped]
    for match in re.finditer(r"```(?:json|JSON)?\s*(.*?)```", stripped, flags=re.S):
        snippet = match.group(1).strip()
        if snippet:
            attempts.append(snippet)
    first = stripped.find("{")
    last = stripped.rfind("}")
    if first != -1 and last > first:
        attempts.append(stripped[first : last + 1])
    seen: set[str] = set()
    for attempt in attempts:
        if attempt in seen:
            continue
        seen.add(attempt)
        try:
            parsed = json.loads(attempt)
        except (TypeError, ValueError):
            continue
        if isinstance(parsed, dict):
            pref_update = _parse_preferences_update(parsed.get("preferences_update"))
            if "items" in parsed:
                items = parsed.get("items")
                if isinstance(items, list):
                    return [item for item in items if isinstance(item, dict)], pref_update
            elif pref_update is not None:
                return [], pref_update
        elif isinstance(parsed, list):
            return [item for item in parsed if isinstance(item, dict)], None
    return [], None


def parse_feed_candidates(text: str) -> list[dict[str, Any]]:
    """Extract candidate Feed items from JSON, tolerating fences and prose."""
    items, _ = parse_feed_response(text)
    return items


def normalize_source_url(raw: Any) -> str | None:
    if not isinstance(raw, str):
        return None
    value = raw.strip()
    if not value:
        return None
    try:
        parts = urlsplit(value)
    except ValueError:
        return None
    scheme = parts.scheme.lower()
    if scheme not in {"http", "https"} or not parts.hostname:
        return None
    host = parts.hostname.lower().rstrip(".")
    try:
        port = parts.port
    except ValueError:
        return None
    if (scheme == "http" and port == 80) or (scheme == "https" and port == 443):
        port = None
    if ":" in host:
        host = f"[{host}]"
    netloc = host if port is None else f"{host}:{port}"
    path = parts.path or ""
    path = path.rstrip("/")
    query_items = []
    for key, val in parse_qsl(parts.query, keep_blank_values=True):
        lowered = key.lower()
        if lowered.startswith("utm_") or lowered in _TRACKING_QUERY_KEYS:
            continue
        query_items.append((key, val))
    query_items.sort()
    query = urlencode(query_items)
    return urlunsplit((scheme, netloc, path, query, ""))


def _normalize_fingerprint_text(value: Any) -> str:
    text = str(value or "")
    text = _MD_LINK_RE.sub(lambda m: m.group(1) or "", text)
    text = _URL_RE.sub("", text)
    text = re.sub(r"[`*_~#>\[\]()!]", " ", text)
    text = re.sub(r"\s+", " ", text)
    return text.strip().lower()


def content_fingerprint(title: str, summary: str, content_md: str) -> str:
    parts = [
        _normalize_fingerprint_text(title),
        _normalize_fingerprint_text(summary),
        _normalize_fingerprint_text(content_md),
    ]
    return hashlib.sha256("\x1f".join(parts).encode("utf-8")).hexdigest()


def _extract_urls(text: str | None) -> list[str]:
    if not text:
        return []
    urls: list[str] = []
    for match in _URL_RE.findall(text):
        cleaned = match.rstrip(".,;:!?，。；：！？")
        normalized = normalize_source_url(cleaned)
        if normalized and normalized not in urls:
            urls.append(normalized)
    return urls


def _domains_for_item(item: dict[str, Any]) -> list[str]:
    urls: list[str] = []
    for raw in item.get("source_urls") or []:
        normalized = normalize_source_url(raw)
        if normalized:
            urls.append(normalized)
    urls.extend(_extract_urls(item.get("content_md")))
    domains: list[str] = []
    for url in urls:
        host = urlsplit(url).hostname or ""
        host = host.lower()
        if host.startswith("www."):
            host = host[4:]
        if host and host not in domains:
            domains.append(host)
    return domains


class FeedAutonomyService:
    def __init__(self, services: Any, *, clock: Any | None = None, hermes: AgentRuntime | None = None):
        self.services = services
        self.repo = services.repo
        self.settings = services.settings
        self.clock = clock or (lambda: datetime.now(timezone.utc))
        self._hermes = hermes
        self._run_lock = asyncio.Lock()
        self._tasks: set[asyncio.Task[Any]] = set()
        self._scheduler_task: asyncio.Task[Any] | None = None
        self._active_run_id: str | None = None

    @property
    def hermes(self) -> AgentRuntime:
        if self._hermes is not None:
            return self._hermes
        return self.services.acp_runtime

    @hermes.setter
    def hermes(self, value: AgentRuntime) -> None:
        self._hermes = value

    def _now(self) -> datetime:
        value = self.clock()
        if value.tzinfo is None:
            return value.replace(tzinfo=timezone.utc)
        return value.astimezone(timezone.utc)

    async def _timezone_name(self) -> str:
        wakeup = getattr(self.services, "wakeup", None)
        if wakeup is not None and hasattr(wakeup, "load_config"):
            try:
                config = await wakeup.load_config()
                name = config.get("timezone")
                if isinstance(name, str) and name:
                    ZoneInfo(name)
                    return name
            except Exception:  # noqa: BLE001 - fall back to default timezone
                pass
        return "Asia/Shanghai"

    async def _local_now(self, now: datetime | None = None) -> datetime:
        current = now or self._now()
        return current.astimezone(ZoneInfo(await self._timezone_name()))

    # ----------------------------------------------------------- preferences
    async def get_preferences(self) -> dict[str, Any]:
        raw = await self.repo.get_app_setting(PREFERENCES_KEY)
        return _normalize_preferences(raw)

    async def _write_preferences(self, preferences: dict[str, Any]) -> dict[str, Any]:
        await self.repo.set_app_setting(PREFERENCES_KEY, preferences)
        return preferences

    async def update_preferences(
        self,
        *,
        add_boost: Any = None,
        remove_boost: Any = None,
        add_muted: Any = None,
        remove_muted: Any = None,
        style_notes: Any = None,
    ) -> dict[str, Any]:
        add_boost_list = _clean_topic_list(add_boost, field="add_boost")
        remove_boost_list = _clean_topic_list(remove_boost, field="remove_boost")
        add_muted_list = _clean_topic_list(add_muted, field="add_muted")
        remove_muted_list = _clean_topic_list(remove_muted, field="remove_muted")
        if style_notes is not None:
            if not isinstance(style_notes, str):
                raise ValueError("style_notes 必须为字符串")
            if len(style_notes) > 4000:
                raise ValueError("style_notes 最多 4000 字符")
        async with self.repo.db.transaction():
            current = await self.get_preferences()
            boost, muted = _merge_topics(
                current, add_boost_list, remove_boost_list, add_muted_list, remove_muted_list
            )
            updated = {
                "revision": int(current["revision"]) + 1,
                "boost_topics": boost,
                "muted_topics": muted,
                "style_notes": (
                    style_notes.strip() if style_notes is not None else current["style_notes"]
                ),
            }
            await self._write_preferences(updated)
        return updated

    async def clear_preferences(self) -> dict[str, Any]:
        async with self.repo.db.transaction():
            current = await self.get_preferences()
            cleared = {
                "revision": int(current["revision"]) + 1,
                "boost_topics": [],
                "muted_topics": [],
                "style_notes": "",
            }
            await self._write_preferences(cleared)
        return cleared

    async def preferences_payload(self) -> dict[str, Any]:
        preferences = await self.get_preferences()
        by_topic = await self.repo.feedback_by_topic()
        return {
            "preferences": preferences,
            **preferences,
            "by_topic": by_topic,
        }

    async def _apply_preferences_update_in_tx(
        self,
        update: dict[str, Any] | None,
        *,
        expected_revision: int | None,
    ) -> dict[str, Any]:
        """Validate and incrementally apply a background preferences_update in an open tx."""
        if not update:
            return {}
        current = await self.get_preferences()
        if expected_revision is not None and int(current["revision"]) != expected_revision:
            return {"preferences_update_skipped": "stale_revision"}

        boost, muted = _merge_topics(
            current, update.get("add_boost") or [], update.get("remove_boost") or [],
            update.get("add_muted") or [], update.get("remove_muted") or [],
        )
        style_notes = update.get("style_notes")
        new_style_notes = (
            style_notes.strip()
            if isinstance(style_notes, str) and style_notes.strip()
            else current["style_notes"]
        )

        if (
            boost == current["boost_topics"]
            and muted == current["muted_topics"]
            and new_style_notes == current["style_notes"]
        ):
            return {}

        updated = {
            "revision": int(current["revision"]) + 1,
            "boost_topics": boost,
            "muted_topics": muted,
            "style_notes": new_style_notes,
        }
        await self._write_preferences(updated)
        return {
            "preferences_updated": True,
            "preferences_revision": updated["revision"],
        }

    # -------------------------------------------------------- autonomy config
    async def load_autonomy_config(self) -> dict[str, Any]:
        raw = await self.repo.get_app_setting(AUTONOMY_CONFIG_KEY)
        enabled = raw.get("enabled", True) if isinstance(raw, dict) else True
        return {"enabled": bool(enabled)}

    async def set_enabled(self, enabled: bool) -> dict[str, Any]:
        config = {"enabled": bool(enabled)}
        await self.repo.set_app_setting(AUTONOMY_CONFIG_KEY, config)
        return config

    async def autonomy_payload(self) -> dict[str, Any]:
        config = await self.load_autonomy_config()
        policy = {
            **POLICY_DEFAULTS,
            "timeout_seconds": int(self.settings.feed_autonomy_timeout_seconds),
            "description": POLICY_DESCRIPTION,
        }
        preferences = await self.get_preferences()
        return {
            "enabled": config["enabled"],
            "policy": policy,
            "defaults": policy,
            "policy_description": POLICY_DESCRIPTION,
            "recent_runs": await self.repo.list_autonomous_runs(20),
            "preferences": preferences,
        }

    # ------------------------------------------------------------- utilities
    def _has_active_chat(self) -> bool:
        chat = getattr(self.services, "chat", None)
        active = getattr(chat, "_active", None)
        if active:
            return True
        admission = getattr(chat, "admission", None)
        locked = getattr(admission, "locked", None)
        return bool(locked()) if callable(locked) else False

    async def _all_feed_items(self) -> list[dict[str, Any]]:
        return await self.repo.list_feed(include_archived=True, include_disliked=True)

    @staticmethod
    def _items_on_local_day(
        items: list[dict[str, Any]], local_now: datetime, origins: set[str] | None = None
    ) -> list[dict[str, Any]]:
        result: list[dict[str, Any]] = []
        day = local_now.date()
        tz = local_now.tzinfo
        for item in items:
            if origins is not None and item.get("origin") not in origins:
                continue
            parsed = _parse_iso(item.get("created_at"))
            if parsed is None:
                continue
            if parsed.astimezone(tz).date() == day:
                result.append(item)
        return result

    async def _last_attempt_at(self) -> datetime | None:
        runs = await self.repo.list_autonomous_runs(500)
        for run in runs:  # newest first
            if run.get("status") == "skipped":
                continue
            if run.get("job_type") not in {"autonomous", "chat_trigger"}:
                continue
            parsed = _parse_iso(run.get("started_at"))
            if parsed is not None:
                return parsed
        return None

    async def _record_skip(
        self,
        *,
        now: datetime,
        outcome: str,
        job_type: str = "autonomous",
        trigger_source: str = "scheduler",
        request_key: str | None = None,
        details: dict[str, Any] | None = None,
        run_id: str | None = None,
        started_at: str | None = None,
    ) -> dict[str, Any]:
        return await self.repo.create_autonomous_run(
            run_id=run_id or f"feed-{uuid.uuid4().hex}",
            job_type=job_type,
            request_key=request_key,
            trigger_source=trigger_source,
            status="skipped",
            started_at=started_at or _iso(now),
            finished_at=_iso(now),
            published_count=0,
            outcome=outcome,
            error_code=None,
            details=details or {},
        )

    async def recover_stale_runs(self) -> int:
        return await self.repo.recover_running_autonomous_runs(finished_at=_iso(self._now()))

    # -------------------------------------------------------------- prompts
    async def _build_prompt(
        self,
        *,
        max_items: int,
        focus_hint: str = "",
        preferences: dict[str, Any] | None = None,
    ) -> str:
        now = self._now()
        local = await self._local_now(now)
        weekday = f"周{_WEEKDAYS[local.weekday()]}"
        preferences = preferences if preferences is not None else await self.get_preferences()
        by_topic = await self.repo.feedback_by_topic()
        items = await self._all_feed_items()
        cutoff = now - timedelta(days=7)
        recent: list[tuple[datetime, dict[str, Any]]] = []
        for item in items:
            parsed = _parse_iso(item.get("created_at"))
            if parsed is None or parsed < cutoff:
                continue
            recent.append((parsed, item))
        recent.sort(key=lambda pair: pair[0], reverse=True)
        recent = recent[:25]
        topic_freq: dict[str, int] = {}
        for _, item in recent:
            topic = normalize_topic(item.get("topic"))
            if topic:
                topic_freq[topic] = topic_freq.get(topic, 0) + 1
        topic_freq_sorted = sorted(
            topic_freq.items(), key=lambda pair: (-pair[1], pair[0])
        )

        goals = [
            goal
            for goal in await self.repo.list_all_goals()
            if goal.get("status") == "active" and goal.get("allow_proactive")
        ]

        lines: list[str] = [
            f"[动态自主生成 · {local.strftime('%Y-%m-%d %H:%M')} {weekday}]",
            "",
            "这是一次后台静默生成任务，不是和用户的实时对话。你的最终回复只应包含结构化 JSON。",
            "动态永远不会弹推送通知，不要尝试通过消息工具通知用户。",
            "",
            "【当前动态口味档案】",
            f"- 偏好主题 boost_topics: {json.dumps(preferences['boost_topics'], ensure_ascii=False)}",
            f"- 屏蔽主题 muted_topics（硬性禁止输出这些主题）: "
            f"{json.dumps(preferences['muted_topics'], ensure_ascii=False)}",
            f"- 风格说明 style_notes: {preferences['style_notes'] or '（暂无）'}",
        ]
        if by_topic:
            lines.append("- 近期按主题反馈统计:")
            for row in by_topic:
                lines.append(
                    f"  - topic={row.get('topic')!r} 喜欢={row.get('like_count')} "
                    f"不喜欢={row.get('dislike_count')} 最近={row.get('last_feedback_at')}"
                )
        else:
            lines.append("- 近期暂无点赞/不感兴趣反馈。")

        lines.extend(["", "【最近 7 天已发动态（最多 25 条，含已归档与不感兴趣）】"])
        if recent:
            for ts, item in recent:
                status_tags: list[str] = []
                if item.get("is_archived"):
                    status_tags.append("已归档")
                if item.get("feedback") == "dislike":
                    status_tags.append("不感兴趣")
                if item.get("feedback") == "like":
                    status_tags.append("喜欢")
                if item.get("origin") in {"autonomy", "chat_trigger"}:
                    status_tags.append(str(item.get("origin")))
                domains = _domains_for_item(item)
                lines.append(
                    f"- [{ts.astimezone(local.tzinfo).strftime('%Y-%m-%d')}] "
                    f"{item.get('title') or ''} | topic={normalize_topic(item.get('topic')) or '未标注'} "
                    f"| 来源域名={', '.join(domains) if domains else '无'}"
                    + (f" | {'/'.join(status_tags)}" if status_tags else "")
                )
        else:
            lines.append("- 最近 7 天暂无已发动态。")
        lines.append(
            "- 主题频次分布: "
            + (
                json.dumps(dict(topic_freq_sorted), ensure_ascii=False)
                if topic_freq_sorted
                else "{}"
            )
        )

        lines.extend(["", "【可选灵感之一：活跃目标极简摘要（allow_proactive=1）】"])
        if goals:
            for goal in goals[:12]:
                description = str(goal.get("description") or "").strip()
                if len(description) > 120:
                    description = description[:120] + "…"
                suffix = f" — {description}" if description else ""
                lines.append(f"- {goal.get('title') or ''}{suffix}")
            lines.append(
                "目标只作为可选灵感维度之一，绝不能围着目标打转；禁止把敏感目标细节拼进外部搜索词，"
                "也不要在动态中暴露隐私目标内容。"
            )
        else:
            lines.append("- 暂无开启主动跟进的活跃目标，请更多依靠外部新鲜信息和用户长期口味。")

        lines.extend(["", "【选题与反信息茧房要求】"])
        lines.append(
            "- 广度优先：融合外部新鲜信息、跨领域探索、近期喜欢/不喜欢反馈、长期记忆与活跃目标；"
            "活跃目标只是其中一个参考维度。"
        )
        lines.append(
            "- 参考上面的主题频次分布，刻意避免连续输出同一主题或把动态扎堆在最近高频主题；"
            "避免重复最近已发过的标题、选题和来源域名，保留跨领域新鲜探索。"
        )
        lines.append(
            "- 如使用检索工具，请查证近期真实、可信、可点击的来源；不要编造新闻、数据或链接。"
        )
        if focus_hint:
            lines.append(
                f"- 用户这次在对话中特别想看的方向：{focus_hint}。在不违背口味档案与去重规则的前提下优先满足。"
            )

        lines.extend(
            [
                "",
                "【Muse 短帖写作规范】",
                "- 每条动态都是一条可以直接读完的短帖：用 2-4 句精炼、自然的语言把重点说明白，"
                "不要写冗长文章，也不要要求用户点进二级页才能读懂全文。",
                "- summary 用 2-4 句自然语言直给核心信息；content_md 保持简短，可补充一句背景或可点击参考，"
                "不要重复堆砌长篇正文。",
                "- 每条外部资讯动态都必须在 sources 中提供真实、可点击的 http/https 原文链接，"
                "供客户端点击卡片直接跳转原文；正文中的链接也使用行内 Markdown 蓝链，"
                "例如 [关键词](https://example.com/article)，只使用 http/https 链接，禁止编造链接。",
                "- 单主题资讯分享优先聚焦 1 个最核心的主原文放入 sources；如果是综合多篇资料的短帖，"
                "按重要度把所有参考原文都列入 sources，并在正文里保留行内 Markdown 蓝链，"
                "方便客户端对单源直跳、多源展示来源清单。",
                "- topic 必须使用稳定英文主题标签（如 ai、tech、health、life、finance、homelab、reading、news、sport），"
                "不要输出 muted_topics 中的主题。",
                "- 如果检索结果自带高质量配图 URL，请顺手填入 media（例如 "
                '{"kind": "image", "url": "https://..."}）；没有合适配图时可留空，服务端会尝试从来源页自动抓取配图并转存本地附件。'
                "图片链接必须是 http/https 或 /api/v1/attachments/...。",
                "",
                "【动态口味自主校准（可选）】",
                "- 如果根据近期点赞/不感兴趣反馈、你的长期记忆、活跃目标或本次关注方向，发现了清晰且稳定的偏好变化，"
                "可在返回 JSON 中附带可选的 `preferences_update` 对象做增量更新，由 Talaria 服务端校验落库；"
                "若当前口味档案已准确或暂无明确新信号，请省略 `preferences_update`（或设为 null）。",
                "- `add_boost`/`remove_boost`/`add_muted`/`remove_muted` 均使用与 `topic` 一致的稳定英文主题标签；"
                "只有在明确出现「不感兴趣」反馈或用户明确排斥某类主题时才写入 `add_muted`，不要随意屏蔽主题。",
                "- `style_notes` 用 1-2 句概括内容偏好、风格与信息密度，不要写入隐私或敏感个人信息；不想修改时不要传或传 null。",
                *(
                    [
                        "- 当前动态口味档案为空：如能结合你的长期记忆、近期反馈或关注方向提炼出初步的偏好主题与风格说明，"
                        "建议在本次 JSON 中通过 `preferences_update` 完成初始化。"
                    ]
                    if (
                        not preferences["boost_topics"]
                        and not preferences["muted_topics"]
                        and not preferences["style_notes"]
                    )
                    else []
                ),
                "",
                f"【输出要求】最多生成 {max_items} 条；宁缺毋滥，没有足够好的内容就返回 {{\"items\": []}}。",
                "只返回如下 JSON，不要输出额外解释或 Markdown 代码块以外的文字：",
                '{"items": [{"title": "...", "topic": "ai", "summary": "2-4 句短帖正文", '
                '"content_md": "简短补充", "media": [{"kind": "image", "url": "https://..."}], '
                '"sources": ["https://..."]}], '
                '"preferences_update": {"add_boost": ["ai"], "remove_boost": [], '
                '"add_muted": [], "remove_muted": [], "style_notes": "可选风格说明，无更新时整项可省略"}}',
                "",
                "【严格限制】",
                "禁止调用任何发送消息或写入工具（后台回合严禁调用 talaria_send_message、"
                "talaria_send_wakeup_message、talaria_publish_feed、talaria_trigger_feed_refresh、"
                "talaria_update_feed_preferences 等）；你只能使用检索/阅读资料的工具，"
                "最终通过回复 JSON 提交候选与可选的 preferences_update，由 Talaria 服务端校验并落库。",
            ]
        )
        return "\n".join(lines)

    # -------------------------------------------------------- generation flow
    async def run_auto(self) -> dict[str, Any]:
        """Run one scheduled autonomous Feed generation attempt."""
        async with self._run_lock:
            return await self._run_auto_locked()

    async def _run_auto_locked(self) -> dict[str, Any]:
        now = self._now()
        local = await self._local_now(now)
        run_id = f"feed-{uuid.uuid4().hex}"
        details = {
            "local_day": local.date().isoformat(),
            "timezone": str(local.tzinfo),
            "trigger_source": "scheduler",
        }
        async with self.repo.db.transaction():
            config = await self.load_autonomy_config()
            if not config["enabled"]:
                return await self._record_skip(
                    now=now,
                    outcome="skipped_disabled",
                    run_id=run_id,
                    details=details,
                )
            if self._has_active_chat():
                return await self._record_skip(
                    now=now,
                    outcome="skipped_active_chat",
                    run_id=run_id,
                    details=details,
                )
            unread = await self.repo.unread_feed_count()
            if unread >= POLICY_DEFAULTS["max_unread_backlog"]:
                details["unread"] = unread
                return await self._record_skip(
                    now=now,
                    outcome="skipped_unread_backlog",
                    run_id=run_id,
                    details=details,
                )
            last_attempt = await self._last_attempt_at()
            if last_attempt is not None:
                elapsed = (now - last_attempt).total_seconds()
                if elapsed < POLICY_DEFAULTS["cooldown_hours"] * 3600:
                    details["cooldown_remaining_seconds"] = int(
                        POLICY_DEFAULTS["cooldown_hours"] * 3600 - elapsed
                    )
                    return await self._record_skip(
                        now=now,
                        outcome="skipped_cooldown",
                        run_id=run_id,
                        details=details,
                    )
            runs = await self.repo.list_autonomous_runs(500)
            auto_runs_today = 0
            auto_run_published_today = 0
            total_run_published_today = 0
            for run in runs:
                if run.get("status") == "skipped":
                    continue
                if run.get("job_type") not in {"autonomous", "chat_trigger"}:
                    continue
                started = _parse_iso(run.get("started_at"))
                if started is None or started.astimezone(local.tzinfo).date() != local.date():
                    continue
                if run.get("job_type") == "autonomous":
                    auto_runs_today += 1
                    auto_run_published_today += int(run.get("published_count") or 0)
                total_run_published_today += int(run.get("published_count") or 0)
            items = await self._all_feed_items()
            auto_items_today = len(
                self._items_on_local_day(items, local, {"autonomy"})
            )
            total_items_today = len(self._items_on_local_day(items, local, None))
            if (
                auto_runs_today >= POLICY_DEFAULTS["max_auto_runs_per_day"]
                or auto_items_today >= POLICY_DEFAULTS["max_auto_items_per_day"]
                or auto_run_published_today >= POLICY_DEFAULTS["max_auto_items_per_day"]
                or total_items_today >= POLICY_DEFAULTS["max_total_items_per_day"]
                or total_run_published_today >= POLICY_DEFAULTS["max_total_items_per_day"]
            ):
                details.update(
                    {
                        "auto_runs_today": auto_runs_today,
                        "auto_items_today": auto_items_today,
                        "total_items_today": total_items_today,
                        "auto_run_published_today": auto_run_published_today,
                        "total_run_published_today": total_run_published_today,
                    }
                )
                return await self._record_skip(
                    now=now,
                    outcome="skipped_daily_limit",
                    run_id=run_id,
                    details=details,
                )
            run = await self.repo.create_autonomous_run(
                run_id=run_id,
                job_type="autonomous",
                request_key=None,
                trigger_source="scheduler",
                status="running",
                started_at=_iso(now),
                outcome="",
                details=details,
            )
        self._active_run_id = run_id
        try:
            return await self._generate_and_finalize(
                run,
                max_items=POLICY_DEFAULTS["max_items_per_auto_run"],
                origin="autonomy",
                focus_hint="",
            )
        finally:
            if self._active_run_id == run_id:
                self._active_run_id = None

    async def _generate_and_finalize(
        self,
        run: dict[str, Any],
        *,
        max_items: int,
        origin: str,
        focus_hint: str,
    ) -> dict[str, Any]:
        run_id = str(run["run_id"])
        try:
            base_preferences = await self.get_preferences()
            base_preferences_revision = int(base_preferences["revision"])
            prompt = await self._build_prompt(
                max_items=max_items,
                focus_hint=focus_hint,
                preferences=base_preferences,
            )
        except Exception as exc:  # noqa: BLE001 - never crash scheduler
            logger.exception("failed to build feed autonomy prompt")
            return await self._finish_failed(run_id, exc)
        local = await self._local_now()
        conversation = f"talaria-feed-{local.date().isoformat()}-{uuid.uuid4().hex}"
        timeout = max(0.001, float(self.settings.feed_autonomy_timeout_seconds))
        context_token = _IN_BACKGROUND_CONTEXT.set(True)
        try:
            async with asyncio.timeout(timeout):
                response_text = await self.hermes.feed_generation_turn(
                    prompt,
                    conversation=conversation,
                    instructions=feed_autonomy_instructions(),
                )
        except TimeoutError:
            return await self._finish_unknown(run_id, "timeout")
        except HermesStreamInterrupted as exc:
            return await self._finish_unknown(run_id, "stream_interrupted", str(exc))
        except HermesError as exc:
            return await self._finish_failed(run_id, exc)
        except Exception as exc:  # noqa: BLE001
            return await self._finish_failed(run_id, exc)
        finally:
            _IN_BACKGROUND_CONTEXT.reset(context_token)
        candidates, preferences_update = parse_feed_response(response_text)
        try:
            return await self._finalize_run(
                run_id,
                candidates,
                origin=origin,
                max_items=max_items,
                conversation=conversation,
                error_free=True,
                preferences_update=preferences_update,
                base_preferences_revision=base_preferences_revision,
            )
        except Exception as exc:  # noqa: BLE001
            logger.exception("failed to finalize feed autonomy run")
            return await self._finish_failed(run_id, exc)

    async def _finish_unknown(
        self, run_id: str, error_code: str, reason: str | None = None
    ) -> dict[str, Any]:
        now = self._now()
        run = await self.repo.get_autonomous_run(run_id)
        details = dict(run.get("details") or {}) if run else {}
        if reason:
            details["error"] = reason[:300]
        updated = await self.repo.update_autonomous_run(
            run_id,
            {
                "status": "unknown",
                "finished_at": _iso(now),
                "published_count": 0,
                "outcome": "unknown",
                "error_code": error_code,
                "details": details,
            },
        )
        return updated or {"run_id": run_id, "status": "unknown", "outcome": "unknown"}

    async def _finish_failed(self, run_id: str, exc: BaseException) -> dict[str, Any]:
        now = self._now()
        run = await self.repo.get_autonomous_run(run_id)
        details = dict(run.get("details") or {}) if run else {}
        details["error"] = (str(exc) or type(exc).__name__)[:300]
        updated = await self.repo.update_autonomous_run(
            run_id,
            {
                "status": "failed",
                "finished_at": _iso(now),
                "published_count": 0,
                "outcome": "error",
                "error_code": type(exc).__name__,
                "details": details,
            },
        )
        return updated or {
            "run_id": run_id,
            "status": "failed",
            "outcome": "error",
        }

    @staticmethod
    def _parse_candidate(raw: dict[str, Any]) -> dict[str, Any] | None:
        title = raw.get("title")
        if not isinstance(title, str) or not title.strip():
            return None
        summary = raw.get("summary", "")
        if summary is None:
            summary = ""
        if not isinstance(summary, str):
            return None
        content_md = raw.get("content_md", "")
        if content_md is None:
            content_md = ""
        if not isinstance(content_md, str):
            return None
        topic = normalize_topic(raw.get("topic"))
        try:
            media = normalize_feed_media(raw.get("media"))
        except ValueError:
            return None
        sources_raw = raw.get("sources", [])
        if sources_raw is None:
            sources_raw = []
        if isinstance(sources_raw, str):
            sources_raw = [sources_raw]
        if not isinstance(sources_raw, list):
            return None
        # Keep the first original link for navigation and media discovery.
        # Normalization can change routing, relative paths and signed queries.
        sources: dict[str, str] = {}
        for raw_url in sources_raw:
            normalized = normalize_source_url(raw_url)
            if normalized and "@" not in urlsplit(raw_url.strip()).netloc:
                sources.setdefault(normalized, raw_url.strip())
        return {
            "title": title.strip(),
            "summary": summary.strip(),
            "content_md": content_md.strip(),
            "topic": topic,
            "media": media or [],
            "sources": list(sources.values()),
            "source_keys": list(sources),
        }

    async def _select_candidates(
        self,
        run_id: str,
        candidate_count: int,
        parsed_candidates: dict[int, dict[str, Any]],
        origin: str,
        max_items: int,
        local: datetime,
        *,
        pending_update: dict[str, Any] | None = None,
        expected_revision: int | None = None,
    ) -> tuple[dict[int, dict[str, Any]], int, dict[str, int]]:
        existing_items = await self._all_feed_items()
        preferences = await self.get_preferences()
        # Preview the same revision-checked change before doing media IO.
        muted = set(preferences["muted_topics"])
        if pending_update and expected_revision in (None, preferences["revision"]):
            _, preview = _merge_topics(
                preferences, pending_update.get("add_boost") or [], [],
                pending_update.get("add_muted") or [], pending_update.get("remove_muted") or [],
            )
            muted = set(preview)
        hashes: set[str] = set()
        urls: set[str] = set()
        for item in existing_items:
            fingerprint = item.get("dedup_hash") or content_fingerprint(
                item.get("title") or "",
                item.get("summary") or "",
                item.get("content_md") or "",
            )
            hashes.add(str(fingerprint))
            for raw_url in item.get("source_urls") or []:
                normalized = normalize_source_url(raw_url)
                if normalized:
                    urls.add(normalized)
            urls.update(_extract_urls(item.get("content_md")))
        auto_today = len(self._items_on_local_day(existing_items, local, {"autonomy"}))
        total_today = len(self._items_on_local_day(existing_items, local, None))
        # Re-count items from today's autonomous runs as well, so simulated or
        # partially-recorded generated items still consume the daily budget.
        runs_today = await self.repo.list_autonomous_runs(500)
        auto_run_published = 0
        total_run_published = 0
        for past_run in runs_today:
            if past_run.get("run_id") == run_id:
                continue
            if past_run.get("status") == "skipped":
                continue
            if past_run.get("job_type") not in {"autonomous", "chat_trigger"}:
                continue
            started = _parse_iso(past_run.get("started_at"))
            if (
                started is None
                or started.astimezone(local.tzinfo).date() != local.date()
            ):
                continue
            if past_run.get("job_type") == "autonomous":
                auto_run_published += int(past_run.get("published_count") or 0)
            total_run_published += int(past_run.get("published_count") or 0)
        if origin == "autonomy":
            allowed = min(
                max_items,
                max(0, POLICY_DEFAULTS["max_auto_items_per_day"] - max(auto_today, auto_run_published)),
                max(0, POLICY_DEFAULTS["max_total_items_per_day"] - max(total_today, total_run_published)),
            )
        else:
            allowed = min(
                max_items,
                max(0, POLICY_DEFAULTS["max_total_items_per_day"] - max(total_today, total_run_published)),
            )
        filtered = {
            "muted": 0,
            "duplicate_url": 0,
            "duplicate_content": 0,
            "invalid": 0,
            "over_limit": 0,
        }
        selected = {}
        for index in range(candidate_count):
            if len(selected) >= allowed:
                filtered["over_limit"] += 1
                continue
            candidate = parsed_candidates.get(index)
            if candidate is None:
                filtered["invalid"] += 1
                continue
            topic = candidate["topic"]
            if topic and topic in muted:
                filtered["muted"] += 1
                continue
            candidate_urls = list(
                dict.fromkeys([*candidate["source_keys"], *_extract_urls(candidate["content_md"])])
            )
            if any(url in urls for url in candidate_urls):
                filtered["duplicate_url"] += 1
                continue
            fingerprint = content_fingerprint(
                candidate["title"], candidate["summary"], candidate["content_md"]
            )
            if fingerprint in hashes:
                filtered["duplicate_content"] += 1
                continue
            selected[index] = candidate
            hashes.add(fingerprint)
            urls.update(candidate_urls)
        return selected, allowed, filtered

    async def _finalize_run(
        self,
        run_id: str,
        candidates: list[dict[str, Any]],
        *,
        origin: str,
        max_items: int,
        conversation: str,
        error_free: bool,
        preferences_update: dict[str, Any] | None = None,
        base_preferences_revision: int | None = None,
    ) -> dict[str, Any]:
        events: list[Any] = []
        now = self._now()
        local = await self._local_now(now)
        run_snapshot = await self.repo.get_autonomous_run(run_id)
        if run_snapshot is None or run_snapshot.get("status") != "running":
            return run_snapshot or {"run_id": run_id, "status": "unknown", "outcome": "unknown"}
        parsed_candidates: dict[int, dict[str, Any]] = {}
        for index, raw in enumerate(candidates):
            candidate = self._parse_candidate(raw)
            if candidate is not None:
                parsed_candidates[index] = candidate
        async with self.services.media_batch():
            selected, _, _ = await self._select_candidates(
                run_id, len(candidates), parsed_candidates, origin, max_items, local,
                pending_update=preferences_update, expected_revision=base_preferences_revision,
            )
            prepared_indices = set(selected)
            if selected:
                # Image localization/discovery performs network IO and must happen
                # before opening the SQLite write transaction.
                semaphore = asyncio.Semaphore(8)

                async def _prepare_candidate(candidate: dict[str, Any]) -> None:
                    async with semaphore:
                        try:
                            candidate["media"] = await self.services.prepare_feed_media(
                                media=candidate["media"],
                                content_md=candidate["content_md"],
                                source_urls=candidate["sources"],
                            )
                        except Exception:  # noqa: BLE001 - never block feed persistence
                            logger.exception("failed to prepare candidate media")
                            candidate["media"] = []

                await asyncio.gather(*(_prepare_candidate(item) for item in selected.values()))
            async with self.repo.db.transaction():
                run = await self.repo.get_autonomous_run(run_id)
                if run is None or run.get("status") != "running":
                    return run or {"run_id": run_id, "status": "unknown", "outcome": "unknown"}
                now = self._now()
                local = await self._local_now(now)
                pref_detail = await self._apply_preferences_update_in_tx(
                    preferences_update,
                    expected_revision=base_preferences_revision,
                )
                selected, allowed, filtered = await self._select_candidates(
                    run_id, len(candidates), parsed_candidates, origin, max_items, local
                )
                published = 0
                committed_indices: list[int] = []
                detail = dict(run.get("details") or {})
                if allowed <= 0:
                    detail.update(
                        {
                            "conversation": conversation,
                            "candidate_count": len(candidates),
                            "allowed": 0,
                            "filtered": filtered,
                            **pref_detail,
                        }
                    )
                    updated = await self.repo.update_autonomous_run(
                        run_id,
                        {
                            "status": "completed",
                            "finished_at": _iso(now),
                            "published_count": 0,
                            "outcome": "skipped_daily_limit",
                            "details": detail,
                        },
                    )
                    return updated or run
                for index, candidate in selected.items():
                    # A concurrent preference edit may bring an unprepared item
                    # into the final selection. Never persist its raw media.
                    if index not in prepared_indices:
                        candidate["media"] = []
                    fingerprint = content_fingerprint(
                        candidate["title"], candidate["summary"], candidate["content_md"]
                    )
                    await self.services.persist_media(candidate["media"])
                    source_tag = "autonomy" if origin == "autonomy" else "chat_trigger"
                    item = await self.repo.create_feed_item(
                        title=candidate["title"],
                        summary=candidate["summary"],
                        content_md=candidate["content_md"],
                        media=candidate["media"],
                        source_tag=source_tag,
                        priority="normal",
                        topic=candidate["topic"],
                        origin=origin,
                        dedup_hash=fingerprint,
                        source_urls=candidate["sources"],
                        created_at=_iso(now),
                    )
                    event = await self.repo.append_event(
                        "feed.created",
                        {"feed_item": item, "feed_item_id": item["id"]},
                        notify=None,
                    )
                    events.append(event)
                    published += 1
                    committed_indices.append(index)
                outcome = "published" if published > 0 else "empty"
                detail.update(
                    {
                        "conversation": conversation,
                        "candidate_count": len(candidates),
                        "allowed": allowed,
                        "filtered": filtered,
                        "committed_indices": committed_indices,
                        "error_free": error_free,
                        **pref_detail,
                    }
                )
                updated = await self.repo.update_autonomous_run(
                    run_id,
                    {
                        "status": "completed",
                        "finished_at": _iso(now),
                        "published_count": published,
                        "outcome": outcome,
                        "error_code": None,
                        "details": detail,
                    },
                )
        for event in events:
            await self.services.bus.publish(event)
        return updated or run

    # ------------------------------------------------------ chat triggers
    @property
    def generating(self) -> bool:
        return self._active_run_id is not None

    async def check_mcp_trigger(self, request_key: str | None, marker: str) -> None:
        # The authenticated tool request carries a random per-attach marker.
        # A background session never shares the active chat's MCP mount.
        if not self.generating:
            return
        if any(
            self.services.acp_runtime.matches_chat_session(turn.acp_session, marker)
            for turn in self.services.chat._active.values()
        ):
            return
        key = (request_key or "").strip()
        if key and await self.repo.get_autonomous_run_by_request_key(key):
            return  # Safe retry: trigger_refresh returns the existing run.
        raise ValueError("后台动态生成期间仅允许当前聊天会话触发刷新")

    def _validate_trigger_count(self, count: Any) -> int:
        if isinstance(count, bool) or not isinstance(count, int):
            raise ValueError("count 必须为 1-5 的整数")
        if count < 1 or count > POLICY_DEFAULTS["max_items_per_chat_trigger"]:
            raise ValueError("count 必须在 1-5 之间")
        return count

    def _default_request_key(self, count: int, focus_hint: str) -> str | None:
        active = getattr(getattr(self.services, "chat", None), "_active", None)
        if not active:
            return None
        try:
            turn_id = max(int(key) for key in active.keys())
        except (TypeError, ValueError):
            return None
        digest = hashlib.sha256(
            f"{count}|{focus_hint.strip()}".encode("utf-8")
        ).hexdigest()[:12]
        return f"chat-turn-{turn_id}-{digest}"

    async def trigger_refresh(
        self,
        *,
        count: int = 1,
        focus_hint: str = "",
        request_key: str | None = None,
    ) -> dict[str, Any]:
        count = self._validate_trigger_count(count)
        if not isinstance(focus_hint, str):
            raise ValueError("focus_hint 必须为字符串")
        focus = focus_hint.strip()
        if len(focus) > 1000:
            raise ValueError("focus_hint 最多 1000 字符")
        if _IN_BACKGROUND_CONTEXT.get():
            raise ValueError("后台动态生成回合中禁止递归触发")
        if request_key is not None:
            if not isinstance(request_key, str) or not request_key.strip():
                raise ValueError("request_key 必须为非空字符串")
            request_key = request_key.strip()[:200]
        else:
            request_key = self._default_request_key(count, focus)
        if request_key is not None:
            existing = await self.repo.get_autonomous_run_by_request_key(request_key)
            if existing is not None:
                return {
                    "accepted": existing.get("status") != "skipped",
                    "deduplicated": True,
                    "run_id": existing["run_id"],
                    "status": existing["status"],
                    "outcome": existing.get("outcome") or "",
                    "published_count": existing.get("published_count", 0),
                }

        now = self._now()
        local = await self._local_now(now)
        run_id = f"feed-{uuid.uuid4().hex}"
        details = {
            "trigger_source": "chat",
            "requested_count": count,
            "focus_hint": focus,
            "local_day": local.date().isoformat(),
        }
        try:
            async with self.repo.db.transaction():
                if request_key is not None:
                    existing = await self.repo.get_autonomous_run_by_request_key(
                        request_key
                    )
                    if existing is not None:
                        return {
                            "accepted": existing.get("status") != "skipped",
                            "deduplicated": True,
                            "run_id": existing["run_id"],
                            "status": existing["status"],
                            "outcome": existing.get("outcome") or "",
                            "published_count": existing.get("published_count", 0),
                        }
                items = await self._all_feed_items()
                total_today = len(self._items_on_local_day(items, local, None))
                runs_today = await self.repo.list_autonomous_runs(500)
                total_run_published = 0
                for past_run in runs_today:
                    if past_run.get("status") == "skipped":
                        continue
                    if past_run.get("job_type") not in {"autonomous", "chat_trigger"}:
                        continue
                    started = _parse_iso(past_run.get("started_at"))
                    if (
                        started is not None
                        and started.astimezone(local.tzinfo).date() == local.date()
                    ):
                        total_run_published += int(past_run.get("published_count") or 0)
                if max(total_today, total_run_published) >= POLICY_DEFAULTS[
                    "max_total_items_per_day"
                ]:
                    details["total_items_today"] = total_today
                    skipped = await self._record_skip(
                        now=now,
                        outcome="skipped_daily_limit",
                        job_type="chat_trigger",
                        trigger_source="chat",
                        request_key=request_key,
                        details=details,
                        run_id=run_id,
                    )
                    return {
                        "accepted": False,
                        "deduplicated": False,
                        "run_id": skipped["run_id"],
                        "status": skipped["status"],
                        "outcome": skipped["outcome"],
                    }
                await self.repo.create_autonomous_run(
                    run_id=run_id,
                    job_type="chat_trigger",
                    request_key=request_key,
                    trigger_source="chat",
                    status="running",
                    started_at=_iso(now),
                    outcome="",
                    details=details,
                )
        except sqlite3.IntegrityError:
            if request_key is None:
                raise
            existing = await self.repo.get_autonomous_run_by_request_key(request_key)
            if existing is None:
                raise
            return {
                "accepted": existing.get("status") != "skipped",
                "deduplicated": True,
                "run_id": existing["run_id"],
                "status": existing["status"],
                "outcome": existing.get("outcome") or "",
                "published_count": existing.get("published_count", 0),
            }

        task = asyncio.create_task(
            self._run_chat_generation(run_id, count=count, focus_hint=focus),
            name=f"talaria-feed-trigger-{run_id}",
        )
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)
        return {
            "accepted": True,
            "deduplicated": False,
            "run_id": run_id,
            "status": "running",
            "count": count,
        }

    async def _run_chat_generation(
        self, run_id: str, *, count: int, focus_hint: str
    ) -> None:
        try:
            async with self._run_lock:
                run = await self.repo.get_autonomous_run(run_id)
                if run is None or run.get("status") != "running":
                    return
                self._active_run_id = run_id
                try:
                    await self._generate_and_finalize(
                        run,
                        max_items=count,
                        origin="chat_trigger",
                        focus_hint=focus_hint,
                    )
                finally:
                    if self._active_run_id == run_id:
                        self._active_run_id = None
        except asyncio.CancelledError:
            raise
        except Exception as exc:  # noqa: BLE001 - background trigger must not crash app
            logger.exception("chat-triggered feed generation failed")
            with suppress(Exception):
                await self._finish_failed(run_id, exc)

    async def wait_for_idle(self) -> None:
        while True:
            tasks = [task for task in list(self._tasks) if not task.done()]
            if not tasks:
                break
            await asyncio.gather(*tasks, return_exceptions=True)
        # Allow any lock waiter to settle as well.
        while self._run_lock.locked() or self._active_run_id is not None:
            await asyncio.sleep(0)

    # ------------------------------------------------------------ scheduler
    def start_scheduler(self) -> None:
        if self._scheduler_task is not None and not self._scheduler_task.done():
            return
        self._scheduler_task = asyncio.create_task(
            self._scheduler_loop(), name="talaria-feed-autonomy-scheduler"
        )

    async def _scheduler_loop(self) -> None:
        logger.info("feed autonomy scheduler started")
        while True:
            try:
                await asyncio.sleep(SCHEDULER_INTERVAL_SECONDS)
                await self.run_auto()
            except asyncio.CancelledError:
                raise
            except Exception:  # noqa: BLE001 - keep scheduler alive
                logger.exception("feed autonomy scheduler check failed")

    async def close(self) -> None:
        task = self._scheduler_task
        self._scheduler_task = None
        if task is not None and not task.done():
            task.cancel()
            with suppress(asyncio.CancelledError, Exception):
                await task
        pending = [item for item in list(self._tasks) if not item.done()]
        for item in pending:
            item.cancel()
        for item in pending:
            with suppress(asyncio.CancelledError, Exception):
                await item


__all__ = [
    "AUTONOMY_CONFIG_KEY",
    "DEFAULT_PREFERENCES",
    "FeedAutonomyService",
    "POLICY_DEFAULTS",
    "PREFERENCES_KEY",
    "content_fingerprint",
    "normalize_source_url",
    "normalize_topic",
    "parse_feed_candidates",
    "parse_feed_response",
]
