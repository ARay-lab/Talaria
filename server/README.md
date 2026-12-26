# Talaria Server

Self-hosted companion server that sits between Talaria clients and Hermes Agent.
It owns the stable REST/SSE/WebSocket/MCP contracts, the SQLite WAL event log,
attachments, Feed, OpenUI interaction actions and slash-command pass-through.

## Requirements

- Python 3.11+ (verified locally on Python 3.12.10)
- A reachable Hermes Agent `api_server` (`API_SERVER_ENABLED=true`, default `http://127.0.0.1:8642`)
- Hermes `API_SERVER_KEY` (passed as `HERMES_API_KEY`)

## Run locally (Windows PowerShell)

```powershell
py -3 -m venv .venv
.\.venv\Scripts\python.exe -m pip install -e .\server[dev]
Copy-Item server\.env.example server\.env   # edit tokens and paths
$env:TALARIA_TOKEN = "your-long-token"
$env:HERMES_API_KEY = "hermes-api-key"
.\.venv\Scripts\python.exe -m uvicorn talaria_server.main:app --app-dir server\src --host 0.0.0.0 --port 8765
```

On Linux/HomeLab, load `server/.env.example` into a systemd unit's
`EnvironmentFile=` and run the same `uvicorn` command, or use the bundled Dockerfile.

## Verified Hermes api_server contract

Talaria uses the OpenAI-compatible Hermes API:

- `GET /health`
- `GET /v1/models`
- `POST /v1/responses` with `{"input": "...", "stream": true, "store": true, "conversation": "talaria-<segment>"}`
  - SSE text deltas: `response.output_text.delta`
  - Tool progress: `response.output_item.added/done` (`function_call`, `function_call_output`), `hermes.tool.progress`
  - Terminal events: `response.completed`, `response.failed`, `response.cancelled`
  - Keepalive comments (`: keepalive`) are skipped by the parser.
- Headers sent by Talaria:
  - `Authorization: Bearer <HERMES_API_KEY>`
  - `X-Hermes-Session-Key: <HERMES_SESSION_KEY>` (stable long-term memory scope)
  - `Idempotency-Key: <user message id>`
- `DELETE /v1/responses/{id}` best-effort stop.

### Full slash command pass-through

Hermes `api_server` does not expose an HTTP command registry/execute endpoint in
current upstream versions. Talaria therefore implements:

1. **Discovery**: merges baseline commands, optional `TALARIA_COMMANDS_FILE` manifest
   and `GET <HERMES_BASE_URL>/api/commands` when a bridge is available.
2. **Pass-through**: every `/xxx` string is sent unchanged. If
   `HERMES_COMMAND_BRIDGE_URL` is configured, Talaria POSTs
   `{"command": "/xxx args", "message_id": "..."}` to `/api/commands/exec`; otherwise
   it forwards the raw text to Hermes `/v1/responses`.
3. **Semantic dividers**:
   - `/new` creates a new context segment/conversation, inserts `── 新对话段落 ──` and keeps history in the single timeline.
   - `/compact` and `/compress` forward the command, then insert `── 上下文已压缩 ──`.

`hermes-skill/commands.example.json` shows the manifest format.

## MCP connection for Hermes

Streamable HTTP endpoint: `POST http://<server>:8765/mcp`

```yaml
# ~/.hermes/config.yaml
mcp_servers:
  talaria:
    url: "http://127.0.0.1:8765/mcp"
    headers:
      Authorization: "Bearer ${TALARIA_TOKEN}"
    timeout: 120
```

Tools:

- `talaria_send_message(text, notify_level="normal", openui_dsl=None)` → persists an assistant message, appends `chat.proactive` and WSS notification.
- `talaria_publish_feed(title, summary="", content_md="", openui_dsl=None, source_tag="agent", priority="normal", notify_level="normal")` → persists a Feed card and `feed.created` event.

All `/mcp` requests require `Authorization: Bearer <TALARIA_TOKEN>`.

## REST / SSE / WebSocket summary

All REST and WS endpoints require Bearer auth. WSS accepts `Authorization` header
(preferred) or `?token=` for environments that cannot set WS headers.

| Endpoint | Purpose |
| --- | --- |
| `GET /health` | Liveness (public, no secrets) |
| `GET /api/v1/events?since=` | Event log catch-up |
| `WS /api/v1/ws?since=` | Replay + live event envelopes; client ping `{"type":"ping"}` → `{"type":"pong"}` |
| `GET/POST /api/v1/messages` | Chat history / SSE chat turn (`message.user`, `message.delta`, `tool.progress`, `message.completed`, `message.failed`) |
| `POST /api/v1/messages/stop` | Stop active turns (idempotent) |
| `GET /api/v1/commands`, `POST /api/v1/commands/exec` | Dynamic commands / lossless pass-through |
| `POST /api/v1/interactions` | OpenUI card action / form submission |
| `POST /api/v1/attachments`, `GET /api/v1/attachments/{id}` | Upload / authenticated download (default 25 MB limit) |
| `POST /api/v1/share` | Share to `chat` (background Hermes turn), `feed` or `space` |
| `GET/POST /api/v1/feed`, `PATCH /api/v1/feed/{id}`, `POST /api/v1/feed/{id}/read` | Feed stream and read/star/archive state |
| `GET/PATCH /api/v1/profile` | Assistant name/avatar, theme and server health |

Event envelope:

```json
{"event_id": 12, "type": "chat.proactive", "notify": {"level": "important", "title": "...", "body": "..."}, "payload": {}}
```

## Tests

```powershell
.\.venv\Scripts\python.exe -m pytest server\tests -q
```

The suite uses an in-process fake Hermes SSE source; it does not require a live
Hermes instance or Android device.

## Security notes

- `TALARIA_TOKEN` is the only client credential; use a long random value and HTTPS/WSS or Tailscale outside trusted LAN.
- Hermes `API_SERVER_KEY` stays server-side only and is never returned to the mobile client.
- Attachments are served only through authenticated endpoints.
- The default dev token (`talaria-dev-token`) is for local smoke tests only.
