# Talaria

**A self-hosted, personal-companion client for [Hermes Agent](https://github.com/NousResearch/hermes-agent).**

English | [简体中文](./README.zh-CN.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)
[![Python 3.11+](https://img.shields.io/badge/Python-3.11%2B-3776AB.svg)](./server/pyproject.toml)
[![Flutter](https://img.shields.io/badge/Flutter-Android%20First-02569B.svg)](./app/pubspec.yaml)
[![Status](https://img.shields.io/badge/Status-Phase%201%20Complete-2EA043.svg)](#roadmap)

---

## Overview

Named after the winged sandals of Hermes, **Talaria** gives your self-hosted **Hermes Agent** (with long-term memory such as **Hindsight**, cron jobs, tools, and skills) a dedicated, long-term mobile home—without rebuilding an agent runtime.

Instead of squeezing a personal AI assistant into a generic chat messenger or juggling dozens of fragmented chat threads, Talaria is built around a **single continuous chat timeline**, **zero-third-party self-hosted push notifications**, **native interactive cards**, **OS-level sharing**, and structured personal-assistant surfaces (**Feed**, **Goals**, **Ideas**, and **Spaces**).

## Key Features

### Available Now (Phase 1)
- **Chat-First, Single Continuous Timeline**: Launches directly into your main conversation with a clean navigation drawer (no cluttered bottom tab bar). Supports `/new` and `/compact` as subtle visual dividers in the same continuous timeline while keeping full history and Hindsight long-term memory intact.
- **Rich Rendering & Agent Transparency**: Markdown, syntax-highlighted code blocks with copy, horizontally scrollable wide tables with full-screen view, attachments/images, and collapsible tool-execution progress capsules.
- **Native Streaming Interactive Cards (OpenUI v1)**: Inspired by [`thesysdev/openui`](https://github.com/thesysdev/openui), renders compact OpenUI Lang blocks natively in Flutter (action buttons, single/multi-choice lists, metrics, callouts, link cards, quick forms) with interactive callbacks back to Hermes.
- **Commands and resumable turns** — Use /new, /status and /help locally. Configure a command bridge for other commands including compression. The updated server supports reconnecting, queuing and stopping a specific turn.
- **Self-Hosted Proactive Notifications (Zero Third-Party Push)**: A lightweight Kotlin `ForegroundService` maintains an OkHttp WebSocket connection with heartbeats, exponential backoff, SQLite event cursor replay, and categorized native Android notification channels—no FCM or external push relay required.
- **Android System Share Sheet**: Share links, text, screenshots, or files from any Android app directly to Talaria (`Chat`, `Feed`, or `Space`) via a lightweight bottom sheet.
- **Feed Surface**: Dedicated stream for briefings, scheduled cron outputs, and proactive discoveries—with read/star/archive filters and one-tap **Quote to Chat**.
- **Built-in MCP Server & Hermes Skill**: Exposes `talaria_send_message` and `talaria_publish_feed` over Streamable HTTP MCP so Hermes can proactively message you or publish structured Feed cards on its own.

### On the Roadmap
- **Phase 2**: Silent Feed with preference feedback loop back to Hermes, AI-proposed executable Ideas pool (tap to run with live progress, dismiss feedback, auto-expiration), lightweight long-term Goals with progress logs & sub-goals (decoupled from Hermes cron reminders), Jetpack Glance Android home-screen widgets, and automatic LAN/Tailscale/remote endpoint switching.
- **Phase 3**: Spaces mini-app engine (declarative OpenUI spaces + sandboxed Web Mini-App spaces with `window.talaria` native bridge, e.g., HomeLab dashboards), OpenUI v2 components, and Desktop/iOS builds.

## Architecture

```mermaid
flowchart TB
    subgraph Client["Talaria Client (Flutter + Native Android Kotlin)"]
        UI["Flutter UI\nChat · Feed · OpenUI Native Renderer · Settings"]
        Share["Android Share Sheet\n(ACTION_SEND / SEND_MULTIPLE)"]
        BG["Kotlin Background Layer\nForegroundService · OkHttp WSS · Native Notifications"]
        LocalDB["Local SQLite Cache (Drift)"]
        UI <--> LocalDB
        BG <--> LocalDB
        Share --> UI
    end

    subgraph HomeLab["Self-Hosted Server (HomeLab / VPS)"]
        Server["Talaria Server (FastAPI + SQLite WAL)\nREST · SSE · WebSocket Hub · Event Log · Attachments"]
        MCP["Talaria MCP Server\n(/mcp Streamable HTTP)"]
        Hermes["Hermes Agent\napi_server · Gateway · Cron · Skills · Hindsight"]
        Server -- "HTTP / SSE (Chat & Slash Commands)" --> Hermes
        Hermes -- "MCP Tool Calls (Proactive Chat & Feed)" --> MCP
        MCP <--> Server
    end

    BG <== "WSS Event Stream + Cursor Replay" ==> Server
    UI <== "HTTPS REST / SSE / Uploads" ==> Server
```

For the full product and technical architecture specification, see [`docs/DESIGN.md`](./docs/DESIGN.md).

## Repository Structure

```text
Talaria/
├── docs/
│   ├── DESIGN.md              # Architecture & product design specification
│   └── superpowers/plans/     # Implementation plans
├── server/                    # Talaria Server (Python / FastAPI / SQLite WAL / MCP)
├── hermes-skill/              # Hermes Agent skill & MCP configuration templates
└── app/                       # Flutter client + Android Kotlin background & share layer
```

## Quick Start

### Prerequisites
- **Hermes Agent** running with `api_server` enabled (`API_SERVER_ENABLED=true`, default `http://127.0.0.1:8642`)
- **Python 3.11+** (or Docker) for `Talaria Server`
- **Flutter SDK** + **Android SDK** for building the Android client

### 1. Enable Hermes `api_server`

Add to `~/.hermes/.env` and restart `hermes gateway`:

```dotenv
API_SERVER_ENABLED=true
API_SERVER_KEY=replace-with-a-long-random-hermes-key
API_SERVER_HOST=127.0.0.1
API_SERVER_PORT=8642
```

### 2. Start Talaria Server

#### Option A: Run directly with Python (recommended alongside host-installed Hermes)

```bash
python3 -m venv .venv
source .venv/bin/activate          # Windows: .\.venv\Scripts\activate
pip install -e ./server

cp server/.env.example server/.env # Set TALARIA_TOKEN and HERMES_API_KEY
export TALARIA_TOKEN="replace-with-a-long-random-token"
export HERMES_API_KEY="replace-with-Hermes-API_SERVER_KEY"

uvicorn talaria_server.main:app --app-dir server/src --host 0.0.0.0 --port 8765
```

#### Option B: Run with Docker

Mount a host directory that is readable by the user running Hermes on the host, and pass its host-side attachments directory via `TALARIA_HOST_ATTACHMENTS_DIR` so host-installed Hermes can directly open binary attachments (`.xlsx`, `.pdf`, etc.) and long text files.

**Fresh install:**

```bash
docker build -t talaria-server ./server

TALARIA_DATA_DIR="${HOME}/talaria-data"
mkdir -p "${TALARIA_DATA_DIR}/attachments"

docker run -d --name talaria-server \
  -p 8765:8765 \
  -v "${TALARIA_DATA_DIR}:/data" \
  -e TALARIA_TOKEN="replace-with-a-long-random-token" \
  -e TALARIA_HOST_ATTACHMENTS_DIR="${TALARIA_DATA_DIR}/attachments" \
  -e HERMES_BASE_URL="http://host.docker.internal:8642" \
  -e HERMES_API_KEY="replace-with-Hermes-API_SERVER_KEY" \
  talaria-server
```

**Upgrading an existing `talaria-data` named-volume deployment:**

> **Important:** Both SQLite (`talaria.db`) and `attachments/` live under `/data`. Do **not** recreate an existing container against an empty host directory without migrating `/data` first, or Talaria will initialize a brand-new empty database and hide existing chat history, Feed items, and attachments. Keep the original `talaria-data` volume untouched until all post-upgrade checks pass.

```bash
# 1. Stop the old container so SQLite flushes cleanly with no concurrent writes
docker stop talaria-server

# 2. Back up and migrate the complete /data directory (talaria.db*, attachments/, etc.)
TALARIA_DATA_DIR="${HOME}/talaria-data"
TALARIA_BACKUP_DIR="${HOME}/talaria-backups"
mkdir -p "${TALARIA_DATA_DIR}" "${TALARIA_BACKUP_DIR}"

docker run --rm \
  -v talaria-data:/src:ro \
  -v "${TALARIA_BACKUP_DIR}:/backup" \
  alpine sh -c 'tar czf "/backup/talaria-data-$(date +%Y%m%d-%H%M%S).tar.gz" -C /src .'

docker run --rm \
  -v talaria-data:/src:ro \
  -v "${TALARIA_DATA_DIR}:/dst" \
  alpine sh -c 'cp -a /src/. /dst/'
mkdir -p "${TALARIA_DATA_DIR}/attachments"

# 3. Ensure host-side read permissions for the user running Hermes
#    (run with sudo if files from the container are root-owned)
chown -R "$(id -u):$(id -g)" "${TALARIA_DATA_DIR}"
chmod -R u+rwX,go+rX "${TALARIA_DATA_DIR}/attachments"

# 4. Rebuild and recreate the container against the migrated host directory
docker build -t talaria-server ./server
docker rm talaria-server
docker run -d --name talaria-server \
  -p 8765:8765 \
  -v "${TALARIA_DATA_DIR}:/data" \
  -e TALARIA_TOKEN="replace-with-a-long-random-token" \
  -e TALARIA_HOST_ATTACHMENTS_DIR="${TALARIA_DATA_DIR}/attachments" \
  -e HERMES_BASE_URL="http://host.docker.internal:8642" \
  -e HERMES_API_KEY="replace-with-Hermes-API_SERVER_KEY" \
  talaria-server
```

Before removing the old `talaria-data` volume (`docker volume rm talaria-data`), verify:
1. Existing chat history and Feed items still appear (`GET /api/v1/messages` or in the app).
2. Existing attachments still download (`GET /api/v1/attachments/<id>`).
3. Host-installed Hermes can directly open an existing attachment under `${TALARIA_DATA_DIR}/attachments/` as well as a newly uploaded `.xlsx` or >64 KiB text file.

> **Note:** Ensure `${TALARIA_DATA_DIR}` and `${TALARIA_DATA_DIR}/attachments` remain readable by the host user running Hermes (pass `--user "$(id -u):$(id -g)"` if your Docker daemon writes root-owned files with a restrictive umask). Avoid an unmapped Docker named volume when Hermes runs on the host, otherwise Hermes cannot open `/data/attachments/...`.

See [`server/README.md`](./server/README.md) for API details, systemd setup, and optional slash-command bridge configuration.

### 3. Connect Hermes via MCP & Skill

1. Copy `hermes-skill/` into your Hermes skills directory (e.g., `~/.hermes/skills/talaria/`).
2. Register the Talaria MCP server in `~/.hermes/config.yaml` (see [`hermes-skill/config.example.yaml`](./hermes-skill/config.example.yaml)):

```yaml
mcp_servers:
  talaria:
    url: "http://127.0.0.1:8765/mcp"
    headers:
      Authorization: "Bearer ${TALARIA_TOKEN}"
    timeout: 120
```

3. Reload MCP in Hermes (`/reload mcp`) or restart `hermes gateway`. See [`hermes-skill/README.md`](./hermes-skill/README.md) for details.

### 4. Build & Run the Android App

```bash
cd app
flutter pub get
flutter run -d android
# Or build an APK:
flutter build apk --debug
```

On first launch, open the drawer → **Settings**, enter your Talaria Server URL (LAN, Tailscale, or HTTPS reverse proxy) and `TALARIA_TOKEN`, test the connection, and enable notification & battery-optimization permissions for reliable background WSS delivery.

## Development & Testing

```bash
# Server unit & contract tests (in-process fake Hermes SSE, no live instance required)
pip install -e ./server[dev]
pytest server/tests -q

# Flutter static analysis & widget/unit tests
cd app
flutter analyze
flutter test

# Android Kotlin unit tests (requires Gradle wrapper generated by Flutter build)
cd app/android
./gradlew :app:testDebugUnitTest
```

## Security & Self-Hosting Notes

- **Change the default token**: Always set a strong random `TALARIA_TOKEN` before exposing `Talaria Server`. Never use the local development fallback token in production.
- **Use HTTPS/WSS outside trusted LAN**: The Android manifest allows cleartext HTTP for convenient local LAN self-hosting (`http://` / `ws://`), so always place Talaria behind HTTPS/WSS or a private mesh VPN (such as Tailscale or WireGuard) when accessing it remotely.
- **Server-side Hermes credentials**: `HERMES_API_KEY` stays strictly on `Talaria Server` and is never sent to mobile clients.
- **Android background reliability**: Because Talaria intentionally avoids third-party push services (FCM), grant Talaria **Unrestricted** battery / background activity permission once in Android settings for instant background notifications.

## Roadmap

- [x] **Phase 1**: Single-timeline Chat, Markdown/table/code/attachment rendering, tool capsules, OpenUI v1 native cards, local commands and optional command bridge, Kotlin foreground WSS & native notifications, Android Share Sheet, Feed v1, Talaria MCP server & Hermes skill.
- [ ] **Phase 2**: Silent Feed with feedback loop, executable AI Ideas pool (tap-to-run & auto-expire), long-term Goals with progress logs & sub-goals (decoupled reminders), Jetpack Glance Android home-screen widgets, multi-endpoint LAN/Tailscale/remote auto-switching.
- [ ] **Phase 3**: Spaces dual-engine mini-apps (OpenUI Spaces + sandboxed Web Mini-App Spaces with `window.talaria` bridge), OpenUI v2 components, Desktop & iOS support.

## Acknowledgements

- Built for [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent) and long-term memory systems like Hindsight.
- Inline generative card architecture inspired by [thesysdev/openui](https://github.com/thesysdev/openui).
- Personal assistant product concept inspired by Meta Muse.

## License

This project is licensed under the [MIT License](./LICENSE).
