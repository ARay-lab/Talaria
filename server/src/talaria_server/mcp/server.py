from __future__ import annotations

from mcp.server.mcpserver import Context, MCPServer

from talaria_server.channel_skill import chat_instructions
from talaria_server.services import Services

from .tools import (
    append_goal_log_tool,
    get_feed_preferences_tool,
    get_goal_tool,
    list_feed_feedback_tool,
    list_goals_tool,
    publish_feed_tool,
    send_message_tool,
    trigger_feed_refresh_tool,
    update_feed_preferences_tool,
    upsert_goal_tool,
)


def create_mcp_server(services_ref: dict[str, Services]) -> MCPServer:
    mcp = MCPServer(
        name="talaria",
        instructions="Talaria chat delivery, silent Feed publishing and goal management.",
    )

    @mcp.tool(
        name="talaria_send_message",
        description=(
            "Send proactive chat with optional OpenUI and silent/normal/important/urgent "
            "notification. For check-ins use talaria_send_wakeup_message.\n"
            # Hermes exposes tool schemas to the model, even when the client
            # ignores the optional MCP initialize instructions.
            + chat_instructions()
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

    @mcp.tool(
        name="talaria_publish_feed",
        description=(
            "Publish a silent Feed post with optional topic, http/https source_urls, "
            "attachment_ids or media. For alerts use talaria_send_message."
        ),
    )
    async def talaria_publish_feed(
        title: str,
        summary: str = "",
        content_md: str = "",
        openui_dsl: str | None = None,
        attachment_ids: list[str] | None = None,
        media: list[dict] | None = None,
        source_tag: str = "agent",
        priority: str = "normal",
        topic: str | None = None,
        notify_level: str = "silent",
        source_urls: list[str] | None = None,
    ) -> dict:
        return await publish_feed_tool(
            services_ref["services"],
            title=title,
            summary=summary,
            content_md=content_md,
            openui_dsl=openui_dsl,
            attachment_ids=attachment_ids,
            media=media,
            source_tag=source_tag,
            priority=priority,
            topic=topic,
            notify_level=notify_level,
            source_urls=source_urls,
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

    @mcp.tool(
        name="talaria_get_feed_preferences",
        description=(
            "Read the assistant's structured Feed taste memory (revision, "
            "boost_topics, muted_topics, style_notes) together with recent "
            "by_topic like/dislike aggregates. No manual form is required."
        ),
    )
    async def talaria_get_feed_preferences() -> dict:
        return await get_feed_preferences_tool(services_ref["services"])

    @mcp.tool(
        name="talaria_update_feed_preferences",
        description=(
            "Incrementally update the Feed taste profile without overwriting the "
            "whole document: add/remove boost or muted topics (normalized across "
            "common Chinese/English synonyms) and optionally set style_notes. "
            "Revision increments automatically."
        ),
    )
    async def talaria_update_feed_preferences(
        add_boost: list[str] | None = None,
        remove_boost: list[str] | None = None,
        add_muted: list[str] | None = None,
        remove_muted: list[str] | None = None,
        style_notes: str | None = None,
    ) -> dict:
        return await update_feed_preferences_tool(
            services_ref["services"],
            add_boost=add_boost,
            remove_boost=remove_boost,
            add_muted=add_muted,
            remove_muted=remove_muted,
            style_notes=style_notes,
        )

    @mcp.tool(
        name="talaria_trigger_feed_refresh",
        description=(
            "When the user explicitly asks in chat to generate fresh Feed items "
            "('来点动态/再发几条'), asynchronously schedule 1-5 silent Feed items "
            "(default 1). Uses a separate manual quota and respects the "
            "daily manual cap (6 items) and request idempotency. Returns immediately and "
            "never blocks the chat turn. Forbidden from background feed sessions."
        ),
    )
    async def talaria_trigger_feed_refresh(
        ctx: Context,
        count: int = 1,
        focus_hint: str = "",
        request_key: str | None = None,
    ) -> dict:
        try:
            headers = ctx.headers or {}
        except ValueError:  # Direct invocation without a transport.
            headers = {}
        await services_ref["services"].feed_autonomy.check_mcp_trigger(
            request_key, headers.get("x-talaria-probe", "")
        )
        return await trigger_feed_refresh_tool(
            services_ref["services"],
            count=count,
            focus_hint=focus_hint,
            request_key=request_key,
        )

    @mcp.tool(
        name="talaria_list_goals",
        description=(
            "List the user's long-term goals (status is active or archived only; legacy "
            "'completed' is accepted and mapped to 'archived') with their small steps "
            "(subgoals), recent timeline logs, allow_proactive flag, and "
            "days_since_activity. Defaults to active top-level goals and "
            "recent_logs_per_goal=3."
        ),
    )
    async def talaria_list_goals(
        status: str = "active",
        include_subgoals: bool = True,
        recent_logs_per_goal: int = 3,
    ) -> dict:
        return await list_goals_tool(
            services_ref["services"],
            status=status,
            include_subgoals=include_subgoals,
            recent_logs_per_goal=recent_logs_per_goal,
        )

    @mcp.tool(
        name="talaria_get_goal",
        description=(
            "Read one goal's complete profile, subgoals, and reverse-chronological "
            "timeline logs (default log_limit=30)."
        ),
    )
    async def talaria_get_goal(goal_id: int, log_limit: int = 30) -> dict:
        return await get_goal_tool(
            services_ref["services"], goal_id=goal_id, log_limit=log_limit
        )

    @mcp.tool(
        name="talaria_upsert_goal",
        description=(
            "Create a long-term goal or small step (parent_id points to a top-level "
            "goal; max two levels), or update a goal's title/description/status/"
            "allow_proactive. Goals have only two statuses: active and archived "
            "(legacy 'completed' is accepted and mapped to 'archived'). Maintain goals "
            "conversationally with the user."
        ),
    )
    async def talaria_upsert_goal(
        goal_id: int | None = None,
        parent_id: int | None = None,
        title: str | None = None,
        description: str | None = None,
        status: str | None = None,
        allow_proactive: bool | None = None,
    ) -> dict:
        return await upsert_goal_tool(
            services_ref["services"],
            goal_id=goal_id,
            parent_id=parent_id,
            title=title,
            description=description,
            status=status,
            allow_proactive=allow_proactive,
        )

    @mcp.tool(
        name="talaria_append_goal_log",
        description=(
            "Append a timeline entry to a goal as author='agent'. entry_type is one "
            "of note, milestone, adjustment, review. Use adjustment when the path "
            "changes while the goal stays the same."
        ),
    )
    async def talaria_append_goal_log(
        goal_id: int,
        content_md: str,
        entry_type: str = "note",
    ) -> dict:
        return await append_goal_log_tool(
            services_ref["services"],
            goal_id=goal_id,
            content_md=content_md,
            entry_type=entry_type,
        )

    @mcp.tool()
    async def talaria_search_resources(q: str = "", kind: str | None = None,
                                       sender: str | None = None, since: str | None = None,
                                       until: str | None = None, before: str | None = None,
                                       limit: int = 40) -> dict:
        """Search chat files by name, message or description. Optional image/file, user/assistant,
        UTC ISO time bounds and next_cursor as before. Use id with other resource tools."""
        return await services_ref["services"].resources.search(
            q=q, kind=kind, sender=sender, since=since, until=until, before=before,
            limit=max(1, min(limit, 100)))

    @mcp.tool()
    async def talaria_get_resource(resource_id: str, before: str | None = None) -> dict:
        """Read resource metadata, linked messages and local path for Hermes file readers."""
        services = services_ref["services"]
        result = await services.resources.search(digest=resource_id, before=before)
        if result["items"]:
            item = await services.get_attachment(result["items"][0]["attachment"]["id"])
            result["path"] = item["path"]
        return result

    @mcp.tool()
    async def talaria_send_resource(resource_id: str, text: str = "") -> dict:
        """Resend an existing chat resource without regenerating or copying it."""
        services = services_ref["services"]
        item = await services.resources.detail(resource_id)
        async with services.repo.db.transaction():
            files = await services.chat.resolve_attachments([item["attachment"]["id"]])
            segment = await services.repo.get_or_create_active_segment()
            msg = await services.repo.add_message(segment["id"], "assistant", text,
                                                  attachments=files, source_type="proactive")
            event = await services.repo.append_event("chat.proactive",
                {"message_id": msg["id"], "message": msg})
        await services.bus.publish(event)
        return {"message_id": msg["id"]}

    @mcp.tool()
    async def talaria_describe_resource(resource_id: str, description: str) -> dict:
        """Save a brief searchable description from your existing understanding of a chat file.
        Do this for files you understand during chat without a separate model call."""
        return await services_ref["services"].resources.describe(resource_id, description)

    @mcp.tool()
    async def talaria_delete_resource(resource_id: str) -> dict:
        """Request one-time user approval in active chat to move one file to 30-day trash."""
        services = services_ref["services"]
        item = await services.resources.detail(resource_id)
        if not await services.chat.approve_resource_deletion(item["attachment"]["filename"], resource_id):
            return {"deleted": False}
        return await services.resources.change(resource_id, "trash")

    return mcp
