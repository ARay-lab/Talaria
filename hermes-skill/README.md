# Talaria Hermes Skill

Install this skill into your Hermes Agent so it knows when and how to call the
Talaria MCP tools.

## Install

Copy this directory into your Hermes skills directory (for example
`~/.hermes/skills/talaria/`) or install it through your normal Hermes skill
workflow. The skill is named `talaria` and pairs with the MCP server named
`talaria` in `~/.hermes/config.yaml`.

## 1. Enable Hermes api_server

In `~/.hermes/.env`:

```dotenv
API_SERVER_ENABLED=true
API_SERVER_KEY=replace-with-a-long-random-hermes-key
API_SERVER_PORT=8642
API_SERVER_HOST=127.0.0.1
```

Start/restart the gateway (`hermes gateway`) and verify:

```bash
curl http://127.0.0.1:8642/health
```

## 2. Register the Talaria MCP server

See `config.example.yaml` and merge into `~/.hermes/config.yaml`:

```yaml
mcp_servers:
  talaria:
    url: "http://127.0.0.1:8765/mcp"
    headers:
      Authorization: "Bearer ${TALARIA_TOKEN}"
    timeout: 120
```

Hermes exposes these tools to the agent as:

- `mcp__talaria__talaria_send_message`
- `mcp__talaria__talaria_send_wakeup_message`
- `mcp__talaria__talaria_publish_feed`
- `mcp__talaria__talaria_list_feed_feedback`

Autonomous check-ins reuse this same main Hermes instance and `/mcp` endpoint
with zero extra setup — just ensure Hermes has loaded the `talaria` MCP server
(including `talaria_send_wakeup_message`).

Reload MCP after config changes with `/reload mcp` in Hermes (or restart the gateway).
If you previously copied `tools.include` from an older `config.example.yaml`, make
sure `talaria_send_wakeup_message` and `talaria_list_feed_feedback` are listed in
`tools.include` and run `/reload mcp`.

## 3. Optional command bridge / manifest

Current Hermes `api_server` does not expose an HTTP command registry endpoint.
Talaria still forwards every slash command unchanged. To provide richer command
metadata and native command execution:

- Set `TALARIA_COMMANDS_FILE` on Talaria Server to a JSON manifest exported from
  your Hermes version. See `commands.example.json`.
- Optionally expose a small HTTP bridge at `HERMES_COMMAND_BRIDGE_URL` with:
  - `GET /api/commands` → `{"commands": [{"name": "status", "description": "...", "args": "..."}]}`
  - `POST /api/commands/exec` with `{"command": "/status", "message_id": "..."}` →
    `{"reply": "markdown result", "message": {"content_md": "..."}}`

Without a bridge, `/new` rotates the Talaria context segment locally (new
Hermes conversation id), `/compact` forwards `/compact` to Hermes and inserts the
compressed divider, and every other `/xxx` is sent verbatim through
`/v1/responses`.

## 4. Optional cron delivery bridge

If you keep existing Hermes `cron` jobs and want their output delivered to Talaria
without rewriting their prompts, configure those jobs to call
`mcp__talaria__talaria_publish_feed` (preferred), or add a thin Gateway plugin
adapter that POSTs cron results to:

- `POST http://<talaria-server>:8765/api/v1/feed`
  with header `Authorization: Bearer <TALARIA_TOKEN>` and JSON body
  `{"title": "...", "summary": "...", "content_md": "...", "source_tag": "cron", "priority": "important"}`.

## Verification

1. Start Talaria Server with `TALARIA_TOKEN` and `HERMES_API_KEY`.
2. In Hermes, ask the agent to use `talaria_publish_feed` to publish a test briefing.
3. Check `GET /api/v1/feed` with the same bearer token; the card should appear and a `feed.created` event should be emitted.
4. Ask Hermes to call `talaria_send_message`; the message should appear in the main chat and trigger an event with `notify.level`.
