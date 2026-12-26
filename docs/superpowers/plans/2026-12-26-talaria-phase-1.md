# Talaria Phase 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship the Phase 1 Talaria loop: FastAPI/SQLite/WSS/MCP server wired to Hermes, Hermes skill package, Flutter native client with OpenUI v1 and Feed, plus Kotlin background connection/notifications and Android share intake.

**Architecture:** `server/` is the stable protocol boundary and event log; every mutation appends a monotonic event that is persisted for cursor catch-up and broadcast over WSS. Hermes is accessed through its OpenAI-compatible Responses SSE API with a configurable command bridge fallback. `app/` is a Flutter/Riverpod/Drift client that renders rich chat/OpenUI natively and syncs through REST + WSS; Kotlin in `app/android` owns background WSS, notifications, local durable cursors and the native share bottom sheet.

**Tech Stack:** Python 3.12 + FastAPI + aiosqlite + httpx + official `mcp` SDK + pytest; Flutter 3.50 + Riverpod + Drift + flutter_markdown + web_socket_channel; Android Kotlin + OkHttp + SQLiteOpenHelper + Android Notification APIs.

**Spec:** `docs/DESIGN.md` sections 3, 4, 5, 6, 7, 8 (Phase 1).

## Global Constraints

- Self-hosted only; no FCM or third-party push.
- All REST/WS endpoints under `/api/v1` require `Authorization: Bearer <TALARIA_TOKEN>`; WSS may pass `token` query only when browser headers are unavailable (Kotlin/OkHttp must use header). Default dev token is `talaria-dev-token` and must be documented as insecure.
- SQLite runs in WAL mode; every durable mutation writes an event with monotonic `event_id`.
- Route/event/query names match `docs/DESIGN.md` section 6.2.
- Hermes `api_server` contract: `GET /health`, `GET /v1/models`, `POST /v1/responses` (SSE), `GET /v1/responses/{id}`, headers `Authorization`, `X-Hermes-Session-Key`, `conversation`, `Idempotency-Key`.
- Commands are never hard-coded as the only allowed set: input beginning `/` is passed through unchanged.
- Flutter chat must be the launch screen; navigation is a drawer, not bottom tabs.
- OpenUI rendering is native Flutter (no WebView in chat), stream-tolerant parser.
- Android background work is Kotlin-owned (`ForegroundService` + OkHttp WebSocket); Flutter owns UI.
- Do not embed third-party credentials or Hermes tokens in the Flutter app.

## Review Focus

- Hermes SSE streams include comments, named custom events, partial chunks and error/cancel terminals; parser must skip keepalives and never duplicate the final answer from deltas + `response.completed`.
- Network/process loss during a Hermes turn: user message and a terminal error/system status must still be committed and retrievable with an event cursor; stop endpoint must be idempotent when no active turn exists.
- SQLite concurrent writes from REST, WSS fanout and MCP tool calls must not fail with `database is locked`; serialize writes through one connection/lock and use WAL.
- OpenUI DSL arrives in arbitrary partial chunks; incomplete last statements/unclosed strings/brackets must not crash or discard already valid cards.
- Share intake can happen while app/service is cold, without a configured token, or with multiple attachments; it must not lose text and must give a clear error path.
- Android 13+/14+ notification permission and foreground-service type requirements; service start failures must not crash app.
- Token/auth failures in Flutter and Kotlin must be visible and must not overwrite cached data with empty responses.

---

### Task 1: Server bootstrap, config, SQLite schema/event log, auth, WSS hub

**Files:**
- Create: `server/pyproject.toml`, `server/src/talaria_server/{__init__.py,config.py,main.py}`
- Create: `server/src/talaria_server/db/{__init__.py,database.py,schema.py,repository.py}`
- Create: `server/src/talaria_server/api/{__init__.py,deps.py,ws.py,events.py}`
- Test: `server/tests/{conftest.py,test_db_events.py,test_ws.py}`

**Interfaces:**
- `Settings.from_env() -> Settings` with `talaria_token`, `host`, `port`, `database_path`, `attachments_dir`, `hermes_base_url`, `hermes_api_key`, `hermes_model`, `hermes_session_key`, `hermes_command_bridge_url`, `commands_file`.
- `Database(path)`: async `connect()`, `close()`, `transaction()` serialized by `asyncio.Lock`; `PRAGMA journal_mode=WAL`, `foreign_keys=ON`.
- `Repository(db)`: `append_event(type: str, payload: dict, notify: dict | None = None) -> Event`, `list_events(since: int, limit: int = 500)`, `latest_event_id()`; CRUD for messages, segments, attachments, feed, interactions and profile.
- `EventBus`: `subscribe() -> asyncio.Queue`, `unsubscribe(q)`, `publish(event)`.
- `WS /api/v1/ws?since=<id>`: authenticate bearer, replay events with `event_id > since`, accept `{"type":"ping"} -> {"type":"pong"}`, stream envelopes.

- [ ] Add failing tests: WAL mode + migration creates all 9 tables; append_event ids strictly increase; `GET /api/v1/events?since=0` requires auth; WS replay then live event, and ping/pong.
- [ ] Implement config, DB, repository, event bus, WS endpoint, lifespan wiring.
- [ ] Run `pytest tests/test_db_events.py tests/test_ws.py -v`; then commit.

### Task 2: Hermes adapter: Responses SSE, tool progress, commands discovery/passthrough

**Files:**
- Create: `server/src/talaria_server/hermes/{__init__.py,client.py,parser.py,commands.py}`
- Test: `server/tests/{test_hermes_parser.py,test_hermes_client.py,test_commands.py}`

**Interfaces:**
- `HermesEvent` dataclass: `kind` in `delta|reasoning|tool_started|tool_completed|commentary|completed|failed|cancelled`, fields `text`, `tool_call_id`, `tool_name`, `arguments`, `output`, `response_id`, `error`.
- `parse_sse_line(line: str) -> tuple[str, dict] | None`; `iter_hermes_events(lines: AsyncIterable[str]) -> AsyncIterator[HermesEvent]`.
- `HermesClient.stream_turn(text, *, segment_external_id, message_id, quote=None, attachments=None) -> AsyncIterator[HermesEvent]` posts `POST /v1/responses` with `stream: true`, `store: true`, `conversation: f"talaria-{segment_external_id}"`, stable `X-Hermes-Session-Key`, `Idempotency-Key: message_id`.
- `HermesClient.stop(conversation: str) -> bool`: best-effort cancel via active run id or `DELETE /v1/responses/{id}` when supported.
- `HermesClient.health() -> dict`; `HermesClient.list_models() -> list[str]`.
- `CommandService`: `list_commands()` merges live `GET /api/commands`, `TALARIA_COMMANDS_FILE`, and built-in baseline; every entry `{name, description, args, source}`. `execute(command_text, message_id)` posts raw text to command bridge when configured else forwards unchanged to Hermes Responses and returns result; `/new` and `/compact` normalization handled by chat service, not by dropping unknown commands.

- [ ] Add failing tests with mock transport/SSE frames covering keepalive comments, text deltas + completed dedupe, function_call started/completed, `function_call_output`, `hermes.tool.progress`, failed and cancelled terminals, command fallback and passthrough of unknown `/foo`.
- [ ] Implement parser, client, command service.
- [ ] Run targeted pytest; commit.

### Task 3: Chat service + REST/SSE routes + interactions + attachments + share + feed + profile + MCP

**Files:**
- Create: `server/src/talaria_server/{services.py,schemas.py}`
- Create: `server/src/talaria_server/api/{messages.py,commands.py,interactions.py,attachments.py,share.py,feed.py,profile.py}`
- Create: `server/src/talaria_server/mcp/{__init__.py,server.py,tools.py}`
- Test: `server/tests/{test_messages_api.py,test_commands_api.py,test_feed_mcp.py,test_attachments_share.py,test_interactions.py}`

**Interfaces:**
- `ChatService.send_message(text, quote, attachment_ids, source_type) -> AsyncIterator[dict]` persists user `messages`, emits `chat.message`, opens/reuses active segment, streams Hermes events as SSE `{type: "message.delta" | "tool.progress" | "message.commentary" | "message.completed" | "message.failed"}`, commits assistant message + event at terminal; errors commit a system message and `chat.error`. Active turns tracked per conversation with `stop_event`.
- `POST /api/v1/messages` accepts `{text, quote_ref?, attachment_ids?, source_type?}` and returns `text/event-stream`; `GET /api/v1/messages?after_id=&limit=`; `POST /api/v1/messages/stop` returns `{stopped: bool}`.
- `GET /api/v1/commands`; `POST /api/v1/commands/exec` returns `{message, divider?: {kind: "new"|"compact", label}, segment_id?}` and emits event. `/new` creates new segment + inserts system divider `── 新对话段落 ──`, `/compact` forwards then inserts divider `── 上下文已压缩 ──`; unknown commands forwarded unchanged.
- `POST /api/v1/interactions` accepts `{card_id, message_id?, feed_item_id?, action_id?, values?, payload?}` and emits `interaction.created`; validates non-empty action or values.
- `POST /api/v1/attachments` multipart returns metadata `{id, filename, mime_type, size, url, kind}`; `GET /api/v1/attachments/{id}` streams file with auth; size limit 25 MB.
- `POST /api/v1/share` accepts JSON `{text?, url?, attachment_ids?, target: "chat"|"feed"|"space", note?, space_id?}`: `chat` creates user message + emits event and starts optional background Hermes turn via `BackgroundTasks` (or returns 202 with message); `feed` creates feed item; `space` stores in space_kv (minimal). Response `{target, message?, feed_item?, space_entry?}`.
- `GET /api/v1/feed?include_archived=false`; `POST /api/v1/feed`; `PATCH /api/v1/feed/{id}` for `is_read/is_starred/is_archived`; `POST /api/v1/feed/{id}/read`. Each emits `feed.created|feed.updated`.
- `GET /api/v1/profile` returns assistant name/avatar/theme defaults, connection health, unread feed count; `PATCH /api/v1/profile`.
- `GET /api/v1/events?since=`.
- MCP Streamable HTTP mounted at `/mcp` with bearer auth; tools `talaria_send_message(text, notify_level="normal", openui_dsl=None)` and `talaria_publish_feed(title, summary, content_md="", openui_dsl=None, source_tag="agent", priority="normal", notify_level="normal")`; both persist rows, append events with notify envelope, publish to WSS.

- [ ] Add failing API tests using ASGI transport + fake Hermes stream: chat SSE order/persistence/event creation, `/new` and `/compact` dividers, unknown command passthrough, feed CRUD/unread, interaction, attachment upload/download/auth/size limit, share to chat/feed, profile; MCP tool functions create rows/events and endpoint rejects missing token.
- [ ] Implement services/routes/MCP.
- [ ] Run full server pytest; commit.

### Task 4: Server deployment artifacts + Hermes skill package

**Files:**
- Create: `server/Dockerfile`, `server/.env.example`, `server/README.md`
- Create: `hermes-skill/SKILL.md`, `hermes-skill/README.md`, `hermes-skill/config.example.yaml`, `hermes-skill/commands.example.json`
- Create: `.gitignore`, `README.md`

**Interfaces:**
- `hermes-skill/SKILL.md` tells Hermes when to call `talaria_send_message` and `talaria_publish_feed`, how to emit OpenUI DSL, notification levels, and never to invent unsupported tool names in Phase 1.
- README contains install/run commands, `.env`/config.yaml MCP snippet, token management, command discovery bridge contract, current verified Hermes API facts and limitations.

- [ ] Write artifacts; validate `commands.example.json` loads via CommandService test; commit.

### Task 5: Flutter scaffold, core API/WS/local cache, theme, profile/settings

**Files:**
- Create: `app/pubspec.yaml`, `app/analysis_options.yaml`, `app/lib/{main.dart,app.dart}`
- Create: `app/lib/core/{config.dart,theme.dart,api_client.dart,realtime.dart,providers.dart}`
- Create: `app/lib/core/db/{app_database.dart,connection.dart}` + generated `app_database.g.dart`
- Create: `app/lib/features/settings/{settings_page.dart,share_intake.dart}`
- Test: `app/test/{api_client_test.dart,openui_test.dart}` later

- [ ] Install portable Flutter SDK 3.50.4 on D drive; run `flutter doctor -v`; create project scaffold under `app/` (Android only + windows? keep android).
- [ ] Add Riverpod, Drift (+ sqlite3_flutter_libs, path_provider, drift_flutter), http, web_socket_channel, flutter_markdown, file_picker, url_launcher, shared_preferences, path; run pub get + build_runner.
- [ ] Implement secure-ish config store (SharedPreferences), API client with bearer + multipart + SSE parser, WSS reconnect client, Drift caches for messages/feed/profile, theme tokens matching soft minimal aesthetic.
- [ ] Settings page: server URL, token, endpoint presets, assistant display name/avatar override, theme mode, connection test, background service status toggle.

### Task 6: OpenUI parser + native renderer v1

**Files:**
- Create: `app/lib/openui/{ast.dart,parser.dart,renderer.dart,widgets.dart}`
- Test: `app/test/openui_parser_test.dart`, `app/test/openui_renderer_test.dart`

**Interfaces:**
- Grammar: line statements `id = Call(positional..., key: value...)`; values string/number/bool/null/list/object/call/ref; `root` entry point. Unknown component renders `Callout`/unknown chip, never crashes.
- `OpenUIParser.parseStreaming(String source) -> OpenUIDocument`; `parse` returns complete + errors; incomplete trailing statements auto-closed where safely possible; valid earlier statements preserved.
- Components v1: `Card`, `Stack`, `Row`, `Grid`, `Divider`, `Tabs` (minimal), `Title`, `Text`, `Badge`, `Metric`, `Progress`, `KeyValue`, `Table`, `List`, `Callout`, `ActionButtons`, `ChoiceList`, `QuickForm`, `LinkCard`, `Image`.
- `OpenUIRenderer(document, cardId, onSubmit(action, payload))` renders native Material widgets; action buttons/choice show selected state; QuickForm collects and submits values.

- [ ] Write failing parser tests for nested calls, references, escaped strings, multi-line streaming chunks, incomplete tail, unknown nodes; renderer widget tests for action selection callback, choice list, metric, link, list.
- [ ] Implement parser/renderer; `flutter test test/openui_*`; commit.

### Task 7: Flutter chat + drawer + feed + share

**Files:**
- Create: `app/lib/features/chat/{chat_page.dart,message_bubble.dart,markdown_content.dart,code_block.dart,table_view.dart,composer.dart,tool_capsule.dart,command_sheet.dart}`
- Create: `app/lib/features/feed/{feed_page.dart,feed_card.dart}`
- Create: `app/lib/features/{home_shell.dart,drawer.dart}`
- Test: `app/test/{chat_logic_test.dart,markdown_widgets_test.dart,feed_test.dart}`

- [ ] Chat launch with drawer, floating top pill (avatar/name/status), right menu (`压缩上下文`/`新对话段落`/搜索/设置), message list, markdown with syntax-ish code block + copy + wrap toggle, horizontally scrollable tables + full-screen table route, image/attachment chips/download, collapsing tool progress capsules, slash command popup from `/commands`, system divider messages, quote bar in composer.
- [ ] Feed page with unread count, card markdown/OpenUI, read/star/archive actions, "和助手聊聊" navigates to chat with quote, customization input sends to chat.
- [ ] Share deep-link/task handling via MethodChannel `talaria/native` on Android: receive `{text,url,attachmentUris}`, show bottom sheet in Flutter for send-to-chat or save-to-feed; use `/share`.
- [ ] Riverpod controllers connect REST + WSS with unread refresh and offline cache; tests for feed filter/read and composer command slash logic; run `flutter analyze` + `flutter test`; commit.

### Task 8: Android Kotlin background service, native notifications, boot/network handling, share sheet

**Files:**
- Modify/Create: `app/android/app/src/main/kotlin/.../MainActivity.kt`, `BackgroundConnectionService.kt`, `BackgroundStore.kt`, `NotificationChannels.kt`, `BootReceiver.kt`, `NetworkMonitor.kt`, `ShareReceiverActivity.kt`, `SharePrefs.kt`, `TalariaBridge.kt`
- Modify: `app/android/app/src/main/AndroidManifest.xml`, `app/android/app/build.gradle.kts`
- Test: `app/android/app/src/test/kotlin/.../BackgroundStoreTest.kt` (JUnit/Robolectric-free pure logic where possible)

**Interfaces:**
- Foreground service channel `connection_service`; notification channels `urgent_alerts`, `proactive_chat`, `feed_updates`, `connection_service`; Android 13 permission request in Flutter + service checks.
- Service reads `server_url`, `token`, `enabled`, `last_event_id` from prefs; OkHttp WebSocket to `/api/v1/ws?since=...`, heartbeat JSON ping 45s, network callback + exponential backoff reconnect; parses event envelope `{event_id,type,notify,payload}`, stores in `BackgroundStore` SQLite, advances cursor, updates unread badge, posts notification based on `notify.level` (`silent|normal|important`) and event type.
- Service starts on app launch (if configured), boot completed, and network available; stops cleanly on disable; no crash if token missing.
- Native `ShareReceiverActivity` registered for `ACTION_SEND`/`ACTION_SEND_MULTIPLE` (`text/plain`, `image/*`, `*/*`), translucent bottom-sheet UI previewing text/URL and attachments, buttons: 发给助手 (background POST `/api/v1/share` target chat), 存为点子/动态 (target feed), 打开 Talaria (forwards to MainActivity with extras); if no config/token, launches MainActivity with extras and shows message; persists last shared text before upload to avoid loss.
- MethodChannel `talaria/native`: `syncConfig`, `startService`, `stopService`, `serviceStatus`, `getPendingShare`, `requestNotificationPermission`, `consumePendingShare`.

- [ ] Implement Kotlin classes + manifest permissions/service/receiver; pure unit tests for cursor/backoff/notification mapping and share intent extraction.
- [ ] Run Gradle unit tests and `flutter build apk --debug`; fix Android compile errors; commit.

### Task 9: Final verification

- [ ] `server`: create venv, install editable `.[dev]`, run `pytest -q`; run uvicorn smoke with curl health/auth/ws.
- [ ] `app`: `flutter analyze`; `flutter test`; `flutter build apk --debug`.
- [ ] Check git diff/status; update README with verified environment notes and what could not be live-verified locally (no Hermes api_server running, no Android device/emulator).
