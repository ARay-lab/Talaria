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
- `GET /v1/capabilities` (auto-probed: when `run_approval_response` and `run_events_sse` are advertised, regular chat turns upgrade automatically to interactive runs)
- `POST /v1/runs`, `GET /v1/runs/{run_id}`, `GET /v1/runs/{run_id}/events`, `POST /v1/runs/{run_id}/approval`, `POST /v1/runs/{run_id}/stop`
  - Streams live text deltas, tool progress, and `approval.request` / `approval.resolved` events for dangerous tools (`allow_once`, `allow_session`, `deny`).
- `POST /v1/responses` with `{"input": "...", "stream": true, "store": true, "conversation": "talaria-<segment>"}` (fallback for regular chat when interactive runs are unavailable, and used with `store: false` for isolated wakeup and autonomous Feed generation sessions)
  - SSE text deltas: `response.output_text.delta`
  - Tool progress: `response.output_item.added/done` (`function_call`, `function_call_output`), `hermes.tool.progress`
  - Terminal events: `response.completed`, `response.failed`, `response.cancelled`
  - Keepalive comments (`: keepalive`) are skipped by the parser.
- Headers sent by Talaria:
  - `Authorization: Bearer <HERMES_API_KEY>`
  - `X-Hermes-Session-Key` keeps the configured binding on the existing segment. Each `/new` persists an independent binding.
  - `Idempotency-Key` uses `talaria-<segment_external_id>-<message_id>` so fresh databases or separate Talaria instances do not collide in Hermes's global admission ledger.

### Turn lifecycle

Run one Uvicorn worker per SQLite database. The server owns a FIFO of accepted turns.
Disconnecting a mobile SSE observer leaves the upstream request running. Explicit
stop closes that turn's upstream stream. Already executed tools cannot be undone.
Never use DELETE on stored responses to stop generation. In a restart, Talaria
checks stored response IDs and marks unconfirmed turns failed without resending them.

Back up SQLite (including WAL via SQLite backup) and attachments before upgrading.
Upgrade the server first. Tables are added on startup. Keep the existing data directory.
Wait for the queue to drain before rollback. Native clients detect `turn_protocol: 1`
in the history response and retain legacy chat support on older servers.

Images (PNG, JPEG, WebP or GIF) are passed as inline `input_image` parts. Common text files
(UTF-8 or GB18030, e.g. `.txt`, `.md`, `.csv`, `.json`, `.yaml`, `.log`) inline up to 64 KiB
with their path when their encoding is unambiguous (explicit `charset`, UTF-8 BOM, or unique
strict decode); ambiguous text files and all other formats (such as `.xlsx`, `.pdf`, or larger
files) are passed to Hermes as file metadata + accessible path (configurable via
`TALARIA_HOST_ATTACHMENTS_DIR`) so Hermes decides how to read them. When running Talaria Server in Docker alongside a host-installed Hermes, bind-mount a dedicated
host directory (outside `0700` home directories) to `/data`, grant traversal on the data dir
and read access on `attachments/` only to the Hermes user (via a dedicated shared group with
`2750` `setgid` or POSIX ACLs, never world-readable), and set `TALARIA_HOST_ATTACHMENTS_DIR`
to that host attachments directory. Talaria Server writes `talaria.db` as `0600` and uploaded
attachments as `0640`. When upgrading an existing Docker `talaria-data` named-volume
deployment, use `server/scripts/migrate_docker_data.sh` so source validation, non-empty target
protection, `0700`/`0600` backups, staged copy + SHA-256/SQLite integrity checks, least-privilege
permissions, and rollback safety are enforced before switching mounts. Default upload and per-turn limit is 5 MB (`TALARIA_MAX_ATTACHMENT_BYTES`). The selected model must support vision for images.

### Inline OpenUI cards & `MEDIA:` extraction

- **Inline OpenUI in chat** (`openui.py`): Regular assistant replies may embed fenced ```` ```openui ```` blocks mixed with Markdown. Talaria Server extracts and validates them into structured `content_blocks` / `openui_dsl`, separating display blocks from interactive prompts docked above the composer.
- **Inline `MEDIA:` extraction** (`media_extract.py`): Assistant and proactive messages may include `MEDIA:<local_path>` or `MEDIA:<https://...>` markers. Talaria verifies local paths against `TALARIA_ATTACHMENTS_DIR`, `TALARIA_HOST_ATTACHMENTS_DIR`, and explicit `TALARIA_MEDIA_ROOTS`, or SSRF/size-checked remote URLs (`TALARIA_MEDIA_FETCH_ENABLED`, `TALARIA_MEDIA_FETCH_TIMEOUT_SECONDS`), mirrors them as native attachments, and strips the markers from stored Markdown.

### Autonomous Feed generation

Talaria Server includes an autonomous Feed scheduler (`feed_autonomy.py`, disable with `TALARIA_FEED_AUTONOMY_SCHEDULER_ENABLED=false`) plus chat-triggered refreshes (`talaria_trigger_feed_refresh`). Background runs execute isolated `store: false` Hermes sessions (`<HERMES_SESSION_KEY>:feed`), enforce cooldown/unread-backlog/daily-cap/active-chat guards, deduplicate candidates, localize cover images from `media` or `source_urls`, and persist silently (Feed never emits push notifications).

### Slash commands

Without a bridge, `/new`, `/status` and `/help` run locally. Other commands return an
explicit error without calling the model. Send one command per request.
With `HERMES_COMMAND_BRIDGE_URL` configured, the server reads `GET /api/commands`
from that bridge and merges the optional `TALARIA_COMMANDS_FILE` manifest and baseline
suggestions. `POST /api/commands/exec` receives `command`, `message_id`, `session_key`
and `conversation`. Return `{"reply":"...", "success":true}`. Only an explicit
successful `/compact` or `/compress` inserts a compression divider. Limit commands
to 15 seconds and check the upstream outcome before manually retrying a timeout.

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

Tools (11 total):

- `talaria_send_message(text, notify_level="normal", openui_dsl=None)` → persists an assistant message, appends `chat.proactive` and WSS notification (use for urgent alerts, monitor threshold breaches, due reminders and long-task reports).
- `talaria_send_wakeup_message(text, wakeup_id, notify_level="normal", openui_dsl=None)` → sends a single check-in message for the active autonomous wakeup window identified by `wakeup_id` (enforces active-chat avoidance, daily quota and `wakeup_id` validation).
- `talaria_publish_feed(title, summary="", content_md="", openui_dsl=None, attachment_ids=None, media=None, source_tag="agent", priority="normal", topic=None, notify_level="silent", source_urls=None)` → persists a quiet short-post Feed card and `feed.created` event (always silent; localizes `media` or auto-discovers covers from `source_urls`).
- `talaria_list_feed_feedback(limit=20, feedback=None)` → returns recent `like` / `dislike` feedback with per-topic `by_topic` aggregates.
- `talaria_get_feed_preferences()` → reads the structured Feed taste profile (`revision`, `boost_topics`, `muted_topics`, `style_notes`, plus `by_topic`).
- `talaria_update_feed_preferences(add_boost=None, remove_boost=None, add_muted=None, remove_muted=None, style_notes=None)` → incrementally updates the Feed taste profile.
- `talaria_trigger_feed_refresh(count=1, focus_hint="", request_key=None)` → asynchronously schedules 1–5 silent Feed items when explicitly requested in chat.
- `talaria_list_goals(status="active", include_subgoals=True, recent_logs_per_goal=3)` → lists long-term goals (`active` / `archived`), subgoals, recent logs, and `days_since_activity`.
- `talaria_get_goal(goal_id, log_limit=30)` → reads one goal's full profile, subgoals, and timeline history.
- `talaria_upsert_goal(goal_id=None, parent_id=None, title=None, description=None, status=None, allow_proactive=None)` → creates or updates a top-level goal or small step (max two levels).
- `talaria_append_goal_log(goal_id, content_md, entry_type="note")` → appends an agent-authored timeline entry (`note`, `milestone`, `adjustment`, or `review`).

All `/mcp` requests require `Authorization: Bearer <TALARIA_TOKEN>`.

## Autonomous wakeups

Wakeups use the Hermes HTTP API (`instructions` + `store: false`) and require no MCP configuration. The model returns JSON with `action` set to `send` or `silent`, and invalid responses are logged as `woken_error`. The legacy `talaria_send_wakeup_message` tool remains backwards-compatible and shares the same single-message lock and quota checks.

Each wakeup runs in an isolated one-off Hermes conversation (`talaria-wakeup-...`,
`store: false`) with a dedicated `X-Hermes-Session-Key` (`<HERMES_SESSION_KEY>:wakeup`)
so it does not pollute the main chat history while still retaining Hermes's
Hindsight memory, SOUL persona, and skills/tools. The server validates
`wakeup_id`, enforces daily message quotas, cancels sends if active chat
resumes, and rechecks settings inside the reservation transaction before launch.
Set `TALARIA_WAKEUP_SCHEDULER_ENABLED=false` to disable just the background timer.

Manual callers should keep the same `client_request_id` on retries. SQLite
retains a small receipt for each admitted manual request beyond the 50 recent
logs so an interrupted response cannot cause a second send.

## REST / SSE / WebSocket summary

All REST and WS endpoints require Bearer auth. WSS accepts `Authorization` header
(preferred) or `?token=` for environments that cannot set WS headers.

| Endpoint | Purpose |
| --- | --- |
| `GET /health` | Liveness (public, no secrets) |
| `GET /api/v1/events?since=` | Event log catch-up |
| `WS /api/v1/ws?since=` | Replay + live event envelopes; client ping `{"type":"ping"}` → `{"type":"pong"}` |
| `GET/POST /api/v1/messages`, `GET /api/v1/messages/{id}` | Chat history (including pending turns & approvals) / SSE chat turn |
| `POST /api/v1/turns` | Accept a turn with optional stable `client_request_id`. A retry must reuse the same payload and ID. |
| `POST /api/v1/turns/reorder`, `POST /api/v1/turns/{id}/send-now` | Reorder queued turns or promote one to run immediately |
| `GET /api/v1/turns/{id}`, `GET /api/v1/turns/{id}/stream?since={seq}` | Inspect a turn or subscribe to SSE with snapshot fallback |
| `POST /api/v1/turns/{id}/approval` | Submit a Hermes dangerous-tool approval decision (`allow_once`, `allow_session`, `deny`) |
| `POST /api/v1/messages/stop?turn_id={id}` | Cancel one running or queued turn. Omitting the ID is allowed only for a single turn. |
| `GET /api/v1/spaces/inbox` | Shared inbox entries and attachment metadata |
| `GET /api/v1/commands`, `POST /api/v1/commands/exec` | Dynamic commands / local commands & optional bridge |
| `POST /api/v1/interactions` | OpenUI card action / form submission |
| `POST /api/v1/attachments`, `GET /api/v1/attachments/{id}` | Upload / authenticated download (default 5 MB limit) |
| `POST /api/v1/share` | Share to `chat` (background Hermes turn) or `space` (Spaces inbox) |
| `GET/POST /api/v1/feed`, `PATCH /api/v1/feed/{id}`, `POST /api/v1/feed/{id}/feedback`, `POST /api/v1/feed/{id}/read`, `POST /api/v1/feed/read-batch`, `POST /api/v1/feed/read-all`, `GET /api/v1/feed/feedback/by-topic` | Silent Feed stream, preference feedback (`like`/`dislike`), read state & per-topic stats |
| `GET/PATCH /api/v1/feed/autonomy`, `DELETE /api/v1/feed/preferences` | Autonomous Feed generation settings, recent runs & taste profile reset |
| `GET/POST /api/v1/goals`, `GET/PATCH/DELETE /api/v1/goals/{id}`, `POST /api/v1/goals/{id}/logs`, `PATCH/DELETE /api/v1/goals/{id}/logs/{log_id}` | Two-level long-term goals (`active`/`archived`) and chronological progress logs |
| `GET/PATCH /api/v1/settings/wakeup`, `POST /api/v1/settings/wakeup/trigger` | Autonomous wakeup settings, recent logs & manual/dry-run trigger |
| `GET/PATCH /api/v1/profile`, `POST /api/v1/profile/avatar` | Assistant name/avatar, theme, unread count, Hermes health & integration diagnostics (`server.diagnostics`) |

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
