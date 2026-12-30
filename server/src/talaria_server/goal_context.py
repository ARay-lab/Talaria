from __future__ import annotations

from datetime import datetime, timezone
from typing import Any

GOAL_INDEX_MAX_CHARS = 600
WAKEUP_GOALS_MAX_CHARS = 1200


def parse_iso(raw: str | None) -> datetime | None:
    if not raw:
        return None
    try:
        parsed = datetime.fromisoformat(str(raw).replace("Z", "+00:00"))
    except ValueError:
        return None
    if parsed.tzinfo is None:
        return parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc)


def days_since_activity(raw: str | None, now: datetime | None = None) -> int | None:
    parsed = parse_iso(raw)
    if parsed is None:
        return None
    current = now or datetime.now(timezone.utc)
    if current.tzinfo is None:
        current = current.replace(tzinfo=timezone.utc)
    else:
        current = current.astimezone(timezone.utc)
    delta = (current - parsed).total_seconds()
    if delta <= 0:
        return 0
    return int(delta // 86400)


def _single_line(value: Any) -> str:
    return " ".join(str(value or "").split())


def _current_steps(goal: dict[str, Any], limit: int = 3) -> str:
    subgoals = [
        sub
        for sub in (goal.get("subgoals") or [])
        if isinstance(sub, dict) and sub.get("status", "active") == "active"
    ]
    if not subgoals:
        return "暂无小步子"
    titles = [_single_line(sub.get("title")) for sub in subgoals if sub.get("title")]
    titles = [title for title in titles if title]
    if not titles:
        return "暂无小步子"
    shown = titles[:limit]
    text = "、".join(shown)
    if len(titles) > limit:
        text += f" 等{len(titles)}项"
    return text


def _goal_date(goal: dict[str, Any]) -> str:
    raw = (
        goal.get("last_activity_at")
        or goal.get("updated_at")
        or goal.get("created_at")
        or ""
    )
    parsed = parse_iso(str(raw))
    if parsed is not None:
        return parsed.date().isoformat()
    return str(raw)[:10]


def format_goal_index(
    goals: list[dict[str, Any]], *, max_chars: int = GOAL_INDEX_MAX_CHARS
) -> str:
    """Format a strictly bounded active-goal index for main chat turns."""
    active = [
        goal
        for goal in goals
        if isinstance(goal, dict)
        and goal.get("parent_id") is None
        and goal.get("status", "active") == "active"
    ]
    if not active or max_chars <= 0:
        return ""
    header = "[活跃目标索引]（相关进展可顺手归档到对应目标）"
    lines: list[str] = []
    for goal in active:
        title = _single_line(goal.get("title")) or "未命名目标"
        line = f"#{goal.get('id')} {title}｜{_current_steps(goal)}｜更新: {_goal_date(goal)}"
        lines.append(line)
    text = "\n".join([header, *lines])
    if len(text) <= max_chars:
        return text
    # Drop whole trailing entries first so earlier goals remain readable.
    while len(lines) > 1:
        lines.pop()
        text = "\n".join([header, *lines, "…"])
        if len(text) <= max_chars:
            return text
    single = "\n".join([header, *lines])
    if len(single) > max_chars:
        return single[: max_chars - 1].rstrip() + "…"
    return single


def _log_summary(log: dict[str, Any] | None, limit: int = 60) -> str:
    if not log:
        return ""
    text = _single_line(log.get("content_md"))
    if len(text) <= limit:
        return text
    return text[: limit - 1] + "…"


def format_goal_followups(
    goals: list[dict[str, Any]],
    now: datetime,
    *,
    max_chars: int = WAKEUP_GOALS_MAX_CHARS,
) -> str:
    """Format gentle follow-up context for wakeup prompts.

    Each line carries the goal title, current small steps, latest log summary and
    how long ago the latest activity/log happened.
    """
    lines: list[str] = []
    for goal in goals:
        if not isinstance(goal, dict):
            continue
        title = _single_line(goal.get("title")) or "未命名目标"
        steps = _current_steps(goal)
        latest = goal.get("latest_log")
        summary = _log_summary(latest if isinstance(latest, dict) else None)
        log_days = days_since_activity(
            (latest or {}).get("created_at") if isinstance(latest, dict) else None, now
        )
        activity_days = days_since_activity(
            goal.get("last_activity_at") or goal.get("updated_at") or goal.get("created_at"),
            now,
        )
        if summary and log_days is not None:
            activity = f"最近动态（{log_days} 天前）: {summary}"
        elif summary:
            activity = f"最近动态: {summary}"
        elif activity_days is not None:
            activity = f"暂无动态（距上次活跃 {activity_days} 天）"
        else:
            activity = "暂无动态"
        lines.append(f"- #{goal.get('id')} {title}｜小步子: {steps}｜{activity}")
    if not lines:
        return ""
    text = "\n".join(lines)
    if len(text) <= max_chars:
        return text
    kept: list[str] = []
    for line in lines:
        candidate = "\n".join([*kept, line])
        if len(candidate) > max_chars:
            break
        kept.append(line)
    if kept:
        return "\n".join(kept)
    return text[: max_chars - 1].rstrip() + "…"
