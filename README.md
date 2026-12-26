# Talaria

Talaria（赫尔墨斯的飞鞋）是一个**自托管、以单一连续时间线为核心体验的 Hermes Agent 独立客户端**。Phase 1 提供可替代日常微信交互的核心闭环：

- **Talaria Server**：FastAPI + SQLite(WAL) + REST/SSE + WebSocket 事件补拉 + MCP Streamable HTTP；负责连接 Hermes `api_server`、持久化消息/Feed/附件/交互、全量 Slash 指令透传。
- **Hermes Skill**：`hermes-skill/SKILL.md` 指导 Hermes 结合 Hindsight、cron 和监控任务主动调用 Talaria 工具发消息或发布 Feed。
- **Flutter Android 客户端**：打开即聊、侧边栏导航、Markdown/代码/横滑表格/附件、`/` 指令补全、可折叠工具进度胶囊、上下文分割线、OpenUI 原生渲染器 v1、Feed 动态页、深浅色主题与个性化设置。
- **Kotlin 原生后台层**：前台服务 + OkHttp WSS 长连接保活、心跳/退避重连、本地 SQLite 事件落盘、断线事件游标补拉、Android 原生通知渠道，以及系统分享接收底部面板。

完整产品与架构设计见 [`docs/DESIGN.md`](docs/DESIGN.md)，实施计划见 [`docs/superpowers/plans/2026-12-26-talaria-phase-1.md`](docs/superpowers/plans/2026-12-26-talaria-phase-1.md)。

## 目录结构

```text
docs/                设计与计划文档
server/              Talaria Server (Python/FastAPI/SQLite/MCP)
hermes-skill/        安装到 Hermes 的 Talaria Skill 与 MCP 配置示例
app/                 Flutter Android 客户端 + Kotlin 后台/分享/通知
```

## 快速开始

### 1. 启动服务端

```powershell
py -3 -m venv .venv
.\.venv\Scripts\python.exe -m pip install -e .\server[dev]
Copy-Item server\.env.example server\.env
# 编辑 token / Hermes key 后加载环境变量，或直接设置：
$env:TALARIA_TOKEN = "your-long-token"
$env:HERMES_API_KEY = "hermes-api-server-key"
.\.venv\Scripts\python.exe -m uvicorn talaria_server.main:app --app-dir server\src --host 0.0.0.0 --port 8765
```

HomeLab 可用 systemd 或 `server/Dockerfile` 部署。详细接口、Hermes 对接与排障见 [`server/README.md`](server/README.md)。

### 2. 接入 Hermes

将 `hermes-skill/` 复制到 Hermes skills 目录，并把 `hermes-skill/config.example.yaml` 的 `mcp_servers.talaria` 合并进 `~/.hermes/config.yaml`。Talaria MCP 端点为 `http://<server>:8765/mcp`（Bearer：`TALARIA_TOKEN`）。详见 [`hermes-skill/README.md`](hermes-skill/README.md)。

### 3. 运行 Flutter 客户端

```powershell
cd app
flutter pub get
flutter run -d android
```

首次打开在「设置」中填写 Talaria Server 地址（如 `http://192.168.1.10:8765` 或 Tailscale 地址）与 Bearer Token，保存后即可测试连接并启动后台保活长连接。也可构建 APK：

```powershell
flutter build apk --debug
```

## 测试

```powershell
# 服务端
.\.venv\Scripts\python.exe -m pytest server\tests -q

# Flutter 客户端（解析器/Widget/API 测试与静态检查）
cd app
flutter analyze
flutter test

# 构建 Debug APK（输出 app/build/app/outputs/flutter-apk/app-debug.apk；
# 首次构建会生成/更新 Gradle wrapper 并拉取 Android 依赖）
flutter build apk --debug

# Android Kotlin 单元测试（使用上面生成的 Gradle wrapper）
cd android
.\gradlew.bat :app:testDebugUnitTest
```

### 本机验证记录（2026-12-26~27）

- 环境：Windows、Python 3.12.10（`.venv`）、Flutter 3.50.4 / Dart 3.14.4、
  JDK 21、Android SDK Platform 36.1/37.0、Android NDK 28.2.13676358、
  Gradle 9.5.0、Android Gradle Plugin 9.3.1。`app/android` 的 Gradle 配置优先使用
  阿里云 Maven 镜像（官方仓库保留兜底）；Pub 依赖使用 `PUB_HOSTED_URL` /
  `FLUTTER_STORAGE_BASE_URL`；本机另用 `~/.gradle/init.d` 私有镜像脚本为 Flutter
  内置 Gradle 构建分流（仓库外本机环境设置）。
- 服务端：`pytest -q --timeout=25 --timeout-method=thread` **42 项全部通过**；
  MCP `initialize`/`tools/list`/`tools/call` 冒烟通过；uvicorn 实跑冒烟通过
  （`/health` 200、无 Bearer 401、带 Bearer 200、匿名 WS 403、带 Bearer WS ping→pong）。
- Flutter 客户端：`flutter analyze` 无问题；`flutter test` **23 项全部通过**
  （OpenUI 解析/渲染、API/SSE、WSS 在线状态、Markdown/代码块/横滑表格、工具胶囊、
  Chat/Feed 状态机、首页/抽屉/设置导航）。
- Android：`:app:testDebugUnitTest` **9 项全部通过**（退避、WS URL、通知渠道、事件信封解析、分享提取/文件名清洗）；`flutter build apk --debug` 构建成功。
- 本机未运行 Hermes `api_server`，未连接 Android 真机/模拟器；因此 Hermes 实际流式回复、
  真机系统分享面板与后台保活/通知行为需部署后真机联调。

### Android 客户端使用与权限

- 打开即进入主对话；左上角抽屉切换「对话 / 动态 / 设置」，无底部 Tab。
- 设置页填写服务器地址与 Bearer Token，保存后自动同步 Kotlin 后台配置，可测试连接、
  请求通知权限（Android 13+）、申请忽略电池优化、启停后台保活服务。
- 系统分享：在浏览器/相册/文件管理器选择「分享 → Talaria」，弹出 Flutter 底部面板，
  可填写一句附言，一键「发给助手 / 存为动态 / 存入空间」；未配置服务器时可直接跳转设置。
  原生将文件/图片 URI 复制到应用私有 `share_inbox`（单文件上限 25 MB，最多 12 个）。
- 后台保活：`BackgroundConnectionService` 为 `specialUse` 前台服务（Android 14+ 需
  `FOREGROUND_SERVICE_SPECIAL_USE` 权限），OkHttp 连接 `/api/v1/ws?since=...`，
  45 秒 ping、网络变化自动重连、断线按 1/2/4/8/16/30 秒退避；收到事件后写入应用私有
  SQLite 并推进游标，切换服务器地址时自动清空旧游标与本地事件缓存。
- 通知渠道：`urgent_alerts`、`proactive_chat`、`feed_updates`、`connection_service`。
  Flutter UI 位于前台时由 Dart 实时渲染，Kotlin 不重复弹系统通知；切到后台后正常提醒。
- Manifest 允许明文 HTTP（`usesCleartextTraffic=true`）以便自托管局域网直连
  `http://` / `ws://`；非可信网络请使用 HTTPS/WSS 或 Tailscale。

## Phase 1 范围与已知边界

- 已实现：服务端聊天 SSE/持久化、`/commands` 发现与透传、`/new`、`/compact` 分割线、Feed、分享、附件、交互回传、MCP 两工具；Flutter 单时间线 Chat、Drawer、Feed、OpenUI v1、设置；Kotlin 后台服务/通知/断网补拉/系统分享入口。
- Hermes `api_server` 当前上游未暴露 `/api/commands` 时，Talaria 使用基线指令 + 可选 manifest/桥接端点；所有 `/xxx` 始终原样透传，不裁剪未知指令。
- Goals / Ideas / Spaces 双引擎 / 桌面小部件属于 Phase 2/3；数据库表与分享归档最小入口已预留。
- 本仓库开发机核验时本机未运行 Hermes `api_server`、无连接 Android 设备；服务端与客户端通过契约测试与冒烟构建验证，部署到实际 HomeLab/手机后需按上述 README 做一次真机联调。
