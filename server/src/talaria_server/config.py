from __future__ import annotations

import os
import re
import secrets
from dataclasses import dataclass, field
from pathlib import Path


def _bool_env(name: str, default: bool = False) -> bool:
    raw = os.getenv(name)
    if raw is None:
        return default
    return raw.strip().lower() in {"1", "true", "yes", "on"}


def _path_env(name: str, default: Path) -> Path:
    raw = os.getenv(name)
    return Path(raw).expanduser() if raw else default


@dataclass(slots=True)
class Settings:
    """Runtime configuration. All values can be overridden via environment variables."""

    talaria_token: str = field(default="talaria-dev-token", repr=False)
    host: str = "0.0.0.0"
    port: int = 8765
    database_path: Path = field(default_factory=lambda: Path("data/talaria.db"))
    attachments_dir: Path = field(default_factory=lambda: Path("data/attachments"))
    host_attachments_dir: Path | None = None
    wakeup_timeout_seconds: float = 3600.0
    assistant_name: str = "Hermes"
    assistant_avatar_url: str | None = None
    max_attachment_bytes: int = 100 * 1024 * 1024
    max_turn_attachment_bytes: int = 200 * 1024 * 1024
    max_turn_attachments: int = 20
    media_roots: list[Path] = field(default_factory=list)
    media_fetch_enabled: bool = True
    media_fetch_timeout_seconds: float = 6.0
    wakeup_scheduler_enabled: bool = True
    feed_autonomy_scheduler_enabled: bool = True
    feed_autonomy_timeout_seconds: float = 3600.0
    assistant_read_only: bool = field(default_factory=lambda: _bool_env("TALARIA_ASSISTANT_READ_ONLY"))
    acp_warmup_enabled: bool = True
    log_level: str = "INFO"

    hermes_acp_command: str | None = field(default=None, repr=False)
    acp_cwd: Path = field(default_factory=Path.home)
    mcp_internal_url: str = field(default="", repr=False)
    mcp_token: str | None = field(default=None, repr=False)

    _runtime_token: str = field(default_factory=lambda: secrets.token_urlsafe(32), repr=False, init=False)

    @property
    def runtime_token(self):
        # Never forward the mobile management credential to ACP.
        if self.mcp_token and self.mcp_token != self.talaria_token:
            return self.mcp_token
        return self._runtime_token

    def __post_init__(self):
        if min(self.max_attachment_bytes, self.max_turn_attachment_bytes, self.max_turn_attachments) <= 0:
            raise ValueError("Attachment limits must be positive")
        if not self.mcp_internal_url:
            self.mcp_internal_url = f"http://127.0.0.1:{self.port}/mcp"
        self.acp_cwd = self.acp_cwd.expanduser().resolve()

    @classmethod
    def from_env(cls) -> "Settings":
        host_attachments = (os.getenv("TALARIA_HOST_ATTACHMENTS_DIR") or "").strip()
        media_roots: list[Path] = []
        raw_roots = os.getenv("TALARIA_MEDIA_ROOTS", "")
        for piece in re.split(rf"[{re.escape(os.pathsep)},]", raw_roots):
            cleaned = piece.strip()
            if cleaned:
                media_roots.append(Path(cleaned).expanduser())
        return cls(
            talaria_token=os.getenv("TALARIA_TOKEN", "talaria-dev-token"),
            hermes_acp_command=os.getenv("HERMES_ACP_COMMAND", "").strip() or None,
            acp_cwd=_path_env("TALARIA_ACP_CWD", Path.home()),
            mcp_internal_url=os.getenv("TALARIA_MCP_INTERNAL_URL", "").strip(),
            mcp_token=os.getenv("TALARIA_MCP_TOKEN", "").strip() or None,
            host=os.getenv("TALARIA_HOST", "0.0.0.0"),
            port=int(os.getenv("TALARIA_PORT", "8765")),
            database_path=_path_env("TALARIA_DB_PATH", Path("data/talaria.db")),
            attachments_dir=_path_env("TALARIA_ATTACHMENTS_DIR", Path("data/attachments")),
            host_attachments_dir=Path(host_attachments).expanduser() if host_attachments else None,
            wakeup_timeout_seconds=float(os.getenv("TALARIA_WAKEUP_TIMEOUT_SECONDS", "3600")),
            assistant_name=os.getenv("TALARIA_ASSISTANT_NAME", "Hermes"),
            assistant_avatar_url=os.getenv("TALARIA_ASSISTANT_AVATAR_URL"),
            max_attachment_bytes=int(os.getenv("TALARIA_MAX_ATTACHMENT_BYTES", str(100 * 1024 * 1024))),
            max_turn_attachment_bytes=int(os.getenv("TALARIA_MAX_TURN_ATTACHMENT_BYTES", str(200 * 1024 * 1024))),
            max_turn_attachments=int(os.getenv("TALARIA_MAX_TURN_ATTACHMENTS", "20")),
            media_roots=media_roots,
            media_fetch_enabled=_bool_env("TALARIA_MEDIA_FETCH_ENABLED", True),
            media_fetch_timeout_seconds=float(
                os.getenv("TALARIA_MEDIA_FETCH_TIMEOUT_SECONDS", "6")
            ),
            wakeup_scheduler_enabled=_bool_env("TALARIA_WAKEUP_SCHEDULER_ENABLED", True),
            feed_autonomy_scheduler_enabled=_bool_env(
                "TALARIA_FEED_AUTONOMY_SCHEDULER_ENABLED", True
            ),
            feed_autonomy_timeout_seconds=float(
                os.getenv("TALARIA_FEED_AUTONOMY_TIMEOUT_SECONDS", "3600")
            ),
            acp_warmup_enabled=_bool_env("TALARIA_ACP_WARMUP_ENABLED", True),
            log_level=os.getenv("TALARIA_LOG_LEVEL", "INFO"),
        )
