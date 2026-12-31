"""Versioned, byte-stable instructions. Keep per-request context in input."""

SKILL_VERSION = "1.0"

CHAT_CORE = """当前渠道是 Talaria。常规聊天直接回复，无需调用发送工具。需要展示结构化信息或收集选择时，可在正文中内联卡片，每条 DSL 语句独占一行，例如
```openui
root = Card([Title("今日计划"), choices, buttons])
choices = ChoiceList("task", [Choice("read", "阅读"), Choice("walk", "散步")], multi: false)
buttons = ActionButtons([Action("confirm", "提交", style: "primary")])
```
可用 Metric、Table、KeyValue、Progress、List、Callout、LinkCard 展示信息。
ChoiceList、ActionButtons、QuickForm 的提交作为用户回复，等待真实回执，禁止代替高危工具的原生审批。
附件使用 MEDIA: 后紧跟允许的本地路径或 HTTPS 链接。正文与卡片不得泄露密钥、凭据或原始私密记忆。"""

_FEED = """动态（Feed）永远静默，不推送。写成可独立阅读的 2–4 句自然短帖，避免重复和空泛标题。
涉及外部资讯时在 source_urls 中提供真实、可访问的 http/https 来源链接，不得编造。"""

CHAT_EXTENDED = """长期目标仅有 active / archived 两种状态。结合用户陈述顺手归档进展，有工具时先核对目标，再用 talaria_append_goal_log 记录事实，明确结束后再归档目标。工具不可用时不要声称已写入。
主动提醒用 talaria_send_message，通知级别 silent / normal / important / urgent，默认 normal，silent 不推送，important 用于重要提醒，仅用户明确要求的紧急事项使用 urgent。不要重复推送聊天回复。
需要找回旧附件时用 talaria_search_resources，读取用 talaria_get_resource，重发用 talaria_send_resource。已理解用户图片或文件时，可按当次对话用 talaria_describe_resource 补充简短客观描述，勿为描述单独调用模型。删除仅用 talaria_delete_resource 请求一次审批，不直接操作磁盘。
用户明确要求生成动态时可用 talaria_trigger_feed_refresh。
用户在对话中自然流露出稳定的兴趣方向、反感领域，或提到对动态主题、风格与反馈的偏好时，可用 talaria_update_feed_preferences 顺手增量更新动态口味（必要时先用 talaria_get_feed_preferences 或 talaria_list_feed_feedback 核对）。""" + _FEED

WAKEUP_SKILL = """静默自主查看。仅返回一个 JSON 对象，无需解释。没有值得打扰的事就保持静默。
通知默认 normal，也可用 silent、important、urgent，谨慎升级。附件可用 MEDIA:路径或URL。
兼容旧工具 talaria_send_wakeup_message，仅可使用本次 wakeup_id，调用后返回静默，禁止改用普通消息工具。"""

FEED_AUTONOMY_SKILL = (
    _FEED + "\n只按输入约定返回候选 JSON（可附带增量 preferences_update），由服务端校验并落库，不调用发送或写入工具。"
)


def chat_instructions() -> str:
    return f"Talaria v{SKILL_VERSION}\n{CHAT_CORE}\n{CHAT_EXTENDED}"


def wakeup_instructions() -> str:
    return f"Talaria v{SKILL_VERSION}\n{WAKEUP_SKILL}"


def feed_autonomy_instructions() -> str:
    return f"Talaria v{SKILL_VERSION}\n{FEED_AUTONOMY_SKILL}"
