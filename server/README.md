# Talaria Server

Self-hosted companion server that sits between Talaria clients and Hermes Agent.
It owns the stable REST/SSE/WebSocket/MCP contracts, the SQLite WAL event log,
attachments, Feed, OpenUI interaction actions and slash-command pass-through.

## Requirements

- Python 3.11+ (verified locally on Python 3.12.10)
- A working Hermes Gateway with `hermes-acp` or `hermes acp` available under the service account.

## Run locally (Windows PowerShell)

```powershell
py -3 -m venv .venv
.\.venv\Scripts\python.exe -m pip install -e .\server[dev]
Copy-Item server\.env.example server\.env   # edit tokens and paths
$env:TALARIA_TOKEN = "your-long-token"
.\.venv\Scripts\python.exe -m uvicorn talaria_server.main:app --app-dir server\src --host 0.0.0.0 --port 8765
```

On Linux, prefer the systemd guide below. The Dockerfile packages Talaria only.
A custom image needs the ACP executable and access to the Gateway profile,
runtime socket, MCP callback URL and shared attachment paths. Use
`scripts/migrate_docker_data.sh --migrate-only` for data extraction alone.

## Host systemd deployment and Docker migration

Use [the single-worker unit](deploy/talaria.service.example) with the Gateway's
Unix account, HOME, Hermes profile and runtime directory. Adapt the example
account `hermes`, paths and group before installation. For a system unit, set
`XDG_RUNTIME_DIR` to the Gateway user's actual runtime directory if needed and
ensure the Gateway is running at boot. Use a trusted reverse proxy for remote access and suppress sensitive
headers and query strings in logs. Prefer Bearer headers over WS query tokens.

1. Install Python 3.11+ and SQLite CLI. From the checkout, create
   `/opt/talaria/.venv` with `python3 -m venv /opt/talaria/.venv` and run
   `/opt/talaria/.venv/bin/python -m pip install ./server`. Copy
   `server/.env.example` to `/etc/talaria/server.env` (root-owned, mode 0600).
   Transfer the Talaria credentials and scheduling settings.
   Set `TALARIA_HOST` and `TALARIA_PORT`. During migration temporarily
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

Talaria uses ACP for all Hermes work. Startup preserves message IDs, attachments,
segment keys and existing ACP session IDs. Any unbound segment opens a fresh
ACP session on first use. Historical messages remain visible in Talaria and are
never resubmitted. Run the authenticated probe to verify a new deployment.

- **Streaming chat & attachments**: Streams `delta`, `reasoning`, and tool
  progress updates while isolating `session/load` history replay. Channel and
  OpenUI rules travel with the `talaria_send_message` tool description during
  discovery. Ordinary user text stays intact. Quotes, attachments, proactive
  context and changed goals are supplied when relevant. Talaria passes validated images natively as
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
  ACP, disables `/retry`, and rejects unknown `/xxx`
  commands before hitting the model.
- **Conservative failure recovery**: Because `hermes-acp` cannot confirm an
  in-flight turn across subprocess crashes or server restarts, unconfirmed turns
  persist as `outcome="outcome_unknown"`. They are never automatically retried
  and their proactive/goal context remains available.

Configuration knobs:

- `HERMES_ACP_COMMAND` accepts an absolute executable or argv such as
  `hermes acp` (no shell, no secrets). Otherwise discovery checks `PATH` and
  common user install locations. `TALARIA_ACP_CWD` defaults to the user's home.
- Main chat waits for a terminal reply, explicit cancellation or connection loss.
  No idle or overall deadline applies. Commands have separate deadlines of 15
  seconds, or 60 seconds for compression. Wakeups and Feed jobs each use a
  dedicated process and session, decline interactive requests and close after use.
  `TALARIA_WAKEUP_TIMEOUT_SECONDS` and `TALARIA_FEED_AUTONOMY_TIMEOUT_SECONDS`
  default to 3600 seconds each. Hermes may retain these separate transcripts.
- `TALARIA_MCP_INTERNAL_URL` defaults to `http://127.0.0.1:<TALARIA_PORT>/mcp`.
  Ensure the listener accepts loopback. Override only for a trusted endpoint
  that preserves custom headers.
- `TALARIA_MCP_TOKEN` (recommended): Set a distinct random token to isolate
  `/mcp` from client management APIs (`TALARIA_TOKEN`). When set, `/mcp`
  accepts only `TALARIA_MCP_TOKEN` (including any static cron MCP callers), and
  `TALARIA_TOKEN` is never passed to `hermes-acp`.

### Assistant management

The existing mobile credential now authorizes session model and reasoning
changes, and changes to the default model for future sessions of the same
Hermes profile. Set `TALARIA_ASSISTANT_READ_ONLY=true` to deny both writes.
ACP receives a separate, process-local MCP credential automatically when a
distinct MCP token is not configured. Static callers retain the existing
authentication rules.

The app reads `/api/v1/assistant/capabilities` and `/api/v1/assistant/models`.
Session changes use the active ACP connection. Default changes require a
recognized Linux hermes-acp launcher (direct or verified Hermes 1.1.1 bootstrap), a verifiable interpreter and
profile, and compatible local Hermes management functions. Unknown wrappers,
remote commands and ambiguous profiles cannot change defaults. No additional
listener is required. Saving a default does not validate provider credentials.

The same mobile credential also authorizes local Cron, skill and external
MCP management. Read-only mode blocks mutations and connection tests.
A connection test can start a configured service or contact its configured
endpoint. Tool selection requires a successful probe of the same configuration.
Built-in toolsets report the upstream configuration platform and stay read-only.

The authenticated collections `/api/v1/assistant/jobs`, `/skills` and
`/connectors` use GET for lists and PUT with a fixed action for operations.
No shell, provider credentials or user-supplied file paths are accepted.
A manual trigger acknowledges scheduling only. Check the run history for
execution results. Editing is limited to local text jobs.

For jobs created with Talaria delivery, Hermes saves the result locally.
Talaria scans subscribed archives every 30 seconds while it can verify the
profile. It accepts framed, non-silent responses and stores the run identity,
assistant message and replayable event in one SQLite transaction. A restart
can recover retained archives. Deletion, upstream pruning and same-second
filename collisions can prevent recovery. For files over 4,000,000 bytes the reader
streams past the counted prompt, validates the response frame and checks
silence markers. Answers over 4,000,000 characters produce a deduplicated
archive notice. Other answers are capped at 64,000 characters in chat. The destination is
the main chat segment active at import time. No running Talaria client is
needed. Saving the Hermes job and its Talaria subscription spans two stores.
Create requests require a stable `request_id`. The app retains it for an
identical retry until acknowledgment. A durable intent precedes creation.
The helper stamps a random marker and the original job ID into the job
at creation. Recovery only adopts exact matches and never creates a job
on its own. If Hermes never saved the task, retry with the same request ID.
Reusing an ID with changed fields returns a conflict.

After 48 successful lookups without a match, background creation recovery
stops for that request. Failures do not count. Listing jobs can still adopt a
late exact match. Retrying the request reuses the marker and resets the budget.
The database retains the request digest and identity for idempotency.

Each scan checks at most 32 candidate identities against the SQLite primary
key and requests only missing archives. Up to 24 rotating jobs get a slot
for their newest filename. A separate rotation shares the remaining slots
among older files, one per job before reusing spare capacity. Each history
cursor moves backwards and wraps to include late files and transient read
failures. A restart resets the rotations and keeps SQLite deduplication.
Directory enumeration costs still depend on the selected jobs' archive counts. Warnings omit paths and
contents and are rate limited per category to once every five minutes.
Truncated messages identify the original Hermes archive. Wrapper verification
ignores comments and formatting while preserving executable tokens, observed
process arguments, interpreter, loaded dependency directory and profile checks.
Unknown bootstrap code disables local management until reviewed.

### Turn lifecycle

Run one Uvicorn worker per SQLite database. The server owns a FIFO of accepted turns.
Disconnecting a mobile SSE observer leaves the upstream request running. Explicit
stop closes that turn's upstream stream. Already executed tools cannot be undone.
On restart, Talaria marks unfinished turns unconfirmed without resending them.

Back up SQLite (including WAL via SQLite backup) and attachments before upgrading.
Upgrade the server first. Tables are added on startup. Keep the existing data directory.
Wait for the queue to drain before rollback. Native clients detect `turn_protocol: 1`
in the history response and retain legacy chat support on older servers.

Images (PNG, JPEG, WebP or GIF) are passed as ACP image blocks. Common text files
(UTF-8 or GB18030, e.g. `.txt`, `.md`, `.csv`, `.json`, `.yaml`, `.log`) inline up to 64 KiB
with their path when their encoding is unambiguous (explicit `charset`, UTF-8 BOM, or unique
strict decode); ambiguous text files and all other formats (such as `.xlsx`, `.pdf`, or larger
files) are passed to Hermes as metadata and a readable local path.
Default limits are 100 MiB per file (`TALARIA_MAX_ATTACHMENT_BYTES`), 200 MiB per turn (`TALARIA_MAX_TURN_ATTACHMENT_BYTES`) and 20 files (`TALARIA_MAX_TURN_ATTACHMENTS`). Raise any reverse proxy body limit above 100 MiB to allow multipart overhead. Existing explicit settings override these defaults. Original images are retained, while ACP may receive a compressed preview. The selected model must support vision for images.

### Inline OpenUI cards & `MEDIA:` extraction

- **Inline OpenUI in chat** (`openui.py`): Regular assistant replies may embed fenced ```` ```openui ```` blocks mixed with Markdown. Talaria Server extracts and validates them into structured `content_blocks` / `openui_dsl`, separating display blocks from interactive prompts docked above the composer.
- **Inline `MEDIA:` extraction** (`media_extract.py`): Assistant and proactive messages may include `MEDIA:<local_path>` or `MEDIA:<https://...>` markers. Talaria verifies local paths against `TALARIA_ATTACHMENTS_DIR`, `TALARIA_HOST_ATTACHMENTS_DIR`, and explicit `TALARIA_MEDIA_ROOTS`, or SSRF/size-checked remote URLs (`TALARIA_MEDIA_FETCH_ENABLED`, `TALARIA_MEDIA_FETCH_TIMEOUT_SECONDS`), mirrors them as native attachments, and strips the markers from stored Markdown.

### Autonomous Feed generation

Talaria Server includes an autonomous Feed scheduler (`feed_autonomy.py`, disable with `TALARIA_FEED_AUTONOMY_SCHEDULER_ENABLED=false`) plus chat-triggered refreshes (`talaria_trigger_feed_refresh`). Background runs execute isolated ACP sessions, deduplicate candidates, localize cover images from `media` or `source_urls`, and persist silently (Feed never emits push notifications).

The scheduler checks the configured wakeup timezone every minute (default Asia/Shanghai). Each even hour starts one automatic slot with a five-minute startup grace period. An empty or failed attempt gets one retry ten minutes after completion, within the same slot. Run history survives restarts. Late results expire at the next slot. Automatic posts and chat refreshes have independent local-day limits of 12 and 6 items respectively. Unread counts and active chats do not pause scheduling.

## MCP connection for Hermes

Talaria mounts its authenticated `/mcp` endpoint dynamically. Only independent
cron jobs need [optional static registration](../hermes-skill/README.md).

Tools (16 total):

- `talaria_search_resources` searches exchanged files by filename, description or message with optional sender, type and UTC time bounds.
- `talaria_get_resource` returns linked messages and a local path for Hermes running on the same host.
- `talaria_send_resource` resends an existing attachment.
- `talaria_describe_resource` saves a description based on the current conversation.
- `talaria_delete_resource` requests one-time approval from a running chat turn. Denial or timeout leaves the file intact.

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

Wakeups use a fresh ACP session. The model returns JSON with `action` set to
`send` or `silent`. The server validates
`wakeup_id`, enforces daily message quotas, cancels sends if active chat
resumes, and rechecks settings inside the reservation transaction before launch.
Set `TALARIA_WAKEUP_SCHEDULER_ENABLED=false` to disable just the background timer.

Manual callers should keep the same `client_request_id` on retries. SQLite
retains a small receipt for each admitted manual request beyond the 50 recent
logs so an interrupted response cannot cause a second send.

## History pagination

Use `GET /api/v1/messages?limit=40` for the newest page. For older rows use
`before_id=<smallest ID>`. For changes use `after_id=<largest confirmed ID>`.
Both cursors are exclusive and mutually exclusive. The server selects by
message ID before pairing replies for display. `has_more` refers to the chosen
direction. Older pages omit live state. The newest and forward pages include
`latest_event_id`, pending turns, approvals and queue metadata. A WebSocket
with `since=-1` skips replay when a cold client has no snapshot yet.

The app fills its SQLite cache a page at a time. Upgrading discards legacy
message cache rows without credential attribution and reloads the recent page.
The server history is unaffected. Images and downloads share a 128 MiB
disk cache, keyed by URL and authorization. Attachments expire after 30 days
and other URLs after one day. The OS can reclaim cached files earlier.

Search all conversation segments with `POST /api/v1/messages/search` and a
JSON body such as `{"query":"会议","limit":20}`. Results are newest first,
with a short snippet per hit. If `has_more` is true, pass the last hit's ID as
`before_id` on the next request. Queries are literal, case-insensitive
substrings of message text. A dedicated SQLite reader keeps scans off the
chat writer. `GET /api/v1/messages/{id}/context` returns the message and up
to five visible neighbors on each side without changing the live cursor.

On resume, the app retires idle HTTP connections and probes its WebSocket.
A silent socket reconnects after three seconds using its last event ID.
Clients advertising gzip receive compressed JSON responses from 1 KiB when
compression reduces the size. SSE, downloads and WebSockets pass through.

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
| `GET /api/v1/resources` | Chat files. Filter with q, kind, sender, since, until, trash and page with before=next_cursor |
| `GET /api/v1/resources/{digest}` | Paged message references |
| `GET /api/v1/resources/stats`, `/api/v1/resources/deleted` | Byte counts and purged attachment IDs |
| `POST /api/v1/resources/{digest}/{action}` | trash, restore or purge. Trash expires after 30 days. Files referenced outside chat are retained. |
| `GET /api/v1/attachments/{id}/thumbnail` | Authenticated JPEG preview, up to 384 px |
| `GET /api/v1/commands`, `POST /api/v1/commands/exec` | Local and advertised ACP commands |
| `POST /api/v1/interactions` | OpenUI card action / form submission |
| `POST /api/v1/attachments`, `GET /api/v1/attachments/{id}` | Upload / authenticated download (default 100 MiB per file) |
| `POST /api/v1/share` | Share to `chat` (background Hermes turn) |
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

The suite uses ACP subprocess and loopback fixtures. It does not require a live
Hermes instance or Android device.

## Security notes

- `TALARIA_TOKEN` is the only client credential; use a long random value and HTTPS/WSS or Tailscale outside trusted LAN.
- Attachments are served only through authenticated endpoints.
- The default dev token (`talaria-dev-token`) is for local smoke tests only.
