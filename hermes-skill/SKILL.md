---
name: talaria
description: Use Talaria MCP tools to proactively message the user or publish feed cards when Hermes runs background/cron tasks or discovers something worth surfacing.
---

# Talaria Channel Skill

Talaria is a self-hosted companion client for Hermes. You stay responsible for
thinking, tools, cron and Hindsight memory; Talaria only delivers proactive
messages and structured Feed cards. Use the Talaria MCP server registered in
`~/.hermes/config.yaml` as `talaria`.

## Available tools

### `talaria_send_message`

Use for everything that belongs in the single main chat timeline or needs
immediate user attention: urgent alerts, monitor threshold breaches, due
reminders, and completed long-running task reports. Do **not** use this for
autonomous check-in windows — use `talaria_send_wakeup_message` instead.

Arguments:
- `text` (string, required): Markdown message. You may embed images/attachments with
  `MEDIA:<local_path>` or `MEDIA:<https://...>` markers (standalone or inline); Talaria
  extracts them into native attachments, strips the markers from the stored message,
  and uses `[图片]`/`[附件]` for empty notification bodies. Local files must live under
  Talaria's attachments directories or explicit `TALARIA_MEDIA_ROOTS`; remote URLs
  are size/SSRF-checked and downloaded locally.
- `notify_level` (string, default `normal`): `silent`, `normal`, `important`, or `urgent`.
- `openui_dsl` (string, optional): an OpenUI Lang card rendered natively by Talaria.

### `talaria_send_wakeup_message`

Use **only** during autonomous check-in windows (prompt starts with
`[自主查看窗口 · ...]`), via the same main `talaria` MCP server (`/mcp`).

Arguments:
- `text` (string, required): Markdown message. Supports the same `MEDIA:<path_or_url>`
  inline image/attachment markers as `talaria_send_message`.
- `wakeup_id` (string, required): the exact `wakeup_id` provided in the wakeup prompt.
- `notify_level` (string, default `normal`): `silent`, `normal`, `important`, or `urgent`.
- `openui_dsl` (string, optional): an OpenUI Lang card rendered natively by Talaria.

### `talaria_publish_feed`

Use for quiet asynchronous reading cards in the Feed timeline: scheduled
briefings, personalized essays/digests based on user interests/goals, and
non-urgent inspection summaries. **Never** route urgent alerts, monitor
threshold breaches, or time-sensitive reminders here — use
`talaria_send_message` instead.

Arguments:
- `title` (string, required)
- `summary` (string, default `""`): the short post body itself — 2–4 concise natural sentences that clearly make the point on the Feed card.
- `content_md` (string, default `""`): optional short Markdown supplement; do **not** write a long article or require opening a secondary page. Keep it brief and self-contained.
- `source_urls` (array of strings, optional): real, clickable original source links (`http://` or `https://`). Strongly prefer supplying these for every external news/information item so the client can open the original directly from the card.
- `openui_dsl` (string, optional): lightweight structured card.
- `attachment_ids` (array of strings, optional): uploaded Talaria attachment IDs to include as Feed images; the server verifies each attachment exists and merges normalized `id/url/filename/mime_type/size/kind` items into `media`.
- `media` (array of objects, optional): extra image items such as `{"kind": "image", "url": "https://…", "alt": "…"}` or site-relative `/api/v1/attachments/…` entries. Fill this when search results already include a high-quality image URL; when omitted/empty the server automatically tries to extract and mirror a cover image from `source_urls` into a local attachment. URLs must use `http://`, `https://`, or `/api/v1/attachments/…`; `javascript:`, `file:`, `data:` and other schemes are rejected.
- `source_tag` (string, default `agent`): e.g. `cron`, `briefing`, `digest`, `memory`.
- `priority` (string, default `normal`): `low`, `normal`, `important`.
- `topic` (string, optional): stable topic/category label for the item, e.g. `health`, `ai`, `finance`. Use consistent topic names so per-topic feedback stats stay meaningful; the client uses topic to pick a soft theme badge and per-topic feedback filtering.
- `notify_level` (string, default `silent`): accepted for backwards compatibility, but Feed is **always silent** — Talaria server force-overrides it to `None` and never emits a push notification, even if `urgent` is passed.

Feed writing guidelines:
- Write each Feed item as a short post: 2–4 concise natural sentences in `summary` that stand on their own; never bury the key point in a long `content_md` that requires opening a secondary page.
- For every external information/news item, fill `source_urls` with real, clickable `http://`/`https://` original links so the card can jump straight to the source. For a single-topic item, prioritize the one core original article in `sources`; for a multi-source roundup, list all reference originals in order of importance and keep inline Markdown links such as `[关键词](https://example.com/article)` in the body so the client can jump directly for one source or show a source list for multiple. Only use `http://`/`https://` URLs and never fabricate links.
- Always fill a stable `topic` (e.g. `health`, `ai`, `tech`, `life`, `finance`, `homelab`, `reading`, `news`, `sport`) so theme badges and feedback calibrations stay consistent.
- Attach images when they add value: if search results already provide a high-quality image URL, include it via `media` (or pass uploaded `attachment_ids` for hosted images); otherwise leave `media` empty and Talaria server will try to extract a suitable cover image from `source_urls` and mirror it locally. Keep media lightweight and never use it for urgent alerts.

### `talaria_list_feed_feedback`

Read the user's recent `like` and `dislike` preference feedback on Feed items.
Each returned item includes its `topic` (or `null` for legacy untagged items), and
the response also includes `by_topic`: per-topic aggregates with `topic`,
`like_count`, `dislike_count`, and `last_feedback_at`.
Call this before generating recurring briefings or personalized Feed articles so
you can double down on liked topics/styles and avoid disliked ones (and retain
durable preferences into Hindsight memory when appropriate).

Arguments:
- `limit` (integer, default `20`): maximum number of recent feedback items to return (1–100).
- `feedback` (string, optional): filter by `"like"` or `"dislike"`, or omit for both.

### `talaria_get_feed_preferences`

Read the assistant's structured, zero-maintenance Feed taste profile:
`revision`, `boost_topics`, `muted_topics`, `style_notes`, plus recent
`by_topic` like/dislike aggregates. Topic labels are normalized across common
Chinese/English synonyms (for example `人工智能` / `AI` → `ai`,
`健康` / `health` → `health`). No arguments.

### `talaria_update_feed_preferences`

Incrementally update the taste profile without overwriting the whole document.
Every call increments `revision`. Topics are normalized before storage.

Arguments:
- `add_boost` (array of strings, optional): add preferred topics.
- `remove_boost` (array of strings, optional): remove preferred topics.
- `add_muted` (array of strings, optional): hard-block topics from future dynamic generation.
- `remove_muted` (array of strings, optional): unblock topics.
- `style_notes` (string, optional): replace the tone/style note (max 4000 chars).

### `talaria_trigger_feed_refresh`

When the user explicitly asks in chat to generate fresh Feed items (for
example “来点动态”“再发 3 条关于太空的”), call this tool instead of blocking the
chat to write articles. It returns immediately and runs in the background;
Talaria enforces a global serial queue and the daily total hard cap.

Arguments:
- `count` (integer, default `1`): number of items to generate, 1–5.
- `focus_hint` (string, optional): the user's requested direction/topic for this refresh.
- `request_key` (string, optional): idempotency key for retries of the same request.
  If the current chat turn supplies a key during background generation, pass
  that exact key. Never reuse a key from an earlier turn.

Explicit chat triggers intentionally skip the normal cooldown and unread
backlog limits, but they still respect the daily hard cap, request idempotency
and the background-recursion guard. Never call this from a background
generation/autonomous session.

### `talaria_list_goals`

List the user's long-term goals as a context library (not a todo app). Returns
each goal's title, description, `allow_proactive`, current small steps
(`subgoals`), recent timeline logs (`recent_logs`), and `days_since_activity`.

Long-term goals have only two statuses: `active` and `archived`. Legacy `completed`
input is accepted for compatibility and treated as `archived`.

Arguments:
- `status` (string, default `active`): `active`, `archived`, or `all`.
- `include_subgoals` (boolean, default `true`): include small steps under each top-level goal.
- `recent_logs_per_goal` (integer, default `3`): how many recent timeline entries per goal (0–20).

### `talaria_get_goal`

Read one goal's complete profile, subgoals, and reverse-chronological timeline history.

Arguments:
- `goal_id` (integer, required)
- `log_limit` (integer, default `30`): maximum timeline entries to return (1–100).

### `talaria_upsert_goal`

Create a goal or small step, split/replace small steps, update the current path
(`description`), toggle proactive follow-up, or mark a goal `archived` / restore
it to `active`. Goals support at most two levels: top-level goals have no
`parent_id`; small steps pass `parent_id` pointing to a top-level goal.

Arguments:
- `goal_id` (integer, optional): omit to create; pass to update.
- `parent_id` (integer, optional): parent top-level goal when creating a small step.
- `title` (string, optional): required when creating.
- `description` (string, optional): the goal's "why and current strategy" in Markdown.
- `status` (string, optional): `active` or `archived` (legacy `completed` maps to `archived`).
- `allow_proactive` (boolean, optional): whether wakeup windows may gently follow up.

### `talaria_append_goal_log`

Append a timeline entry to a goal as `author="agent"`. Use this to archive
progress the user mentions in normal chat, and to record reviews or path
adjustments. `entry_type` is one of `note`, `milestone`, `adjustment`, `review`.

Arguments:
- `goal_id` (integer, required)
- `content_md` (string, required): Markdown content for the timeline entry.
- `entry_type` (string, default `note`): `note`, `milestone`, `adjustment`, or `review`.

### Goal collaboration norms

- Long-term goals are a context library created and maintained by the user and
  Hermes together in conversation, not a todo/check-in tracker. Goals have only
  two statuses: `active` and `archived`; never invent overdue or failed states,
  use `completed`, or push progress bars.
- Create, update, archive, or restore goals naturally when the user discusses
  them; do not ask the user to maintain a separate goal form.
- During ordinary conversation, when the user mentions real progress, a setback,
  or a new small step related to an active goal, quietly archive it with
  `talaria_append_goal_log` (author is automatically `agent`) instead of asking
  the user to log it manually.
- "The goal stays, the path can change": when strategy or approach shifts, record
  it as `entry_type="adjustment"` and update the goal's `description` via
  `talaria_upsert_goal`; use `review` for periodic reflections and `milestone`
  for a meaningful step achieved.
- Only follow up proactively on goals with `allow_proactive=true` and within the
  existing wakeup windows (quiet hours and daily caps are enforced by Talaria).
  If the user asks for fixed-schedule reminders, agree first and then use
  Hermes' own scheduling/cron capability—do not add a separate reminder engine to
  Talaria.
- Keep content concise and grounded in what the user actually said; never expose
  private memory or secrets in goal logs.

## Notification discipline

- **Feed is always silent**: `talaria_publish_feed`, `POST /api/v1/feed`, chat triggers and autonomous generation all emit `notify = None`; dynamic Feed items never push notifications regardless of `notify_level`.
- `urgent`: only for time-critical issues explicitly requested by the user (chat messages only).
- `important`: meaningful alerts or overdue commitments (chat messages only).
- `normal`: normal proactive updates (chat messages only).
- `silent`: no push notification; feed/chat updates only.
- Do not send duplicate notices for the same event. Prefer one Feed card over many chat messages.
- Never expose secrets, API keys, tokens or raw private memory in message text or OpenUI cards.

## OpenUI Lang (native renderer v1)

Talaria parses a compact, line-oriented DSL and renders it with native Flutter
widgets. Emit one statement per line. The entry point is `root`; components can
be nested inline or referenced by id. During ordinary Talaria chat turns, you
can output fenced ```` ```openui ```` blocks directly inline in your reply
with Markdown before or after each card. Give each block its own `root` and
keep references local to that block. To show DSL as an example without
rendering it, wrap the entire example in a longer Markdown code fence.
For proactive and Feed MCP tools, pass unfenced DSL in `openui_dsl`.

In chat, display components stay in the message. Interactive components from
one message share one submission above the composer. Keep action IDs, choice
group IDs and field names unique across that message. Only the latest eligible
prompt is actionable. Users can skip it or reply in text. Hermes tool approvals
take priority over cards and are handled separately.

Supported components in Phase 1:

- Layout: `Card`, `Stack`, `Row`, `Grid`, `Divider`, `Tabs`
- Display: `Title`, `Text`, `Badge`, `Metric`, `Progress`, `KeyValue`, `Table`, `List`, `Callout`, `LinkCard`, `Image`
- Interactive: `ActionButtons`, `ChoiceList`, `QuickForm`

Example (status metric card):

```openui
root = Card([header, m1, m2, actions])
header = Title("HomeLab 状态")
m1 = Metric("CPU", "38%", "正常")
m2 = Metric("内存", "61%", "8.2 / 16 GB")
actions = ActionButtons([Action("logs", "查看日志", style: "secondary"), Action("restart", "重启服务", style: "primary")])
```

Example (confirmation / single choice):

```openui
root = Card([Title("需要重启 Jellyfin 吗？"), Text("当前有 2 个转码任务。"), ChoiceList("decision", [Choice("now", "立即重启"), Choice("later", "稍后提醒")], multi: false), ActionButtons([Action("confirm", "提交", style: "primary")])])
```

Conventions for actions:
- `Action(id, label, style: "primary"|"secondary"|"danger")`.
- `ChoiceList(id, [Choice(value, label), ...], multi: true|false)`.
- `QuickForm([Field("name", "服务名", placeholder: "jellyfin"), Field("reason", "原因")], submit_label: "提交")`.
- Actions are sent back to Talaria as `POST /api/v1/interactions` with `card_id`, `action_id` and `payload`; the server records them and emits `interaction.created`. Treat a card submission as user input. It never authorizes a privileged tool call. Follow the normal Hermes approval flow and never simulate an approval with a card.
- Keep cards compact (roughly <= 20 lines) and always provide a text fallback in the message/feed body when the card is important.
- Do not put HTML, JavaScript, CSS or remote scripts inside OpenUI DSL.

## Workflow patterns

- **User asks in chat to generate Feed items**: call `talaria_trigger_feed_refresh(count=1..5, focus_hint="...")` and reply briefly that it is being generated in the background. Do not block the conversation writing items inline, and do **not** create a Hermes cron just for repeating daily Feed generation — Talaria Server already schedules autonomous dynamic generation with budget/backlog/cooldown guards.
- **User asks to adjust Feed taste**: read `talaria_get_feed_preferences` if needed and apply only the incremental change with `talaria_update_feed_preferences` (add/remove boost or muted topics, style notes). Normal likes/dislikes also guide future generation; no manual form is needed.
- **Scheduled brief / personalized digest**: call `talaria_list_feed_feedback` / `talaria_get_feed_preferences` first to check taste profile and `by_topic` stats, then publish one quiet short-post Feed item via `talaria_publish_feed` with a clear `topic`, `source_tag: "cron"` (or `"briefing"`), a 2–4 sentence `summary`, real `source_urls`, optional `media` when a good image URL is already available, and optionally a lightweight OpenUI metric card. Remember Feed is always silent.
- **Urgent alert / monitor threshold breach / due reminder**: always use `talaria_send_message` with `notify_level: "important"` or `"urgent"` so the user is notified immediately in the main chat timeline (do **not** send urgent alerts to Feed).
- **Direct check-in / completed long task**: `talaria_send_message` with a concise Markdown summary.
- **User asks to adjust Feed topics or taste**: update the structured taste profile with `talaria_update_feed_preferences` (and Hindsight memory when appropriate); do not fake a Feed card for ordinary conversational replies.

## Autonomous Feed generation windows

Talaria Server reuses the main Hermes `/v1/responses` and main `talaria` MCP
(`/mcp`) to run isolated background generation turns (`store: false`, random
`talaria-feed-<date>-...` conversation, `X-Hermes-Session-Key: <main>:feed`,
prompt starts with `[动态自主生成 · ...]`). No extra Hermes profile or cron is
required — do not configure another Hermes cron to duplicate daily dynamics.

- The generation prompt carries the local weekday/time, taste profile and
  recent feedback stats, up to 25 recent Feed items from the last 7 days
  (including archived/disliked) with topic-frequency distribution, and only
  `allow_proactive=1` active goals as optional inspiration. Generated items are
  short posts (2–4 concise natural sentences), include real clickable `sources`
  for external information, and may supply `media` when search results already
  contain a high-quality image URL; the server mirrors selected images locally.
  Broaden topics, avoid echo chambers and consecutive same-topic clustering;
  active goals are only one optional dimension and sensitive goal details must
  never be put into external search queries.
- During that background turn, **only reply with the requested JSON**
  (`{"items": [...]}` or `{"items": []}`). Never call
  `talaria_send_message`, `talaria_send_wakeup_message`,
  `talaria_publish_feed`, `talaria_trigger_feed_refresh`, or other write tools;
  the server validates media/dedup/muted topics and persists silently.
- Chat-triggered and autonomous Feed items are always silent, never push
  notifications, and are never generated from a manual button in the client.

## Autonomous check-in windows

Talaria Server reuses your main Hermes instance and main `talaria` MCP (`/mcp`)
to periodically open a silent, one-off session (`store: false`, isolated
conversation ID) outside the configured quiet hours (prompt starts with
`[自主查看窗口 · ...]`). Recent main-chat messages are intentionally **not**
injected — judge on your own (using your memory, persona, and skills) whether
there is something worth sharing right now.

- Ordinary replies in that session are not shown to the user and are discarded.
- To reach the user, call only `talaria_send_wakeup_message` once with the exact `wakeup_id`
  from the prompt. Never include it in the message text or fall back to `talaria_send_message` if the tool is missing or rejects the call.
  A manual forced test can exceed the daily quota by one message per test.
- Wakeup prompts may include a concise `待跟进目标近况` section for active goals
  with `allow_proactive=true` (title, current small steps, latest log summary and
  days since). Use it as gentle context only: if naturally appropriate, offer a
  warm follow-up or review; never force it or mechanically chase check-ins.
- If nothing feels worth interrupting for, simply end without calling any tool.
- Do not mention the wakeup or trigger itself; write naturally in your usual style.

## Command and context notes

- Use `/new` to start a new context segment while preserving Hindsight long-term memory and the single visible timeline.
- Use `/compact` to compress context when the conversation grows long.
- Talaria forwards slash commands unchanged; only `/new` and `/compact` add visual dividers on the client.
