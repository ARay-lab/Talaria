# Talaria and Hermes

Talaria Server sends versioned channel rules through top-level HTTP
`instructions` on every chat, wakeup and Feed generation request. Skip manual
`SKILL.md` installation. Review any old local `talaria` skill for conflicts.
Chat, inline OpenUI, JSON wakeups and automatic Feed generation work without MCP.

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

## 2. Optional MCP tools

Register MCP once for external cron delivery or HTTP sessions that need direct
Talaria tool calls (including older installations). Instructions alone grant no tools.
Remove any old `tools.include` allowlist so newly registered tools are available.

See `config.example.yaml` and merge into `~/.hermes/config.yaml`:

```yaml
mcp_servers:
  talaria:
    url: "http://127.0.0.1:8765/mcp"
    headers:
      Authorization: "Bearer ${TALARIA_TOKEN}"
    timeout: 120
```

Reload with `/reload mcp` or restart the gateway. Check
`GET /api/v1/profile` under `server.diagnostics` for model validation, capabilities,
legacy skill warnings and authenticated MCP activity. Activity is process-local
and does not confirm that a specific tool was discovered.

## 3. Optional command bridge / manifest

Current Hermes `api_server` does not expose an HTTP command registry endpoint.
To provide richer command
metadata and native command execution:

- Set `TALARIA_COMMANDS_FILE` on Talaria Server to a JSON manifest exported from
  your Hermes version. See `commands.example.json`.
- Optionally expose a small HTTP bridge at `HERMES_COMMAND_BRIDGE_URL` with:
  - `GET /api/commands` → `{"commands": [{"name": "status", "description": "...", "args": "..."}]}`
  - `POST /api/commands/exec` with `{"command": "/status", "message_id": "..."}` →
    `{"reply": "markdown result", "message": {"content_md": "..."}}`

Without a bridge, Talaria handles `/new`, `/status` and `/help` locally.
Other commands require the bridge.

## 4. Optional cron delivery bridge

If you keep existing Hermes `cron` jobs and want their output delivered to Talaria
without rewriting their prompts, configure those jobs to call
`mcp__talaria__talaria_publish_feed` (preferred), or add a thin Gateway plugin
adapter that POSTs cron results to:

- `POST http://<talaria-server>:8765/api/v1/feed`
  with header `Authorization: Bearer <TALARIA_TOKEN>` and JSON body
  `{"title": "...", "summary": "...", "content_md": "...", "source_tag": "cron", "priority": "important"}`.

## Verification with MCP enabled

1. Start Talaria Server with `TALARIA_TOKEN` and `HERMES_API_KEY`.
2. In Hermes, ask the agent to use `talaria_publish_feed` to publish a test briefing.
3. Check `GET /api/v1/feed` with the same bearer token; the card should appear and a `feed.created` event should be emitted.
4. Ask Hermes to call `talaria_send_message`; the message should appear in the main chat and trigger an event with `notify.level`.
