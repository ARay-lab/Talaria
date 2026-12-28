from __future__ import annotations

import http.server
import json
import os
import re
import sqlite3
import stat
import subprocess
import sys
import tarfile
import threading
from pathlib import Path

import httpx
import pytest
from httpx import ASGITransport

from talaria_server.config import Settings
from talaria_server.main import create_app

SCRIPT_PATH = Path(__file__).resolve().parents[1] / "scripts" / "migrate_docker_data.sh"


def _posix_can_access(
    path: Path,
    *,
    uid: int,
    gids: set[int],
    want_read: bool = False,
    want_write: bool = False,
    want_exec: bool = False,
    stop_at: Path,
) -> bool:
    """Evaluate POSIX kernel DAC permission checks across path components below stop_at."""
    chain: list[Path] = []
    cur = path.resolve()
    root = stop_at.resolve()
    while True:
        chain.append(cur)
        if cur == root or cur == cur.parent:
            break
        cur = cur.parent
    chain.reverse()

    def _mode_allows(st: os.stat_result, r: bool, w: bool, x: bool) -> bool:
        mode = stat.S_IMODE(st.st_mode)
        if uid == st.st_uid:
            shift = 6
        elif st.st_gid in gids:
            shift = 3
        else:
            shift = 0
        perms = (mode >> shift) & 0o7
        if r and not (perms & 0o4):
            return False
        if w and not (perms & 0o2):
            return False
        if x and not (perms & 0o1):
            return False
        return True

    for ancestor in chain[:-1]:
        if not _mode_allows(ancestor.stat(), r=False, w=False, x=True):
            return False
    return _mode_allows(chain[-1].stat(), r=want_read, w=want_write, x=want_exec)


def _create_mock_docker(tmp_path: Path) -> tuple[Path, Path]:
    """Create a mock `docker` CLI backed by real host directories and JSON state."""
    bin_dir = tmp_path / "mock-bin"
    bin_dir.mkdir(mode=0o755)
    state_file = tmp_path / "mock-docker-state.json"
    state_file.write_text(
        json.dumps(
            {
                "volumes": {},
                "containers": {},
                "next_id": 1,
                "events": [],
                "staging_snapshots": [],
            }
        ),
        encoding="utf-8",
    )

    mock_docker = bin_dir / "docker"
    mock_docker.write_text(
        f"""#!{sys.executable}
import json
import os
import stat
import subprocess
import sys
from pathlib import Path

STATE_PATH = Path({str(state_file)!r})
FAIL_STAGE = os.environ.get("MOCK_DOCKER_FAIL", "")
HEALTH_PORT = os.environ.get("MOCK_HEALTH_PORT", "")
PYTHON_BIN = {sys.executable!r}


def load_state():
    return json.loads(STATE_PATH.read_text(encoding="utf-8"))


def save_state(state):
    STATE_PATH.write_text(json.dumps(state, indent=2), encoding="utf-8")


def find_container(state, ref):
    if ref in state["containers"]:
        return ref, state["containers"][ref]
    for name, meta in state["containers"].items():
        if meta.get("id") == ref:
            return name, meta
    return None, None


def record_staging_snapshot(state, phase, dst_host_path):
    dst = Path(dst_host_path)
    root = dst.parent
    snap = {{
        "phase": phase,
        "staging_root": str(root),
        "staging_root_mode": stat.S_IMODE(root.stat().st_mode) if root.exists() else None,
        "staging_data": str(dst),
        "staging_data_mode": stat.S_IMODE(dst.stat().st_mode) if dst.exists() else None,
    }}
    state["staging_snapshots"].append(snap)


def main():
    args = sys.argv[1:]
    if not args:
        sys.exit(2)
    state = load_state()
    cmd = args[0]
    state["events"].append(args)

    if cmd == "volume" and len(args) >= 3 and args[1] == "inspect":
        vol = args[2]
        save_state(state)
        sys.exit(0 if vol in state["volumes"] else 1)

    if cmd == "inspect":
        fmt = None
        rest = args[1:]
        if rest and rest[0] == "-f":
            fmt = rest[1]
            rest = rest[2:]
        ref = rest[0]
        save_state(state)
        _, meta = find_container(state, ref)
        if meta is None:
            sys.exit(1)
        if fmt == "{{{{.State.Running}}}}":
            print("true" if meta.get("running") else "false")
        elif fmt == "{{{{.HostConfig.AutoRemove}}}}":
            print("true" if meta.get("auto_remove") else "false")
        sys.exit(0)

    if cmd == "stop":
        ref = args[1]
        name, meta = find_container(state, ref)
        if meta is None:
            sys.exit(1)
        if meta.get("auto_remove"):
            state["containers"].pop(name, None)
        else:
            meta["running"] = False
        save_state(state)
        sys.exit(0)

    if cmd == "start":
        ref = args[1]
        _, meta = find_container(state, ref)
        if meta is None:
            sys.exit(1)
        meta["running"] = True
        save_state(state)
        sys.exit(0)

    if cmd == "rename":
        old_ref, new_name = args[1], args[2]
        old_name, meta = find_container(state, old_ref)
        if meta is None:
            sys.exit(1)
        state["containers"][new_name] = state["containers"].pop(old_name)
        save_state(state)
        sys.exit(0)

    if cmd == "rm":
        ref = args[-1]
        name, _ = find_container(state, ref)
        if name is not None:
            state["containers"].pop(name, None)
        save_state(state)
        sys.exit(0)

    if cmd == "exec":
        ref = args[1]
        rest = args[2:]
        name, meta = find_container(state, ref)
        save_state(state)
        if meta is None or not meta.get("running"):
            sys.exit(1)
        is_probe = bool(meta.get("is_probe"))
        if FAIL_STAGE == "unhealthy" and is_probe:
            sys.exit(1)
        if FAIL_STAGE in ("live_unhealthy", "live_unhealthy_no_writes") and not is_probe:
            sys.exit(1)
        if HEALTH_PORT and rest[:2] == ["python", "-c"]:
            code = rest[2].replace("8765", HEALTH_PORT)
            proc = subprocess.run([PYTHON_BIN, "-c", code])
            sys.exit(proc.returncode)
        sys.exit(0)

    if cmd == "run":
        i = 1
        detach = False
        name = None
        mounts = {{}}
        envs = {{}}
        ports = []
        user = None
        while i < len(args) and args[i].startswith("-"):
            flag = args[i]
            if flag == "--rm":
                i += 1
            elif flag == "-d":
                detach = True
                i += 1
            elif flag in ("-v", "--volume"):
                spec = args[i + 1]
                parts = spec.split(":")
                src, dst = parts[0], parts[1]
                host_src = state["volumes"].get(src, src)
                mounts[dst] = host_src
                i += 2
            elif flag == "--name":
                name = args[i + 1]
                i += 2
            elif flag == "-p":
                ports.append(args[i + 1])
                i += 2
            elif flag in ("-e", "--user"):
                if flag == "-e":
                    k, _, v = args[i + 1].partition("=")
                    envs[k] = v
                elif flag == "--user":
                    user = args[i + 1]
                i += 2
            else:
                i += 1

        image = args[i]
        rest = args[i + 1 :]

        if detach:
            is_probe = len(ports) == 0
            if FAIL_STAGE == "new_container" and not is_probe:
                save_state(state)
                sys.stderr.write("injected docker run failure\\n")
                sys.exit(1)
            running_after_start = True
            if FAIL_STAGE in ("crash_on_start", "probe_crash") and is_probe:
                running_after_start = False
            elif FAIL_STAGE == "live_crash" and not is_probe:
                running_after_start = False
            cid = f"cid-{{state['next_id']}}"
            state["next_id"] += 1
            state["containers"][name] = {{
                "id": cid,
                "running": running_after_start,
                "is_probe": is_probe,
                "ports": ports,
                "image": image,
                "mounts": mounts,
                "envs": envs,
                "user": user,
            }}
            # Simulate a real client POST /api/v1/attachments -> HTTP 201 right after
            # the live service port is published (before live readiness probe fails).
            if FAIL_STAGE == "live_unhealthy" and not is_probe and "/data" in mounts:
                data_root = Path(mounts["/data"])
                att_dir = data_root / "attachments"
                att_dir.mkdir(parents=True, exist_ok=True)
                upload_code = (
                    "import asyncio, httpx\\n"
                    "from pathlib import Path\\n"
                    "from httpx import ASGITransport\\n"
                    "from talaria_server.config import Settings\\n"
                    "from talaria_server.main import create_app\\n"
                    "async def do_upload():\\n"
                    f"    s = Settings(talaria_token={{envs.get('TALARIA_TOKEN', 'tok')!r}}, database_path=Path({{str(data_root / 'talaria.db')!r}}), attachments_dir=Path({{str(att_dir)!r}}), hermes_base_url='http://hermes.test', hermes_api_key='key')\\n"
                    "    app = create_app(s)\\n"
                    "    async with app.router.lifespan_context(app):\\n"
                    "        async with httpx.AsyncClient(transport=ASGITransport(app=app), base_url='http://test') as c:\\n"
                    "            r = await c.post('/api/v1/attachments', headers={{'Authorization': f'Bearer {{s.talaria_token}}'}}, files={{'file': ('confirmed_upload.xlsx', b'PK\\x03\\x04confirmed-201-upload', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')}})\\n"
                    "            assert r.status_code == 201, r.text\\n"
                    "            print(r.json()['id'])\\n"
                    "asyncio.run(do_upload())\\n"
                )
                up_proc = subprocess.run([PYTHON_BIN, "-c", upload_code], capture_output=True, text=True)
                if up_proc.returncode != 0:
                    sys.stderr.write(up_proc.stderr)
                    sys.exit(1)
                state["uploaded_id"] = up_proc.stdout.strip().splitlines()[-1]
            save_state(state)
            print(cid)
            sys.exit(0)

        save_state(state)
        if rest[:2] == ["sh", "-c"]:
            script = rest[2]
            if FAIL_STAGE == "backup" and "tar czf" in script:
                sys.stderr.write("injected ENOSPC during backup\\n")
                sys.exit(1)
            if FAIL_STAGE == "copy" and "cp -a" in script:
                dst_dir = Path(mounts["/dst"])
                (dst_dir / "partial.tmp").write_bytes(b"incomplete")
                sys.stderr.write("injected ENOSPC during copy\\n")
                sys.exit(1)
            rewritten = script
            for c_path, h_path in sorted(mounts.items(), key=lambda kv: -len(kv[0])):
                rewritten = rewritten.replace(c_path, h_path)
            preamble = (
                'if ! command -v sha256sum >/dev/null 2>&1; then '
                'sha256sum() {{ shasum -a 256 "$@"; }}; fi\\n'
            )
            proc = subprocess.run(["bash", "-c", preamble + rewritten])
            if proc.returncode == 0 and "cp -a" in script and "/dst" in mounts:
                if FAIL_STAGE == "manifest_mismatch":
                    (Path(mounts["/dst"]) / "extra-corrupt.bin").write_bytes(b"mismatch")
                state = load_state()
                record_staging_snapshot(state, "after_copy", mounts["/dst"])
                save_state(state)
            elif proc.returncode == 0 and "sha256sum" in script and "/dst" in mounts:
                state = load_state()
                record_staging_snapshot(state, "during_manifest_verify", mounts["/dst"])
                save_state(state)
            sys.exit(proc.returncode)

        if rest[:2] == ["python", "-c"]:
            if "/dst" in mounts and "PRAGMA integrity_check" in rest[2]:
                state = load_state()
                record_staging_snapshot(state, "during_db_verify", mounts["/dst"])
                save_state(state)
            if FAIL_STAGE == "db_corrupt" and "PRAGMA integrity_check" in rest[2]:
                print("malformed database disk image")
                sys.exit(0)
            code = rest[2]
            for c_path, h_path in sorted(mounts.items(), key=lambda kv: -len(kv[0])):
                code = code.replace(c_path, h_path)
            proc = subprocess.run([PYTHON_BIN, "-c", code])
            sys.exit(proc.returncode)

        sys.exit(0)

    save_state(state)
    sys.exit(0)


if __name__ == "__main__":
    main()
""",
        encoding="utf-8",
    )
    mock_docker.chmod(0o755)
    return bin_dir, state_file


def _seed_sqlite(db_path: Path, message_text: str) -> None:
    conn = sqlite3.connect(db_path)
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("CREATE TABLE IF NOT EXISTS notes (id INTEGER PRIMARY KEY, body TEXT)")
    conn.execute("INSERT INTO notes (body) VALUES (?)", (message_text,))
    conn.commit()
    conn.close()


def _run_migration(
    *,
    bin_dir: Path,
    extra_env: dict[str, str],
    extra_args: list[str] | None = None,
    strip_no_proxy: bool = False,
) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    if strip_no_proxy:
        for key in ("NO_PROXY", "no_proxy"):
            env.pop(key, None)
    env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"
    env.setdefault("READY_TIMEOUT_SECONDS", "2")
    env.update(extra_env)
    return subprocess.run(
        ["bash", str(SCRIPT_PATH), *(extra_args or [])],
        env=env,
        capture_output=True,
        text=True,
    )


def _start_local_health_server():
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/health":
                body = b'{"status":"ok","service":"talaria-server"}'
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            else:
                self.send_response(404)
                self.end_headers()

        def log_message(self, format, *args):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server


@pytest.mark.asyncio
async def test_migration_happy_path_large_archive_proxy_bypass_staging_quarantine_and_permissions(
    tmp_path: Path,
):
    bin_dir, state_file = _create_mock_docker(tmp_path)
    health_server = _start_local_health_server()
    try:
        health_port = health_server.server_address[1]

        # Seed realistic legacy source volume with 0755 root, 0644 DB/attachments, and 350 attachments.
        src_vol = tmp_path / "src-volume"
        src_vol.mkdir(mode=0o755)
        src_vol.chmod(0o755)
        src_att_dir = src_vol / "attachments"
        src_att_dir.mkdir(mode=0o755)
        src_att_dir.chmod(0o755)
        legacy_xlsx = b"PK\x03\x04migrated-xlsx-content"
        legacy_file = src_att_dir / "oldatt1.xlsx"
        legacy_file.write_bytes(legacy_xlsx)
        legacy_file.chmod(0o644)
        for idx in range(350):
            extra = src_att_dir / f"attachment_long_filename_padding_{idx:04d}_abcdef0123456789.bin"
            extra.write_bytes(b"x")
            extra.chmod(0o644)

        seed_settings = Settings(
            talaria_token="test-token",
            database_path=src_vol / "talaria.db",
            attachments_dir=src_att_dir,
            hermes_base_url="http://hermes.test",
            hermes_api_key="hermes-key",
        )
        seed_app = create_app(seed_settings)
        async with seed_app.router.lifespan_context(seed_app):
            await seed_app.state.services.repo.add_message(
                (await seed_app.state.services.repo.get_or_create_active_segment())["id"],
                role="user",
                content_md="历史聊天消息-验证保留",
                source_type="user",
            )
        (src_vol / "talaria.db").chmod(0o644)

        state = json.loads(state_file.read_text(encoding="utf-8"))
        state["volumes"]["talaria-data"] = str(src_vol)
        state["containers"]["talaria-server"] = {
            "id": "cid-old",
            "running": True,
            "image": "talaria-server",
            "mounts": {"/data": str(src_vol)},
            "envs": {},
        }
        state_file.write_text(json.dumps(state), encoding="utf-8")

        srv_root = tmp_path / "srv-talaria"
        srv_root.mkdir(mode=0o755)
        srv_root.chmod(0o755)
        target_dir = srv_root / "data"
        backup_dir = srv_root / "backups"

        # Inject broken HTTP_PROXY/http_proxy WITHOUT NO_PROXY to prove loopback /health probe connects directly.
        proc = _run_migration(
            bin_dir=bin_dir,
            strip_no_proxy=True,
            extra_env={
                "HTTP_PROXY": "http://127.0.0.1:1",
                "http_proxy": "http://127.0.0.1:1",
                "MOCK_HEALTH_PORT": str(health_port),
                "SOURCE_VOLUME": "talaria-data",
                "CONTAINER_NAME": "talaria-server",
                "IMAGE_NAME": "talaria-server",
                "TALARIA_DATA_DIR": str(target_dir),
                "TALARIA_BACKUP_DIR": str(backup_dir),
                "TALARIA_TOKEN": "tok-123",
                "HERMES_API_KEY": "hermes-123",
            },
        )
        assert proc.returncode == 0, f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}"
    finally:
        health_server.shutdown()
        health_server.server_close()

    after_state = json.loads(state_file.read_text(encoding="utf-8"))

    # Verify outer staging root stayed strictly 0700 throughout copy and verification.
    snapshots = after_state["staging_snapshots"]
    phases = {s["phase"]: s for s in snapshots}
    assert {"after_copy", "during_manifest_verify", "during_db_verify"} <= set(phases)
    for phase_name, snap in phases.items():
        assert snap["staging_root_mode"] == 0o700, f"{phase_name}: {snap}"
    assert list(srv_root.glob("data.staging.*")) == []

    # Verify portless pre-probe ran and was cleaned up before switching live container.
    assert "talaria-server" in after_state["containers"]
    assert not any("-probe-" in k for k in after_state["containers"])
    new_c = after_state["containers"]["talaria-server"]
    assert new_c["running"] is True
    assert new_c["ports"] == ["8765:8765"]
    assert new_c["mounts"]["/data"] == str(target_dir)
    assert new_c["envs"]["TALARIA_HOST_ATTACHMENTS_DIR"] == str(target_dir / "attachments")
    rollback_containers = [k for k in after_state["containers"] if k.startswith("talaria-server-pre-migration-")]
    assert len(rollback_containers) == 1
    assert after_state["containers"][rollback_containers[0]]["running"] is False
    assert (src_vol / "talaria.db").is_file()

    # Verify backup dir (0700), archive (0600), and migrated permissions.
    assert stat.S_IMODE(backup_dir.stat().st_mode) == 0o700
    backups = list(backup_dir.glob("talaria-data-*.tar.gz"))
    assert len(backups) == 1
    backup_archive = backups[0]
    assert stat.S_IMODE(backup_archive.stat().st_mode) == 0o600
    with tarfile.open(backup_archive, "r:gz") as tf:
        names = {m.name.lstrip("./") for m in tf.getmembers()}
        assert "talaria.db" in names
        assert "attachments/oldatt1.xlsx" in names

    migrated_db = target_dir / "talaria.db"
    migrated_att_dir = target_dir / "attachments"
    migrated_old_att = migrated_att_dir / "oldatt1.xlsx"
    assert stat.S_IMODE(target_dir.stat().st_mode) == 0o750
    assert stat.S_IMODE(migrated_db.stat().st_mode) == 0o600
    assert stat.S_IMODE(migrated_att_dir.stat().st_mode) & 0o777 == 0o750
    assert stat.S_IMODE(migrated_old_att.stat().st_mode) == 0o640
    assert migrated_old_att.read_bytes() == legacy_xlsx

    # Boot app against migrated dir, verify old history AND new upload permissions (0640).
    new_settings = Settings(
        talaria_token="tok-123",
        database_path=migrated_db,
        attachments_dir=migrated_att_dir,
        host_attachments_dir=migrated_att_dir,
        hermes_base_url="http://hermes.test",
        hermes_api_key="hermes-123",
    )
    new_app = create_app(new_settings)
    async with new_app.router.lifespan_context(new_app):
        async with httpx.AsyncClient(
            transport=ASGITransport(app=new_app), base_url="http://test"
        ) as client:
            headers = {"Authorization": "Bearer tok-123"}
            msgs = (await client.get("/api/v1/messages", headers=headers)).json()["messages"]
            assert any("历史聊天消息-验证保留" in m["content_md"] for m in msgs)

            up = await client.post(
                "/api/v1/attachments",
                headers=headers,
                files={"file": ("new_upload.xlsx", b"PK\x03\x04new-upload", "application/octet-stream")},
            )
            assert up.status_code == 201
            new_att_id = up.json()["id"]

    new_uploaded_file = migrated_att_dir / f"{new_att_id}.xlsx"
    assert new_uploaded_file.is_file()
    assert stat.S_IMODE(new_uploaded_file.stat().st_mode) == 0o640
    assert stat.S_IMODE(migrated_db.stat().st_mode) == 0o600

    # Cross-identity POSIX permission checks across all path components.
    owner_st = target_dir.stat()
    owner_uid = owner_st.st_uid
    shared_gid = owner_st.st_gid
    hermes_uid = owner_uid + 1001
    unrelated_uid = 65534
    unrelated_gid = 65534

    assert _posix_can_access(
        migrated_old_att, uid=hermes_uid, gids={shared_gid}, want_read=True, stop_at=srv_root
    )
    assert _posix_can_access(
        new_uploaded_file, uid=hermes_uid, gids={shared_gid}, want_read=True, stop_at=srv_root
    )
    assert not _posix_can_access(
        migrated_db, uid=hermes_uid, gids={shared_gid}, want_read=True, stop_at=srv_root
    )
    assert not _posix_can_access(
        backup_archive, uid=hermes_uid, gids={shared_gid}, want_read=True, stop_at=srv_root
    )
    for sensitive_path in (migrated_old_att, new_uploaded_file, migrated_db, backup_archive):
        assert not _posix_can_access(
            sensitive_path,
            uid=unrelated_uid,
            gids={unrelated_gid},
            want_read=True,
            stop_at=srv_root,
        )


def test_migration_refuses_non_empty_target_without_overwriting_or_stopping_container(tmp_path: Path):
    bin_dir, state_file = _create_mock_docker(tmp_path)

    src_vol = tmp_path / "src-volume"
    src_vol.mkdir()
    _seed_sqlite(src_vol / "talaria.db", "old-volume-message")

    target_dir = tmp_path / "srv-talaria" / "data"
    target_dir.mkdir(parents=True)
    _seed_sqlite(target_dir / "talaria.db", "existing-host-message")
    before_bytes = (target_dir / "talaria.db").read_bytes()

    state = json.loads(state_file.read_text(encoding="utf-8"))
    state["volumes"]["talaria-data"] = str(src_vol)
    state["containers"]["talaria-server"] = {"id": "cid-old", "running": True, "mounts": {"/data": str(src_vol)}}
    state_file.write_text(json.dumps(state), encoding="utf-8")

    proc = _run_migration(
        bin_dir=bin_dir,
        extra_env={
            "TALARIA_DATA_DIR": str(target_dir),
            "TALARIA_BACKUP_DIR": str(tmp_path / "srv-talaria" / "backups"),
            "TALARIA_TOKEN": "tok",
            "HERMES_API_KEY": "key",
        },
    )
    assert proc.returncode != 0
    assert "not empty" in proc.stderr.lower()
    assert (target_dir / "talaria.db").read_bytes() == before_bytes
    conn = sqlite3.connect(target_dir / "talaria.db")
    rows = [r[0] for r in conn.execute("SELECT body FROM notes").fetchall()]
    conn.close()
    assert rows == ["existing-host-message"]
    after_state = json.loads(state_file.read_text(encoding="utf-8"))
    assert after_state["containers"]["talaria-server"]["running"] is True
    assert list(after_state["containers"].keys()) == ["talaria-server"]


def test_migration_refuses_autoremove_container_before_stopping(tmp_path: Path):
    bin_dir, state_file = _create_mock_docker(tmp_path)

    src_vol = tmp_path / "src-volume"
    src_vol.mkdir()
    _seed_sqlite(src_vol / "talaria.db", "old-volume-message")

    state = json.loads(state_file.read_text(encoding="utf-8"))
    state["volumes"]["talaria-data"] = str(src_vol)
    state["containers"]["talaria-server"] = {
        "id": "cid-ephemeral",
        "running": True,
        "auto_remove": True,
        "mounts": {"/data": str(src_vol)},
    }
    state_file.write_text(json.dumps(state), encoding="utf-8")

    target_dir = tmp_path / "srv-talaria" / "data"
    proc = _run_migration(
        bin_dir=bin_dir,
        extra_env={
            "TALARIA_DATA_DIR": str(target_dir),
            "TALARIA_BACKUP_DIR": str(tmp_path / "srv-talaria" / "backups"),
            "TALARIA_TOKEN": "tok",
            "HERMES_API_KEY": "key",
        },
    )
    assert proc.returncode != 0
    assert "--rm" in proc.stderr and "autoremove" in proc.stderr.lower()
    assert not target_dir.exists()
    after_state = json.loads(state_file.read_text(encoding="utf-8"))
    # Old --rm container was NEVER stopped or deleted.
    assert "talaria-server" in after_state["containers"]
    assert after_state["containers"]["talaria-server"]["running"] is True
    assert not any(ev[0] == "stop" for ev in after_state["events"])


@pytest.mark.parametrize(
    "fail_stage",
    ["backup", "copy", "manifest_mismatch", "db_corrupt", "crash_on_start", "unhealthy"],
)
def test_migration_rolls_back_and_cleans_staging_on_pre_switch_failures(
    tmp_path: Path, fail_stage: str
):
    bin_dir, state_file = _create_mock_docker(tmp_path)

    src_vol = tmp_path / "src-volume"
    src_vol.mkdir(mode=0o755)
    src_vol.chmod(0o755)
    _seed_sqlite(src_vol / "talaria.db", "old-volume-message")
    (src_vol / "talaria.db").chmod(0o644)
    (src_vol / "attachments").mkdir(mode=0o755)
    (src_vol / "attachments").chmod(0o755)
    (src_vol / "attachments" / "oldatt1.xlsx").write_bytes(b"PK\x03\x04orig")
    (src_vol / "attachments" / "oldatt1.xlsx").chmod(0o644)

    state = json.loads(state_file.read_text(encoding="utf-8"))
    state["volumes"]["talaria-data"] = str(src_vol)
    state["containers"]["talaria-server"] = {"id": "cid-old", "running": True, "mounts": {"/data": str(src_vol)}}
    state_file.write_text(json.dumps(state), encoding="utf-8")

    srv_root = tmp_path / "srv-talaria"
    target_dir = srv_root / "data"
    backup_dir = srv_root / "backups"

    proc = _run_migration(
        bin_dir=bin_dir,
        extra_env={
            "MOCK_DOCKER_FAIL": fail_stage,
            "READY_TIMEOUT_SECONDS": "1",
            "TALARIA_DATA_DIR": str(target_dir),
            "TALARIA_BACKUP_DIR": str(backup_dir),
            "TALARIA_TOKEN": "tok",
            "HERMES_API_KEY": "key",
        },
    )
    assert proc.returncode != 0
    # Failure occurred before live port was published -> staging & target cleaned cleanly.
    assert not target_dir.exists()
    assert list(srv_root.glob("data.staging.*")) == []

    after_state = json.loads(state_file.read_text(encoding="utf-8"))
    for snap in after_state["staging_snapshots"]:
        assert snap["staging_root_mode"] == 0o700, snap

    # Original container is restored with original mount and restarted back to running; no probe left behind.
    assert list(after_state["containers"].keys()) == ["talaria-server"]
    assert after_state["containers"]["talaria-server"]["running"] is True
    assert after_state["containers"]["talaria-server"]["mounts"]["/data"] == str(src_vol)
    assert (src_vol / "attachments" / "oldatt1.xlsx").read_bytes() == b"PK\x03\x04orig"


@pytest.mark.asyncio
async def test_migration_keeps_live_service_and_confirmed_upload_downloadable_when_live_probe_fails(
    tmp_path: Path,
):
    bin_dir, state_file = _create_mock_docker(tmp_path)

    src_vol = tmp_path / "src-volume"
    src_vol.mkdir()
    src_att = src_vol / "attachments"
    src_att.mkdir()

    # Seed real Talaria schema and an existing chat message in the old volume.
    seed_settings = Settings(
        talaria_token="tok",
        database_path=src_vol / "talaria.db",
        attachments_dir=src_att,
        hermes_base_url="http://hermes.test",
        hermes_api_key="key",
    )
    seed_app = create_app(seed_settings)
    async with seed_app.router.lifespan_context(seed_app):
        await seed_app.state.services.repo.add_message(
            (await seed_app.state.services.repo.get_or_create_active_segment())["id"],
            role="user",
            content_md="旧卷里的历史消息",
            source_type="user",
        )

    state = json.loads(state_file.read_text(encoding="utf-8"))
    state["volumes"]["talaria-data"] = str(src_vol)
    state["containers"]["talaria-server"] = {"id": "cid-old", "running": True, "mounts": {"/data": str(src_vol)}}
    state_file.write_text(json.dumps(state), encoding="utf-8")

    target_dir = tmp_path / "srv-talaria" / "data"
    proc = _run_migration(
        bin_dir=bin_dir,
        extra_env={
            "MOCK_DOCKER_FAIL": "live_unhealthy",
            "READY_TIMEOUT_SECONDS": "1",
            "TALARIA_DATA_DIR": str(target_dir),
            "TALARIA_BACKUP_DIR": str(tmp_path / "srv-talaria" / "backups"),
            "TALARIA_TOKEN": "tok",
            "HERMES_API_KEY": "key",
        },
    )
    assert proc.returncode != 0
    assert "skipping rollback to stale volume" in proc.stderr.lower()

    # Because a real HTTP 201 upload was committed to target_dir, the active live container
    # MUST stay serving target_dir (NOT roll back to the stale old volume which would 404).
    after_state = json.loads(state_file.read_text(encoding="utf-8"))
    uploaded_id = after_state["uploaded_id"]
    active = after_state["containers"]["talaria-server"]
    assert active["running"] is True
    assert active["id"] != "cid-old"
    active_data_dir = Path(active["mounts"]["/data"])
    assert active_data_dir == target_dir

    # Verify downloading with the confirmed attachment ID against the active container's data dir returns 200 (not 404).
    verify_settings = Settings(
        talaria_token="tok",
        database_path=active_data_dir / "talaria.db",
        attachments_dir=active_data_dir / "attachments",
        hermes_base_url="http://hermes.test",
        hermes_api_key="key",
    )
    verify_app = create_app(verify_settings)
    async with verify_app.router.lifespan_context(verify_app):
        async with httpx.AsyncClient(
            transport=ASGITransport(app=verify_app), base_url="http://test"
        ) as client:
            headers = {"Authorization": "Bearer tok"}
            dl = await client.get(f"/api/v1/attachments/{uploaded_id}", headers=headers)
            assert dl.status_code == 200
            assert dl.content == b"PK\x03\x04confirmed-201-upload"

            msgs = (await client.get("/api/v1/messages", headers=headers)).json()["messages"]
            assert any("旧卷里的历史消息" in m["content_md"] for m in msgs)


def test_migration_rolls_back_cleanly_when_live_probe_fails_without_writes(tmp_path: Path):
    bin_dir, state_file = _create_mock_docker(tmp_path)

    src_vol = tmp_path / "src-volume"
    src_vol.mkdir()
    _seed_sqlite(src_vol / "talaria.db", "old-volume-message")

    state = json.loads(state_file.read_text(encoding="utf-8"))
    state["volumes"]["talaria-data"] = str(src_vol)
    state["containers"]["talaria-server"] = {"id": "cid-old", "running": True, "mounts": {"/data": str(src_vol)}}
    state_file.write_text(json.dumps(state), encoding="utf-8")

    target_dir = tmp_path / "srv-talaria" / "data"
    proc = _run_migration(
        bin_dir=bin_dir,
        extra_env={
            "MOCK_DOCKER_FAIL": "live_unhealthy_no_writes",
            "READY_TIMEOUT_SECONDS": "1",
            "TALARIA_DATA_DIR": str(target_dir),
            "TALARIA_BACKUP_DIR": str(tmp_path / "srv-talaria" / "backups"),
            "TALARIA_TOKEN": "tok",
            "HERMES_API_KEY": "key",
        },
    )
    assert proc.returncode != 0
    # Zero writes occurred -> safe to stop/remove new container, remove promoted dir, and restore old container.
    after_state = json.loads(state_file.read_text(encoding="utf-8"))
    assert list(after_state["containers"].keys()) == ["talaria-server"]
    assert after_state["containers"]["talaria-server"]["id"] == "cid-old"
    assert after_state["containers"]["talaria-server"]["running"] is True
    assert not target_dir.exists()


@pytest.mark.parametrize("fail_stage", ["probe_crash", "live_unhealthy_no_writes"])
def test_migration_cleans_up_new_container_when_no_old_container_exists(
    tmp_path: Path, fail_stage: str
):
    bin_dir, state_file = _create_mock_docker(tmp_path)

    src_vol = tmp_path / "src-volume"
    src_vol.mkdir()
    _seed_sqlite(src_vol / "talaria.db", "old-volume-message")

    # No existing container in state["containers"] (user already removed old container).
    state = json.loads(state_file.read_text(encoding="utf-8"))
    state["volumes"]["talaria-data"] = str(src_vol)
    state_file.write_text(json.dumps(state), encoding="utf-8")

    target_dir = tmp_path / "srv-talaria" / "data"
    proc = _run_migration(
        bin_dir=bin_dir,
        extra_env={
            "MOCK_DOCKER_FAIL": fail_stage,
            "READY_TIMEOUT_SECONDS": "1",
            "TALARIA_DATA_DIR": str(target_dir),
            "TALARIA_BACKUP_DIR": str(tmp_path / "srv-talaria" / "backups"),
            "TALARIA_TOKEN": "tok",
            "HERMES_API_KEY": "key",
        },
    )
    assert proc.returncode != 0
    # Newly created container MUST be stopped and removed even without any pre-existing container.
    after_state = json.loads(state_file.read_text(encoding="utf-8"))
    assert after_state["containers"] == {}
    assert not target_dir.exists()


def test_migration_aborts_when_source_volume_missing_db(tmp_path: Path):
    bin_dir, state_file = _create_mock_docker(tmp_path)

    src_vol = tmp_path / "empty-src-volume"
    src_vol.mkdir()

    state = json.loads(state_file.read_text(encoding="utf-8"))
    state["volumes"]["talaria-data"] = str(src_vol)
    state["containers"]["talaria-server"] = {"id": "cid-old", "running": True, "mounts": {"/data": str(src_vol)}}
    state_file.write_text(json.dumps(state), encoding="utf-8")

    target_dir = tmp_path / "srv-talaria" / "data"
    proc = _run_migration(
        bin_dir=bin_dir,
        extra_env={
            "TALARIA_DATA_DIR": str(target_dir),
            "TALARIA_BACKUP_DIR": str(tmp_path / "srv-talaria" / "backups"),
            "TALARIA_TOKEN": "tok",
            "HERMES_API_KEY": "key",
        },
    )
    assert proc.returncode != 0
    assert "talaria.db" in proc.stderr
    assert not target_dir.exists()
    after_state = json.loads(state_file.read_text(encoding="utf-8"))
    assert after_state["containers"]["talaria-server"]["running"] is True


@pytest.mark.asyncio
async def test_existing_group_owned_db_and_attachments_dir_start_and_upload_without_chmod_error(
    tmp_path: Path, monkeypatch
):
    """Existing root-owned, group-writable DB (0660) and attachments dir (0770) must start and accept uploads."""
    data_dir = tmp_path / "group-owned-data"
    att_dir = data_dir / "attachments"
    att_dir.mkdir(parents=True)
    db_path = data_dir / "talaria.db"

    seed_settings = Settings(
        talaria_token="test-token",
        database_path=db_path,
        attachments_dir=att_dir,
        hermes_base_url="http://hermes.test",
        hermes_api_key="hermes-key",
    )
    seed_app = create_app(seed_settings)
    async with seed_app.router.lifespan_context(seed_app):
        await seed_app.state.services.repo.add_message(
            (await seed_app.state.services.repo.get_or_create_active_segment())["id"],
            role="user",
            content_md="既有同组数据库消息",
            source_type="user",
        )
    db_path.chmod(0o660)
    att_dir.chmod(0o770)

    real_chmod = os.chmod
    protected_paths = {
        data_dir.resolve(),
        att_dir.resolve(),
        db_path.resolve(),
        Path(f"{db_path.resolve()}-wal"),
        Path(f"{db_path.resolve()}-shm"),
    }

    def guarded_chmod(path, mode, *args, **kwargs):
        resolved = Path(path).resolve()
        if resolved in protected_paths:
            raise PermissionError(1, "Operation not permitted", str(path))
        return real_chmod(path, mode, *args, **kwargs)

    monkeypatch.setattr(os, "chmod", guarded_chmod)

    app = create_app(seed_settings)
    async with app.router.lifespan_context(app):
        async with httpx.AsyncClient(
            transport=ASGITransport(app=app), base_url="http://test"
        ) as client:
            headers = {"Authorization": "Bearer test-token"}
            msgs = (await client.get("/api/v1/messages", headers=headers)).json()["messages"]
            assert any("既有同组数据库消息" in m["content_md"] for m in msgs)

            up = await client.post(
                "/api/v1/attachments",
                headers=headers,
                files={"file": ("group_upload.csv", b"a,b\n1,2\n", "text/csv")},
            )
            assert up.status_code == 201
            att_id = up.json()["id"]

    assert stat.S_IMODE(db_path.stat().st_mode) == 0o660
    assert stat.S_IMODE(att_dir.stat().st_mode) == 0o770
    uploaded = att_dir / f"{att_id}.csv"
    assert uploaded.is_file()
    assert stat.S_IMODE(uploaded.stat().st_mode) == 0o640
