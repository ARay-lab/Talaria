"""Bind only a live, direct Linux Hermes console script to its own interpreter."""
import asyncio
import json
import os
import signal
import tokenize
from pathlib import Path

_LAUNCHER = '''# -*- coding: utf-8 -*-
import sys
from acp_adapter.entry import main
if __name__ == "__main__":
    if sys.argv[0].endswith("-script.pyw"):
        sys.argv[0] = sys.argv[0][:-11]
    elif sys.argv[0].endswith(".exe"):
        sys.argv[0] = sys.argv[0][:-4]
    sys.exit(main())
'''

def bootstrap_signature(code, root):
    """Ignore formatting only. Preserve executable tokens and block structure."""
    import hashlib
    import io
    import json
    import tokenize

    tokens = []
    for token in tokenize.generate_tokens(io.StringIO(code).readline):
        kind, value = token.type, token.string
        if kind in (tokenize.COMMENT, tokenize.NL):
            continue
        if kind == tokenize.INDENT:
            value = ""
        elif kind == tokenize.STRING and value == repr(str(root)):
            value = "<checkout>"
        tokens.append((tokenize.tok_name[kind], value))
    return hashlib.sha256(json.dumps(tokens).encode()).hexdigest()


class UnknownBootstrap(ValueError):
    pass


def managed_launcher(script, proc):
    """Match the installed Hermes 1.1.1 bootstrap, never evaluate shell text."""
    import shlex

    if script.stat().st_size < 1024:
        words = shlex.split(script.read_text(), comments=True)
        if len(words) != 3 or words[0] != "exec" or words[2] != "$@":
            return None
        script = Path(words[1])
    if not script.is_absolute() or script.stat().st_size > 65536:
        return None
    root = script.parents[2]
    if script != root / ".hermes/bin/hermes-acp":
        return None
    words = shlex.split(script.read_text(), comments=True)
    if len(words) != 6 or words[0] != "exec" or words[2:4] != ["-I", "-c"] or words[-1] != "$@":
        return None
    python, code = words[1], words[4]
    if bootstrap_signature(code, root) != "c38fb4ec041c2a5810c3b040ae575812020c5f24d3c903cb77349208096bc5c2":
        raise UnknownBootstrap
    if (proc / "cmdline").read_bytes().split(b"\0") != [os.fsencode(v) for v in words[1:-1]] + [b""]:
        return None
    sites = set()
    for line in (proc / "maps").read_text().splitlines():
        if "/site-packages/" in line and ".so" in line:
            site = Path(line.split(None, 5)[5].split("/site-packages/")[0]) / "site-packages"
            sites.add(site)
    if len(sites) != 1:
        return None
    site = sites.pop()
    if not site.match("installs/*/environments/*/venv/lib/python*/site-packages"):
        return None
    return python, {"TALARIA_ROOT": str(root), "TALARIA_SITE": str(site)}


def binding(runtime):
    runtime.binding_reason = "无法确认本机 Hermes 实例或 Profile"
    if not runtime.rpc or not runtime.rpc.running or len(runtime.argv) != 1:
        return None
    try:
        script = Path(runtime.argv[0])
        proc = Path("/proc") / str(runtime.rpc.process.pid)
        if script.name != "hermes-acp" or proc.stat().st_uid != os.getuid():
            return None
        extra = {}
        if script.stat().st_size > 65536:
            return None
        first, _, body = script.read_text().partition("\n")
        if body == _LAUNCHER:
            python = first.removeprefix("#!")
            if (proc / "cmdline").read_bytes().split(b"\0") != [os.fsencode(python), os.fsencode(script), b""]:
                return None
        else:
            managed = managed_launcher(script, proc)
            if not managed:
                runtime.binding_reason = "无法核对 Hermes 启动器、运行进程或依赖目录"
                return None
            python, extra = managed
        if not python.startswith("/") or not (proc / "exe").samefile(python):
            return None
        env = dict(pair.split("=", 1) for pair in (proc / "environ").read_text().split("\0") if "=" in pair)
        if any(env.get(k) for k in (
            "HERMES_MANAGED", "HERMES_PROFILE", "HERMES_CONFIG", "HERMES_CONFIG_PATH",
            "HERMES_ENV", "HERMES_ENV_PATH", "HERMES_DATA_DIR_SUFFIX", "PYTHONHOME", "PYTHONPATH",
        )):
            return None
        home = Path(env["HOME"])
        target = Path(env.get("HERMES_HOME") or home / ".hermes")
        if "$" in str(target) or str(target) != str(target).strip():
            return None
        if not target.is_absolute() or not (target / "config.yaml").is_file():
            return None
        return python, dict(HOME=str(home), HERMES_HOME=str(target), PATH=os.defpath, **extra)
    except (UnknownBootstrap, tokenize.TokenError, SyntaxError):
        runtime.binding_reason = "未验证的 Hermes 包装器版本，已关闭本机管理。请检查 Talaria 版本兼容性"
        return None
    except (OSError, ValueError, KeyError, AttributeError, IndexError):
        return None


async def local_call(runtime, change=None):
    rpc = runtime.rpc
    bound = binding(runtime)
    if not bound:
        return None
    python, env = bound
    try:
        proc = await asyncio.create_subprocess_exec(
            python, "-I", str(Path(__file__).with_name("model_helper.py")),
            env=env, cwd=runtime.settings.acp_cwd, start_new_session=True, stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
        try:
            async with asyncio.timeout(12):
                output, _ = await proc.communicate(json.dumps(change).encode())
        finally:
            if proc.returncode is None:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                await proc.wait()
        if proc.returncode == 0 and runtime.rpc is rpc and binding(runtime) == bound:
            value = json.loads(output)
            if isinstance(value, dict) or (isinstance(value, str) and runtime.clean(value) == value):
                return value
    except (OSError, TimeoutError, ValueError):
        pass
    return None


async def default_model(runtime, change=None):
    value = await local_call(runtime, change)
    return value if isinstance(value, str) else None
