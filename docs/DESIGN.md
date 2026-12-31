# Talaria — 独立 Hermes Agent 个人助手客户端设计文档

> **项目代号**：Talaria（赫尔墨斯的飞鞋）  
> **文档状态**：v1.2 同步（对齐主线 v1.1 已落地实现：内联 OpenUI、高危工具审批、随机唤醒、动态自主生成与长期目标库）  
> **目标平台**：Android 优先（原生流畅 + 桌面小部件），架构天然支持未来扩展至 Web / 桌面端 / iOS  
> **部署环境**：自托管 HomeLab（主推宿主机 `systemd` 直装以与 Hermes 同机无缝集成，同时兼容 Docker 通用部署）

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
- 通过宿主机本地开启的 Hermes `api_server`（默认 `127.0.0.1:8642`）对接；自动探测 `GET /v1/capabilities`，支持交互式 runs 时优先走 `POST /v1/runs` + `GET /v1/runs/{id}/events` + `POST /v1/runs/{id}/approval` 承接高危工具实时审批，否则平滑降级至 `POST /v1/responses` SSE。
- 完整解析并转发 Hermes 的工具执行进度事件（`response.output_item.added/done`、`hermes.tool.progress`）与高危审批事件（`approval.request` / `approval.resolved`），在客户端渲染为可折叠的执行状态胶囊与输入框上方的实时审批 Dock。
- 常规对话中支持直接输出内联 ```` ```openui ```` 卡片以及 `MEDIA:` 附件标记，由 `Talaria Server` 自动解析、提取与托管。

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
| `talaria_send_message` | 主动发送一条消息到主对话流（负责所有需要即时触达的强提醒、紧急告警、到点约定提醒与长任务完成汇报） | 写入主对话 + 按需普通/强系统通知，支持附带 OpenUI 交互卡片与 `MEDIA:` 媒体 |
| `talaria_send_wakeup_message` | 随机唤醒（自主查看窗口）专用消息工具（携带 `wakeup_id` 校验） | 在静默时段/配额/活跃聊天保护下写入单条主动问候消息 |
| `talaria_publish_feed` | 发布一条异步产出短帖卡片到 Feed（定时简报、个性化短文、非紧急巡检汇总，支持 `topic`、`source_urls`、`attachment_ids`/`media`） | 写入 Feed 列表 + 自动封面抓取 + 未读计数，**始终绝对静默不弹通知** |
| `talaria_list_feed_feedback` / `talaria_get_feed_preferences` / `talaria_update_feed_preferences` | 读取按主题汇总的「喜欢 / 不感兴趣」反馈，并增量维护零维护动态口味档案（`boost_topics` / `muted_topics` / `style_notes`） | 持续校准动态自主生成与定时简报的内容口味 |
| `talaria_trigger_feed_refresh` | 用户在主对话中显式要求生成新动态时异步触发后台生成（1–5 条） | 立即返回不阻塞对话，后台静默落库并受每日硬上限保护 |
| `talaria_list_goals` / `talaria_get_goal` / `talaria_upsert_goal` / `talaria_append_goal_log` | 读取或维护长期目标与两层小步子（`active` / `archived`），追加时间线进展日志 | 同步更新 Goals 页面，并向主对话、动态与随机唤醒提供轻量目标上下文（**不内置提醒调度**） |
| `talaria_list_ideas` / `talaria_propose_idea` / `talaria_update_idea`（规划中） | 读取待选/已划掉提案、结合记忆与目标提出可执行点子，或回写执行结果 | 写入 Ideas 提案池（带可执行意图与过期时间）；用户点击后触发 Hermes 执行并展示进度 |
| `talaria_manage_space` / `talaria_space_kv_get` / `talaria_space_kv_set`（规划中） | 创建、更新或发布一个 Space（OpenUI 声明或 Web Mini-App 包）并读写隔离 KV | 侧边栏动态新增/更新专属空间，承接监控面板、打卡器、收件箱等具体工具需求 |

> **可选增强**：如希望保留现有 Hermes `cron` 任务而不修改其提示词，可在 `~/.hermes/plugins/` 中放置一个极薄的 `talaria` Gateway Platform Adapter，将静默类简报转交 `Talaria Server` 的 Feed 接口，将需要即时触达的提醒/告警转交 `talaria_send_message`。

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
      1. **对话（Chat）** — 默认主视图（实时交流 + 强触达通道）
      2. **动态（Feed）** — 静默异步产出流，显示未读数
      3. **点子（Ideas）** — AI 可执行提案池，显示待选提案数
      4. **目标（Goals）** — 长期锚点与进展日志，显示进行中数量
      5. **我的空间（Spaces）** — 直接列出常用专属空间快捷入口（含收件箱等）+ `+ 新建空间`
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
  - 在任意 App 点击“分享 → Talaria”后，弹出简洁的半屏底部面板（展示分享内容预览 + 可选一句话附言输入框），收敛为两个职责清晰的去向（**不混入 AI 产出的动态，也不塞进 AI 提案的点子池**）：
    1. **发给助手（Chat）**：立即送入主对话流（支持后台发送并留在原 App，或发送并打开对话），由 Hermes 直接阅读、总结或按指示归档到外部笔记/知识库。
    2. **存入空间（Spaces）**：直接归档到默认「收件箱」或指定 Space（如“稍后阅读”、“购物对比”）。

### 4.4 五大模块边界：动态（Feed）、点子（Ideas）、目标（Goals）与空间（Spaces）

为了避免 Talaria 沦为“监控箱 + 备忘录 + OKR 软件”的拼装，五大模块严格按 **「是否打扰用户」×「谁来主导」** 切分职责——每个模块只做普通效率工具无法替代、必须依赖 Agent 与长期记忆完成的事：

| 模块 | 一句话定位 | 谁主导 | 通知策略 | 边界约束 |
| :--- | :--- | :--- | :--- | :--- |
| **主对话（Chat）** | 实时沟通 + **强触达通道** | 双向 | 按需提醒 / 紧急强提醒 | 正常聊天、紧急告警、到点约定提醒、长任务完成汇报 |
| **动态（Feed）** | **安静的异步产出流** | AI → 人 | **默认绝对静默** | 定时简报、个性化短文、非紧急巡检汇总；**不放**紧急告警和用户分享 |
| **点子（Ideas）** | **一键开干的 AI 提案池** | AI → 人 | 静默 | AI 提议“可以帮你做”的可交付事项（点下真执行）；**不做**用户备忘录 |
| **目标（Goals）** | **长期锚点 + 陪伴日志** | 人定方向，AI 陪跑 | 无独立通知 | 长期方向、子目标、进展日志；**不内置**定时提醒调度器 |
| **空间（Spaces）** | **具体工具与数据容器** | AI 生成，人使用 | 无 | 监控面板、打卡器、稍后阅读收件箱、对比清单等重工具 |

- **Feed（动态 · 静默异步产出流）**：
  - **内容定位**：承接 Hermes 异步产出的慢阅读内容——包括每日/周期简报、结合网上信息 + 个人兴趣 + 近期对话 + 活跃目标为你撰写的短文、以及非紧急巡检汇总。所有**需要立刻打扰用户的告警与提醒统一走主对话 `talaria_send_message`**，用户自己通过系统分享保存的链接走「空间/收件箱」或「发给助手」，不污染动态流。
  - **绝对静默**：新内容安安静静出现在动态页，**默认不弹系统通知**，仅在导航处呈现轻量未读数。
  - **阅读与口味回流**：卡片在列表中优先呈现标题、摘要与轻量 OpenUI 卡片，长文点击进入详情页阅读；每条支持 **「喜欢」「不感兴趣（删除）」「和助手聊聊」**（切回主 Chat 挂起引用条）。其中「喜欢 / 不感兴趣」会持久化并回传给 Hermes / Hindsight，持续调优后续内容口味。
  - **自然语言调方向**：顶部保留快捷输入条（如“调整动态方向，例如：多写健康美食、早报精简到 5 条…”），带入主对话让 Hermes 调整内容偏好与简报风格。
- **Ideas（点子 · AI 单向可执行提案池）**：
  - **单向提议，不做备忘录**：纯粹由 Hermes 结合 Hindsight 记忆、近期对话与活跃目标主动提出“**可以帮你做完的事情**”（例如“做一个晚餐记录 Space”、“把上周聊的几个方案整理成对比表”、“规划一次周末出游”）。用户自己的随手记与碎片链接交给专门笔记工具、主对话或空间收件箱，不混入点子池。
  - **点下去就真的开始做**：每张点子卡片绑定明确的执行意图（`action_prompt`）。用户点「去做吧」后，直接提交给 Hermes 后台执行，并在卡片上实时呈现执行进度（运行中 / 已完成），完成后可一键直达对话交付结果或新创建的 Space。
  - **自动代谢、零积压负担**：不喜欢的卡片支持**长按划掉（Dismiss）**并记录负反馈供 Hermes 学习；卡片自带过期时间（`expires_at`，如默认 7 天），过期未采纳自动清理，不变成压迫感十足的任务清单。用户也可以随时在主对话里说“给我想几个点子”即时触发生成。
- **Goals（目标 · 长期锚点与陪伴日志）**：
  - **极简反焦虑状态**：目标承载想长期推进的事（如「控制体重」「长期写作」），**仅保留「进行中（`active`）」和「已归档（`archived`）」两种状态**（接口兼容旧版 `completed` 输入并映射为 `archived`）。想休息或暂缓时无需删除，也不设“暂停/失败/逾期”状态，只需归档或暂停对应的外部提醒。
  - **进展日志 + 子目标拆分（弱化硬性进度条）**：核心是按时间线沉淀的**进展日志（Goal Logs）**（比如哪天晚餐吃了什么、有没有散步、阶段复盘）以及**大目标拆成小目标（子目标）**；数值进度条设为可选项，仅适合量化目标时使用。
  - **创建与联动**：点 `+` 切回主 Chat 进行对话式共建，聊清方向后由 Hermes 调用 MCP 落库。目标不仅给人看，更作为 **Hermes 的显性长期上下文**——自动影响动态选题与点子提案。
  - **彻底解耦自动调度**：**目标本身不会自动干活、不内置定时调度器**。定时提醒与周期复盘完全由用户与 Hermes 另行约定的 `cron` 任务或外部待办提醒工具负责，避免目标字段与真实调度状态脱节。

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
     - `urgent_alerts`：紧急告警与强提醒（主对话 `talaria_send_message`，响铃 + 震动 + 悬浮横幅）
     - `proactive_chat`：助手主动消息与约定提醒（主对话 `talaria_send_message`，标准提醒 + 支持通知栏快捷操作）
     - `feed_updates`：动态异步产出（**默认静默不弹窗**，仅更新未读计数；渠道保留作用户显式开启时可选）
     - `connection_service`：保活常驻通道（最低优先级，用户可在系统设置中完全静默隐藏）
2. **可靠兜底通道（事件序列号 + WorkManager）**：
   - 服务端所有下发事件均带单调递增 `event_id`；客户端重连或通过 `WorkManager` 周期唤醒时携带 `last_event_id` 拉取增量，确保断网、进地铁或偶发杀后台后**零漏报**。
3. **一次性系统权限引导**：
   - App 内置简洁的“保活健康检查页”，引导用户一次性完成 Android 电池优化白名单（无限制）与通知权限配置。

### 5.2 多地址智能连接
客户端支持配置多个服务端 Endpoint（例如：局域网地址 `http://192.168.x.x:8765`、Tailscale 地址、VPS 内网穿透 HTTPS 地址），按优先级自动探测连通性并无感切换，保障在家毫秒级直连、外出稳定穿透。

### 5.3 Android 桌面小部件（Jetpack Glance）
由原生 Kotlin 后台服务实时驱动更新，规划三款高价值小部件：
1. **快捷开口小部件**：桌面一键直达主对话输入框，快速发消息或丢一段想法给 Hermes 处理。
2. **最新动态 / 助手状态小部件**：展示最新一条动态摘要或助手当前后台任务状态（如正在执行的点子/长任务进度）。
3. **长期目标小部件**：展示置顶的 1~3 个进行中目标与最近一条进展，支持一键补记进展日志。

---

## 6. 核心数据模型与通信协议概览

### 6.1 服务端核心数据表（SQLite WAL）
- `messages`：主对话连续时间线（`id`, `segment_id`, `role`, `content_md`, `openui_dsl`, `tool_trace_json`, `quote_ref_json`, `source_type` [user/agent/proactive/system/share], `created_at`）
- `context_segments`：上下文段落记录（对应 `/new` 与 `/compact` 产生的 Hermes session 映射与视觉分割线）
- `attachments`：图片与文件元信息及本地存储路径（含缩略图）
- `feed_items`：静默异步动态流（`id`, `title`, `summary`, `content_md`, `openui_dsl`, `media_json`, `source_tag`, `priority`, `is_read`, `feedback` [`like`/`dislike`/null], `is_archived`, `created_at`, `updated_at`）
- `goals`：长期目标主表（`id`, `parent_id` [支持大目标拆子目标], `category`, `title`, `description`, `status` [`active`/`archived`], `progress` [可空，仅量化型目标使用], `allow_proactive`, `created_at`, `updated_at`；**不内置调度字段**）
- `goal_logs`：目标时间线进展日志（`id`, `goal_id`, `content_md`, `author` [`user`/`agent`], `entry_type` [`note`/`milestone`/`adjustment`/`review`], `created_at`）
- `turns` & `turn_approvals`：服务端持久化的回合队列、排队顺序（`queue_order`）、上游运行标识（`response_id`）及高危工具审批记录
- `wakeup_state` / `wakeup_logs` / `wakeup_manual_receipts`：随机唤醒状态、历史日志与手动触发幂等凭证
- `feed_autonomous_runs` & `app_settings`：动态自主生成执行记录、零维护口味档案、随机唤醒配置与段级上下文注入标记
- `ideas`：AI 单向可执行提案池（`id`, `title`, `pitch`, `reason`, `action_prompt`, `status` [`proposed`/`running`/`done`/`dismissed`/`expired`], `turn_id` [关联执行中的后台回合], `result_ref` [产出消息或 Space 引用], `expires_at`, `created_at`, `updated_at`）
- `spaces` & `space_kv`：空间元数据（`type` [openui/webapp/external], `bundle_path`, `icon`, `pinned`, `order`）及各空间隔离的 KV/JSON 数据存储
- `events`：全局有序事件日志（`event_id`, `type`, `payload_json`, `created_at`），支撑 WSS 推送与断线游标补拉

### 6.2 Client ↔ Talaria Server 协议
- **鉴权**：Bearer Token（长期设备 Token，HTTPS/WSS 传输；内网穿透场景强制 HTTPS）。
- **REST API（`/api/v1/...`）**：
  - 会话与消息：`GET /messages`、`POST /messages`（SSE 流式回复）、`POST /messages/stop`、`GET /commands`、`POST /commands/exec`
  - 卡片交互：`POST /interactions`（回传 OpenUI 交互卡片按钮/表单动作）
  - 媒体与分享：`POST /attachments`、`POST /share`
  - 业务模块：`/feed`（含偏好反馈 `/feed/{id}/feedback`）、`/goals`（含进展日志 `/goals/{id}/logs`）、`/ideas`（含一键执行 `/ideas/{id}/execute` 与划掉 `/ideas/{id}/dismiss`）、`/spaces`、`/spaces/{id}/kv`、`/spaces/{id}/actions`
  - 同步与配置：`GET /events?since={event_id}`、`GET /profile`（助手名称、头像、服务健康状态）
- **WebSocket（`/api/v1/ws?since={event_id}`）**：
  - 统一事件信封：`{ "event_id": 1024, "type": "chat.proactive | feed.created | goal.updated | idea.created | idea.updated | space.updated | task.status", "notify": { "level": "...", "title": "...", "body": "..." }, "payload": { ... } }`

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
│   │   ├── api/                # REST & SSE & WebSocket 路由（含 /api/v1/acp/probe）
│   │   ├── runtime/            # 运行时抽象与 Hermes ACP 客户端（动态 MCP、权限审批、原生指令）
│   │   ├── hermes/             # Hermes api_server HTTP 客户端与可选指令桥
│   │   ├── mcp/                # Talaria MCP Server 工具实现（11 工具）
│   │   ├── db/                 # SQLite Schema、迁移与仓储层
│   │   ├── channel_skill.py    # 服务端统一注入的版本化 Channel Skill
│   │   └── spaces/             # Spaces 静态包托管与安全 Action 执行器
│   ├── deploy/                 # 宿主机 systemd unit 示例
│   ├── pyproject.toml
│   └── Dockerfile
├── hermes-skill/               # 无痛接入说明与可选静态 MCP 配置模板（HTTP / 独立 Cron 用）
└── app/                        # Flutter 跨端客户端
    ├── lib/
    │   ├── core/               # 网络/多地址探测、主题、本地库、同步引擎
    │   ├── openui/             # OpenUI Lang 流式解析器与 Flutter 原生组件目录
    │   └── features/           # chat / feed / goals / ideas / spaces / share / settings
    └── android/                # Kotlin 后台保活服务、原生通知、Share Intent、Glance 小部件
```

---

## 8. 分阶段实施路线图与当前进展

### Phase 1（已完成）：核心闭环
- 服务端 FastAPI + SQLite WAL + WSS 事件流、Hermes `api_server` 对接、MCP Server、基础 Slash 指令与可选指令桥；
- Android Flutter 客户端（单时间线主对话、富文本/横滑表格/代码块/附件、工具状态胶囊、OpenUI v1 原生卡片、Kotlin 前台 WSS 保活与原生通知、Android 系统分享、Feed v1）。

### Phase 2（核心功能已上线，部分体验持续演进）
- **已上线**：
  - **静默 Feed 闭环与自主生成**：绝对静默、短帖化与原文链接、配图画廊与自动封面抓取、按主题「喜欢 / 不感兴趣」反馈、零维护口味档案、对话内异步触发刷新与定时自主生成；
  - **长期目标库（Goals）**：`active` / `archived` 双状态、两层子目标、时间线进展日志与对话/动态/唤醒联动上下文；
  - **随机唤醒（自主查看窗口）**：服务端定时预检、静默时段/冷却/配额/活跃聊天保护；
  - **常规对话内联 OpenUI + Composer Action Dock + Hermes 高危工具审批**：普通回复内联卡片、输入框上方统一交互与审批面板、消息队列排序与立即插队发送、`MEDIA:` 内联媒体提取；
  - **无痛零配置 Hermes 集成与宿主机 `systemd` 部署**：服务端统一注入版本化 Channel Skill（`channel_skill.py`）、原生 Hermes ACP 通道与动态 MCP 探活校验（无需编辑 `~/.hermes/config.yaml` 与 `~/.hermes/skills/`）、原生斜杠指令直通、权限与澄清卡交互、`outcome_unknown` 保守故障恢复及独立 `TALARIA_MCP_TOKEN` 隔离（已于宿主机实机验证通过）。
- **进行中 / 待完成**：
  - **Ideas 可执行提案池**、**Android 桌面小部件（Jetpack Glance）**、**多地址自动切换**、**统一资源库（#19）**、**Hermes 常用配置可视化（#85）**。

### Phase 3 与远期规划
- **Spaces 双引擎**：OpenUI 声明式空间 + 沙盒 Web Mini-App 空间（`window.talaria` 桥接），以 HomeLab 监控面板作为首个标杆空间验证。
- **OpenUI 渲染器 v2**：扩展图表、多标签页等高阶组件。
- **电脑 Web 端与多 Agent 适配**：提供面向电脑浏览器的 Talaria Web 客户端（#86），并在服务端运行时抽象基础上支持基于 ACP 等协议接入 Hermes 之外的其他 Agent（#87），后续按需推进桌面端与 iOS 端。
