from __future__ import annotations

from typing import Any

from talaria_server.services import Services


async def send_message_tool(
    services: Services,
    *,
    text: str,
    notify_level: str = "normal",
    openui_dsl: str | None = None,
) -> dict[str, Any]:
    if not isinstance(text, str) or not text.strip():
        raise ValueError("text must not be blank")
    message, event = await services.publish_proactive_message(
        text,
        notify_level=notify_level,
        openui_dsl=openui_dsl,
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
    notify_level: str = "normal",
) -> dict[str, Any]:
    if not isinstance(title, str) or not title.strip():
        raise ValueError("title must not be blank")
    item, event = await services.publish_feed(
        title=title.strip(),
        summary=summary,
        content_md=content_md,
        openui_dsl=openui_dsl,
        source_tag=source_tag,
        priority=priority,
        notify_level=notify_level,
    )
    return {**item, "event_id": event.event_id}
