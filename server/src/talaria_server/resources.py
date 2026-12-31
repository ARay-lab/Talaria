"""Derived chat attachment index. Original attachment IDs remain valid."""

from __future__ import annotations

import asyncio
import hashlib
import json
import logging
import os
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

from .db.repository import VISIBLE_HISTORY, public_attachment

log = logging.getLogger(__name__)


def digest_file(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def share_storage(original: Path, duplicate: Path) -> None:
    # Both paths are immutable server-owned files. Replace only after linking
    # succeeds, so interrupted compaction leaves both download URLs usable.
    if original.samefile(duplicate) or original.is_symlink() or duplicate.is_symlink():
        return
    temp = duplicate.with_name(f".resource-{uuid.uuid4().hex}")
    os.link(original, temp)
    try:
        os.replace(temp, duplicate)
    finally:
        temp.unlink(missing_ok=True)


class ResourceLibrary:
    def __init__(self, db, root: Path, emit=None):
        self.emit = emit
        self.db = db
        self.root = root.resolve()
        self.lock = asyncio.Lock()

    async def _link_messages(self):
        while True:
            async with self.db.transaction() as conn:
                rows = await self.db.fetchall(
                    "SELECT id,attachments_json FROM messages WHERE role IN ('assistant','user') "
                    "AND id > COALESCE((SELECT through_id FROM resource_cursor WHERE id=1),0) "
                    "AND attachments_json != '[]' ORDER BY id LIMIT 100"
                )
                if not rows:
                    return
                links = []
                for row in rows:
                    try:
                        items = json.loads(row["attachments_json"])
                    except (ValueError, TypeError):
                        continue
                    if isinstance(items, list):
                        links.extend(
                            (row["id"], item["id"])
                            for item in items
                            if isinstance(item, dict)
                            and isinstance(item.get("id"), str)
                        )
                await conn.executemany(
                    "INSERT OR IGNORE INTO resource_links SELECT ?,id FROM attachments WHERE id=?",
                    links,
                )
                await conn.execute(
                    "INSERT OR REPLACE INTO resource_cursor VALUES(1,?)",
                    (rows[-1]["id"],),
                )
            if len(rows) < 100:
                return

    async def refresh(self):
        async with self.lock:
            await self._link_messages()
            rows = await self.db.fetchall(f"""
                SELECT DISTINCT a.id,a.path FROM resource_links l
                JOIN messages m ON m.id=l.message_id
                JOIN attachments a ON a.id=l.attachment_id
                LEFT JOIN resource_files f ON f.attachment_id=a.id
                WHERE f.digest IS NULL AND a.id NOT IN (SELECT attachment_id FROM resource_deleted) AND {VISIBLE_HISTORY}
            """)
            for row in rows:
                path = Path(row["path"])
                try:
                    if (
                        path.resolve().parent != self.root
                        or path.is_symlink()
                        or not path.is_file()
                    ):
                        continue
                    digest = await asyncio.to_thread(digest_file, path)
                except OSError:
                    log.warning("Cannot index attachment %s", row["id"])
                    continue
                existing = await self.db.fetchone(
                    "SELECT a.path FROM resource_files f JOIN attachments a ON a.id=f.attachment_id "
                    "WHERE f.digest=? LIMIT 1",
                    (digest,),
                )
                if existing:
                    original = Path(existing["path"])
                    try:
                        if (
                            original.resolve().parent == self.root
                            and await asyncio.to_thread(digest_file, original) == digest
                        ):
                            await asyncio.to_thread(share_storage, original, path)
                    except OSError:
                        log.warning("Storage compaction skipped for %s", row["id"])
                async with self.db.transaction() as conn:
                    # A new delivery of previously trashed bytes brings them back.
                    await conn.execute(
                        """
                        UPDATE resource_state SET trashed_at=NULL WHERE digest=? AND
                        julianday(trashed_at) < (SELECT max(julianday(m.created_at))
                            FROM resource_links l JOIN messages m ON l.message_id=m.id
                            WHERE l.attachment_id=?)
                    """,
                        (digest, row["id"]),
                    )
                    await conn.execute(
                        "INSERT OR IGNORE INTO resource_files VALUES(?,?)",
                        (row["id"], digest),
                    )

    async def run(self):
        while True:
            await asyncio.sleep(30)
            try:
                await self.refresh()
                await self.cleanup()
            except Exception:
                log.exception("Resource indexing failed")

    async def search(
        self,
        *,
        q="",
        kind=None,
        sender=None,
        before=None,
        limit=40,
        since=None,
        until=None,
        digest=None,
        trash=False,
    ):
        await self.refresh()
        rows = await self.db.fetchall(
            f"""
            WITH history AS (
                SELECT a.*, f.digest, s.trashed_at, COALESCE(s.description, '') AS description, m.id AS message_id, m.role, m.created_at AS sent_at,
                    m.content_md, row_number() OVER (
                        PARTITION BY f.digest ORDER BY m.id DESC,a.id DESC
                    ) AS pos
                FROM resource_links l JOIN resource_files f USING(attachment_id)
                JOIN messages m ON m.id=l.message_id JOIN attachments a ON a.id=l.attachment_id
                LEFT JOIN resource_state s ON s.digest=f.digest
                WHERE (s.trashed_at IS NOT NULL)=:trash AND {VISIBLE_HISTORY} AND (:digest IS NULL OR f.digest=:digest)
            ), matches AS (
                SELECT DISTINCT digest FROM history
                WHERE (:kind IS NULL OR kind=:kind) AND (:sender IS NULL OR role=:sender)
                AND (:since IS NULL OR julianday(sent_at)>=julianday(:since)) AND (:until IS NULL OR julianday(sent_at)<julianday(:until))
                AND (instr(lower(filename),lower(:q)) OR instr(lower(content_md),lower(:q))
                     OR instr(lower(description),lower(:q)))
            )
            SELECT * FROM history JOIN matches USING(digest)
            WHERE (:detail OR pos=1) AND (:before IS NULL OR
                (printf('%020d',message_id)||digest||id)<:before)
            ORDER BY message_id DESC,digest DESC,id DESC LIMIT :count
        """,
            dict(
                trash=trash,
                q=q,
                kind=kind,
                sender=sender,
                before=before,
                count=limit + 1,
                since=since,
                until=until,
                digest=digest,
                detail=digest is not None,
            ),
        )
        items = [
            dict(
                id=r["digest"],
                description=r["description"],
                trashed_at=r["trashed_at"],
                attachment=public_attachment(dict(r)),
                message_id=r["message_id"],
                sender=r["role"],
                sent_at=r["sent_at"],
            )
            for r in rows[:limit]
        ]
        cursor = None
        if len(rows) > limit:
            last = items[-1]
            cursor = f"{last['message_id']:020d}{last['id']}{last['attachment']['id']}"
        return {"items": items, "next_cursor": cursor}

    async def detail(self, digest):
        result = await self.search(digest=digest)
        if not result["items"]:
            raise ValueError("资源不存在或已移入回收站")
        return result["items"][0]

    async def describe(self, digest, description):
        if not 0 < len(description.strip()) <= 1000:
            raise ValueError("描述长度应为 1 至 1000 字")
        await self.detail(digest)
        async with self.db.transaction() as conn:
            result = await conn.execute(
                """
                INSERT INTO resource_state(digest,description)
                SELECT ?,? WHERE EXISTS(SELECT 1 FROM resource_files WHERE digest=?)
                ON CONFLICT(digest) DO UPDATE SET description=excluded.description
                WHERE trashed_at IS NULL
            """,
                (digest, description.strip(), digest),
            )
            if result.rowcount != 1:
                raise ValueError("资源不存在或已移入回收站")
        return {"id": digest, "description": description.strip()}

    async def change(self, digest, action, *, expired_at=None):
        await self.refresh()
        async with self.lock:
            async with self.db.transaction() as conn:
                rows = await self.db.fetchall(
                    """
                    SELECT a.id,a.path,s.trashed_at FROM resource_files f
                    JOIN attachments a ON a.id=f.attachment_id
                    LEFT JOIN resource_state s USING(digest) WHERE f.digest=?
                """,
                    (digest,),
                )
                if not rows or bool(rows[0]["trashed_at"]) != (action != "trash"):
                    raise ValueError("资源状态已改变，请刷新")
                if expired_at is not None and rows[0]["trashed_at"] != expired_at:
                    raise ValueError("清理计划已改变")
                if action in ("trash", "restore"):
                    now = (
                        datetime.now(timezone.utc).isoformat()
                        if action == "trash"
                        else None
                    )
                    await conn.execute(
                        """
                        INSERT INTO resource_state(digest,trashed_at) VALUES(?,?)
                        ON CONFLICT(digest) DO UPDATE SET trashed_at=excluded.trashed_at
                    """,
                        (digest, now),
                    )
                elif action == "purge":
                    await self._purge(conn, digest, rows)
                else:
                    raise ValueError("未知操作")
            if action == "purge":
                await self._unlink_pending()
        if action == "purge" and self.emit:
            await self.emit("resource.purged", {"id": digest})
        return {"id": digest, "action": action}

    async def _purge(self, conn, digest, rows):
        active = await self.db.fetchone(
            """
            SELECT 1 FROM resource_links l JOIN resource_files f USING(attachment_id)
            JOIN turns t ON t.turn_id=l.message_id
            WHERE f.digest=? AND t.status IN ('queued','running') LIMIT 1
        """,
            (digest,),
        )
        if active:
            raise ValueError("文件正在对话中使用，请稍后重试")
        ids = {r["id"] for r in rows}
        messages = await self.db.fetchall(
            """
            SELECT DISTINCT m.id,m.attachments_json FROM messages m
            JOIN resource_links l ON l.message_id=m.id
            JOIN resource_files f USING(attachment_id) WHERE f.digest=?
        """,
            (digest,),
        )
        for msg in messages:
            items = json.loads(msg["attachments_json"])
            for i, item in enumerate(items):
                if isinstance(item, dict) and item.get("id") in ids:
                    items[i] = {"filename": "文件已删除", "kind": "deleted"}
            await conn.execute(
                "UPDATE messages SET attachments_json=? WHERE id=?",
                (json.dumps(items), msg["id"]),
            )
        for row in rows:
            aid = row["id"]
            shared = await self.db.fetchone(
                """
                SELECT 1 FROM feed_items WHERE instr(media_json,?)
                UNION ALL SELECT 1 FROM space_kv WHERE instr(value_json,?)
                UNION ALL SELECT 1 FROM profile WHERE instr(avatar_url,?)
                UNION ALL SELECT 1 FROM attachments WHERE path=? AND id!=?
                LIMIT 1
            """,
                (aid, aid, aid, row["path"], aid),
            )
            await conn.execute(
                "INSERT INTO resource_deleted VALUES(?,?)",
                (aid, None if shared else row["path"]),
            )
            await conn.execute(
                "DELETE FROM resource_links WHERE attachment_id=?", (aid,)
            )
            await conn.execute(
                "DELETE FROM resource_files WHERE attachment_id=?", (aid,)
            )
            if not shared:
                await conn.execute("DELETE FROM attachments WHERE id=?", (aid,))
        await conn.execute("DELETE FROM resource_state WHERE digest=?", (digest,))

    async def _unlink_pending(self):
        for row in await self.db.fetchall(
            "SELECT * FROM resource_deleted WHERE pending_path IS NOT NULL"
        ):
            path = Path(row["pending_path"])
            try:
                if path.parent.resolve() != self.root or path.is_symlink():
                    continue
                path.unlink(missing_ok=True)
            except OSError:
                log.warning("Resource cleanup deferred for %s", row["attachment_id"])
                continue
            async with self.db.transaction() as conn:
                await conn.execute(
                    "UPDATE resource_deleted SET pending_path=NULL WHERE attachment_id=?",
                    (row["attachment_id"],),
                )

    async def cleanup(self):
        cutoff = (datetime.now(timezone.utc) - timedelta(days=30)).isoformat()
        async with self.lock:
            await self._unlink_pending()
        for row in await self.db.fetchall(
            "SELECT digest,trashed_at FROM resource_state WHERE trashed_at<=?",
            (cutoff,),
        ):
            try:
                await self.change(row["digest"], "purge", expired_at=row["trashed_at"])
            except ValueError:
                continue

    async def stats(self):
        await self.refresh()
        rows = await self.db.fetchall("""
            SELECT a.path,a.kind,f.digest,s.trashed_at FROM resource_files f
            JOIN attachments a ON a.id=f.attachment_id LEFT JOIN resource_state s USING(digest)
        """)

        def measure():
            inodes, digests = set(), set()
            sizes = dict(total=0, image=0, file=0, saved=0, trash=0)
            for row in rows:
                try:
                    st = Path(row["path"]).stat()
                except OSError:
                    continue
                digests.add(row["digest"])
                key = st.st_dev, st.st_ino
                if key in inodes:
                    sizes["saved"] += st.st_size
                    continue
                inodes.add(key)
                sizes["total"] += st.st_size
                sizes["image" if row["kind"] == "image" else "file"] += st.st_size
                if row["trashed_at"]:
                    sizes["trash"] += st.st_size
            return dict(count=len(digests), **sizes)

        return await asyncio.to_thread(measure)
