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

On Linux, follow the systemd guide below or use the bundled Dockerfile.

## Host systemd deployment and Docker migration

Use [the single-worker unit](deploy/talaria.service.example) with the Gateway's
Unix account, HOME, Hermes profile and runtime directory. Adapt the example
account `hermes`, paths and group before installation. For a system unit, set
`XDG_RUNTIME_DIR` to the Gateway user's actual runtime directory if needed and
ensure the Gateway is running at boot. Keep the HTTP API enabled for background
jobs. Use a trusted reverse proxy for remote access and suppress sensitive
headers and query strings in logs. Prefer Bearer headers over WS query tokens.

1. Install Python 3.11+ and SQLite CLI. From the checkout, create
   `/opt/talaria/.venv` with `python3 -m venv /opt/talaria/.venv` and run
   `/opt/talaria/.venv/bin/python -m pip install ./server`. Copy
   `server/.env.example` to `/etc/talaria/server.env` (root-owned, mode 0600).
   Transfer existing credentials, session key, model and scheduling settings.
   Set both `TALARIA_HOST` and `TALARIA_PORT`. Use a reachable host
   `HERMES_BASE_URL` instead of Docker DNS. Keep transport `http` and temporarily
   set `TALARIA_WAKEUP_SCHEDULER_ENABLED=false` and
   `TALARIA_FEED_AUTONOMY_SCHEDULER_ENABLED=false` until verification. Remove obsolete Docker path
   mappings, including `TALARIA_HOST_ATTACHMENTS_DIR` when paths match.
2. Drain the turn queue, pause clients and stop any Compose supervisor. Check
   the container name, mounts, restart policy and auto-remove flag first.
   For an auto-remove container, preserve its external data volume and launch
   configuration before stopping. For a retained container named `talaria`,
   run the following as root. Use a **fresh** backup and empty host destination.
   The example assumes the Docker defaults and a dedicated, unused host
   `/data`. SQLite stores absolute attachment paths. Keep the original paths
   visible to the service and Gateway, using a host bind mount if necessary.
   Never overwrite an existing host directory.

   ```sh
   set -eu
   umask 077
   test ! -e /data
   docker update --restart=no talaria
   docker stop talaria
   backup=$(mktemp -d /var/backups/talaria.XXXXXXXX)
   docker cp talaria:/data/. "$backup/"
   test -s "$backup/talaria.db" && test -d "$backup/attachments" || exit 1
   mkdir /data
   cp -a "$backup/." /data/
   chown -R hermes:hermes /data
   chmod 700 /data /data/attachments
   chmod 600 /data/talaria.db
   sudo -u hermes test -w /data
   sudo -u hermes test -w /data/talaria.db
   sudo -u hermes test -w /data/attachments
   sudo -u hermes sqlite3 /data/talaria.db 'PRAGMA integrity_check; SELECT count(*) FROM messages; SELECT path FROM attachments LIMIT 5;'
   ```

   Keep the stopped container, original volume and entire backup (including
   any WAL/SHM files). Require `ok`, compare message counts with the source,
   verify sampled paths with `sudo -u hermes test -r <path>`, and compare
   attachment contents with `diff -qr "$backup/attachments" /data/attachments`.
   Include any separately mounted directories in the backup and checks.
3. Install the edited unit as `/etc/systemd/system/talaria.service`, run
   `systemctl daemon-reload`, then `systemctl start talaria`. Check
   `systemctl status talaria` and `curl -fsS http://127.0.0.1:8765/health`
   (adjust port). With an authenticated client check profile, old messages
   and downloads of several old attachments. Confirm only one instance owns
   the queue. Restore the scheduler settings, restart and enable the unit,
   then reopen traffic.
4. To roll back before reopening traffic, run `systemctl disable --now talaria`
   and confirm it stopped before restarting the retained container and restoring
   its prior restart policy. If the host has accepted writes, drain and stop it,
   back up the complete host data and verify schema compatibility with the old
   image first. Mount a verified copy of the latest data at the same container
   paths to preserve new history. Starting the untouched old volume alone would
   omit those writes. Never run both schedulers together.

## Native ACP runtime (zero-config Hermes integration)

`TALARIA_HERMES_TRANSPORT=http` remains the default for backwards compatibility.
Existing segments without a binding stay pinned to `http`; only `/new` selects
a backend for the new segment (`acp` pins ACP, `auto` selects ACP when
`hermes-acp` is discovered and falls back to `http` otherwise). Switching back
to HTTP only requires setting `http`, restarting and issuing `/new` — existing
bindings and upstream history remain intact. Wakeups and autonomous Feed
generation always use the HTTP API with `store=false` so they never create
persistent Gateway ACP sessions.

ACP segments support the full main-chat experience without editing
`~/.hermes/config.yaml` or installing a local `talaria` Skill:

- **Streaming chat & attachments**: Streams `delta`, `reasoning`, and tool
  progress updates while isolating `session/load` history replay; injects
  compact versioned channel rules per turn; passes validated images natively as
  ACP `ImageContent` blocks (magic-byte, 10-attachment, and 16 MiB frame checks)
  and safe/path-referenced text or binary attachments.
- **Verified dynamic MCP mount**: Attaches `TALARIA_MCP_INTERNAL_URL` on
  `session/new` / `session/load` with a per-attach `X-Talaria-Probe` header and
  verifies that `/mcp` actually served `tools/list` containing
  `talaria_send_message`, surfacing silent discovery failures as
  `mcp_degraded: true`. Use `POST /api/v1/acp/probe` (or `?rebind=true` when
  idle) and inspect `GET /api/v1/profile` under `server.diagnostics.acp`.
- **Interactive approvals & clarifications**: Maps ACP `session/request_permission`
  for dangerous commands, edit diffs (no `allow_session`), and `clarify` prompts
  (resolved via REST or `/answer <card> <option>` without client changes),
  rejecting stale or disconnected cards with `409`.
- **Native slash commands**: Handles `/new`, `/status`, `/help`, and `/answer`
  locally (without sending `/new` into the old ACP session), forwards allowlisted
  commands advertised by Hermes (`/model`, `/compact`→`/compress`, `/skills`,
  `/tools`, `/context`, `/usage`, `/version`, `/title`, `/undo`) directly over
  ACP without an external bridge, disables `/retry`, and rejects unknown `/xxx`
  commands before hitting the model.
- **Conservative failure recovery**: Because `hermes-acp` cannot confirm an
  in-flight turn across subprocess crashes or server restarts, unconfirmed turns
  persist as `outcome="outcome_unknown"` and never auto-resend, silently fall
  back to HTTP, or consume proactive/goal injection markers.

Configuration knobs:

- `HERMES_ACP_COMMAND` accepts an absolute executable or argv such as
  `hermes acp` (no shell, no secrets). Otherwise discovery checks `PATH` and
  common user install locations. `TALARIA_ACP_CWD` defaults to the user's home.
- For ACP chat, `HERMES_TIMEOUT_SECONDS` (default 120) measures inactivity.
  Progress resets the timer and pending approvals or clarifications pause it.
  `TALARIA_ACP_MAX_TURN_SECONDS` (default 1800, <=0 disables) caps total prompt
  time including user input waits. Native commands retain their own timeouts.
- `TALARIA_MCP_INTERNAL_URL` defaults to `http://127.0.0.1:<TALARIA_PORT>/mcp`.
  Ensure the listener accepts loopback. Override only for a trusted endpoint
  that preserves custom headers.
- `TALARIA_MCP_TOKEN` (recommended): Set a distinct random token to isolate
  `/mcp` from client management APIs (`TALARIA_TOKEN`). When set, `/mcp`
  accepts only `TALARIA_MCP_TOKEN` (including any static cron MCP callers), and
  `TALARIA_TOKEN` is never passed to `hermes-acp`. Check `server.diagnostics`
  for legacy local `talaria` Skill warnings.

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

- **ACP segments**: `/new`, `/status`, `/help`, and `/answer` run locally, while
  allowlisted commands advertised by Hermes (`/model`, `/compact`→`/compress`,
  `/skills`, `/tools`, `/context`, `/usage`, `/version`, `/title`, `/undo`) run
  natively over ACP with no external bridge required. `/retry` is disabled and
  unknown `/xxx` commands are rejected locally before reaching the model.
- **HTTP segments**: Without a bridge, `/new`, `/status` and `/help` run locally.
  Other commands return an explicit error without calling the model. With
  `HERMES_COMMAND_BRIDGE_URL` configured, the server reads `GET /api/commands`
  from that bridge and merges the optional `TALARIA_COMMANDS_FILE` manifest and
  baseline suggestions. `POST /api/commands/exec` receives `command`,
  `message_id`, `session_key` and `conversation`, returning
  `{"reply":"...", "success":true}`.

Send one command per request. Only an explicit successful `/compact` or
`/compress` inserts a compression divider. Standard commands time out after 15
seconds; `/compact` and `/compress` allow up to 60 seconds (capped by
`HERMES_TIMEOUT_SECONDS`). Always check the upstream outcome before manually
retrying a timeout.

## MCP connection for Hermes

For manual HTTP integration use the MCP credential (replace TALARIA_TOKEN below
with TALARIA_MCP_TOKEN when configured). ACP supplies its own session mount.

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

All `/mcp` requests require `Authorization: Bearer <TALARIA_MCP_TOKEN>` (or `<TALARIA_TOKEN>` when `TALARIA_MCP_TOKEN` is unset).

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
| `POST /api/v1/acp/probe` | Probe or rebind (`?rebind=true`) the active ACP session and verify dynamic MCP mounting without sending a model prompt |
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
