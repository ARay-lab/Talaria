# Talaria

**面向 [Hermes Agent](https://github.com/NousResearch/hermes-agent) 的自托管个人 AI 助手独立客户端。**

[English](./README.md) | 简体中文

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)
[![Python 3.11+](https://img.shields.io/badge/Python-3.11%2B-3776AB.svg)](./server/pyproject.toml)
[![Flutter](https://img.shields.io/badge/Flutter-Android%20First-02569B.svg)](./app/pubspec.yaml)
[![Status](https://img.shields.io/badge/Status-Phase%201%20Complete-2EA043.svg)](#路线图)

---

## 项目简介

**Talaria**（赫尔墨斯的飞鞋）是为自托管 **Hermes Agent**（配合 **Hindsight** 长期记忆、定时任务、工具与 Skills）打造的长期个人入口客户端。它**不重写 Agent 内核**，而是补齐聊天软件（如微信）无法提供的完整个人助手体验：

- **聊天优先、单一连续时间线**：打开即聊，无需在碎片化多窗口间来回切换。
- **纯自托管、零第三方推送**：不依赖 FCM 或第三方推送中转，通过自有网络与 Android 原生保活长连接实现实时主动触达。
- **富文本与原生交互卡片**：流畅渲染 Markdown、宽表格、高亮代码块、工具执行进度，以及参考 [`thesysdev/openui`](https://github.com/thesysdev/openui) 实现的 Flutter 原生交互卡片。
- **从纯聊天延伸到个人操作系统**：支持系统级分享、动态聚合（Feed），并将逐步扩展至目标（Goals）、点子（Ideas）与专属迷你应用空间（Spaces）。

## 核心特性

### 已完成（Phase 1）
- **单一主对话流与侧边栏导航**：去底部多 Tab，打开直接进入主对话；支持通过 `/new` 与 `/compact` 在同一时间线中插入视觉分割线，保留完整历史与 Hindsight 长期记忆。
- **高质量富内容与执行透明感**：完整 Markdown、代码块高亮与一键复制、可手势横向滚动与全屏查看的宽表格、图片/文件收发，以及可折叠的 Agent 工具执行过程胶囊。
- **OpenUI 原生流式交互卡片 v1**：借鉴 `thesysdev/openui` 的紧凑行式 DSL 理念，在 Flutter 端原生渲染确认按钮、单选/多选、指标卡、提示卡、链接卡与轻量表单，点击直接回传 Hermes。
- **指令与回合恢复**　默认支持本地 /new、/status 和 /help。其他指令和上下文压缩需要配置指令桥。新版服务端支持断线恢复、排队和定向停止。
- **零第三方服务的 Android 主动提醒**：由原生 Kotlin `ForegroundService` 维持 OkHttp WSS 长连接（心跳、指数退避重连、本地 SQLite 游标补拉、分级原生通知渠道），后台不拉起 Flutter 引擎，轻量稳定。
- **Android 系统级分享接收**：在浏览器、相册、文件管理器或任意 App 中点击「分享 → Talaria」，通过轻量底部面板一键发送到 **对话 / 动态 / 空间**。
- **Feed 动态聚合页**：集中呈现定时任务产出、每日简报与助手主动发现，支持未读/收藏/归档筛选与一键**引用到主对话**。
- **内置 MCP Server 与 Hermes Skill**：通过 Streamable HTTP MCP 暴露 `talaria_send_message` 与 `talaria_publish_feed`，让 Hermes 主动发消息或发布结构化动态卡片。

### 后续规划
- **Phase 2**：动态（Feed）静默化与口味反馈回流、AI 可执行点子提案池（点击即执行、可见进度、自动过期代谢）、长期目标锚点与进展日志（仅进行中/已完成双状态、支持子目标、提醒与 Hermes cron 解耦）、Jetpack Glance Android 桌面小部件、局域网/Tailscale/外网多地址自动切换。
- **Phase 3**：Spaces 双引擎专属小应用（OpenUI 声明式空间 + 沙盒 Web Mini-App 与 `window.talaria` 原生桥接，如 HomeLab 监控面板）、OpenUI v2 组件，以及桌面端与 iOS 适配。

## 系统架构

```mermaid
flowchart TB
    subgraph Client["Talaria 客户端 (Flutter + Android 原生 Kotlin)"]
        UI["Flutter UI\n对话 · 动态 · OpenUI 原生渲染器 · 设置"]
        Share["Android 系统分享入口\n(ACTION_SEND / SEND_MULTIPLE)"]
        BG["Kotlin 原生后台层\nForegroundService · OkHttp WSS · 原生通知"]
        LocalDB["本地 SQLite 缓存 (Drift)"]
        UI <--> LocalDB
        BG <--> LocalDB
        Share --> UI
    end

    subgraph HomeLab["自托管服务端 (HomeLab / VPS)"]
        Server["Talaria Server (FastAPI + SQLite WAL)\nREST · SSE · WebSocket Hub · 事件日志 · 附件托管"]
        MCP["Talaria MCP Server\n(/mcp Streamable HTTP)"]
        Hermes["Hermes Agent\napi_server · Gateway · Cron · Skills · Hindsight"]
        Server -- "HTTP / SSE (对话与可选指令桥)" --> Hermes
        Hermes -- "MCP 工具调用 (主动消息与动态发布)" --> MCP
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
├── hermes-skill/              # 安装到 Hermes 的 Talaria Skill 与 MCP 配置示例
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

请将宿主机上 **Hermes 运行用户可读** 的目录挂载到容器 `/data`，并通过 `TALARIA_HOST_ATTACHMENTS_DIR` 传入对应的宿主机附件目录，确保宿主机直装的 Hermes 能够直接读取 `.xlsx`、`.pdf` 及超过内联上限的长文本附件。

**全新部署：**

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

**已有 `talaria-data` 命名卷升级迁移：**

> **重要提示**：SQLite 数据库（`talaria.db`）与 `attachments/` 均存放在 `/data` 下。**切勿**在未迁移 `/data` 的情况下直接把旧容器改挂到新建空宿主机目录，否则 Talaria 会自动初始化空数据库，导致旧聊天记录、Feed 与附件全部不可见。在完成升级验证前，请始终保留原 `talaria-data` 命名卷。

```bash
# 1. 停止旧容器，避免复制期间写入并确保 SQLite WAL 状态一致
docker stop talaria-server

# 2. 备份并完整迁移 /data（含 talaria.db*、attachments/ 等全部文件）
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

# 3. 确认宿主机 Hermes 运行用户对迁移目录有读取权限
#    （若旧容器内文件属主为 root，请加 sudo 执行 chown）
chown -R "$(id -u):$(id -g)" "${TALARIA_DATA_DIR}"
chmod -R u+rwX,go+rX "${TALARIA_DATA_DIR}/attachments"

# 4. 重建镜像并切换挂载到已迁移的宿主机目录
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

验证以下三项全部通过后，再决定是否删除旧命名卷（`docker volume rm talaria-data`）：
1. 旧聊天历史与 Feed 记录正常显示（`GET /api/v1/messages` 或在客户端查看）。
2. 已有附件可正常下载（`GET /api/v1/attachments/<旧附件ID>`）。
3. 宿主机 Hermes 可从 `${TALARIA_DATA_DIR}/attachments/` 映射路径直接读取旧附件，以及新上传的 `.xlsx` 和超过 64 KiB 的文本附件。

> **注意**：请确保宿主机上运行 Hermes 的用户对 `${TALARIA_DATA_DIR}` 及其 `attachments` 子目录持续拥有读取权限（如容器默认以 root 写入且 umask 较严，可按需追加 `--user "$(id -u):$(id -g)"`）。若宿主机运行 Hermes，请勿使用未映射宿主机路径的 Docker 命名卷，否则 Hermes 无法打开容器内的 `/data/attachments/...`。

更多接口说明、systemd 部署及可选指令桥接配置，见 [`server/README.md`](./server/README.md)。

### 3. 在 Hermes 中接入 MCP 与 Skill

1. 将 `hermes-skill/` 复制到 Hermes skills 目录（例如 `~/.hermes/skills/talaria/`）。
2. 将 [`hermes-skill/config.example.yaml`](./hermes-skill/config.example.yaml) 合并到 `~/.hermes/config.yaml`：

```yaml
mcp_servers:
  talaria:
    url: "http://127.0.0.1:8765/mcp"
    headers:
      Authorization: "Bearer ${TALARIA_TOKEN}"
    timeout: 120
```

3. 在 Hermes 中执行 `/reload mcp` 或重启 `hermes gateway`。详见 [`hermes-skill/README.md`](./hermes-skill/README.md)。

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
- [ ] **Phase 2**：动态静默化与偏好回流、AI 可执行点子提案池（点击即执行与自动过期）、长期目标锚点与进展日志（解耦提醒调度）、Jetpack Glance Android 桌面小部件、多地址（局域网 / Tailscale / 外网）自动探测切换。
- [ ] **Phase 3**：Spaces 双引擎专属小应用（OpenUI 空间 + 沙盒 Web Mini-App 与 `window.talaria` 桥接）、OpenUI v2 组件、桌面端与 iOS 适配。

## 致谢

- 专为 [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent) 及 Hindsight 等长期记忆体系构建。
- 消息内流式交互卡片架构灵感来自 [thesysdev/openui](https://github.com/thesysdev/openui)。
- 个人助手产品体验理念参考 Meta Muse。

## 开源协议

本项目基于 [MIT License](./LICENSE) 开源。
