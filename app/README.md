# Talaria Android Client

Flutter UI + Riverpod state + Drift offline cache, with a Kotlin-owned Android
background layer (foreground WSS connection, native notifications, share intake).

See the repository root [`README.md`](../README.md) for setup and verification
instructions, and [`docs/DESIGN.md`](../docs/DESIGN.md) for the architecture.

## Layout

- `lib/core/`: config, REST/SSE API client, authenticated WSS client, Drift
  cache, Riverpod chat/feed/goals/profile controllers, brand & UI primitives,
  native bridge.
- `lib/openui/`: streaming OpenUI Lang parser, inline chat splitter
  (`splitter.dart`), and native Flutter renderer v1 (`renderer.dart`).
- `lib/features/chat/`: single continuous chat timeline, composer with slash
  completion, `ComposerActionDock` (unified OpenUI interactive prompts, Hermes
  dangerous-tool approval cards, and queued-turn controls), attachments,
  Markdown/code/table renderers, tool capsules, context dividers.
- `lib/features/feed/`: silent short-post Feed cards with topic badges, image
  galleries, clickable original sources, `like`/`dislike` feedback, archive
  filtering, and quote to chat.
- `lib/features/goals/`: long-term goal library (`active`/`archived`), two-level
  subgoals, chronological timeline progress logs, and quote to chat.
- `lib/features/settings/`: grouped settings hub and subpages for server
  URL/token, connection test, assistant name/avatar, theme, autonomous wakeup,
  autonomous Feed generation, notification permission, background service and
  battery-optimization controls.
- `lib/features/share/`: bottom sheet for shared links/text/files.
- `android/app/src/main/kotlin/com/talaria/talaria/`: `MainActivity` MethodChannel
  bridge (`talaria.native`), `BackgroundConnectionService` (OkHttp WSS + heartbeat
  + backoff + network callback), `BackgroundStore` SQLite event log,
  `NotificationHelper` channels/notifications, `BootReceiver`, `ShareInbox`.
- `android/app/src/test/kotlin/`: pure JVM unit tests for backoff, WS URL,
  notification mapping, envelope parsing and share extraction/sanitization.

## Quick commands

```powershell
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
cd android
.\gradlew.bat :app:testDebugUnitTest
```

On Android 13+ grant the notification permission from Settings (the app asks
through the native bridge); on Xiaomi/Huawei/OPPO/vivo also allow background
activity or ignore battery optimization for reliable long-lived WSS.
For self-hosted LAN servers plain `http://` / `ws://` is permitted; prefer HTTPS/WSS
or Tailscale outside a trusted LAN.
