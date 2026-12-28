from __future__ import annotations

import asyncio
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any, AsyncIterator

import aiosqlite

from .schema import SCHEMA_SQL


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
        self.path.parent.mkdir(parents=True, exist_ok=True)
        conn = await aiosqlite.connect(self.path)
        conn.row_factory = aiosqlite.Row
        self._conn = conn
        await conn.execute("PRAGMA journal_mode=WAL")
        await conn.execute("PRAGMA foreign_keys=ON")
        await conn.execute("PRAGMA busy_timeout=5000")
        await conn.executescript(SCHEMA_SQL)
        async with conn.execute("PRAGMA table_info(messages)") as cur:
            columns = {row["name"] for row in await cur.fetchall()}
        if "context_consumed_at" not in columns:
            await conn.execute("ALTER TABLE messages ADD COLUMN context_consumed_at TEXT")
        async with conn.execute("PRAGMA table_info(hermes_sync_state)") as cur:
            sync_cols = {row["name"] for row in await cur.fetchall()}
        if "version" not in sync_cols:
            await conn.execute(
                "ALTER TABLE hermes_sync_state ADD COLUMN version INTEGER NOT NULL DEFAULT 0"
            )
        await conn.commit()

    async def close(self) -> None:
        if self._conn is not None:
            await self._conn.close()
            self._conn = None

    @asynccontextmanager
    async def transaction(self) -> AsyncIterator[aiosqlite.Connection]:
        # Repository operations inside a turn share its commit and rollback.
        if self._owner is asyncio.current_task():
            yield self.conn
            return
        async with self._lock:
            conn = self.conn
            self._owner = asyncio.current_task()
            try:
                yield conn
                await conn.commit()
            except BaseException:
                await conn.rollback()
                raise
            finally:
                self._owner = None

    async def fetchone(self, sql: str, params: tuple[Any, ...] = ()) -> aiosqlite.Row | None:
        async with self.transaction() as conn:
            async with conn.execute(sql, params) as cur:
                return await cur.fetchone()

    async def fetchall(self, sql: str, params: tuple[Any, ...] = ()) -> list[aiosqlite.Row]:
        async with self.transaction() as conn:
            async with conn.execute(sql, params) as cur:
                return list(await cur.fetchall())
