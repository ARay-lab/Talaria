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
- `text` (string, required): Markdown message.
- `notify_level` (string, default `normal`): `silent`, `normal`, `important`, or `urgent`.
- `openui_dsl` (string, optional): an OpenUI Lang card rendered natively by Talaria.

### `talaria_send_wakeup_message`

Use **only** during autonomous check-in windows (prompt starts with
`[自主查看窗口 · ...]`), via the same main `talaria` MCP server (`/mcp`).

Arguments:
- `text` (string, required): Markdown message.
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
- `summary` (string, default `""`): concise 2–4 line summary shown on the Feed list card.
- `content_md` (string, default `""`): full Markdown article shown on the Feed detail page.
- `openui_dsl` (string, optional): lightweight structured card.
- `source_tag` (string, default `agent`): e.g. `cron`, `briefing`, `digest`, `memory`.
- `priority` (string, default `normal`): `low`, `normal`, `important`.
- `topic` (string, optional): stable topic/category label for the item, e.g. `health`, `ai`, `finance`. Use consistent topic names so per-topic feedback stats stay meaningful.
- `notify_level` (string, default `silent`): defaults to `silent` (no push notification, unread badge only). Leave as `silent` for normal Feed items.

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

## Notification discipline

- `urgent`: only for time-critical issues explicitly requested by the user.
- `important`: meaningful alerts or overdue commitments.
- `normal`: normal proactive updates.
- `silent`: no push notification; feed/chat updates only.
- Do not send duplicate notices for the same event. Prefer one Feed card over many chat messages.
- Never expose secrets, API keys, tokens or raw private memory in message text or OpenUI cards.

## OpenUI Lang (native renderer v1)

Talaria parses a compact, line-oriented DSL and renders it with native Flutter
widgets. Emit one statement per line. The entry point is `root`; components can
be nested inline or referenced by id.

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
- Actions are sent back to Talaria as `POST /api/v1/interactions` with `card_id`, `action_id` and `payload`; the server records them and emits `interaction.created`. Do not assume the action already has side effects — run any privileged work yourself after reading the interaction event/tool result.
- Keep cards compact (roughly <= 20 lines) and always provide a text fallback in the message/feed body when the card is important.
- Do not put HTML, JavaScript, CSS or remote scripts inside OpenUI DSL.

## Workflow patterns

- **Cron morning brief / personalized digest**: call `talaria_list_feed_feedback` first to check recent likes/dislikes and `by_topic` stats, then publish one quiet Feed item via `talaria_publish_feed` with a clear `topic`, `source_tag: "cron"` (or `"briefing"`), `notify_level: "silent"`, a crisp `summary`, full `content_md`, and optionally a lightweight OpenUI metric card.
- **Urgent alert / monitor threshold breach / due reminder**: always use `talaria_send_message` with `notify_level: "important"` or `"urgent"` so the user is notified immediately in the main chat timeline (do **not** send urgent alerts to Feed).
- **Direct check-in / completed long task**: `talaria_send_message` with a concise Markdown summary.
- **User asks to adjust Feed topics or taste**: update the user's preferences / Hindsight memory or cron prompt in the main conversation; do not fake a Feed card for ordinary conversational replies.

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
- If nothing feels worth interrupting for, simply end without calling any tool.
- Do not mention the wakeup or trigger itself; write naturally in your usual style.

## Command and context notes

- Use `/new` to start a new context segment while preserving Hindsight long-term memory and the single visible timeline.
- Use `/compact` to compress context when the conversation grows long.
- Talaria forwards slash commands unchanged; only `/new` and `/compact` add visual dividers on the client.
