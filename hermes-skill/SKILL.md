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

Use when Hermes has something the user should see in the single main chat
timeline right now (a reminder, completed background task, proactive check-in).

Arguments:
- `text` (string, required): Markdown message.
- `notify_level` (string, default `normal`): `silent`, `normal`, `important`, or `urgent`.
- `openui_dsl` (string, optional): an OpenUI Lang card rendered natively by Talaria.

### `talaria_publish_feed`

Use for scheduled briefings, monitor changes, digests, or discoveries that belong
in the Feed timeline rather than interrupting the main conversation.

Arguments:
- `title` (string, required)
- `summary` (string, default `""`): short preview shown in notifications.
- `content_md` (string, default `""`): full Markdown body.
- `openui_dsl` (string, optional): rich structured card.
- `source_tag` (string, default `agent`): e.g. `cron`, `monitor`, `memory`, `briefing`.
- `priority` (string, default `normal`): `low`, `normal`, `important`.
- `notify_level` (string, default `normal`): `silent`, `normal`, `important`, `urgent`.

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

- **Cron morning brief**: publish one Feed item with `source_tag: "cron"`, `priority: "important"`, `notify_level: "normal"`, Markdown body, and optionally a metric/metrics card.
- **Monitor threshold breach**: publish Feed with `source_tag: "monitor"`, `priority: "important"`, `notify_level: "important"` or `urgent` for critical.
- **Direct check-in / completed long task**: `talaria_send_message` with a concise Markdown summary.
- **User asks to change reminders/monitoring**: use the main conversation or adjust the cron job; do not fake a Feed card for ordinary conversational replies.

## Command and context notes

- Use `/new` to start a new context segment while preserving Hindsight long-term memory and the single visible timeline.
- Use `/compact` to compress context when the conversation grows long.
- Talaria forwards slash commands unchanged; only `/new` and `/compact` add visual dividers on the client.
