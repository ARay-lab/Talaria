# Talaria and Hermes

Talaria Server automatically injects versioned channel rules (via HTTP
`instructions` on HTTP/wakeup/Feed turns and per-turn framing on ACP turns), so
manual `SKILL.md` installation is no longer required. Review and remove any old
local `~/.hermes/skills/talaria/` skill to avoid rule conflicts.

- **Zero-config ACP mode (`TALARIA_HERMES_TRANSPORT=acp` or `auto` on host `systemd`)**:
  Main chat, all 11 Talaria MCP tools (dynamically mounted and probe-verified),
  interactive approvals, and native Hermes slash commands (`/model`, `/compact`,
  `/undo`, etc.) work out of the box with **no edits to `~/.hermes/config.yaml`
  or `~/.hermes/skills/`**.
- **HTTP mode or external Hermes `cron` push**: Chat, inline OpenUI, JSON wakeups
  and automatic Feed generation still work without MCP; register the static MCP
  server once below only if HTTP sessions or standalone Hermes cron jobs need to
  call `talaria_*` tools directly.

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

## 2. Optional static MCP registration (HTTP mode / external Hermes cron)

In ACP mode, Talaria dynamically mounts `/mcp` per session without editing
`~/.hermes/config.yaml`. Register static MCP once only for external Hermes cron
delivery or HTTP sessions that need direct Talaria tool calls. Remove any old
`tools.include` allowlist so all 11 tools remain available.

See `config.example.yaml` and merge into `~/.hermes/config.yaml` (prefer a
separate `TALARIA_MCP_TOKEN` to isolate `/mcp` from client management APIs):

```yaml
mcp_servers:
  talaria:
    url: "http://127.0.0.1:8765/mcp"
    headers:
      Authorization: "Bearer ${TALARIA_MCP_TOKEN}" # or ${TALARIA_TOKEN} if TALARIA_MCP_TOKEN is unset
    timeout: 120
```

Reload with `/reload mcp` or restart the gateway. Check
`GET /api/v1/profile` under `server.diagnostics` for model validation, capabilities,
ACP dynamic MCP status, legacy skill warnings and authenticated MCP activity.

## 3. Optional command bridge / manifest (HTTP segments only)

ACP segments forward allowlisted Hermes slash commands (`/model`, `/compact`,
`/skills`, `/tools`, `/context`, `/usage`, `/version`, `/title`, `/undo`)
natively without a bridge. For HTTP segments, current Hermes `api_server` does
not expose an HTTP command registry endpoint. To provide richer command metadata
and native command execution on HTTP segments:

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
