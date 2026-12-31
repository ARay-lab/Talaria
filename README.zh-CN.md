# Talaria

**面向 [Hermes Agent](https://github.com/NousResearch/hermes-agent) 的自托管个人 AI 助手独立客户端。**

[English](./README.md) | 简体中文

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)
[![Python 3.11+](https://img.shields.io/badge/Python-3.11%2B-3776AB.svg)](./server/pyproject.toml)
[![Flutter](https://img.shields.io/badge/Flutter-Android%20First-02569B.svg)](./app/pubspec.yaml)
[![Status](https://img.shields.io/badge/Status-v1.1%20Active-2EA043.svg)](#路线图)

---

## 项目简介

**Talaria**（赫尔墨斯的飞鞋）是为自托管 **Hermes Agent**（配合 **Hindsight** 长期记忆、定时任务、工具与 Skills）打造的长期个人入口客户端。它**不重写 Agent 内核**，而是补齐聊天软件（如微信）无法提供的完整个人助手体验：

- **聊天优先、单一连续时间线**：打开即聊，无需在碎片化多窗口间来回切换。
- **纯自托管、零第三方推送**：不依赖 FCM 或第三方推送中转，通过自有网络与 Android 原生保活长连接实现实时主动触达。
- **富文本与原生交互卡片**：流畅渲染 Markdown、宽表格、高亮代码块、工具执行进度，以及参考 [`thesysdev/openui`](https://github.com/thesysdev/openui) 实现的 Flutter 原生交互卡片。
- **从纯聊天延伸到个人操作系统**：支持系统级分享、动态聚合（Feed），并将逐步扩展至目标（Goals）、点子（Ideas）与专属迷你应用空间（Spaces）。

## 核心特性

### 已完成（当前主线 v1.1）
- **单一主对话流与侧边栏导航**：去底部多 Tab，打开直接进入主对话；支持通过 `/new` 与 `/compact` 在同一时间线中插入视觉分割线，保留完整历史与 Hindsight 长期记忆；支持自定义助手名称与头像。
- **高质量富内容与执行透明感**：完整 Markdown、代码块高亮与一键复制、可手势横向滚动与全屏查看的宽表格、图片/文件收发、`MEDIA:` 内联媒体自动提取，以及可折叠的 Agent 工具执行过程胶囊。
- **常规对话内联 OpenUI 卡片 + Composer Action Dock**：借鉴 [`thesysdev/openui`](https://github.com/thesysdev/openui) 的紧凑行式 DSL 理念，不仅支持主动推送与 Feed 卡片，也支持在常规聊天回复中直接输出 ```` ```openui ```` 内联卡片（展示组件留气泡内、交互组件聚合到输入框上方统一提交）。
- **Hermes 高危工具实时审批**：自动探测 Hermes `/v1/capabilities`，支持时升级至 `/v1/runs` + `/approval`，把高危工具审批请求实时推送到移动端通知与输入框上方 Action Dock（支持单次允许 / 本会话允许 / 拒绝，优先级高于普通交互卡片）。
- **消息队列控制、断线恢复与指令**：默认支持本地 `/new`、`/status` 与 `/help`（其他指令与上下文压缩可配指令桥）；支持多轮排队管理（调整队列顺序、立即插队发送、定向停止）与服务端断线恢复。
- **零第三方服务的 Android 主动提醒**：由原生 Kotlin `ForegroundService` 维持 OkHttp WSS 长连接（心跳、指数退避重连、本地 SQLite 游标补拉、分级原生通知渠道），后台不拉起 Flutter 引擎，轻量稳定。
- **随机唤醒（自主查看窗口）**：服务端内置带静默时段、冷却期、每日配额、概率放行与活跃聊天避让的随机唤醒调度器，复用主 Hermes 实例发起隔离会话，按需主动问候或温和跟进长期目标。
- **静默 Feed 动态流与自主生成闭环**：绝对静默不弹推送通知；支持短帖展示、来源原文跳转、单图/多图画廊预览与服务端自动封面抓取；内置「喜欢 / 不感兴趣」按主题反馈统计、零维护口味档案、对话内异步触发刷新，以及受未读水位/冷却/每日预算保护的定时自主生成。
- **长期目标库（Goals）与进展时间线**：支持顶层目标与两层小步子（`active` / `archived` 双状态，无逾期焦虑）、时间线进展日志（`note` / `milestone` / `adjustment` / `review`）、一键引用到主对话，以及向主对话、动态与随机唤醒自动注入轻量目标上下文（提醒调度与 Hermes cron 解耦）。
- **Android 系统级分享接收**：在浏览器、相册、文件管理器或任意 App 中点击「分享 → Talaria」，通过轻量底部面板一键 **发给助手** 或 **存入空间**。
- **无痛零配置接入 Hermes**：服务端自动注入版本化通道 Skill（无需再手工同步 `~/.hermes/skills/talaria/SKILL.md`）；支持宿主机 `systemd` 直装与原生 **Hermes ACP** 通道（`TALARIA_HERMES_TRANSPORT=acp|auto`），每会话动态挂载全量 11 个 MCP 工具并做真实探活校验、直连 Hermes 原生斜杠指令（`/model` `/compact` `/undo` 等，无需外部指令桥）、支持权限与澄清卡交互、`outcome_unknown` 保守故障恢复及独立 `TALARIA_MCP_TOKEN` 最小权限隔离。
- **内置 MCP Server（11 个工具）**：通过 Streamable HTTP MCP 暴露主动消息、唤醒消息、静默 Feed 发布、偏好与反馈读写、异步动态刷新，以及完整 Goals 读写与日志工具（ACP 模式下由服务端自动挂载；HTTP 模式或外部 Hermes Cron 主动推送按需静态注册一次即可）。

### 后续规划
- **Phase 2 剩余项**：AI 可执行点子提案池（Ideas）、Jetpack Glance Android 桌面小部件、局域网 / Tailscale / 外网多地址自动切换、资源库（[#19](https://github.com/ARay-lab/Talaria/issues/19)）与 Hermes 常用配置可视化（[#85](https://github.com/ARay-lab/Talaria/issues/85)）。
- **Phase 3 与远期方向**：Spaces 双引擎专属小应用（OpenUI 声明式空间 + 沙盒 Web Mini-App 与 `window.talaria` 桥接）、OpenUI v2 组件、电脑 Web 客户端（[#86](https://github.com/ARay-lab/Talaria/issues/86)）、基于 ACP 的多 Agent 适配（[#87](https://github.com/ARay-lab/Talaria/issues/87)），以及桌面端与 iOS 适配。

## 系统架构

```mermaid
flowchart TB
    subgraph Client["Talaria 客户端 (Flutter + Android 原生 Kotlin)"]
        UI["Flutter UI\n对话 · 动态 · 目标 · OpenUI & 审批 Dock · 设置"]
        Share["Android 系统分享入口\n(ACTION_SEND / SEND_MULTIPLE)"]
        BG["Kotlin 原生后台层\nForegroundService · OkHttp WSS · 原生通知"]
        LocalDB["本地 SQLite 缓存 (Drift)"]
        UI <--> LocalDB
        BG <--> LocalDB
        Share --> UI
    end

    subgraph HomeLab["自托管服务端 (HomeLab / VPS)"]
        Server["Talaria Server (FastAPI + SQLite WAL)\nREST · SSE · WebSocket Hub · 唤醒/动态调度 · 事件日志 · 附件托管"]
        MCP["Talaria MCP Server\n(/mcp Streamable HTTP · 11 工具)"]
        Hermes["Hermes Agent\nACP (hermes-acp) & api_server (/v1/responses, /v1/runs) · Gateway · Cron · Skills · Hindsight"]
        Server -- "ACP 或 HTTP/SSE (对话 · 动态 MCP · 审批 · 指令 · 唤醒 · 动态生成)" --> Hermes
        Hermes -- "MCP 工具调用 (主动消息 · 动态 · 目标)" --> MCP
        MCP <--> Server
    end

    BG <== "WSS 实时事件流 + 断线游标补拉" ==> Server
    UI <== "HTTPS REST / SSE / 附件上传" ==> Server
```

完整产品与技术设计文档见 [`docs/DESIGN.md`](./docs/DESIGN.md)。

## 仓库结构

```text
Talaria/
├── docs/
│   ├── DESIGN.md              # 项目总体架构与产品设计文档
│   └── superpowers/plans/     # 分阶段实施计划
├── server/                    # Talaria Server (Python / FastAPI / SQLite WAL / MCP)
├── hermes-skill/              # Skill 迁移说明与可选 MCP 配置示例
└── app/                       # Flutter 客户端 + Android Kotlin 后台/通知/分享层
```

## 快速开始

### 环境要求
- 已运行并启用 `api_server` 的 **Hermes Agent**（`API_SERVER_ENABLED=true`，默认 `http://127.0.0.1:8642`）
- **Python 3.11+**（或 Docker）用于运行 `Talaria Server`
- **Flutter SDK** 与 **Android SDK** 用于构建 Android 客户端

### 1. 开启 Hermes `api_server`

在 `~/.hermes/.env` 中配置并重启 `hermes gateway`：

```dotenv
API_SERVER_ENABLED=true
API_SERVER_KEY=replace-with-a-long-random-hermes-key
API_SERVER_HOST=127.0.0.1
API_SERVER_PORT=8642
```

### 2. 启动 Talaria Server

#### 方式 A：直接通过 Python 运行（推荐与宿主机直装 Hermes 同机运行）

```bash
python3 -m venv .venv
source .venv/bin/activate          # Windows: .\.venv\Scripts\activate
pip install -e ./server

cp server/.env.example server/.env # 修改 TALARIA_TOKEN 与 HERMES_API_KEY
export TALARIA_TOKEN="replace-with-a-long-random-token"
export HERMES_API_KEY="replace-with-Hermes-API_SERVER_KEY"

uvicorn talaria_server.main:app --app-dir server/src --host 0.0.0.0 --port 8765
```

#### 方式 B：使用 Docker 运行

请在非 `0700` 家目录的独立路径（例如 `/srv/talaria/data`）挂载宿主机目录，通过**专用共享组或 POSIX ACL** 仅向实际运行 Hermes 的宿主机账号授予数据目录遍历权与 `attachments/` 读权限（不要对所有本机账号开放），并通过 `TALARIA_HOST_ATTACHMENTS_DIR` 传入宿主机附件路径。Talaria Server 会以 `0600` 写入 `talaria.db`、以 `0640` 写入新上传附件；配合 `attachments/` 的 `2750`（`setgid`）或默认 ACL，Hermes 可读取迁移后的旧附件及后续新上传附件，无关宿主机账号无法读取。

**全新部署：**

```bash
docker build -t talaria-server ./server

# 创建 Talaria 与宿主机 Hermes 共用的专用组
sudo groupadd -f talaria-hermes
sudo usermod -aG talaria-hermes "${HERMES_USER}"   # 替换为实际运行 Hermes 的宿主机账号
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

*（如偏好 POSIX ACL 而非共享组，保持 `0750` / `0640` 且移除其他用户权限，再仅为 Hermes 账号授权：`sudo setfacl -m "u:${HERMES_USER}:x" "${TALARIA_DATA_DIR}" && sudo setfacl -R -m "u:${HERMES_USER}:rX" "${TALARIA_DATA_DIR}/attachments" && sudo setfacl -d -m "u:${HERMES_USER}:rX" "${TALARIA_DATA_DIR}/attachments"`。）*

**已有 `talaria-data` 命名卷升级迁移：**

> **重要提示**：SQLite 数据库（`talaria.db`）与 `attachments/` 均存放在 `/data` 下。切勿在未迁移时直接切换至空目录，也切勿覆盖已有数据的目标目录。请使用内置迁移脚本 [`server/scripts/migrate_docker_data.sh`](./server/scripts/migrate_docker_data.sh)：脚本启用 `set -euo pipefail` 与 `umask 077`，会先校验源卷及 `talaria.db` 存在并拒绝非空目标目录，再创建 `0700`/`0600` 私有备份归档、复制到独立暂存目录、校验全量文件 SHA-256 与 SQLite `PRAGMA integrity_check`、收紧最小权限（数据目录 `0750`、`talaria.db*` `0600`、`attachments/` `2750`、附件文件 `0640`）；任一步失败均自动中止并回滚，旧容器（重命名保留）与原 `talaria-data` 卷保持可恢复状态。

```bash
docker build -t talaria-server ./server

# 使用专用组（或传入 HERMES_USER=<账号> 改用 POSIX ACL）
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

验证以下三项全部通过后，再移除重命名保留的旧容器与原 `talaria-data` 卷（`docker volume rm talaria-data`）：
1. 旧聊天历史与 Feed 记录正常显示（`GET /api/v1/messages` 或在客户端查看）。
2. 已有附件可正常下载（`GET /api/v1/attachments/<旧附件ID>`）。
3. 切换为 `${HERMES_USER}` 身份可读取 `/srv/talaria/data/attachments/` 下的旧附件及新上传 `.xlsx` / 超 64 KiB 文本附件，同时无关宿主机账号对附件与 `/srv/talaria/backups/` 均无读取权限。

更多接口说明、systemd 部署及可选指令桥接配置，见 [`server/README.md`](./server/README.md)。

### 3. Hermes MCP 接入（ACP 模式下零配置）

Talaria Server 会自动注入版本化渠道规范，无需手动安装或同步 `SKILL.md`。

- **ACP 模式（宿主机 `systemd` 搭配 `TALARIA_HERMES_TRANSPORT=acp` 或 `auto`）**：Talaria 会在每个 ACP 会话动态挂载 `/mcp`（全部 11 个工具）并自动验证探活，同时直连 Hermes 原生斜杠指令，**无需修改 `~/.hermes/config.yaml` 或 `~/.hermes/skills/`**。
- **HTTP 模式或外部 Hermes Cron 主动推送**：仅在这类场景下需在 `~/.hermes/config.yaml` 中静态注册一次 MCP（移除旧的 `tools.include` 白名单；若设置了独立的 `TALARIA_MCP_TOKEN`，请优先使用该令牌以隔离客户端管理权限，见 [`hermes-skill/config.example.yaml`](./hermes-skill/config.example.yaml)）：

```yaml
mcp_servers:
  talaria:
    url: "http://127.0.0.1:8765/mcp"
    headers:
      Authorization: "Bearer ${TALARIA_MCP_TOKEN}" # 未设置 TALARIA_MCP_TOKEN 时使用 ${TALARIA_TOKEN}
    timeout: 120
```

随后在 Hermes 中执行 `/reload mcp` 或重启 `hermes gateway`。详见 [`hermes-skill/README.md`](./hermes-skill/README.md) 与 [`server/README.md`](./server/README.md)。

### 4. 构建并运行 Android 客户端

```bash
cd app
flutter pub get
flutter run -d android
# 或构建 Debug APK：
flutter build apk --debug
```

首次打开客户端后，从左上角侧边栏进入 **设置**，填入 Talaria Server 地址（局域网、Tailscale 或 HTTPS 反代地址）与 `TALARIA_TOKEN`，测试连接后即可开启通知权限与后台长连接保活。

## 开发与测试

```bash
# 服务端单元测试与契约测试（内置伪造 Hermes SSE，无需连接真实实例）
pip install -e ./server[dev]
pytest server/tests -q

# Flutter 静态检查与组件/单元测试
cd app
flutter analyze
flutter test

# Android Kotlin 单元测试（需先通过 Flutter 构建生成 Gradle wrapper）
cd app/android
./gradlew :app:testDebugUnitTest
```

## 安全与自托管注意事项

- **务必更换默认 Token**：部署前请将 `TALARIA_TOKEN` 设置为高强度随机字符串，切勿在生产环境使用本地开发默认 Token。
- **公网访问强制 HTTPS / WSS**：为便于局域网直连，Android Manifest 允许明文 `http://` / `ws://`；在非可信网络或公网穿透场景下，请务必使用 HTTPS/WSS 反向代理或 Tailscale / WireGuard 等私密组网。
- **凭据隔离**：`HERMES_API_KEY` 仅保存在 `Talaria Server` 服务端，绝不下发到移动端。
- **Android 后台保活**：由于零第三方推送设计，请在手机系统设置中为 Talaria 开启一次 **电池优化：无限制** 及通知权限，以获得即时稳定的后台提醒。

## 路线图

- [x] **Phase 1**：单一时间线主对话、富文本/横滑表格/代码/附件、工具状态胶囊、OpenUI v1 原生卡片、本地指令与可选指令桥、Kotlin 前台 WSS 保活与原生通知、Android 系统分享、Feed 动态页 v1、Talaria MCP Server 与 Hermes Skill。
- [x] **Phase 2（已完成核心）**：静默 Feed 闭环 + 口味档案 + 自主生成 + 配图画廊与自动封面抓取、长期目标库（`active`/`archived`、两层子目标与时间线日志）、随机唤醒调度、常规聊天内联 OpenUI + Composer Action Dock、Hermes 高危工具实时审批、消息队列排序/立即插队发送、`MEDIA:` 内联附件提取、无痛零配置 Hermes 集成（服务端注入 Channel Skill、原生 ACP 运行时与动态 MCP/斜杠指令、`TALARIA_MCP_TOKEN` 隔离与宿主机 `systemd` 部署）。
- [ ] **Phase 2（剩余项）**：AI 可执行点子提案池（Ideas）、Jetpack Glance Android 桌面小部件、多地址（局域网 / Tailscale / 外网）自动探测切换、资源库（#19）、Hermes 常用配置可视化（#85）。
- [ ] **Phase 3 与远期**：Spaces 双引擎专属小应用（OpenUI 空间 + 沙盒 Web Mini-App 与 `window.talaria` 桥接）、OpenUI v2 组件、电脑 Web 客户端（#86）、基于 ACP 的多 Agent 适配（#87）、桌面端与 iOS 适配。

## 致谢

- 专为 [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent) 及 Hindsight 等长期记忆体系构建。
- 消息内流式交互卡片架构灵感来自 [thesysdev/openui](https://github.com/thesysdev/openui)。
- 个人助手产品体验理念参考 Meta Muse。

## 开源协议

本项目基于 [MIT License](./LICENSE) 开源。
