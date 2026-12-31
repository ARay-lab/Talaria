from __future__ import annotations

import asyncio
import json
import os
from contextlib import asynccontextmanager, suppress
from pathlib import Path
from typing import Any, AsyncIterator

import aiosqlite

from .schema import SCHEMA_SQL


def _split_sql_statements(script: str) -> list[str]:
    return [stmt.strip() for stmt in script.split(";") if stmt.strip()]


class Database:
    """Single-connection SQLite wrapper with serialized, transactional writes."""

    def __init__(self, path: Path | str):
        self.path = Path(path)
        self._conn: aiosqlite.Connection | None = None
        self._lock = asyncio.Lock()
        self._owner = None

    @property
    def conn(self) -> aiosqlite.Connection:
        if self._conn is None:
            raise RuntimeError("Database is not connected")
        return self._conn

    async def connect(self) -> None:
        parent_existed = self.path.parent.exists()
        self.path.parent.mkdir(parents=True, exist_ok=True)
        if not parent_existed and os.name == "posix":
            os.chmod(self.path.parent, 0o750)
        db_existed = self.path.exists()
        if not db_existed and os.name == "posix":
            try:
                fd = os.open(self.path, os.O_RDWR | os.O_CREAT | os.O_EXCL, 0o600)
                os.close(fd)
            except FileExistsError:
                db_existed = True
        conn = await aiosqlite.connect(self.path, isolation_level=None)
        conn.row_factory = aiosqlite.Row
        self._conn = conn
        try:
            await conn.execute("PRAGMA journal_mode=WAL")
            await conn.execute("PRAGMA foreign_keys=OFF")
            await conn.execute("PRAGMA busy_timeout=5000")
            await conn.execute("BEGIN IMMEDIATE")
            for stmt in _split_sql_statements(SCHEMA_SQL):
                await conn.execute(stmt)
            await self._migrate(conn)
            async with conn.execute("PRAGMA foreign_key_check") as cur:
                violations = await cur.fetchall()
            if violations:
                raise RuntimeError(f"SQLite foreign key check failed after migration: {violations}")
            await conn.execute("COMMIT")
            await conn.execute("PRAGMA foreign_keys=ON")
        except BaseException:
            if conn.in_transaction:
                with suppress(Exception):
                    await conn.execute("ROLLBACK")
            self._conn = None
            with suppress(Exception):
                await conn.close()
            raise
        if not db_existed and os.name == "posix":
            euid = os.geteuid()
            for suffix in ("", "-wal", "-shm"):
                db_file = Path(f"{self.path}{suffix}")
                if db_file.exists() and db_file.stat().st_uid == euid:
                    os.chmod(db_file, 0o600)

    async def _table_columns(self, conn: aiosqlite.Connection, table: str) -> dict[str, aiosqlite.Row]:
        async with conn.execute(f"PRAGMA table_info({table})") as cur:
            return {row["name"]: row for row in await cur.fetchall()}

    async def _table_sql(self, conn: aiosqlite.Connection, table: str) -> str:
        async with conn.execute(
            "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?", (table,)
        ) as cur:
            row = await cur.fetchone()
            return str(row["sql"] or "") if row else ""

    async def _get_sequence(self, conn: aiosqlite.Connection, table: str) -> int | None:
        async with conn.execute(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'sqlite_sequence'"
        ) as cur:
            if await cur.fetchone() is None:
                return None
        async with conn.execute(
            "SELECT seq FROM sqlite_sequence WHERE name = ?", (table,)
        ) as cur:
            row = await cur.fetchone()
            return int(row["seq"]) if row is not None else None

    async def _restore_sequence(
        self, conn: aiosqlite.Connection, table: str, prev_seq: int | None
    ) -> None:
        if prev_seq is None:
            return
        async with conn.execute(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'sqlite_sequence'"
        ) as cur:
            if await cur.fetchone() is None:
                return
        cur_seq = await self._get_sequence(conn, table)
        if cur_seq is None:
            await conn.execute(
                "INSERT INTO sqlite_sequence(name, seq) VALUES (?, ?)", (table, prev_seq)
            )
        elif cur_seq < prev_seq:
            await conn.execute(
                "UPDATE sqlite_sequence SET seq = ? WHERE name = ?", (prev_seq, table)
            )

    async def _migrate(self, conn: aiosqlite.Connection) -> None:
        keys = await self._table_columns(conn, "segment_keys")
        if "runtime_backend" not in keys:
            await conn.execute(
                "ALTER TABLE segment_keys ADD COLUMN runtime_backend TEXT NOT NULL DEFAULT 'acp'"
            )
        if "upstream_session_id" not in keys:
            await conn.execute("ALTER TABLE segment_keys ADD COLUMN upstream_session_id TEXT")

        # Keep historical keys and message/turn IDs. Only confirmed ACP
        # session IDs are safe to pass to session/load.
        await conn.execute(
            "UPDATE segment_keys SET runtime_backend='acp', upstream_session_id=NULL "
            "WHERE runtime_backend IS NOT 'acp'"
        )
        await conn.execute(
            "INSERT OR IGNORE INTO segment_keys(segment_id,session_key,runtime_backend) "
            "SELECT id,external_id,'acp' FROM context_segments"
        )

        msg_cols = await self._table_columns(conn, "messages")
        if "context_consumed_at" not in msg_cols:
            await conn.execute("ALTER TABLE messages ADD COLUMN context_consumed_at TEXT")
        if "interaction_json" not in msg_cols:
            await conn.execute("ALTER TABLE messages ADD COLUMN interaction_json TEXT")
        if "content_blocks_json" not in msg_cols:
            await conn.execute("ALTER TABLE messages ADD COLUMN content_blocks_json TEXT")

        turn_cols = await self._table_columns(conn, "turns")
        if "outcome" not in turn_cols:
            await conn.execute("ALTER TABLE turns ADD COLUMN outcome TEXT")
        if "acp_options_json" not in await self._table_columns(conn, "turn_approvals"):
            await conn.execute("ALTER TABLE turn_approvals ADD COLUMN acp_options_json TEXT")
        if "injected_context_json" not in turn_cols:
            await conn.execute("ALTER TABLE turns ADD COLUMN injected_context_json TEXT")
        if "queue_order" not in turn_cols:
            await conn.execute("ALTER TABLE turns ADD COLUMN queue_order INTEGER")
        await conn.execute("UPDATE turns SET queue_order = turn_id WHERE queue_order IS NULL")
        await conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_turns_queue ON turns(status, queue_order)"
        )

        await conn.execute("CREATE INDEX IF NOT EXISTS idx_turns_result ON turns(result_id)")
        await conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_messages_cancelled ON messages(id) "
            "WHERE source_type='cancelled_queued'"
        )

        feed_cols = await self._table_columns(conn, "feed_items")
        if "topic" not in feed_cols:
            await conn.execute("ALTER TABLE feed_items ADD COLUMN topic TEXT")
        if "feedback" not in feed_cols:
            await conn.execute(
                "ALTER TABLE feed_items ADD COLUMN feedback TEXT "
                "CHECK(feedback IS NULL OR feedback IN ('like','dislike'))"
            )
        if "feedback_updated_at" not in feed_cols:
            await conn.execute("ALTER TABLE feed_items ADD COLUMN feedback_updated_at TEXT")
            await conn.execute(
                "UPDATE feed_items SET feedback_updated_at = updated_at "
                "WHERE feedback IS NOT NULL AND feedback_updated_at IS NULL"
            )
        if "feedback_rev" not in feed_cols:
            await conn.execute(
                "ALTER TABLE feed_items ADD COLUMN feedback_rev INTEGER NOT NULL DEFAULT 0"
            )
            await conn.execute(
                "UPDATE feed_items SET feedback_rev = 1 "
                "WHERE feedback IS NOT NULL AND feedback_rev = 0"
            )
        if "feedback_client_id" not in feed_cols:
            await conn.execute("ALTER TABLE feed_items ADD COLUMN feedback_client_id TEXT")
        if "feedback_client_seq" not in feed_cols:
            await conn.execute("ALTER TABLE feed_items ADD COLUMN feedback_client_seq INTEGER")
        if "feedback_client_seqs_json" not in feed_cols:
            await conn.execute(
                "ALTER TABLE feed_items ADD COLUMN feedback_client_seqs_json TEXT NOT NULL DEFAULT '{}'"
            )
            async with conn.execute(
                "SELECT id, feedback_client_id, feedback_client_seq FROM feed_items "
                "WHERE feedback_client_id IS NOT NULL AND feedback_client_seq IS NOT NULL"
            ) as cur:
                existing_clients = await cur.fetchall()
            for row in existing_clients:
                await conn.execute(
                    "UPDATE feed_items SET feedback_client_seqs_json = ? WHERE id = ?",
                    (
                        json.dumps({str(row["feedback_client_id"]): int(row["feedback_client_seq"])}),
                        row["id"],
                    ),
                )

        async with conn.execute("PRAGMA user_version") as cur:
            row = await cur.fetchone()
            user_version = int(row[0]) if row is not None else 0
        if user_version < 1:
            await conn.execute(
                "UPDATE feed_items "
                "SET feedback = 'like', "
                "    feedback_updated_at = COALESCE(feedback_updated_at, updated_at), "
                "    feedback_rev = CASE WHEN feedback_rev = 0 THEN 1 ELSE feedback_rev END "
                "WHERE is_starred = 1 AND feedback IS NULL"
            )
            await conn.execute("PRAGMA user_version = 1")

        await self._migrate_goals(conn)
        await self._migrate_ideas(conn)
        await self._migrate_wakeup(conn)
        await self._migrate_feed_autonomy(conn)

    async def _migrate_wakeup(self, conn: aiosqlite.Connection) -> None:
        # Fresh installs already created the tables via SCHEMA_SQL; older databases
        # get the same idempotent DDL here so upgrades never require manual steps.
        await conn.execute(
            """
            CREATE TABLE IF NOT EXISTS app_settings (
                key TEXT PRIMARY KEY,
                value_json TEXT NOT NULL,
                updated_at TEXT NOT NULL
            )
            """
        )
        await conn.execute(
            """
            CREATE TABLE IF NOT EXISTS wakeup_state (
                id INTEGER PRIMARY KEY CHECK(id = 1),
                day_key TEXT NOT NULL,
                daily_wakeups INTEGER NOT NULL DEFAULT 0,
                daily_sent INTEGER NOT NULL DEFAULT 0,
                last_wakeup_at TEXT,
                last_sent_at TEXT,
                last_check_at TEXT,
                updated_at TEXT NOT NULL
            )
            """
        )
        state_cols = await self._table_columns(conn, "wakeup_state")
        if "daily_wakeups" not in state_cols:
            await conn.execute(
                "ALTER TABLE wakeup_state ADD COLUMN daily_wakeups INTEGER NOT NULL DEFAULT 0"
            )
            am_expr = "COALESCE(am_wakeups, 0)" if "am_wakeups" in state_cols else "0"
            pm_expr = "COALESCE(pm_wakeups, 0)" if "pm_wakeups" in state_cols else "0"
            await conn.execute(
                f"UPDATE wakeup_state SET daily_wakeups = {am_expr} + {pm_expr}"
            )
        await conn.execute(
            """
            CREATE TABLE IF NOT EXISTS wakeup_logs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                checked_at TEXT NOT NULL,
                triggered INTEGER NOT NULL DEFAULT 0,
                outcome TEXT NOT NULL,
                reason TEXT NOT NULL DEFAULT "",
                sent_message_id INTEGER,
                details_json TEXT NOT NULL DEFAULT '{}'
            )
            """
        )

    async def _migrate_feed_autonomy(self, conn: aiosqlite.Connection) -> None:
        feed_cols = await self._table_columns(conn, "feed_items")
        if "origin" not in feed_cols:
            await conn.execute(
                "ALTER TABLE feed_items ADD COLUMN origin TEXT NOT NULL DEFAULT 'external'"
            )
        if "dedup_hash" not in feed_cols:
            await conn.execute("ALTER TABLE feed_items ADD COLUMN dedup_hash TEXT")
        if "source_urls_json" not in feed_cols:
            await conn.execute(
                "ALTER TABLE feed_items ADD COLUMN source_urls_json TEXT NOT NULL DEFAULT '[]'"
            )
        if "read_at" not in feed_cols:
            await conn.execute("ALTER TABLE feed_items ADD COLUMN read_at TEXT")
        await conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_feed_origin ON feed_items(origin)"
        )
        await conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_feed_dedup_hash ON feed_items(dedup_hash)"
        )
        await conn.execute(
            """
            CREATE TABLE IF NOT EXISTS autonomous_runs (
                run_id TEXT PRIMARY KEY,
                job_type TEXT NOT NULL,
                request_key TEXT UNIQUE,
                trigger_source TEXT NOT NULL,
                status TEXT NOT NULL,
                started_at TEXT NOT NULL,
                finished_at TEXT,
                published_count INTEGER NOT NULL DEFAULT 0,
                outcome TEXT NOT NULL DEFAULT "",
                error_code TEXT,
                details_json TEXT NOT NULL DEFAULT "{}"
            )
            """
        )
        await conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_autonomous_runs_started "
            "ON autonomous_runs(started_at DESC)"
        )
        await conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_autonomous_runs_status ON autonomous_runs(status)"
        )

    async def _migrate_goals(self, conn: aiosqlite.Connection) -> None:
        cols = await self._table_columns(conn, "goals")
        ddl = await self._table_sql(conn, "goals")
        ddl_lower = ddl.lower()
        needs_rebuild = (
            "parent_id" not in cols
            or "check_in_rule" in cols
            or "milestones_json" in cols
            or (cols.get("progress") is not None and bool(cols["progress"]["notnull"]))
            or "CHECK" not in ddl.upper()
            or "'completed'" in ddl_lower
            or "'archived'" not in ddl_lower
        )
        if not needs_rebuild:
            if "allow_proactive" not in cols:
                await conn.execute(
                    "ALTER TABLE goals ADD COLUMN allow_proactive INTEGER NOT NULL DEFAULT 1"
                )
            await conn.execute("CREATE INDEX IF NOT EXISTS idx_goals_parent ON goals(parent_id)")
            await self._migrate_goal_logs(conn)
            return

        prev_seq = await self._get_sequence(conn, "goals")
        await conn.execute("DROP TABLE IF EXISTS goals_v2")
        await conn.execute(
            """
            CREATE TABLE goals_v2 (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                parent_id INTEGER REFERENCES goals(id) ON DELETE SET NULL,
                category TEXT NOT NULL DEFAULT 'custom',
                title TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT 'active' CHECK(status IN ('active','archived')),
                progress REAL,
                allow_proactive INTEGER NOT NULL DEFAULT 1,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            )
            """
        )
        parent_expr = "parent_id" if "parent_id" in cols else "NULL"
        if "status" in cols:
            status_expr = (
                "CASE "
                "WHEN status IN ('active', 'archived') THEN status "
                "WHEN status = 'completed' THEN 'archived' "
                "ELSE 'active' END"
            )
        else:
            status_expr = "'active'"
        category_expr = "COALESCE(category, 'custom')" if "category" in cols else "'custom'"
        desc_expr = "COALESCE(description, '')" if "description" in cols else "''"
        progress_expr = "progress" if "progress" in cols else "NULL"
        allow_expr = "COALESCE(allow_proactive, 1)" if "allow_proactive" in cols else "1"
        updated_expr = "COALESCE(updated_at, created_at)" if "updated_at" in cols else "created_at"
        await conn.execute(
            f"""
            INSERT INTO goals_v2 (
                id, parent_id, category, title, description, status, progress,
                allow_proactive, created_at, updated_at
            )
            SELECT
                id,
                {parent_expr},
                {category_expr},
                title,
                {desc_expr},
                {status_expr},
                {progress_expr},
                {allow_expr},
                created_at,
                {updated_expr}
            FROM goals
            """
        )
        await conn.execute("DROP TABLE goals")
        await conn.execute("ALTER TABLE goals_v2 RENAME TO goals")
        await self._restore_sequence(conn, "goals", prev_seq)
        await conn.execute("CREATE INDEX IF NOT EXISTS idx_goals_parent ON goals(parent_id)")
        await self._migrate_goal_logs(conn)

    async def _migrate_goal_logs(self, conn: aiosqlite.Connection) -> None:
        cols = await self._table_columns(conn, "goal_logs")
        if not cols:
            await conn.execute(
                """
                CREATE TABLE IF NOT EXISTS goal_logs (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    goal_id INTEGER NOT NULL REFERENCES goals(id) ON DELETE CASCADE,
                    content_md TEXT NOT NULL DEFAULT '',
                    author TEXT NOT NULL DEFAULT 'user' CHECK(author IN ('user','agent')),
                    entry_type TEXT NOT NULL DEFAULT 'note'
                        CHECK(entry_type IN ('note','milestone','adjustment','review')),
                    created_at TEXT NOT NULL
                )
                """
            )
        elif "entry_type" not in cols:
            await conn.execute(
                "ALTER TABLE goal_logs ADD COLUMN entry_type TEXT NOT NULL DEFAULT 'note' "
                "CHECK(entry_type IN ('note','milestone','adjustment','review'))"
            )
        await conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_goal_logs_goal ON goal_logs(goal_id, id)"
        )

    async def _migrate_ideas(self, conn: aiosqlite.Connection) -> None:
        cols = await self._table_columns(conn, "ideas")
        ddl = await self._table_sql(conn, "ideas")
        expected = {
            "id",
            "title",
            "pitch",
            "reason",
            "action_prompt",
            "status",
            "turn_id",
            "result_ref",
            "expires_at",
            "created_at",
            "updated_at",
        }
        needs_rebuild = set(cols.keys()) != expected or "CHECK" not in ddl.upper()
        if not needs_rebuild:
            await conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_ideas_status ON ideas(status, id DESC)"
            )
            return

        prev_seq = await self._get_sequence(conn, "ideas")
        await conn.execute("DROP TABLE IF EXISTS ideas_v2")
        await conn.execute(
            """
            CREATE TABLE ideas_v2 (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                pitch TEXT NOT NULL DEFAULT '',
                reason TEXT NOT NULL DEFAULT '',
                action_prompt TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT 'proposed' CHECK(status IN ('proposed','running','done','dismissed','expired')),
                turn_id INTEGER REFERENCES turns(turn_id) ON DELETE SET NULL,
                result_ref TEXT,
                expires_at TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            )
            """
        )
        pitch_expr = "COALESCE(pitch, '')" if "pitch" in cols else "''"
        reason_expr = "COALESCE(reason, '')" if "reason" in cols else "''"
        action_expr = "COALESCE(action_prompt, '')" if "action_prompt" in cols else "''"
        turn_expr = "turn_id" if "turn_id" in cols else "NULL"
        if "result_ref" in cols:
            result_expr = "result_ref"
        elif "converted_ref" in cols:
            result_expr = "converted_ref"
        else:
            result_expr = "NULL"
        expires_expr = "expires_at" if "expires_at" in cols else "NULL"
        updated_expr = "COALESCE(updated_at, created_at)" if "updated_at" in cols else "created_at"
        if "origin" in cols:
            status_expr = (
                "CASE "
                "WHEN status = 'converted' THEN 'done' "
                "WHEN origin = 'user' THEN 'dismissed' "
                "WHEN status IN ('proposed','running','done','dismissed','expired') THEN status "
                "ELSE 'proposed' "
                "END"
            )
        else:
            status_expr = (
                "CASE "
                "WHEN status = 'converted' THEN 'done' "
                "WHEN status IN ('proposed','running','done','dismissed','expired') THEN status "
                "ELSE 'proposed' "
                "END"
            )
        await conn.execute(
            f"""
            INSERT INTO ideas_v2 (
                id, title, pitch, reason, action_prompt, status,
                turn_id, result_ref, expires_at, created_at, updated_at
            )
            SELECT
                id,
                title,
                {pitch_expr},
                {reason_expr},
                {action_expr},
                {status_expr},
                {turn_expr},
                {result_expr},
                {expires_expr},
                created_at,
                {updated_expr}
            FROM ideas
            """
        )
        await conn.execute("DROP TABLE ideas")
        await conn.execute("ALTER TABLE ideas_v2 RENAME TO ideas")
        await self._restore_sequence(conn, "ideas", prev_seq)
        await conn.execute("CREATE INDEX IF NOT EXISTS idx_ideas_status ON ideas(status, id DESC)")

    async def close(self) -> None:
        if self._conn is not None:
            await self._conn.close()
            self._conn = None

    async def _await_uninterruptible(self, fut: asyncio.Future[Any]) -> None:
        while not fut.done():
            try:
                await asyncio.shield(fut)
            except asyncio.CancelledError:
                continue

    async def _rollback_or_discard(self, conn: aiosqlite.Connection) -> None:
        rollback_failed = False
        if conn.in_transaction:
            rb_task = asyncio.ensure_future(conn.execute("ROLLBACK"))
            try:
                await self._await_uninterruptible(rb_task)
            except BaseException:
                rollback_failed = True
        if rollback_failed or conn.in_transaction:
            if self._conn is conn:
                self._conn = None
            close_task = asyncio.ensure_future(conn.close())
            with suppress(BaseException):
                await self._await_uninterruptible(close_task)

    @asynccontextmanager
    async def transaction(self) -> AsyncIterator[aiosqlite.Connection]:
        # Repository operations inside a turn share its commit and rollback.
        if self._owner is asyncio.current_task():
            yield self.conn
            return
        async with self._lock:
            conn = self.conn
            self._owner = asyncio.current_task()
            begin_task: asyncio.Task[Any] | None = None
            committed = False
            try:
                begin_task = asyncio.ensure_future(conn.execute("BEGIN"))
                await asyncio.shield(begin_task)
                yield conn
                commit_task = asyncio.ensure_future(conn.execute("COMMIT"))
                try:
                    await asyncio.shield(commit_task)
                except BaseException:
                    if not commit_task.done():
                        with suppress(BaseException):
                            await self._await_uninterruptible(commit_task)
                    if not conn.in_transaction:
                        committed = True
                    raise
                committed = True
            except BaseException:
                if begin_task is not None and not begin_task.done():
                    with suppress(BaseException):
                        await self._await_uninterruptible(begin_task)
                if not committed:
                    await self._rollback_or_discard(conn)
                raise
            finally:
                self._owner = None

    @asynccontextmanager
    async def history_reader(self) -> AsyncIterator[aiosqlite.Connection]:
        """Keep long scans off the writer. In-memory databases need their original connection."""
        if str(self.path) == ":memory:" or self._owner is asyncio.current_task():
            async with self.transaction() as conn:
                yield conn
        else:
            async with aiosqlite.connect(self.path.resolve().as_uri() + "?mode=ro", uri=True) as conn:
                yield conn

    async def fetchone(self, sql: str, params: tuple[Any, ...] = ()) -> aiosqlite.Row | None:
        if self._owner is asyncio.current_task():
            async with self.conn.execute(sql, params) as cur:
                return await cur.fetchone()
        async with self._lock:
            async with self.conn.execute(sql, params) as cur:
                return await cur.fetchone()

    async def fetchall(self, sql: str, params: tuple[Any, ...] = ()) -> list[aiosqlite.Row]:
        if self._owner is asyncio.current_task():
            async with self.conn.execute(sql, params) as cur:
                return list(await cur.fetchall())
        async with self._lock:
            async with self.conn.execute(sql, params) as cur:
                return list(await cur.fetchall())
