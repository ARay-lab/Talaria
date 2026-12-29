from __future__ import annotations

from typing import Any

from talaria_server.services import Services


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
    source_tag: str = "agent",
    priority: str = "normal",
    topic: str | None = None,
    notify_level: str = "silent",
) -> dict[str, Any]:
    if not isinstance(title, str) or not title.strip():
        raise ValueError("title must not be blank")
    if topic is not None and not isinstance(topic, str):
        raise ValueError("topic must be a string or omitted")
    level = _validate_notify_level(notify_level)
    item, event = await services.publish_feed(
        title=title.strip(),
        summary=summary,
        content_md=content_md,
        openui_dsl=openui_dsl,
        source_tag=source_tag,
        priority=priority,
        topic=topic.strip() if isinstance(topic, str) and topic.strip() else None,
        notify_level=level,
    )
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
