from __future__ import annotations

from mcp.server.mcpserver import MCPServer

from talaria_server.services import Services

from .tools import publish_feed_tool, send_message_tool


def create_mcp_server(services_ref: dict[str, Services]) -> MCPServer:
    mcp = MCPServer(
        name="talaria",
        instructions=(
            "Talaria tools let Hermes proactively message the user or publish "
            "structured Feed cards. Use talaria_send_message for direct proactive "
            "chat messages and talaria_publish_feed for scheduled briefs, monitor "
            "updates and rich OpenUI cards."
        ),
    )

    @mcp.tool(
        name="talaria_send_message",
        description=(
            "Send a proactive assistant message into Talaria's single continuous chat "
            "timeline. Optionally attach an OpenUI Lang DSL card and choose a "
            "notification level (silent, normal, important, urgent)."
        ),
    )
    async def talaria_send_message(
        text: str,
        notify_level: str = "normal",
        openui_dsl: str | None = None,
    ) -> dict:
        return await send_message_tool(
            services_ref["services"],
            text=text,
            notify_level=notify_level,
            openui_dsl=openui_dsl,
        )

    @mcp.tool(
        name="talaria_publish_feed",
        description=(
            "Publish a structured card to Talaria's Feed timeline. Use for cron "
            "briefings, monitor changes and agent discoveries. Supports Markdown, "
            "OpenUI DSL, source tag, priority and notification level."
        ),
    )
    async def talaria_publish_feed(
        title: str,
        summary: str = "",
        content_md: str = "",
        openui_dsl: str | None = None,
        source_tag: str = "agent",
        priority: str = "normal",
        notify_level: str = "normal",
    ) -> dict:
        return await publish_feed_tool(
            services_ref["services"],
            title=title,
            summary=summary,
            content_md=content_md,
            openui_dsl=openui_dsl,
            source_tag=source_tag,
            priority=priority,
            notify_level=notify_level,
        )

    return mcp
