from __future__ import annotations

from mcp.server.mcpserver import MCPServer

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
        instructions=(
            "Talaria tools let Hermes reach the user in the main chat timeline or "
            "publish silent asynchronous Feed items. Use talaria_send_message for all "
            "urgent alerts, monitor threshold breaches, due reminders, and completed "
            "long-task reports that need immediate attention. Use talaria_publish_feed "
            "for silent scheduled briefings, personalized essays/digests, and "
            "non-urgent inspection summaries. Feed items are always silent and never "
            "trigger push notifications. Use talaria_list_feed_feedback, "
            "talaria_get_feed_preferences and talaria_update_feed_preferences to read "
            "and incrementally adjust the user's dynamic taste profile, and use "
            "talaria_trigger_feed_refresh when the user explicitly asks in chat to "
            "generate a few Feed items asynchronously. "
            "Use talaria_list_goals / talaria_get_goal / talaria_upsert_goal / "
            "talaria_append_goal_log to maintain the user's long-term goal context "
            "library (only active and archived statuses) and timeline logs; archive "
            "progress from normal chat proactively when relevant."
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
            "Publish a quiet asynchronous short post to Talaria's Feed timeline "
            "(2-4 concise natural sentences that stand on their own; scheduled "
            "briefings, personalized short updates, and non-urgent summaries). "
            "Optionally set topic (a consistent category such as 'health' or 'ai') "
            "so per-topic like/dislike feedback can be tracked. Provide real "
            "clickable source URLs in source_urls (http/https) for external news; "
            "attach uploaded images by passing attachment_ids, or external/site "
            "media items via media (only http(s) URLs or /api/v1/attachments/... "
            "paths are allowed). When media is empty the server automatically tries "
            "to extract and localize a cover image from source_urls. Defaults to "
            "notify_level='silent' (unread badge only, no push alert); always use "
            "talaria_send_message instead for urgent alerts, threshold breaches, or "
            "time-sensitive reminders."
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
            "(default 1). Skips normal cooldown/unread backlog, still respects the "
            "daily total hard cap and request idempotency. Returns immediately and "
            "never blocks the chat turn. Forbidden from background feed sessions."
        ),
    )
    async def talaria_trigger_feed_refresh(
        count: int = 1,
        focus_hint: str = "",
        request_key: str | None = None,
    ) -> dict:
        await services_ref["services"].feed_autonomy.check_mcp_trigger(request_key)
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

    return mcp
