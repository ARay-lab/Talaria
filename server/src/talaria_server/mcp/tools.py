from __future__ import annotations

from typing import Any

from talaria_server.goal_context import days_since_activity, parse_iso
from talaria_server.db import utc_now
from talaria_server.schemas import normalize_feed_media, normalize_source_urls
from talaria_server.services import FeedAttachmentNotFound, Services


VALID_NOTIFY_LEVELS = {"silent", "normal", "important", "urgent"}


def _validate_notify_level(notify_level: str) -> str:
    if not isinstance(notify_level, str) or notify_level not in VALID_NOTIFY_LEVELS:
        raise ValueError(
            "notify_level must be one of 'silent', 'normal', 'important', or 'urgent'"
        )
    return notify_level


async def send_message_tool(
    services: Services,
    *,
    text: str,
    notify_level: str = "normal",
    openui_dsl: str | None = None,
    wakeup_id: str | None = None,
) -> dict[str, Any]:
    if not isinstance(text, str) or not text.strip():
        raise ValueError("text must not be blank")
    level = _validate_notify_level(notify_level)
    message, event = await services.publish_proactive_message(
        text,
        notify_level=level,
        openui_dsl=openui_dsl,
        wakeup_id=wakeup_id,
    )
    return {**message, "event_id": event.event_id}


async def publish_feed_tool(
    services: Services,
    *,
    title: str,
    summary: str = "",
    content_md: str = "",
    openui_dsl: str | None = None,
    attachment_ids: list[str] | None = None,
    media: list[dict[str, Any]] | None = None,
    source_tag: str = "agent",
    priority: str = "normal",
    topic: str | None = None,
    notify_level: str = "silent",
    source_urls: list[str] | None = None,
) -> dict[str, Any]:
    if not isinstance(title, str) or not title.strip():
        raise ValueError("title must not be blank")
    if topic is not None and not isinstance(topic, str):
        raise ValueError("topic must be a string or omitted")
    if attachment_ids is not None:
        if not isinstance(attachment_ids, list) or any(
            not isinstance(item, str) or not item.strip() for item in attachment_ids
        ):
            raise ValueError("attachment_ids must be a list of attachment ID strings")
    if media is not None:
        media = normalize_feed_media(media)
    cleaned_source_urls = normalize_source_urls(source_urls)
    level = _validate_notify_level(notify_level)
    try:
        item, event = await services.publish_feed(
            title=title.strip(),
            summary=summary,
            content_md=content_md,
            openui_dsl=openui_dsl,
            media=media,
            attachment_ids=attachment_ids,
            source_tag=source_tag,
            priority=priority,
            topic=topic.strip() if isinstance(topic, str) and topic.strip() else None,
            notify_level=level,
            source_urls=cleaned_source_urls,
        )
    except FeedAttachmentNotFound as exc:
        raise ValueError(f"Unknown attachment: {exc}") from exc
    return {**item, "event_id": event.event_id}


async def list_feed_feedback_tool(
    services: Services,
    *,
    limit: int = 20,
    feedback: str | None = None,
) -> dict[str, Any]:
    normalized = feedback.strip().lower() if isinstance(feedback, str) and feedback.strip() else None
    if normalized is not None and normalized not in {"like", "dislike"}:
        raise ValueError("feedback must be 'like', 'dislike', or omitted")
    items = await services.list_feed_feedback(limit=limit, feedback=normalized)
    by_topic = await services.feedback_by_topic()
    return {"items": items, "count": len(items), "by_topic": by_topic}


async def get_feed_preferences_tool(services: Services) -> dict[str, Any]:
    return await services.feed_autonomy.preferences_payload()


async def update_feed_preferences_tool(
    services: Services,
    *,
    add_boost: list[str] | None = None,
    remove_boost: list[str] | None = None,
    add_muted: list[str] | None = None,
    remove_muted: list[str] | None = None,
    style_notes: str | None = None,
) -> dict[str, Any]:
    preferences = await services.feed_autonomy.update_preferences(
        add_boost=add_boost,
        remove_boost=remove_boost,
        add_muted=add_muted,
        remove_muted=remove_muted,
        style_notes=style_notes,
    )
    return {
        "preferences": preferences,
        **preferences,
        "by_topic": await services.repo.feedback_by_topic(),
    }


async def trigger_feed_refresh_tool(
    services: Services,
    *,
    count: int = 1,
    focus_hint: str = "",
    request_key: str | None = None,
) -> dict[str, Any]:
    return await services.feed_autonomy.trigger_refresh(
        count=count, focus_hint=focus_hint, request_key=request_key
    )


async def list_goals_tool(
    services: Services,
    *,
    status: str = "active",
    include_subgoals: bool = True,
    recent_logs_per_goal: int = 3,
) -> dict[str, Any]:
    normalized_status = Services._normalize_goal_status(status)
    if normalized_status not in {"active", "archived", "all"}:
        raise ValueError("status must be 'active', 'archived', or 'all'")
    if not isinstance(include_subgoals, bool):
        raise ValueError("include_subgoals must be a boolean")
    if isinstance(recent_logs_per_goal, bool) or not isinstance(recent_logs_per_goal, int):
        raise ValueError("recent_logs_per_goal must be an integer")
    items = await services.goal_overview(
        status=normalized_status,
        include_subgoals=include_subgoals,
        recent_logs_per_goal=max(0, min(recent_logs_per_goal, 20)),
    )
    counts = await services.goal_counts()
    return {
        "items": items,
        "count": len(items),
        "status": normalized_status,
        **counts,
    }


async def get_goal_tool(
    services: Services,
    *,
    goal_id: int,
    log_limit: int = 30,
) -> dict[str, Any]:
    if isinstance(goal_id, bool) or not isinstance(goal_id, int) or goal_id <= 0:
        raise ValueError("goal_id must be a positive integer")
    if isinstance(log_limit, bool) or not isinstance(log_limit, int):
        raise ValueError("log_limit must be an integer")
    detail = await services.get_goal_detail(goal_id, limit=max(1, min(log_limit, 100)))
    detail["days_since_activity"] = days_since_activity(
        detail.get("last_activity_at"), parse_iso(utc_now())
    )
    return detail


async def upsert_goal_tool(
    services: Services,
    *,
    goal_id: int | None = None,
    parent_id: int | None = None,
    title: str | None = None,
    description: str | None = None,
    status: str | None = None,
    allow_proactive: bool | None = None,
) -> dict[str, Any]:
    if goal_id is None:
        if title is None:
            raise ValueError("title is required when creating a goal")
        created = await services.create_goal(
            title=title,
            description=description or "",
            parent_id=parent_id,
            status=status or "active",
            allow_proactive=True if allow_proactive is None else allow_proactive,
        )
        return {**created, "created": True}
    if isinstance(goal_id, bool) or not isinstance(goal_id, int) or goal_id <= 0:
        raise ValueError("goal_id must be a positive integer")
    changes: dict[str, Any] = {}
    if parent_id is not None:
        changes["parent_id"] = parent_id
    if title is not None:
        changes["title"] = title
    if description is not None:
        changes["description"] = description
    if status is not None:
        changes["status"] = status
    if allow_proactive is not None:
        changes["allow_proactive"] = allow_proactive
    updated = await services.update_goal(goal_id, changes)
    return {**updated, "created": False}


async def append_goal_log_tool(
    services: Services,
    *,
    goal_id: int,
    content_md: str,
    entry_type: str = "note",
) -> dict[str, Any]:
    if isinstance(goal_id, bool) or not isinstance(goal_id, int) or goal_id <= 0:
        raise ValueError("goal_id must be a positive integer")
    if not isinstance(content_md, str) or not content_md.strip():
        raise ValueError("content_md must not be blank")
    return await services.add_goal_log(
        goal_id,
        content_md=content_md,
        entry_type=entry_type,
        author="agent",
    )
