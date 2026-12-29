from __future__ import annotations

from mcp.server.mcpserver import MCPServer

from talaria_server.services import Services

from .tools import list_feed_feedback_tool, publish_feed_tool, send_message_tool


def create_mcp_server(services_ref: dict[str, Services]) -> MCPServer:
    mcp = MCPServer(
        name="talaria",
        instructions=(
            "Talaria tools let Hermes reach the user in the main chat timeline or "
            "publish silent asynchronous Feed items. Use talaria_send_message for all "
            "urgent alerts, monitor threshold breaches, due reminders, and completed "
            "long-task reports that need immediate attention. Use talaria_publish_feed "
            "for silent scheduled briefings, personalized essays/digests, and "
            "non-urgent inspection summaries. Use talaria_list_feed_feedback to read "
            "recent like/dislike signals and calibrate Feed topics and tone."
        ),
    )

    @mcp.tool(
        name="talaria_send_message",
        description=(
            "Send a proactive assistant message into Talaria's single continuous chat "
            "timeline. Use for urgent alerts, monitor threshold breaches, scheduled "
            "reminders, and completed background task reports. Optionally attach an "
            "OpenUI Lang DSL card and choose a notification level (silent, normal, "
            "important, urgent). Never use for autonomous check-ins. "
            "Use talaria_send_wakeup_message for those."
        ),
    )
    async def talaria_send_message(
        text: str,
        notify_level: str = "normal",
        openui_dsl: str | None = None,
        wakeup_id: str | None = None,
    ) -> dict:
        # A cached tool definition must never silently drop a supplied ID.
        if wakeup_id is not None:
            raise ValueError("唤醒消息请使用 talaria_send_wakeup_message")
        return await send_message_tool(
            services_ref["services"], text=text, notify_level=notify_level, openui_dsl=openui_dsl
        )

    @mcp.tool(
        name="talaria_publish_feed",
        description=(
            "Publish a quiet asynchronous card to Talaria's Feed timeline (scheduled "
            "briefings, personalized short articles, and non-urgent summaries). "
            "Optionally set topic (a consistent category such as 'health' or 'ai') "
            "so per-topic like/dislike feedback can be tracked. "
            "Defaults to notify_level='silent' (unread badge only, no push alert); "
            "always use talaria_send_message instead for urgent alerts, threshold "
            "breaches, or time-sensitive reminders."
        ),
    )
    async def talaria_publish_feed(
        title: str,
        summary: str = "",
        content_md: str = "",
        openui_dsl: str | None = None,
        source_tag: str = "agent",
        priority: str = "normal",
        topic: str | None = None,
        notify_level: str = "silent",
    ) -> dict:
        return await publish_feed_tool(
            services_ref["services"],
            title=title,
            summary=summary,
            content_md=content_md,
            openui_dsl=openui_dsl,
            source_tag=source_tag,
            priority=priority,
            topic=topic,
            notify_level=notify_level,
        )

    @mcp.tool(
        name="talaria_list_feed_feedback",
        description=(
            "List recent user preference feedback ('like' or 'dislike') on Feed items "
            "with each item's topic, plus by_topic totals (like_count, dislike_count, "
            "last_feedback_at) so Hermes can calibrate future briefing topics, length, "
            "and writing style."
        ),
    )
    async def talaria_list_feed_feedback(
        limit: int = 20,
        feedback: str | None = None,
    ) -> dict:
        return await list_feed_feedback_tool(
            services_ref["services"],
            limit=limit,
            feedback=feedback,
        )

    return mcp


def create_wakeup_mcp_server(services_ref: dict[str, Services]) -> MCPServer:
    mcp = MCPServer(
        name="talaria-wakeup",
        instructions="Only send a check-in for the current wakeup_id. Never use ordinary tools.",
    )

    @mcp.tool(
        name="talaria_send_wakeup_message",
        description=(
            "Only for autonomous check-ins. Pass the exact wakeup_id from the prompt. "
            "If unavailable or rejected, stay silent and never fall back to ordinary messages."
        ),
    )
    async def talaria_send_wakeup_message(
        text: str,
        wakeup_id: str,
        notify_level: str = "normal",
        openui_dsl: str | None = None,
    ) -> dict:
        if not wakeup_id:
            raise ValueError("缺少 wakeup_id")
        return await send_message_tool(
            services_ref["services"],
            text=text,
            notify_level=notify_level,
            openui_dsl=openui_dsl,
            wakeup_id=wakeup_id,
        )

    return mcp
