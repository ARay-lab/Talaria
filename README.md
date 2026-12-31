# Talaria

**A self-hosted, personal-companion client for [Hermes Agent](https://github.com/NousResearch/hermes-agent).**

English | [简体中文](./README.zh-CN.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)
[![Python 3.11+](https://img.shields.io/badge/Python-3.11%2B-3776AB.svg)](./server/pyproject.toml)
[![Flutter](https://img.shields.io/badge/Flutter-Android%20First-02569B.svg)](./app/pubspec.yaml)
[![Status](https://img.shields.io/badge/Status-v1.1%20Active-2EA043.svg)](#roadmap)

---

## Overview

Named after the winged sandals of Hermes, **Talaria** gives your self-hosted **Hermes Agent** (with long-term memory such as **Hindsight**, cron jobs, tools, and skills) a dedicated, long-term mobile home—without rebuilding an agent runtime.

Instead of squeezing a personal AI assistant into a generic chat messenger or juggling dozens of fragmented chat threads, Talaria is built around a **single continuous chat timeline**, **zero-third-party self-hosted push notifications**, **native interactive cards**, **OS-level sharing**, and structured personal-assistant surfaces (**Feed**, **Goals**, **Ideas**, and **Spaces**).

## Key Features

### Available Now (v1.1)
- **Chat-First, Single Continuous Timeline**: Launches directly into your main conversation with a clean navigation drawer (no cluttered bottom tab bar). Supports `/new` and `/compact` as subtle visual dividers while keeping full history and Hindsight long-term memory intact, plus customizable assistant name and avatar.
- **Rich Rendering & Agent Transparency**: Markdown, syntax-highlighted code blocks with copy, horizontally scrollable wide tables with full-screen view, attachments/images, inline `MEDIA:` attachment extraction, and collapsible tool-execution progress capsules.
- **Inline OpenUI Cards in Chat + Composer Action Dock**: Inspired by [`thesysdev/openui`](https://github.com/thesysdev/openui), renders compact OpenUI Lang blocks natively in Flutter both in proactive/Feed cards and inline ```` ```openui ```` blocks during regular chat (display widgets stay in the bubble; interactive controls dock cleanly above the composer for single-batch submission).
- **Real-Time Hermes Dangerous-Tool Approvals**: Auto-probes Hermes `/v1/capabilities` and upgrades to `/v1/runs` + `/approval`, relaying dangerous-tool approval prompts to Android notifications and the Composer Action Dock (`Allow once`, `Allow session`, `Deny`) with priority over interactive cards.
- **Queue Controls, Resumable Turns & Commands**: Supports local `/new`, `/status`, and `/help` out of the box (with optional command bridge for other commands), plus server-owned turn recovery, multi-turn queue reordering, `send-now` promotion, and targeted cancellation.
- **Self-Hosted Proactive Notifications (Zero Third-Party Push)**: A lightweight Kotlin `ForegroundService` maintains an OkHttp WebSocket connection with heartbeats, exponential backoff, SQLite event cursor replay, and categorized native Android notification channels—no FCM or external push relay required.
- **Autonomous Check-ins (Wakeups)**: Built-in randomized wakeup scheduler with quiet hours, cooldowns, daily caps, probability gating, and active-chat grace—reusing the main Hermes instance in isolated sessions to gently check in or follow up on proactive goals.
- **Silent Feed Surface & Autonomous Generation**: Always silent (never emits push notifications). Short-post cards with clickable original sources, image galleries, automatic cover-image extraction/localization, per-topic `like`/`dislike` feedback stats, zero-maintenance taste profile, chat-triggered async refreshes, and guarded background generation.
- **Long-Term Goals & Progress Timeline**: Two-level goals (`active` / `archived`, with subgoals and zero overdue anxiety), chronological progress logs (`note`, `milestone`, `adjustment`, `review`), one-tap quote to chat, and automatic lightweight goal context injection into chat, Feed, and wakeups (decoupled from Hermes cron reminders).
- **Android System Share Sheet**: Share links, text, screenshots, or files from any Android app directly to Talaria (`Chat` or `Space`) via a lightweight bottom sheet.
- **Painless Zero-Config Hermes Integration**: Server-side versioned channel skill injection (`channel_skill.py`, no manual `~/.hermes/skills/talaria/SKILL.md` syncing), optional native **Hermes ACP** main-chat runtime (`TALARIA_HERMES_TRANSPORT=acp|auto`) with verified dynamic MCP mounting (all 11 tools without editing `~/.hermes/config.yaml`), native slash commands, permission/clarify prompts, conservative `outcome_unknown` recovery, dedicated `TALARIA_MCP_TOKEN` isolation, and host `systemd` deployment.
- **Built-in MCP Server (11 Tools)**: Exposes proactive chat/wakeup messaging, silent Feed publishing, feedback & taste profile management, async Feed refresh, and full Goals CRUD/logging over Streamable HTTP MCP (auto-mounted per session in ACP mode, or optionally registered once in `~/.hermes/config.yaml` for HTTP mode / external Hermes cron delivery).

### On the Roadmap
- **Remaining Phase 2 Items**: AI-proposed executable Ideas pool, Jetpack Glance Android home-screen widgets, automatic LAN/Tailscale/remote endpoint switching, unified media/resource library ([#19](https://github.com/ARay-lab/Talaria/issues/19)), and simple Hermes settings UI ([#85](https://github.com/ARay-lab/Talaria/issues/85)).
- **Phase 3 & Beyond**: Spaces mini-app engine (declarative OpenUI spaces + sandboxed Web Mini-App spaces with `window.talaria` native bridge), OpenUI v2 components, desktop Web client ([#86](https://github.com/ARay-lab/Talaria/issues/86)), ACP-based multi-agent support ([#87](https://github.com/ARay-lab/Talaria/issues/87)), and Desktop/iOS builds.

## Architecture

```mermaid
flowchart TB
    subgraph Client["Talaria Client (Flutter + Native Android Kotlin)"]
        UI["Flutter UI\nChat · Feed · Goals · OpenUI & Approval Dock · Settings"]
        Share["Android Share Sheet\n(ACTION_SEND / SEND_MULTIPLE)"]
        BG["Kotlin Background Layer\nForegroundService · OkHttp WSS · Native Notifications"]
        LocalDB["Local SQLite Cache (Drift)"]
        UI <--> LocalDB
        BG <--> LocalDB
        Share --> UI
    end

    subgraph HomeLab["Self-Hosted Server (HomeLab / VPS)"]
        Server["Talaria Server (FastAPI + SQLite WAL)\nREST · SSE · WebSocket Hub · Wakeup/Feed Schedulers · Event Log · Attachments"]
        MCP["Talaria MCP Server\n(/mcp Streamable HTTP · 11 Tools)"]
        Hermes["Hermes Agent\nACP (hermes-acp) & api_server (/v1/responses, /v1/runs) · Gateway · Cron · Skills · Hindsight"]
        Server -- "ACP or HTTP/SSE (Chat · Dynamic MCP · Approvals · Commands · Wakeups · Feed Gen)" --> Hermes
        Hermes -- "MCP Tool Calls (Proactive Chat · Feed · Goals)" --> MCP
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

Mount a dedicated host directory outside `0700` home directories (for example `/srv/talaria/data`), grant traversal on the data directory and read access on `attachments/` **only** to the Hermes host account (via a dedicated shared group or POSIX ACL, never world-readable), and pass the host-side attachments path via `TALARIA_HOST_ATTACHMENTS_DIR`. Talaria Server writes `talaria.db` as `0600` and new attachments as `0640`, so combined with `2750` (`setgid`) on `attachments/` (or a default POSIX ACL), Hermes can read both existing and newly uploaded attachments while unrelated host users have no access.

**Fresh install:**

```bash
docker build -t talaria-server ./server

# Create a dedicated shared group for Talaria + the host Hermes user
sudo groupadd -f talaria-hermes
sudo usermod -aG talaria-hermes "${HERMES_USER}"   # replace with the host user running Hermes
# If the container runs as your local UID, also add yourself or use a dedicated talaria UID.
TALARIA_UID="$(id -u)"
HERMES_GID="$(getent group talaria-hermes | cut -d: -f3)"

TALARIA_DATA_DIR="/srv/talaria/data"
sudo install -d -m 0755 /srv/talaria
sudo install -d -o "${TALARIA_UID}" -g "${HERMES_GID}" -m 0750 "${TALARIA_DATA_DIR}"
sudo install -d -o "${TALARIA_UID}" -g "${HERMES_GID}" -m 2750 "${TALARIA_DATA_DIR}/attachments"

docker run -d --name talaria-server \
  --user "${TALARIA_UID}:${HERMES_GID}" \
  -p 8765:8765 \
  -v "${TALARIA_DATA_DIR}:/data" \
  -e TALARIA_TOKEN="replace-with-a-long-random-token" \
  -e TALARIA_HOST_ATTACHMENTS_DIR="${TALARIA_DATA_DIR}/attachments" \
  -e HERMES_BASE_URL="http://host.docker.internal:8642" \
  -e HERMES_API_KEY="replace-with-Hermes-API_SERVER_KEY" \
  talaria-server
```

*(Prefer POSIX ACLs over a shared group? Keep `0750` / `0640` with no world bits and grant only the Hermes account: `sudo setfacl -m "u:${HERMES_USER}:x" "${TALARIA_DATA_DIR}" && sudo setfacl -R -m "u:${HERMES_USER}:rX" "${TALARIA_DATA_DIR}/attachments" && sudo setfacl -d -m "u:${HERMES_USER}:rX" "${TALARIA_DATA_DIR}/attachments"`.)*

**Upgrading an existing `talaria-data` named-volume deployment:**

> **Important:** Both SQLite (`talaria.db`) and `attachments/` live under `/data`. Never point an existing deployment at an empty host directory without migrating `/data`, and never overwrite a non-empty target directory. Use the bundled migration script [`server/scripts/migrate_docker_data.sh`](./server/scripts/migrate_docker_data.sh), which runs with `set -euo pipefail` + `umask 077`, verifies the source volume & `talaria.db` exist, refuses non-empty target directories, creates a private `0700`/`0600` backup archive, copies into an isolated staging directory, verifies full SHA-256 file parity + SQLite `PRAGMA integrity_check`, sets least-privilege permissions (`data` `0750`, `talaria.db*` `0600`, `attachments/` `2750`, attachment files `0640`), and rolls back automatically if any step fails while keeping the original container (renamed) and `talaria-data` volume intact.

```bash
docker build -t talaria-server ./server

# Dedicated group (or pass HERMES_USER=<user> to apply POSIX ACLs instead)
sudo groupadd -f talaria-hermes
sudo usermod -aG talaria-hermes "${HERMES_USER}"
TALARIA_UID="$(id -u)"
HERMES_GID="$(getent group talaria-hermes | cut -d: -f3)"

sudo \
  SOURCE_VOLUME="talaria-data" \
  CONTAINER_NAME="talaria-server" \
  IMAGE_NAME="talaria-server" \
  TALARIA_DATA_DIR="/srv/talaria/data" \
  TALARIA_BACKUP_DIR="/srv/talaria/backups" \
  HERMES_GROUP="talaria-hermes" \
  TALARIA_CONTAINER_USER="${TALARIA_UID}:${HERMES_GID}" \
  TALARIA_TOKEN="replace-with-a-long-random-token" \
  HERMES_BASE_URL="http://host.docker.internal:8642" \
  HERMES_API_KEY="replace-with-Hermes-API_SERVER_KEY" \
  ./server/scripts/migrate_docker_data.sh
```

Before removing the renamed rollback container or original `talaria-data` volume (`docker volume rm talaria-data`), verify:
1. Existing chat history and Feed items still appear (`GET /api/v1/messages` or in the app).
2. Existing attachments still download (`GET /api/v1/attachments/<id>`).
3. Running as `${HERMES_USER}`, Hermes can read both migrated old attachments and newly uploaded `.xlsx` / >64 KiB text files under `/srv/talaria/data/attachments/`, while an unrelated host user gets `Permission denied` on both attachments and `/srv/talaria/backups/`.

See [`server/README.md`](./server/README.md) for API details, systemd setup, and optional slash-command bridge configuration.

### 3. Hermes MCP integration (zero-config in ACP mode)

Talaria Server injects versioned channel rules automatically, so manual `SKILL.md` installation is no longer required.

- **ACP mode (`TALARIA_HERMES_TRANSPORT=acp` or `auto` on host `systemd`)**: Talaria dynamically mounts `/mcp` (all 11 tools) into each ACP session with probe verification and native slash commands — **no changes to `~/.hermes/config.yaml` or `~/.hermes/skills/` are needed**.
- **HTTP mode or external Hermes `cron` push**: Register Talaria MCP once in `~/.hermes/config.yaml` (remove any legacy `tools.include` allowlist; use `TALARIA_MCP_TOKEN` when configured for least-privilege isolation, see [`hermes-skill/config.example.yaml`](./hermes-skill/config.example.yaml)):

```yaml
mcp_servers:
  talaria:
    url: "http://127.0.0.1:8765/mcp"
    headers:
      Authorization: "Bearer ${TALARIA_MCP_TOKEN}" # or ${TALARIA_TOKEN} when TALARIA_MCP_TOKEN is unset
    timeout: 120
```

Reload MCP in Hermes (`/reload mcp`) or restart `hermes gateway`. See [`hermes-skill/README.md`](./hermes-skill/README.md) and [`server/README.md`](./server/README.md) for details.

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
- [x] **Phase 2 (Core Shipped)**: Silent Feed with per-topic feedback, taste profile, autonomous generation, media galleries & cover localization; long-term Goals (`active`/`archived`, two-level subgoals, timeline logs); randomized autonomous wakeups; inline OpenUI in regular chat + Composer Action Dock; Hermes dangerous-tool approvals; turn queue reorder & `send-now`; inline `MEDIA:` extraction; painless Hermes integration (server-side channel skill injection, native ACP runtime with dynamic MCP & slash commands, `TALARIA_MCP_TOKEN` isolation, and host `systemd` deployment).
- [ ] **Phase 2 (Remaining)**: Executable AI Ideas pool, Jetpack Glance Android home-screen widgets, multi-endpoint LAN/Tailscale/remote auto-switching, unified resource library (#19), simple Hermes settings UI (#85).
- [ ] **Phase 3 & Future**: Spaces dual-engine mini-apps (OpenUI Spaces + sandboxed Web Mini-App Spaces with `window.talaria` bridge), OpenUI v2 components, desktop Web client (#86), ACP-based multi-agent support (#87), Desktop & iOS builds.

## Acknowledgements

- Built for [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent) and long-term memory systems like Hindsight.
- Inline generative card architecture inspired by [thesysdev/openui](https://github.com/thesysdev/openui).
- Personal assistant product concept inspired by Meta Muse.

## License

This project is licensed under the [MIT License](./LICENSE).
