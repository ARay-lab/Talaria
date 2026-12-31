"""Events and safe errors shared by Talaria and the ACP adapter."""
from dataclasses import dataclass
from typing import Any


class HermesError(RuntimeError):
    """Upstream error safe for display."""


class HermesApprovalConflict(HermesError):
    """Approval is no longer pending."""


class HermesStreamInterrupted(HermesError):
    """The result of a background run is unknown."""


@dataclass(slots=True)
class HermesEvent:
    kind: str
    text: str = ""
    tool_call_id: str | None = None
    tool_name: str | None = None
    arguments: str = ""
    output: str = ""
    response_id: str | None = None
    error: str | None = None
    approval: dict[str, Any] | None = None
