from __future__ import annotations

from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator


class RequestIdentity(BaseModel):
    client_request_id: str | None = Field(default=None, min_length=1, max_length=128)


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
    media: list[dict[str, Any]] = Field(default_factory=list)
    source_tag: str = "agent"
    priority: Literal["low", "normal", "important"] = "normal"
    topic: str | None = None
    notify_level: Literal["silent", "normal", "important", "urgent"] = "silent"

    @field_validator("title")
    @classmethod
    def title_not_blank(cls, value: str) -> str:
        if not value.strip():
            raise ValueError("title required")
        return value.strip()

    @field_validator("topic")
    @classmethod
    def normalize_topic(cls, value: str | None) -> str | None:
        if value is None:
            return None
        cleaned = value.strip()
        return cleaned or None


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
