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
- **One continuous timeline**. Open the latest 40 cached messages, scroll up for older pages and sync changes on resume. Images, avatars and attachments use a disk cache. Start a new segment with `/new` while retaining the timeline.
- **History search**. Search message text across all segments. Tap a match to jump to a loaded message or open an older message with surrounding context.
- **Rich Rendering & Agent Transparency**: Markdown, syntax-highlighted code blocks with copy, horizontally scrollable wide tables with full-screen view, attachments/images, inline `MEDIA:` attachment extraction, and collapsible tool-execution progress capsules.
- **Inline OpenUI Cards in Chat + Composer Action Dock**: Inspired by [`thesysdev/openui`](https://github.com/thesysdev/openui), renders compact OpenUI Lang blocks natively in Flutter both in proactive/Feed cards and inline ```` ```openui ```` blocks during regular chat (display widgets stay in the bubble; interactive controls dock cleanly above the composer for single-batch submission).
- **Live approvals**. Hermes ACP permission requests take precedence over interactive cards in the composer and support one-time approval, session approval and denial.
- **Queue controls and commands**. Reorder turns, send immediately, stop a specific turn and reconnect to ongoing work. Use `/help` for local and session-advertised commands.
- **Self-Hosted Proactive Notifications (Zero Third-Party Push)**: A lightweight Kotlin `ForegroundService` maintains an OkHttp WebSocket connection with heartbeats, exponential backoff, SQLite event cursor replay, and categorized native Android notification channels—no FCM or external push relay required.
- **Autonomous Check-ins (Wakeups)**: Built-in randomized wakeup scheduler with quiet hours, cooldowns, daily caps, probability gating, and active-chat grace—using isolated ACP sessions to gently check in or follow up on proactive goals.
- **Silent Feed Surface & Autonomous Generation**: Always silent (never emits push notifications). Short-post cards with clickable original sources, image galleries, automatic cover-image extraction/localization, per-topic `like`/`dislike` feedback stats, zero-maintenance taste profile, chat-triggered async refreshes, and guarded background generation.
- **Long-Term Goals & Progress Timeline**: Two-level goals (`active` / `archived`, with subgoals and zero overdue anxiety), chronological progress logs (`note`, `milestone`, `adjustment`, `review`), one-tap quote to chat, and automatic lightweight goal context injection into chat, Feed, and wakeups (decoupled from Hermes cron reminders).
- **Android System Share Sheet**: Share links, text, screenshots, or files from any Android app directly to chat via a lightweight bottom sheet.
- **[Resource Library](docs/RESOURCE_LIBRARY.md)** automatically indexes exchanged files and photos, with search, original messages, multi-select reuse, previews and 30-day trash.
- **Hermes ACP**. Main chat has no inactivity or total time limit. Check-ins and Feed generation run in separate ACP sessions.
- **Built-in MCP server**. Each session automatically receives 16 tools for chat, resources, Feed and Goals, with channel and OpenUI guidance in the tool schema. No Hermes configuration edits are needed.

### On the Roadmap
- **Remaining Phase 2 Items**: AI-proposed executable Ideas pool, Jetpack Glance Android home-screen widgets, and simple Hermes settings UI ([#85](https://github.com/ARay-lab/Talaria/issues/85)).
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
        MCP["Talaria MCP Server\n(/mcp Streamable HTTP · 16 Tools)"]
        Hermes["Hermes Agent\nACP (hermes-acp) · Gateway · Cron · Skills · Hindsight"]
        Server -- "ACP (Chat · Dynamic MCP · Approvals · Commands · Wakeups · Feed Gen)" --> Hermes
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
- **Hermes Agent** with `hermes-acp` or `hermes acp` available to the Talaria service account.
- **Python 3.11+** (or Docker) for `Talaria Server`
- **Flutter SDK** + **Android SDK** for building the Android client

### 1. Prepare Hermes

Run Talaria under the same account, HOME and runtime directory as the Hermes Gateway. Talaria discovers the ACP executable automatically. Set `HERMES_ACP_COMMAND` for custom installations. No local skill is required.

### 2. Start Talaria Server

#### Run directly with Python (recommended alongside host-installed Hermes)

```bash
python3 -m venv .venv
source .venv/bin/activate          # Windows: .\.venv\Scripts\activate
pip install -e ./server

export TALARIA_TOKEN="replace-with-a-long-random-token"

uvicorn talaria_server.main:app --app-dir server/src --host 0.0.0.0 --port 8765
```

### 3. Verify ACP and MCP

Call `POST /api/v1/acp/probe` with `Authorization: Bearer <TALARIA_TOKEN>`. Check for `initialized: true` and `mcp_degraded: false`. The first message also connects automatically. Before upgrading, back up SQLite and attachments and retain your data directory. Existing segments without an ACP binding start a fresh session without replaying past messages.

Host systemd deployment is recommended. Containers must separately provide the ACP executable, Gateway runtime and shared paths. See [deployment and migration](server/README.md) and [standalone cron delivery](hermes-skill/README.md).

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
# Server unit & contract tests (simulated Hermes ACP, no live instance required)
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
- **Android background reliability**: Because Talaria intentionally avoids third-party push services (FCM), grant Talaria **Unrestricted** battery / background activity permission once in Android settings for instant background notifications.

## Roadmap

- [x] **Phase 1**: Single-timeline Chat, Markdown/table/code/attachment rendering, tool capsules, OpenUI v1 native cards, local commands and native ACP commands, Kotlin foreground WSS & native notifications, Android Share Sheet, Feed v1, Talaria MCP server & Hermes skill.
- [x] **Phase 2 (Core Shipped)**: Silent Feed with per-topic feedback, taste profile, autonomous generation, media galleries & cover localization; long-term Goals (`active`/`archived`, two-level subgoals, timeline logs); randomized autonomous wakeups; inline OpenUI in regular chat + Composer Action Dock; Hermes dangerous-tool approvals; turn queue reorder & `send-now`; inline `MEDIA:` extraction; painless Hermes integration (channel rules in MCP tool descriptions, native ACP runtime with dynamic MCP & slash commands, `TALARIA_MCP_TOKEN` isolation, and host `systemd` deployment).
- [ ] **Phase 2 (Remaining)**: Executable AI Ideas pool, Jetpack Glance Android home-screen widgets, simple Hermes settings UI (#85).
- [ ] **Phase 3 & Future**: Spaces dual-engine mini-apps (OpenUI Spaces + sandboxed Web Mini-App Spaces with `window.talaria` bridge), OpenUI v2 components, desktop Web client (#86), ACP-based multi-agent support (#87), Desktop & iOS builds.

## Acknowledgements

- Built for [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent) and long-term memory systems like Hindsight.
- Inline generative card architecture inspired by [thesysdev/openui](https://github.com/thesysdev/openui).
- Personal assistant product concept inspired by Meta Muse.

## License

This project is licensed under the [MIT License](./LICENSE).
