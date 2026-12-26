# Talaria — 独立 Hermes Agent 个人助手客户端设计文档

> **项目代号**：Talaria（赫尔墨斯的飞鞋）  
> **文档状态**：初版定稿（供架构评审与分阶段开发参考）  
> **目标平台**：Android 优先（原生流畅 + 桌面小部件），架构天然支持未来扩展至 Windows / macOS / Linux / iOS  
> **部署环境**：自托管 HomeLab（优先适配宿主机直接安装的 Hermes Agent，同时兼容 Docker 通用部署）

---

## 1. 项目背景与产品定位

### 1.1 为什么做 Talaria
当前通过微信与自托管的 Hermes Agent（已接入 Hindsight 长期记忆及多个个人服务）交互，存在明显瓶颈：
- **富内容渲染差**：Markdown、宽表格、代码块、结构化卡片与文件展示体验极差。
- **主动触达受限**：长时间无主动交互后，Agent 无法可靠、实时地主动联系用户。
- **信息形态单一**：纯聊天窗口无法承载“长期目标追踪、灵感沉淀、信息动态聚合、专属场景小应用”等个人助手能力。
- **系统集成弱**：无法直接通过 Android 系统分享将文章、链接、图片、文件一键发给 Agent，每次只能手动复制粘贴。

### 1.2 核心定位与设计原则
Talaria 是一款**通用、自托管、以个人长期陪伴为核心体验的 Hermes Agent 独立客户端**。设计灵感部分借鉴 Meta Muse 的产品理念，但结合高频日常使用做了深度重构：

1. **不重写 Agent，彻底复用 Hermes + Hindsight**：Talaria 只做“呈现层、应用状态层与可靠触达层”；思考、工具调用、定时任务、长期记忆（`retain` / `recall` / `reflect`）全部由 Hermes Agent 自身完成。
2. **聊天为主、单一连续时间线**：打开 App 即进入主对话界面，像与一位固定好友长期交流一样持续聊下去，绝不强制切分碎片化窗口。
3. **纯自托管、零第三方推送依赖**：不依赖 FCM 或第三方推送中转服务，通过自有网络（局域网 / Tailscale / VPS 内网穿透）与 Android 原生保活长连接实现实时主动提醒。
4. **通用化与可配置性**：不硬编码助手名称、头像或个人服务，任何 Hermes Agent 自托管用户均可开箱接入。
5. **稳定与可维护优先**：克制堆功能，以清晰的协议边界和分阶段演进保证长期可用。

---

## 2. 总体系统架构

采用 **三层解耦架构**，由部署在 HomeLab 的轻量伴随服务 `Talaria Server` 作为客户端与 Hermes 之间的稳定中间层：

```mermaid
flowchart TB
    subgraph Device["移动端 / 跨端设备 (Talaria Client)"]
        UI["Flutter UI 层\n(Chat / Feed / Goals / Ideas / Spaces / OpenUI Renderer)"]
        Share["Android 系统分享入口\n(Share Sheet BottomSheet)"]
        Widget["Android 桌面小部件\n(Jetpack Glance)"]
        BG["Android 原生后台层 (Kotlin)\nForegroundService + OkHttp WSS + 本地通知 + 断线补拉"]
        LocalDB["本地缓存 (SQLite / Drift)"]

        UI <--> LocalDB
        BG <--> LocalDB
        BG --> Widget
        Share --> UI
    end

    subgraph HomeLab["HomeLab 宿主机 (127.0.0.1 互通)"]
        Server["Talaria Server (Python / FastAPI)\nREST API · WebSocket Hub · 离线事件队列 · 媒体与空间托管"]
        DB["SQLite (WAL 模式)\n消息 · 动态 · 目标 · 点子 · 空间数据 · 附件索引"]
        MCP["Talaria MCP Server\n(Streamable HTTP / SSE)"]

        subgraph Hermes["Hermes Agent (宿主机直装)"]
            API["Hermes api_server\n(会话 / SSE / Tool Progress / Commands)"]
            Core["Agent Core + Gateway + Cron + Skills"]
            Memory["Hindsight 长期记忆"]
        end

        Server <--> DB
        Server <--> MCP
        Server -- "HTTP / SSE (对话 & 全量指令)" --> API
        Core -- "MCP Tool Calls (主动发消息 / 写动态 / 管目标点子空间)" --> MCP
        API <--> Core
        Core <--> Memory
    end

    BG <== "WSS 实时长连接 (LAN / Tailscale / VPS穿透)" ==> Server
    UI <== "HTTPS REST / SSE / 文件上传" ==> Server
```

### 2.1 为什么需要薄中间层 `Talaria Server`？
- **断线不丢任务**：手机锁屏、切网或杀后台时，Hermes 长耗时任务由 HomeLab 侧的 `Talaria Server` 完整接管并落库，手机重连瞬间无缝同步。
- **结构化应用状态**：持久化保存连续对话历史、离线事件游标（Cursor）、Feed 卡片、Goals、Ideas、Spaces 数据与上传附件。
- **通用协议隔离**：客户端只与 `Talaria Server` 的稳定协议通信，隔离 Hermes 上游版本升级带来的接口细节变动。

---

## 3. 与 Hermes Agent 的深度集成设计

### 3.1 对话与流式执行状态（人 → Hermes）
- 通过宿主机本地开启的 Hermes `api_server`（默认 `127.0.0.1:8642`）对接。
- 使用有状态响应接口（如 `POST /v1/responses`）建立持久会话映射，开启 SSE 流式输出。
- 完整解析并转发 Hermes 的工具执行进度事件（如 `hermes.tool.progress`），在客户端渲染为可折叠的执行状态胶囊（正在检索 Hindsight 记忆、调用工具名称、参数摘要、耗时与结果状态）。

### 3.2 全量 Hermes Slash 指令支持（`/new`、`/compact`、`/model`、`/status` 等）
Talaria **不硬编码阉割指令集**，而是采用 **“动态指令发现 + 全量透传执行”** 机制：
1. **动态拉取指令清单**：`Talaria Server` 从 Hermes 动态获取完整 `COMMAND_REGISTRY`（优先通过 `api_server` 的指令端点如 `GET /api/commands`；若特定版本未暴露全量命令，则通过可选的轻量 Hermes Gateway 插件桥接补齐）。
2. **输入即提示**：用户在 Chat 输入框键入 `/` 时，自动弹出指令补全浮层（展示所有原生与插件注册的 Hermes 指令、参数格式和简述）。
3. **透传执行与 UI 映射**：
   - 所有 `/xxx` 指令均原样透传给 Hermes 执行（`POST /api/commands/exec` 或会话指令路由），返回结果以系统反馈卡片呈现。
   - 对具有上下文边界语义的指令做优雅的时间线适配：
     - `/compact`（或 `/compress`）：触发 Hermes 压缩上下文，同时在主对话流中插入一条轻量分割线 `── 上下文已压缩 ──`。
     - `/new`：在 Hermes 侧开启新 session（Hindsight 长期记忆保持连通），主对话流**不跳转、不清空历史**，仅插入分割线 `── 新对话段落 ──`，维持“单一主窗口”的沉浸体验。

### 3.3 Agent 主动能力与业务写入（Hermes → Talaria）
`Talaria Server` 内置一个 **Talaria MCP Server**（同时配套一份轻量 `talaria` Skill 提示词，教 Hermes 何时该用哪个工具），注册进 `~/.hermes/config.yaml` 后，Hermes 在日常聊天、后台任务或 `cron` 定时任务中均可直接调用：

| MCP 工具名 | 作用 | 触发效果 |
| :--- | :--- | :--- |
| `talaria_send_message` | 主动发送一条消息到主对话流 | 写入主对话 + 可选强/普通系统通知，支持附带 OpenUI 交互卡片 |
| `talaria_publish_feed` | 发布一条结构化动态卡片到 Feed | 写入 Feed 列表 + 未读计数 + 可选通知（静默/普通/重要） |
| `talaria_list_goals` / `talaria_upsert_goal` | 读取、创建或更新目标及里程碑进度 | 同步更新 Goals 页面与桌面目标小部件 |
| `talaria_list_ideas` / `talaria_propose_idea` | 读取用户灵感，或结合 Hindsight 主动提出新点子 | 写入 Ideas 列表（标注来源与可执行建议） |
| `talaria_manage_space` | 创建、更新或发布一个 Space（OpenUI 声明或 Web Mini-App 包） | 侧边栏动态新增/更新专属空间，无需重装 App |
| `talaria_space_kv_get` / `talaria_space_kv_set` | 读写指定 Space 的持久化结构化数据 | 驱动 HomeLab 监控面板、打卡器等空间实时更新 |

> **可选增强**：如希望保留现有 Hermes `cron` 任务而不修改其提示词，可在 `~/.hermes/plugins/` 中放置一个极薄的 `talaria` Gateway Platform Adapter，将原有 `cron` 的投递输出自动转交 `Talaria Server` 的 Feed 或主动消息接口。

---

## 4. 产品与 UI / 交互设计

### 4.1 视觉气质与导航框架
- **美学基调**：参考 Meta Muse 的柔和极简风格——高留白、纯净浅色底（及深度适配的护眼深色模式）、极浅灰卡片容器、低饱和主题色、圆润胶囊控件、去“后台管理感”。
- **去底部多 Tab，采用“打开即聊 + 侧边栏”布局**：
  - **启动直达主 Chat**：全屏垂直空间服务于对话内容与底部输入体验。
  - **顶部极简浮动栏**：
    - 左上角：圆形 `=` 按钮（有未读动态时显示微小红点）；同时支持**屏幕左缘右滑**呼出侧边栏。
    - 正中：可自定义**助手头像 + 名称胶囊** + 实时状态指示（在线 / 思考中 / 后台运行任务）。
    - 右上角：圆形快捷操作菜单（上下文压缩、开启新段落、历史消息搜索、当前视图设置）。
  - **侧边栏（Drawer / 跨端响应式左侧栏）**：
    - 手机端为流畅滑出抽屉；未来平板与桌面端自动常驻为左侧栏。
    - 导航顺序：
      1. **对话（Chat）** — 默认主视图
      2. **动态（Feed）** — 显示未读数
      3. **点子（Ideas）** — 显示新提案数
      4. **目标（Goals）** — 显示追踪中数量
      5. **我的空间（Spaces）** — 直接列出常用专属空间快捷入口 + `+ 新建空间`
      6. 底部：连接状态（局域网 / Tailscale / 外网）与系统设置

### 4.2 主对话（Chat）与 OpenUI 流式交互卡片
- **纯打字优先的极简输入区**：底部悬浮胶囊输入框（`+` 附件/图片/文件/快捷操作 + 文本输入 + `/` 指令补全 + 发送/停止按钮），不强占语音输入位（保留系统输入法自身语音能力）。
- **高质量富内容渲染**：
  - 完整 Markdown、语法高亮代码块（一键复制、自动换行切换）、**可手势横向滚动且支持全屏查看的宽表格**、引用块、折叠块、图片画廊缩放、文件预览与下载。
  - 可折叠的 Agent 工具执行过程胶囊，默认紧凑、点击展开查看详情，完成后自动收起。
- **参考 `thesysdev/openui` 的流式声明式交互卡片（Generative UI）**：
  - **核心思路**：借鉴 OpenUI 的 **OpenUI Lang（紧凑、按行流式解析、高 Token 效率、流式未闭合自动容错）** 与 **Schema 驱动组件目录** 理念。
  - **Flutter 原生渲染**：在 Flutter 客户端内置轻量的 OpenUI Lang 解析器与一套高一致性原生组件目录（约 15~20 个核心原语），直接以 60/120fps 原生组件渲染，**绝不在聊天列表里嵌沉重的 WebView**：
    - 布局类：`Card`、`Stack`、`Row`、`Grid`、`Divider`、`Tabs`
    - 展示类：`Title`、`Text`、`Badge`、`Metric`（指标大字卡）、`Progress`、`KeyValue`、`Table`、`List`、`Chart`（基础折线/柱状/环形图）、`Image`、`Callout`
    - 交互类：`ActionButtons`（单选/快捷确认按钮，如 `[重启容器]` `[查日志]` `[忽略]`）、`ChoiceList`（多选/单选卡片）、`QuickForm`（轻量表单填写并提交）、`LinkCard`
  - **交互闭环**：用户点击卡片内的按钮或提交表单后，客户端将结构化动作事件发回 `Talaria Server`（作为明确的用户选择回传 Hermes 或触发服务端 Action），并在卡片上即时呈现已选状态。

### 4.3 Android 系统级分享（Share Sheet 一键发给 Hermes）
彻底解决微信环境下“只能复制链接再切换粘贴”的痛点：
- 在 `AndroidManifest.xml` 注册标准系统分享接收器（`ACTION_SEND`、`ACTION_SEND_MULTIPLE`），全面支持：
  - 网页链接与选中的文本（浏览器、知乎、小红书、B站、X、公众号链接等）
  - 单张 / 多张图片与截图
  - 任意文件（PDF、文档、日志、音视频等）
- **不打断当前阅读的轻量弹窗体验**：
  - 在任意 App 点击“分享 → Talaria”后，弹出简洁的半屏底部面板（展示分享内容预览 + 可选一句话附言输入框），提供三个一键去向：
    1. **发给助手（Chat）**：立即送入主对话流（支持勾选“后台发送并留在原 App”或“发送并打开对话”）。
    2. **存为点子（Ideas）**：直接沉淀进灵感池，后台通知 Hermes 归类并补充关联思考。
    3. **存入空间（Spaces）**：直接归档到某个指定 Space（如“稍后阅读”、“购物对比”）。

### 4.4 动态（Feed）、目标（Goals）、点子（Ideas）
- **Feed（动态聚合）**：
  - 承接定时任务产出、每日简报、监控变化、Agent 主动发现与建议，与主对话里的短提醒自然分工。
  - 顶部提供快捷定制输入条（如“想让助手多关注哪些动态…”），点击后直接带入主对话让 Hermes 配置对应监控/定时规则。
  - 卡片同时支持富文本与 OpenUI 声明式卡片；支持已读、收藏、归档，以及一键 **“和助手聊聊”**（切回主 Chat 并在输入框上方挂起该动态的引用条）。
- **Goals（目标推进）**：
  - 上方展示“正在追踪”的活跃目标（状态、进度条、最近进展、下次检查时间）；下方提供分类快捷入口（健康、效率、财务、事业、兴趣、自定义）。
  - 创建目标采用**对话式共建**：点 `+` 切回主 Chat 并注入引导上下文，与 Hermes 聊清预期后，由 Hermes 调用 MCP 自动落地为结构化目标并安排周期回顾。
- **Ideas（双向灵感池）**：
  - **助手提案**：Hermes 定期结合 Hindsight 长期记忆提出有价值的行动建议（带配图/图标、标题、可执行描述、提出原因）。
  - **我的灵感**：用户随手记录或通过系统分享/桌面小部件写入的碎片想法。
  - 每条点子支持一键：**开始聊 / 转为目标 / 建一个空间 / 归档**。

### 4.5 空间（Spaces）—— 个人专属迷你应用引擎
为了真正实现“每个人按自身需求定制专属小应用（如 HomeLab 监控面板、健身打卡、购物对比、项目管理）”，Spaces 采用 **双引擎托管架构**：

1. **轻量声明式空间（OpenUI Space）**：
   - 由 OpenUI Lang 模板 + `Talaria Server` 的 Space KV 数据构成，直接在 Flutter 原生渲染，打开零延迟，适合清单、指标卡、打卡面板、进度看板。
2. **完整迷你应用空间（Sandboxed Web Mini-App Space）**：
   - 每个 Space 是一个托管在 `Talaria Server` 的独立前端包（HTML/CSS/JS，可由 Hermes 直接通过对话生成和迭代修改），在 Flutter 中通过原生 WebView 容器加载（带本地离线缓存）。
   - 向页面注入受控的原生桥接对象 `window.talaria`：
     - `talaria.getData(key)` / `talaria.setData(key, val)`：读写该 Space 专属的持久化状态（无需自建后端数据库）。
     - `talaria.invokeAction(action, payload)`：将按钮操作安全代理给服务端或 Hermes 执行（如刷新 HomeLab 节点指标、重启指定服务），**前端代码不接触任何宿主机凭据**。
     - `talaria.discuss(title, context)`：一键带着当前数据/异常切回主对话，直接让 Hermes 分析或继续修改这个 Space 的界面。
     - `talaria.theme`：自动注入当前浅色/深色主题色变量与安全区边距，保证视觉统一。
   - **兼顾已有服务**：也支持将用户已自托管的独立 Web 面板 URL 直接登记为一个 Space 入口。

---

## 5. 纯自托管主动提醒、网络切换与 Android 桌面小部件

### 5.1 零第三方服务的 Android 后台长连接方案
采用 **“Flutter 管 UI + 原生 Kotlin 管后台与小部件”** 的工程分层（位于同一 Flutter 项目的 `android/` 模块内），避免后台常驻拉起 Dart 引擎造成耗电：

1. **主力实时通道（Kotlin `ForegroundService` + OkHttp WebSocket）**：
   - 纯原生轻量进程维持 WSS 长连接，支持心跳保活（30~60s）、网络变化监听（Wi-Fi/5G 切换自动重连）与指数退避重连。
   - 收到服务端推送事件后，Kotlin 层直接落盘本地 SQLite、弹出 **Android 原生 Notification**，并触发桌面小部件刷新。
   - 通知渠道分级：
     - `urgent_alerts`：重要提醒（响铃 + 震动 + 悬浮横幅）
     - `proactive_chat`：助手主动消息（标准提醒 + 支持通知栏快捷操作）
     - `feed_updates`：动态简报（静默或轻提示，不打扰）
     - `connection_service`：保活常驻通道（最低优先级，用户可在系统设置中完全静默隐藏）
2. **可靠兜底通道（事件序列号 + WorkManager）**：
   - 服务端所有下发事件均带单调递增 `event_id`；客户端重连或通过 `WorkManager` 周期唤醒时携带 `last_event_id` 拉取增量，确保断网、进地铁或偶发杀后台后**零漏报**。
3. **一次性系统权限引导**：
   - App 内置简洁的“保活健康检查页”，引导用户一次性完成 Android 电池优化白名单（无限制）与通知权限配置。

### 5.2 多地址智能连接
客户端支持配置多个服务端 Endpoint（例如：局域网地址 `http://192.168.x.x:8765`、Tailscale 地址、VPS 内网穿透 HTTPS 地址），按优先级自动探测连通性并无感切换，保障在家毫秒级直连、外出稳定穿透。

### 5.3 Android 桌面小部件（Jetpack Glance）
由原生 Kotlin 后台服务实时驱动更新，规划三款高价值小部件：
1. **快捷开口 / 速记小部件**：桌面一键直达主对话输入框，或 3 秒快速记录一条 Idea。
2. **最新动态 / 助手状态小部件**：展示最新一条未读提醒或 Feed 摘要，以及当前后台任务状态。
3. **今日目标小部件**：展示置顶的 1~3 个核心 Goals 进度与快捷打卡入口。

---

## 6. 核心数据模型与通信协议概览

### 6.1 服务端核心数据表（SQLite WAL）
- `messages`：主对话连续时间线（`id`, `segment_id`, `role`, `content_md`, `openui_dsl`, `tool_trace_json`, `quote_ref_json`, `source_type` [user/agent/proactive/system/share], `created_at`）
- `context_segments`：上下文段落记录（对应 `/new` 与 `/compact` 产生的 Hermes session 映射与视觉分割线）
- `attachments`：图片与文件元信息及本地存储路径（含缩略图）
- `feed_items`：动态流卡片（`id`, `title`, `summary`, `content_md`, `openui_dsl`, `media_json`, `source_tag`, `priority`, `is_read`, `is_starred`, `is_archived`, `created_at`）
- `goals`：目标主表（`id`, `category`, `title`, `description`, `status`, `progress`, `milestones_json`, `check_in_rule`, `updated_at`）
- `ideas`：灵感池（`id`, `origin` [user/agent], `title`, `pitch`, `reason`, `status`, `converted_ref`, `created_at`）
- `spaces` & `space_kv`：空间元数据（`type` [openui/webapp/external], `bundle_path`, `icon`, `pinned`, `order`）及各空间隔离的 KV/JSON 数据存储
- `events`：全局有序事件日志（`event_id`, `type`, `payload_json`, `created_at`），支撑 WSS 推送与断线游标补拉

### 6.2 Client ↔ Talaria Server 协议
- **鉴权**：Bearer Token（长期设备 Token，HTTPS/WSS 传输；内网穿透场景强制 HTTPS）。
- **REST API（`/api/v1/...`）**：
  - 会话与消息：`GET /messages`、`POST /messages`（SSE 流式回复）、`POST /messages/stop`、`GET /commands`、`POST /commands/exec`
  - 卡片交互：`POST /interactions`（回传 OpenUI 交互卡片按钮/表单动作）
  - 媒体与分享：`POST /attachments`、`POST /share`
  - 业务模块：`/feed`、`/goals`、`/ideas`、`/spaces`、`/spaces/{id}/kv`、`/spaces/{id}/actions`
  - 同步与配置：`GET /events?since={event_id}`、`GET /profile`（助手名称、头像、服务健康状态）
- **WebSocket（`/api/v1/ws?since={event_id}`）**：
  - 统一事件信封：`{ "event_id": 1024, "type": "chat.proactive | feed.created | goal.updated | idea.created | space.updated | task.status", "notify": { "level": "...", "title": "...", "body": "..." }, "payload": { ... } }`

---

## 7. 技术栈与项目仓库结构规划

### 7.1 选定技术栈
| 模块 | 技术选型 | 选型理由 |
| :--- | :--- | :--- |
| **客户端 UI** | Flutter (Dart) + Riverpod + Drift (SQLite) | Android 极高流畅度、精细自绘质感、天然支持未来 Windows/macOS/Linux/iOS |
| **Android 原生层** | Kotlin (`ForegroundService` + OkHttp + Jetpack Glance) | 零第三方推送、低功耗后台长连接、原生系统分享与桌面小部件 |
| **服务端** | Python 3.11+ / FastAPI / Uvicorn / `aiosqlite` / 官方 `mcp` SDK | 与宿主机直装 Hermes 同技术栈，零摩擦集成 MCP，单 SQLite 文件极易备份维护 |
| **部署方式** | 宿主机 `systemd` 服务（主推）+ `Dockerfile`（通用开源部署） | 贴合当前宿主机环境，同时保持通用 Hermes 客户端的易部署性 |

### 7.2 Monorepo 目录结构（规划）
```text
Talaria/
├── docs/
│   └── DESIGN.md               # 项目总体架构与产品设计文档（本文档）
├── server/                     # Talaria Server (FastAPI + SQLite + MCP Server)
│   ├── src/talaria_server/
│   │   ├── api/                # REST & SSE & WebSocket 路由
│   │   ├── hermes/             # Hermes api_server 与指令适配客户端
│   │   ├── mcp/                # Talaria MCP Server 工具实现
│   │   ├── db/                 # SQLite Schema、迁移与仓储层
│   │   └── spaces/             # Spaces 静态包托管与安全 Action 执行器
│   ├── pyproject.toml
│   └── Dockerfile
├── hermes-skill/               # 提供给 Hermes Agent 安装的 Talaria Skill（及可选 Gateway 适配插件）
└── app/                        # Flutter 跨端客户端
    ├── lib/
    │   ├── core/               # 网络/多地址探测、主题、本地库、同步引擎
    │   ├── openui/             # OpenUI Lang 流式解析器与 Flutter 原生组件目录
    │   └── features/           # chat / feed / goals / ideas / spaces / share / settings
    └── android/                # Kotlin 后台保活服务、原生通知、Share Intent、Glance 小部件
```

---

## 8. 分阶段实施路线图

### Phase 1：核心闭环（全面替代微信，每天爽用）
- **服务端**：搭建 `Talaria Server`（FastAPI + SQLite + WSS 事件流），打通宿主机 Hermes `api_server`、全量 Slash 指令透传，以及首批 MCP 工具（`talaria_send_message`、`talaria_publish_feed`）。
- **Android 客户端**：
  - 侧边栏导航 + 打开即进的单一连续主 Chat（支持深/浅色模式、自定义助手头像与名字）。
  - 富文本体验：Markdown、横滑/全屏表格、高亮代码块、图片/文件收发、可折叠工具状态胶囊、`/` 指令自动补全、上下文压缩/新段落分割线。
  - **OpenUI 原生渲染器 v1**：支持首批高频交互卡片（确认按钮、单选/多选、指标卡、链接卡、列表卡）。
  - **Kotlin 后台保活服务 + 原生通知提醒 + 断线补拉**（零第三方推送）。
  - **Android 系统分享接收（Share Sheet）**：一键把链接、文字、图片、文件发给 Hermes。
  - **Feed 动态页 v1**：展示定时任务与主动信息流，支持一键引用到主对话。

### Phase 2：个人助手进化（目标、灵感与桌面生态）
- **Goals 模块**：活跃目标追踪、分类对话共建、里程碑与 Hermes 主动定期回访提醒。
- **Ideas 模块**：双向灵感池（用户速记/系统分享 + Hermes 结合 Hindsight 主动提案），支持一键转化。
- **Android 桌面小部件（Jetpack Glance）**：快捷开口/速记、最新动态、今日目标三款小部件。
- **多地址自动切换**：局域网直连、Tailscale、外网穿透智能切换优化。

### Phase 3：无限扩展与跨端（Spaces 迷你应用 + 桌面/iOS）
- **Spaces 双引擎**：上线 OpenUI 声明式空间 + 沙盒 Web Mini-App 空间（`window.talaria` 桥接 + Hermes 自动创建/迭代空间 Skill），以 HomeLab 监控面板作为首个标杆空间验证。
- **OpenUI 渲染器 v2**：扩展图表、轻量表单、多标签页等高阶组件。
- **跨端适配**：桌面端（Windows / macOS / Linux）常驻侧边栏布局适配与打包，后续按需推进 iOS 端。

---

## 9. 进入 Phase 1 开发前的技术核验清单

在正式动手写第一行代码前，建议先在当前 HomeLab 宿主机上花 5 分钟确认以下三项环境细节，以便后端适配层一次写准：
1. **Hermes 版本与 `api_server` 端点核验**：确认当前宿主机安装的 Hermes 版本是否已启用 `API_SERVER_ENABLED=true`，以及 `/v1/responses`、工具进度 SSE 事件与 `/api/commands` 的实际返回格式（决定是否需要同步编写极薄的 Gateway 指令桥接插件）。
2. **MCP 接入方式核验**：确认当前 Hermes 配置（`~/.hermes/config.yaml`）支持的 MCP 传输模式（Streamable HTTP / SSE / stdio），使 `Talaria MCP Server` 直接采用原生最稳的方式挂载。
3. **Android 机型与本地开发环境**：确认日常主力 Android 机型/系统版本（方便针对性优化前台服务保活文案与通知渠道），以及开发机的 Flutter / Android SDK 环境是否就绪。
