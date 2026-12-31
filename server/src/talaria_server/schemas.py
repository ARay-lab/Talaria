from __future__ import annotations

import re
from typing import Any, Literal
from urllib.parse import urlsplit
from zoneinfo import ZoneInfo

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

VALID_NOTIFY_LEVELS = {"silent", "normal", "important", "urgent"}


_HHMM_RE = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")
_ATTACHMENT_PATH_PREFIX = "/api/v1/attachments/"

_TOPIC_SYNONYMS: dict[str, str] = {
    "ai": "ai",
    "人工智能": "ai",
    "大模型": "ai",
    "llm": "ai",
    "artificial intelligence": "ai",
    "health": "health",
    "健康": "health",
    "养生": "health",
    "wellness": "health",
    "医疗": "health",
    "睡眠": "health",
    "sleep": "health",
    "tech": "tech",
    "technology": "tech",
    "技术": "tech",
    "科技": "tech",
    "编程": "tech",
    "开发": "tech",
    "code": "tech",
    "dev": "tech",
    "finance": "finance",
    "财经": "finance",
    "金融": "finance",
    "理财": "finance",
    "投资": "finance",
    "sport": "sport",
    "sports": "sport",
    "运动": "sport",
    "健身": "sport",
    "fitness": "sport",
    "跑步": "sport",
    "life": "life",
    "生活": "life",
    "日常": "life",
    "家庭": "life",
    "reading": "reading",
    "阅读": "reading",
    "读书": "reading",
    "book": "reading",
    "news": "news",
    "资讯": "news",
    "新闻": "news",
    "homelab": "homelab",
    "server": "homelab",
    "服务器": "homelab",
    "运维": "homelab",
    "infra": "homelab",
    "docker": "homelab",
    "food": "food",
    "美食": "food",
    "饮食": "food",
    "食谱": "food",
    "recipe": "food",
    "travel": "travel",
    "旅行": "travel",
    "旅游": "travel",
    "work": "work",
    "工作": "work",
    "职场": "work",
    "career": "work",
    "learn": "learn",
    "learning": "learn",
    "study": "learn",
    "学习": "learn",
    "课程": "learn",
}


def normalize_topic(value: Any) -> str | None:
    """Normalize a Feed topic label for storage, aggregation and muted matching."""
    if value is None:
        return None
    if not isinstance(value, str):
        value = str(value)
    cleaned = re.sub(r"\s+", " ", value.strip()).lower()
    if not cleaned:
        return None
    mapped = _TOPIC_SYNONYMS.get(cleaned)
    if mapped:
        return mapped
    underscored = cleaned.replace("_", " ").replace("-", " ")
    underscored = re.sub(r"\s+", " ", underscored).strip()
    if underscored in _TOPIC_SYNONYMS:
        return _TOPIC_SYNONYMS[underscored]
    return cleaned


def normalize_feed_media(media: list[dict[str, Any]] | None) -> list[dict[str, Any]] | None:
    """Validate and copy Feed media items with safe URL schemes only."""
    if media is None:
        return None
    if not isinstance(media, list):
        raise ValueError("media must be a list")
    normalized: list[dict[str, Any]] = []
    for index, raw in enumerate(media):
        if not isinstance(raw, dict):
            raise ValueError(f"media[{index}] must be an object")
        item = dict(raw)
        url = item.get("url")
        if not isinstance(url, str) or not url.strip():
            raise ValueError(f"media[{index}].url is required")
        url = url.strip()
        parsed = urlsplit(url)
        if url.startswith("/") and not url.startswith("//"):
            if (
                parsed.scheme
                or parsed.netloc
                or not parsed.path.startswith(_ATTACHMENT_PATH_PREFIX)
                or len(parsed.path) <= len(_ATTACHMENT_PATH_PREFIX)
                or ".." in parsed.path.split("/")
            ):
                raise ValueError(
                    "media url must use http://, https://, or /api/v1/attachments/ paths"
                )
        elif parsed.scheme.lower() not in {"http", "https"} or not parsed.netloc:
            raise ValueError(
                "media url must use http://, https://, or /api/v1/attachments/ paths"
            )
        item["url"] = url
        normalized.append(item)
    return normalized


def normalize_source_urls(value: Any) -> list[str]:
    """Validate and deduplicate clickable source URLs while preserving order."""
    if value is None:
        return []
    if isinstance(value, str):
        value = [value]
    if not isinstance(value, list):
        raise ValueError("source_urls must be a list of http(s) URLs")
    result: list[str] = []
    for index, raw in enumerate(value):
        if not isinstance(raw, str):
            raise ValueError(f"source_urls[{index}] must be a string")
        cleaned = raw.strip()
        if not cleaned:
            continue
        parsed = urlsplit(cleaned)
        if parsed.scheme.lower() not in {"http", "https"} or not parsed.netloc or not parsed.hostname:
            raise ValueError("source_urls entries must use http:// or https://")
        if cleaned not in result:
            result.append(cleaned)
    return result


class RequestIdentity(BaseModel):
    client_request_id: str | None = Field(default=None, min_length=1, max_length=128)


class MessageSearch(BaseModel):
    model_config = ConfigDict(str_strip_whitespace=True, extra="forbid")
    query: str = Field(min_length=1, max_length=200)
    before_id: int | None = Field(default=None, ge=1, le=9223372036854775807)
    limit: int = Field(default=20, ge=1, le=50)


class MessageCreate(RequestIdentity):
    interrupt_turn_id: int | None = Field(default=None, ge=1)
    text: str = ""
    quote_ref: dict[str, Any] | None = None
    attachment_ids: list[str] = Field(default_factory=list)
    source_type: str = "user"

    @model_validator(mode="after")
    def require_content(self) -> "MessageCreate":
        if not self.text.strip() and not self.attachment_ids:
            raise ValueError("text or attachments required")
        return self


class TurnReorder(BaseModel):
    model_config = ConfigDict(extra="forbid")
    turn_ids: list[int] = Field(default_factory=list, max_length=500)

    @field_validator("turn_ids", mode="before")
    @classmethod
    def valid_turn_ids(cls, value: Any) -> list[int]:
        if value is None:
            return []
        if not isinstance(value, (list, tuple)):
            raise ValueError("turn_ids must be a list of positive integers")
        result: list[int] = []
        for raw in value:
            if isinstance(raw, bool) or not isinstance(raw, int) or raw <= 0:
                raise ValueError("turn_ids must be a list of positive integers")
            if raw not in result:
                result.append(raw)
        return result


class TurnApprovalCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    decision: str = Field(pattern=r"^(allow_once|allow_session|deny|choice-[0-9]+|skip)$")
    approval_id: str | None = Field(default=None, min_length=1, max_length=256)
    request_id: str | None = Field(default=None, min_length=1, max_length=256)

    def resolved_request_id(self) -> str:
        ids = {value.strip() for value in (self.request_id, self.approval_id) if value is not None}
        if len(ids) != 1 or "" in ids:
            raise ValueError("请提供唯一且非空的审批请求编号")
        return ids.pop()


class CommandExec(BaseModel):
    command: str

    @field_validator("command")
    @classmethod
    def valid_command(cls, value: str) -> str:
        stripped = value.strip()
        if not stripped.startswith("/") or len(stripped) <= 1:
            raise ValueError("command must start with '/'")
        if len(stripped.splitlines()) > 1:
            raise ValueError("请分开发送多条指令")
        return value


class InteractionCreate(RequestIdentity):
    card_id: str = Field(min_length=1)
    message_id: int | None = None
    feed_item_id: int | None = None
    action_id: str | None = None
    payload: dict[str, Any] = Field(default_factory=dict)
    values: dict[str, Any] | None = None

    @model_validator(mode="after")
    def require_action(self) -> "InteractionCreate":
        action_ok = bool(self.action_id and self.action_id.strip())
        payload_ok = bool(self.payload) or bool(self.values)
        if not action_ok and not payload_ok:
            raise ValueError("action_id or payload required")
        return self

    def stored_payload(self) -> dict[str, Any]:
        data = dict(self.payload)
        if self.values is not None:
            data["values"] = self.values
        return data


class FeedCreate(BaseModel):
    title: str
    summary: str = ""
    content_md: str = ""
    openui_dsl: str | None = None
    media: list[dict[str, Any]] | None = None
    attachment_ids: list[str] | None = None
    source_tag: str = "agent"
    priority: Literal["low", "normal", "important"] = "normal"
    topic: str | None = None
    notify_level: Literal["silent", "normal", "important", "urgent"] = "silent"
    source_urls: list[str] | None = None

    @field_validator("title")
    @classmethod
    def title_not_blank(cls, value: str) -> str:
        if not value.strip():
            raise ValueError("title required")
        return value.strip()

    @field_validator("media")
    @classmethod
    def safe_media_urls(cls, value: list[dict[str, Any]] | None) -> list[dict[str, Any]] | None:
        return normalize_feed_media(value)

    @field_validator("topic")
    @classmethod
    def normalize_topic_field(cls, value: str | None) -> str | None:
        return normalize_topic(value)

    @field_validator("source_urls")
    @classmethod
    def safe_source_urls(cls, value: list[str] | None) -> list[str] | None:
        return normalize_source_urls(value)


class FeedPatch(BaseModel):
    is_read: bool | None = None
    is_starred: bool | None = None
    is_archived: bool | None = None
    feedback: Literal["like", "dislike"] | None = None
    expected_feedback_rev: int | None = Field(default=None, ge=0, le=9223372036854775807)
    client_id: str | None = Field(default=None, min_length=1, max_length=128)
    client_seq: int | None = Field(default=None, ge=1, le=9223372036854775807)

    @model_validator(mode="after")
    def pair_client_order(self) -> "FeedPatch":
        if (self.client_id is None) != (self.client_seq is None):
            raise ValueError("client_id and client_seq must be provided together")
        return self


class FeedFeedback(BaseModel):
    model_config = ConfigDict(extra="forbid")
    feedback: Literal["like", "dislike"] | None
    expected_feedback_rev: int | None = Field(default=None, ge=0, le=9223372036854775807)
    client_id: str | None = Field(default=None, min_length=1, max_length=128)
    client_seq: int | None = Field(default=None, ge=1, le=9223372036854775807)

    @model_validator(mode="after")
    def pair_client_order(self) -> "FeedFeedback":
        if (self.client_id is None) != (self.client_seq is None):
            raise ValueError("client_id and client_seq must be provided together")
        return self


class FeedReadBatch(BaseModel):
    model_config = ConfigDict(extra="forbid")

    item_ids: list[int] = Field(default_factory=list, max_length=500)

    @field_validator("item_ids")
    @classmethod
    def valid_item_ids(cls, value: list[int]) -> list[int]:
        return [int(item) for item in value if isinstance(item, int) and not isinstance(item, bool) and item > 0]


class FeedAutonomyPatch(BaseModel):
    model_config = ConfigDict(extra="forbid")

    enabled: bool


def _normalize_goal_status(value: Any) -> Any:
    if isinstance(value, str):
        cleaned = value.strip().lower()
        if cleaned == "completed":
            return "archived"
        return cleaned
    return value


class GoalCreate(BaseModel):
    title: str
    description: str = ""
    parent_id: int | None = Field(default=None, ge=1)
    allow_proactive: bool = True
    progress: float | None = None
    status: Literal["active", "archived"] = "active"

    @field_validator("status", mode="before")
    @classmethod
    def compat_goal_status(cls, value: Any) -> Any:
        return _normalize_goal_status(value)

    @field_validator("title")
    @classmethod
    def title_not_blank(cls, value: str) -> str:
        cleaned = value.strip()
        if not cleaned:
            raise ValueError("title required")
        return cleaned


class GoalPatch(BaseModel):
    title: str | None = None
    description: str | None = None
    status: Literal["active", "archived"] | None = None
    allow_proactive: bool | None = None
    progress: float | None = None

    @field_validator("status", mode="before")
    @classmethod
    def compat_goal_status(cls, value: Any) -> Any:
        return _normalize_goal_status(value)

    @field_validator("title")
    @classmethod
    def title_not_blank(cls, value: str | None) -> str | None:
        if value is None:
            return value
        cleaned = value.strip()
        if not cleaned:
            raise ValueError("title required")
        return cleaned


class GoalLogCreate(BaseModel):
    content_md: str
    entry_type: Literal["note", "milestone", "adjustment", "review"] = "note"
    author: Literal["user", "agent"] = "user"

    @field_validator("content_md")
    @classmethod
    def content_not_blank(cls, value: str) -> str:
        if not value.strip():
            raise ValueError("content_md required")
        return value


class GoalLogPatch(BaseModel):
    content_md: str | None = None
    entry_type: Literal["note", "milestone", "adjustment", "review"] | None = None

    @field_validator("content_md")
    @classmethod
    def content_not_blank(cls, value: str | None) -> str | None:
        if value is None:
            return value
        if not value.strip():
            raise ValueError("content_md required")
        return value


class ShareRequest(RequestIdentity):
    target: Literal["chat", "space"] = "chat"
    text: str = ""
    url: str | None = None
    note: str | None = None
    attachment_ids: list[str] = Field(default_factory=list)
    space_id: int | None = None

    @model_validator(mode="after")
    def require_content(self) -> "ShareRequest":
        if not any(
            [self.text.strip(), (self.url or "").strip(), (self.note or "").strip(), self.attachment_ids]
        ):
            raise ValueError("share content required")
        return self


class AssistantPatch(BaseModel):
    name: str | None = None
    avatar_url: str | None = None


class ThemePatch(BaseModel):
    mode: Literal["system", "light", "dark"] | None = None


class ProfilePatch(BaseModel):
    assistant: AssistantPatch | None = None
    theme: ThemePatch | None = None


class WakeupConfigPatch(BaseModel):
    model_config = ConfigDict(extra="forbid")

    enabled: bool | None = None
    timezone: str | None = None
    quiet_start: str | None = None
    quiet_end: str | None = None
    max_wakeups_per_day: int | None = Field(default=None, ge=1, le=20)
    # Legacy client compatibility; translated by WakeupService.update_config.
    max_wakeups_per_half_day: int | None = Field(default=None, ge=1, le=10)
    max_messages_per_day: int | None = Field(default=None, ge=1, le=20)
    cooldown_hours: float | None = Field(default=None, ge=0.5, le=24.0)
    probability: float | None = Field(default=None, ge=0.05, le=1.0)
    recent_chat_grace_minutes: int | None = Field(default=None, ge=0, le=240)
    custom_prompt: str | None = Field(default=None, max_length=4000)

    @field_validator("timezone")
    @classmethod
    def valid_timezone(cls, value: str | None) -> str | None:
        if value is None:
            return value
        cleaned = value.strip()
        if not cleaned:
            raise ValueError("timezone 必须为有效的 IANA 时区")
        try:
            ZoneInfo(cleaned)
        except Exception as exc:  # noqa: BLE001
            raise ValueError(f"无效的时区: {cleaned}") from exc
        return cleaned

    @field_validator("quiet_start", "quiet_end")
    @classmethod
    def valid_clock(cls, value: str | None) -> str | None:
        if value is None:
            return value
        if not _HHMM_RE.match(value):
            raise ValueError("时间必须为 HH:MM 格式")
        return value

    @model_validator(mode="after")
    def reject_explicit_nulls(self) -> "WakeupConfigPatch":
        for name in self.model_fields_set:
            if getattr(self, name) is None:
                raise ValueError(f"{name} 不能为空")
        return self


class WakeupTriggerRequest(RequestIdentity):
    model_config = ConfigDict(extra="forbid")

    dry_run: bool = False
    force: bool = False
