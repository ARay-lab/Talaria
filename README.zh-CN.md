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
- **单一主对话流**。打开时先显示本地最近 40 条消息，上翻按需加载，回前台只同步增量。图片、头像和附件保留磁盘缓存。用 `/new` 切换对话段，不清空历史。
- **历史搜索**。可跨对话段搜索全部消息正文。点击结果可跳转到已加载的消息，或直接查看较早消息及前后文。
- **高质量富内容与执行透明感**：完整 Markdown、代码块高亮与一键复制、可手势横向滚动与全屏查看的宽表格、图片/文件收发、`MEDIA:` 内联媒体自动提取，以及可折叠的 Agent 工具执行过程胶囊。
- **常规对话内联 OpenUI 卡片 + Composer Action Dock**：借鉴 [`thesysdev/openui`](https://github.com/thesysdev/openui) 的紧凑行式 DSL 理念，不仅支持主动推送与 Feed 卡片，也支持在常规聊天回复中直接输出 ```` ```openui ```` 内联卡片（展示组件留气泡内、交互组件聚合到输入框上方统一提交）。
- **实时审批**。Hermes ACP 审批请求优先显示在输入框上方，支持单次允许、会话允许和拒绝。
- **回合队列与指令**。支持队列排序、立即发送、定向停止和断线续接。输入 `/help` 查看本地指令及当前 Hermes 会话提供的指令。
- **零第三方服务的 Android 主动提醒**：由原生 Kotlin `ForegroundService` 维持 OkHttp WSS 长连接（心跳、指数退避重连、本地 SQLite 游标补拉、分级原生通知渠道），后台不拉起 Flutter 引擎，轻量稳定。
- **随机唤醒（自主查看窗口）**：服务端内置带静默时段、冷却期、每日配额、概率放行与活跃聊天避让的随机唤醒调度器，使用独立 ACP 会话，按需主动问候或温和跟进长期目标。
- **静默 Feed 动态流与自主生成闭环**：绝对静默不弹推送通知；支持短帖展示、来源原文跳转、单图/多图画廊预览与服务端自动封面抓取；内置「喜欢 / 不感兴趣」按主题反馈统计、零维护口味档案、对话内异步触发刷新，以及本地时间偶数整点自动生成一条动态。未发布时，10 分钟后在同一时段内重试一次。自动每天最多 12 条，手动刷新每天最多 6 条，分别计数。
- **长期目标库（Goals）与进展时间线**：支持顶层目标与两层小步子（`active` / `archived` 双状态，无逾期焦虑）、时间线进展日志（`note` / `milestone` / `adjustment` / `review`）、一键引用到主对话，以及向主对话、动态与随机唤醒自动注入轻量目标上下文（提醒调度与 Hermes cron 解耦）。
- **Android 系统级分享接收**：在浏览器、相册、文件管理器或任意 App 中点击「分享 → Talaria」，通过轻量底部面板一键 **发给助手**。
- **[资源库](docs/RESOURCE_LIBRARY.md)** 自动归集聊天文件和图片，支持搜索、预览、定位原消息、多选引用和 30 天回收站。
- **Hermes ACP**。主对话没有空闲或总时长限制。随机唤醒与动态生成分别运行在独立会话中。
- **内置 MCP 服务**。自动挂载 16 个工具，提供聊天、资源库、动态与目标能力。渠道和 OpenUI 规则随工具描述提供，无需修改 Hermes 配置。

### 后续规划
- **Phase 2 剩余项**：AI 可执行点子提案池（Ideas）、Jetpack Glance Android 桌面小部件与 Hermes 常用配置可视化（[#85](https://github.com/ARay-lab/Talaria/issues/85)）。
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
        MCP["Talaria MCP Server\n(/mcp Streamable HTTP · 16 工具)"]
        Hermes["Hermes Agent\nACP (hermes-acp) · Gateway · Cron · Skills · Hindsight"]
        Server -- "ACP (对话 · 动态 MCP · 审批 · 指令 · 唤醒 · 动态生成)" --> Hermes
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
- 已安装 **Hermes Agent**，可在运行 Talaria 的账号下启动 `hermes-acp` 或 `hermes acp`。
- **Python 3.11+**（或 Docker）用于运行 `Talaria Server`
- **Flutter SDK** 与 **Android SDK** 用于构建 Android 客户端

### 1. 准备 Hermes

使用与 Hermes Gateway 相同的账号、HOME 和运行目录启动 Talaria。服务端自动查找 ACP 命令，非标准安装可指定 `HERMES_ACP_COMMAND`。无需安装本地 Skill。

### 2. 启动 Talaria Server

#### 直接通过 Python 运行（推荐与宿主机直装 Hermes 同机运行）

```bash
python3 -m venv .venv
source .venv/bin/activate          # Windows: .\.venv\Scripts\activate
pip install -e ./server

export TALARIA_TOKEN="replace-with-a-long-random-token"

uvicorn talaria_server.main:app --app-dir server/src --host 0.0.0.0 --port 8765
```

### 3. 验证 ACP 与 MCP

带上 `Authorization: Bearer <TALARIA_TOKEN>` 调用 `POST /api/v1/acp/probe`，确认 `initialized` 为真且 `mcp_degraded` 为假。首条消息也会自动建连。升级前备份 SQLite 及附件，沿用原数据目录。没有 ACP 绑定的旧段会自动建立新会话，不重发旧消息。

建议使用宿主机 systemd 部署。容器需另行提供可执行的 ACP 命令、Gateway 运行环境和共享路径。参见 [部署与迁移](server/README.md) 及 [独立定时任务接入](hermes-skill/README.md)。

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
# 服务端单元测试与契约测试（模拟 Hermes ACP，无需连接真实实例）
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
- **Android 后台保活**：由于零第三方推送设计，请在手机系统设置中为 Talaria 开启一次 **电池优化：无限制** 及通知权限，以获得即时稳定的后台提醒。

## 路线图

- [x] **Phase 1**：单一时间线主对话、富文本/横滑表格/代码/附件、工具状态胶囊、OpenUI v1 原生卡片、本地指令与 ACP 指令、Kotlin 前台 WSS 保活与原生通知、Android 系统分享、Feed 动态页 v1、Talaria MCP Server 与 Hermes Skill。
- [x] **Phase 2（已完成核心）**：静默 Feed 闭环 + 口味档案 + 自主生成 + 配图画廊与自动封面抓取、长期目标库（`active`/`archived`、两层子目标与时间线日志）、随机唤醒调度、常规聊天内联 OpenUI + Composer Action Dock、Hermes 高危工具实时审批、消息队列排序/立即插队发送、`MEDIA:` 内联附件提取、无痛零配置 Hermes 集成（MCP 工具描述提供渠道规则、原生 ACP 运行时与动态 MCP/斜杠指令、`TALARIA_MCP_TOKEN` 隔离与宿主机 `systemd` 部署）。
- [ ] **Phase 2（剩余项）**：AI 可执行点子提案池（Ideas）、Jetpack Glance Android 桌面小部件、Hermes 常用配置可视化（#85）。
- [ ] **Phase 3 与远期**：Spaces 双引擎专属小应用（OpenUI 空间 + 沙盒 Web Mini-App 与 `window.talaria` 桥接）、OpenUI v2 组件、电脑 Web 客户端（#86）、基于 ACP 的多 Agent 适配（#87）、桌面端与 iOS 适配。

## 致谢

- 专为 [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent) 及 Hindsight 等长期记忆体系构建。
- 消息内流式交互卡片架构灵感来自 [thesysdev/openui](https://github.com/thesysdev/openui)。
- 个人助手产品体验理念参考 Meta Muse。

## 开源协议

本项目基于 [MIT License](./LICENSE) 开源。
