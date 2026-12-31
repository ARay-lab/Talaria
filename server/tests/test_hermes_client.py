import json

import httpx
import pytest
from talaria_server.hermes.client import HermesClient


def _stream_body():
    return "\n".join(
        [
            ": keepalive",
            "",
            "event: response.output_text.delta",
            'data: {"type":"response.output_text.delta","delta":"Hi"}',
            "",
            "event: response.completed",
            'data: {"type":"response.completed","response":{"id":"resp_9","status":"completed","output":['
            '{"type":"message","content":[{"type":"output_text","text":"Hi there"}]}]}}',
            "",
        ]
    )


@pytest.mark.asyncio
async def test_stream_turn_sends_responses_payload_and_headers(settings):
    captured = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["path"] = request.url.path
        captured["headers"] = {k.lower(): v for k, v in request.headers.items()}
        captured["json"] = json.loads(request.content)
        return httpx.Response(
            200, headers={"content-type": "text/event-stream"}, content=_stream_body().encode()
        )

    transport = httpx.MockTransport(handler)
    client = HermesClient(settings, transport=transport)
    events = [
        e
        async for e in client.stream_turn(
            "hello",
            segment_external_id="seg-1",
            message_id="42",
            quote={"title": "Feed"},
            attachments=[],
        )
    ]
    assert captured["path"] == "/v1/responses"
    assert captured["json"]["stream"] is True
    assert captured["json"]["store"] is True
    assert captured["json"]["conversation"] == "talaria-seg-1"
    assert "hello" in captured["json"]["input"]
    assert "Feed" in captured["json"]["input"]
    assert captured["headers"]["authorization"] == "Bearer hermes-key"
    assert captured["headers"]["x-hermes-session-key"] == "talaria-test"
    assert captured["headers"]["idempotency-key"] == "talaria-seg-1-42"
    assert [e.kind for e in events] == ["delta", "completed"]
    assert events[-1].text == "Hi there"
    await client.close()


@pytest.mark.asyncio
async def test_health_and_models_and_recovery(settings):
    calls = []

    def handler(request: httpx.Request) -> httpx.Response:
        calls.append((request.method, request.url.path))
        if request.url.path == "/health":
            return httpx.Response(200, json={"status": "ok"})
        if request.url.path == "/v1/models":
            return httpx.Response(200, json={"data": [{"id": "hermes-agent"}]})
        if request.method == "GET" and request.url.path == "/v1/responses/resp_1":
            return httpx.Response(200, json={"status": "completed"})
        return httpx.Response(404)

    client = HermesClient(settings, transport=httpx.MockTransport(handler))
    assert await client.health() == {"status": "ok", "reachable": True}
    assert await client.list_models() == ["hermes-agent"]
    assert (await client.get_response("resp_1"))["status"] == "completed"
    assert not any(method == "DELETE" for method, _ in calls)
    await client.close()


@pytest.mark.asyncio
async def test_stream_error_raises_hermes_error(settings):
    def handler(request):
        return httpx.Response(500, json={"error": {"message": "boom"}})

    client = HermesClient(settings, transport=httpx.MockTransport(handler))
    with pytest.raises(Exception) as exc:
        async for _ in client.stream_turn("hi", segment_external_id="s", message_id="1"):
            pass
    assert "500" in str(exc.value) or "boom" in str(exc.value)
    await client.close()


@pytest.mark.asyncio
async def test_attachments_pass_through_gbk_csv_and_arbitrary_binary_with_host_path(
    settings, tmp_path
):
    captured = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["json"] = json.loads(request.content)
        return httpx.Response(
            200, headers={"content-type": "text/event-stream"}, content=_stream_body().encode()
        )

    csv_path = tmp_path / "abc.csv"
    csv_path.write_bytes("交易时间,商品说明,金额\n2026-12-28,午餐,32.50\n".encode("gb18030"))
    xlsx_path = tmp_path / "def.xlsx"
    xlsx_path.write_bytes(b"PK\x03\x04binary-excel-bytes")
    bad_png_path = tmp_path / "bad.png"
    bad_png_path.write_bytes(b"not-a-real-png")

    settings.host_attachments_dir = tmp_path / "host-mount"
    client = HermesClient(settings, transport=httpx.MockTransport(handler))
    events = [
        e
        async for e in client.stream_turn(
            "帮我记账",
            segment_external_id="seg-1",
            message_id="99",
            attachments=[
                {
                    "filename": "支付宝账单.csv",
                    "mime_type": "application/octet-stream",
                    "path": str(csv_path),
                },
                {
                    "filename": "微信账单.xlsx",
                    "mime_type": "application/octet-stream",
                    "path": str(xlsx_path),
                },
                {
                    "filename": "broken.png",
                    "mime_type": "image/png",
                    "path": str(bad_png_path),
                },
            ],
        )
    ]
    assert events[-1].kind == "completed"
    prompt = captured["json"]["input"]
    assert isinstance(prompt, str)
    assert "帮我记账" in prompt
    assert "商品说明" in prompt and "午餐" in prompt
    assert str(settings.host_attachments_dir / "abc.csv") in prompt
    assert "微信账单.xlsx" in prompt
    assert str(settings.host_attachments_dir / "def.xlsx") in prompt
    assert "broken.png" in prompt
    assert str(settings.host_attachments_dir / "bad.png") in prompt
    await client.close()


@pytest.mark.asyncio
async def test_truncated_gb18030_and_utf8_decode_cleanly_without_garbling(settings, tmp_path):
    captured = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["json"] = json.loads(request.content)
        return httpx.Response(
            200, headers={"content-type": "text/event-stream"}, content=_stream_body().encode()
        )

    # 1 ASCII byte + 8193 * 8 bytes = 65545 bytes -> crosses 64 KiB boundary mid-character
    gbk_path = tmp_path / "big_gbk.csv"
    gbk_path.write_bytes(b"a" + "交易金额".encode("gb18030") * 8193)

    # UTF-8 3-byte Chinese chars split across 64 KiB boundary
    utf8_path = tmp_path / "big_utf8.txt"
    utf8_path.write_bytes(b"a" + "你好世界".encode("utf-8") * 6000)

    client = HermesClient(settings, transport=httpx.MockTransport(handler))
    events = [
        e
        async for e in client.stream_turn(
            "分析",
            segment_external_id="seg-2",
            message_id="100",
            attachments=[
                {"filename": "big_gbk.csv", "mime_type": "text/csv; charset=gb18030", "path": str(gbk_path)},
                {"filename": "big_utf8.txt", "mime_type": "text/plain; charset=utf-8", "path": str(utf8_path)},
            ],
        )
    ]
    assert events[-1].kind == "completed"
    prompt = captured["json"]["input"]
    assert "交易金额" in prompt
    assert "你好世界" in prompt
    assert "\ufffd" not in prompt
    assert "内联预览已截断至 64 KiB" in prompt
    await client.close()


@pytest.mark.asyncio
async def test_compressed_and_binary_mime_not_inlined_and_relative_path_resolved(
    settings, tmp_path, monkeypatch
):
    captured = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["json"] = json.loads(request.content)
        return httpx.Response(
            200, headers={"content-type": "text/event-stream"}, content=_stream_body().encode()
        )

    monkeypatch.chdir(tmp_path)
    rel_dir = tmp_path / "data" / "attachments"
    rel_dir.mkdir(parents=True)

    gz_path = rel_dir / "report.csv.gz"
    gz_path.write_bytes(b"\x1f\x8b\x08\x00\x00\x00\x00\x00fake-gzip-stream")
    ts_path = rel_dir / "clip.ts"
    ts_path.write_bytes(b"G\x40\x00\x10not-typescript-video-stream")
    pdf_path = rel_dir / "doc.pdf"
    pdf_path.write_bytes(b"%PDF-1.7\nfake-pdf")

    monkeypatch.setenv("TALARIA_HOST_ATTACHMENTS_DIR", "   ")
    from talaria_server.config import Settings

    assert Settings.from_env().host_attachments_dir is None

    settings.host_attachments_dir = None
    client = HermesClient(settings, transport=httpx.MockTransport(handler))
    events = [
        e
        async for e in client.stream_turn(
            "检查附件",
            segment_external_id="seg-3",
            message_id="101",
            attachments=[
                {"filename": "report.csv.gz", "mime_type": "application/gzip", "path": "data/attachments/report.csv.gz"},
                {"filename": "clip.ts", "mime_type": "video/mp2t", "path": "data/attachments/clip.ts"},
                {"filename": "doc.pdf", "mime_type": "application/pdf", "path": "data/attachments/doc.pdf"},
            ],
        )
    ]
    assert events[-1].kind == "completed"
    prompt = captured["json"]["input"]
    assert "fake-gzip-stream" not in prompt
    assert "not-typescript-video-stream" not in prompt
    assert "--- 附件文件 report.csv.gz ---" in prompt
    assert "--- 附件文件 clip.ts ---" in prompt
    assert "--- 附件文件 doc.pdf ---" in prompt
    assert str(pdf_path.resolve()) in prompt
    await client.close()


@pytest.mark.asyncio
async def test_ambiguous_csv_encoding_signals_and_fallback(settings, tmp_path):
    captured = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["json"] = json.loads(request.content)
        return httpx.Response(
            200, headers={"content-type": "text/event-stream"}, content=_stream_body().encode()
        )

    # "陆".encode("gb18030") == b"\xc2\xbd" == "½".encode("utf-8")
    ambiguous_bytes = "陆,200\n".encode("gb18030")
    no_charset_path = tmp_path / "ambiguous_no_charset.csv"
    no_charset_path.write_bytes(ambiguous_bytes)
    explicit_gbk_path = tmp_path / "explicit_gbk.csv"
    explicit_gbk_path.write_bytes(ambiguous_bytes)
    explicit_utf8_path = tmp_path / "explicit_utf8.csv"
    explicit_utf8_path.write_bytes(ambiguous_bytes)
    utf8_bom_path = tmp_path / "utf8_bom.csv"
    utf8_bom_path.write_bytes(b"\xef\xbb\xbf" + ambiguous_bytes)

    client = HermesClient(settings, transport=httpx.MockTransport(handler))

    # 1. Ambiguous CSV without charset or BOM must NOT inline a guessed body; hand path to Hermes.
    events = [
        e
        async for e in client.stream_turn(
            "核对无编码账单",
            segment_external_id="seg-4a",
            message_id="102",
            attachments=[
                {
                    "filename": "ambiguous_no_charset.csv",
                    "mime_type": "text/csv",
                    "path": str(no_charset_path),
                }
            ],
        )
    ]
    assert events[-1].kind == "completed"
    prompt = captured["json"]["input"]
    assert "--- 附件文件 ambiguous_no_charset.csv ---" in prompt
    assert str(no_charset_path.resolve()) in prompt
    assert "½,200" not in prompt
    assert "陆,200" not in prompt

    # 2. Explicit GB18030 charset inlines as "陆,200".
    events = [
        e
        async for e in client.stream_turn(
            "读取GB18030",
            segment_external_id="seg-4b",
            message_id="103",
            attachments=[
                {
                    "filename": "explicit_gbk.csv",
                    "mime_type": "text/csv; charset=gb18030",
                    "path": str(explicit_gbk_path),
                }
            ],
        )
    ]
    assert events[-1].kind == "completed"
    prompt = captured["json"]["input"]
    assert "陆,200" in prompt
    assert "½,200" not in prompt

    # 3. Explicit UTF-8 charset inlines as "½,200".
    events = [
        e
        async for e in client.stream_turn(
            "读取UTF8",
            segment_external_id="seg-4c",
            message_id="104",
            attachments=[
                {
                    "filename": "explicit_utf8.csv",
                    "mime_type": "text/csv; charset=utf-8",
                    "path": str(explicit_utf8_path),
                }
            ],
        )
    ]
    assert events[-1].kind == "completed"
    prompt = captured["json"]["input"]
    assert "½,200" in prompt
    assert "陆,200" not in prompt

    # 4. UTF-8 BOM without charset inlines as UTF-8 with BOM stripped.
    events = [
        e
        async for e in client.stream_turn(
            "读取BOM",
            segment_external_id="seg-4d",
            message_id="105",
            attachments=[
                {
                    "filename": "utf8_bom.csv",
                    "mime_type": "text/csv",
                    "path": str(utf8_bom_path),
                }
            ],
        )
    ]
    assert events[-1].kind == "completed"
    prompt = captured["json"]["input"]
    assert "½,200" in prompt
    assert "\ufeff" not in prompt
    assert "陆,200" not in prompt
    await client.close()


@pytest.mark.asyncio
async def test_hermes_host_side_opens_xlsx_and_overlong_text_via_host_attachments_dir(
    settings, tmp_path
):
    import re
    from pathlib import Path

    # Simulate Docker bind mount: container writes to container_mount/attachments,
    # host-installed Hermes reads from host_attachments_dir pointing to the same storage.
    host_data = tmp_path / "host-talaria-data" / "attachments"
    host_data.mkdir(parents=True)
    container_mount = tmp_path / "container-data"
    container_mount.mkdir(parents=True)
    container_attachments = container_mount / "attachments"
    container_attachments.symlink_to(host_data)

    xlsx_bytes = b"PK\x03\x04xlsx-real-payload-check"
    long_text_bytes = ("line-content-0123456789\n" * 4000).encode("utf-8")
    assert len(long_text_bytes) > 65536

    xlsx_container_path = container_attachments / "att1.xlsx"
    xlsx_container_path.write_bytes(xlsx_bytes)
    long_container_path = container_attachments / "att2.txt"
    long_container_path.write_bytes(long_text_bytes)

    opened_by_hermes: dict[str, bytes] = {}

    def handler(request: httpx.Request) -> httpx.Response:
        prompt = json.loads(request.content)["input"]
        m_xlsx = re.search(r"本地路径:\s*(.+att1\.xlsx)", prompt)
        m_long = re.search(r"完整文件位于\s*(.+att2\.txt)，", prompt)
        assert m_xlsx is not None, prompt
        assert m_long is not None, prompt
        xlsx_host_path = Path(m_xlsx.group(1).strip())
        long_host_path = Path(m_long.group(1).strip())
        # Verify Hermes receives host path (not container path) and can open both files directly.
        assert str(xlsx_host_path).startswith(str(host_data))
        assert str(long_host_path).startswith(str(host_data))
        opened_by_hermes["xlsx"] = xlsx_host_path.read_bytes()
        opened_by_hermes["long_txt"] = long_host_path.read_bytes()
        return httpx.Response(
            200, headers={"content-type": "text/event-stream"}, content=_stream_body().encode()
        )

    settings.attachments_dir = container_attachments
    settings.host_attachments_dir = host_data
    client = HermesClient(settings, transport=httpx.MockTransport(handler))
    events = [
        e
        async for e in client.stream_turn(
            "打开这两个附件",
            segment_external_id="seg-host",
            message_id="106",
            attachments=[
                {
                    "filename": "bill.xlsx",
                    "mime_type": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                    "path": str(xlsx_container_path),
                },
                {
                    "filename": "report.txt",
                    "mime_type": "text/plain; charset=utf-8",
                    "path": str(long_container_path),
                },
            ],
        )
    ]
    assert events[-1].kind == "completed"
    assert opened_by_hermes["xlsx"] == xlsx_bytes
    assert opened_by_hermes["long_txt"] == long_text_bytes
    await client.close()


async def test_instructions_in_runs_fallback_and_oneshots(settings):
    posts = []
    probes = []
    features = {"run_approval_response": True, "run_events_sse": True}

    def handler(request):
        path = request.url.path
        if path == "/v1/capabilities":
            probes.append(path)
            return httpx.Response(200, json={"features": features})
        if path == "/v1/skills":
            return httpx.Response(200, json={"data": [{"name": "talaria"}]})
        posts.append((path, json.loads(request.content)))
        if path == "/v1/runs":
            return httpx.Response(404)
        return httpx.Response(200, content=_stream_body())

    client = HermesClient(settings, transport=httpx.MockTransport(handler))
    try:
        assert await client.get_capabilities() == {"features": features}
        assert (await client.capabilities()).interactive_approvals
        assert await client.list_skills() == ["talaria"]
        events = [event async for event in client.stream_turn(
            "hello", segment_external_id="a", message_id=1,
            interactive_approvals=True, instructions="chat",
        )]
        assert events[-1].kind == "completed"
        for method, value in [(client.wakeup_turn, "wake"), (client.feed_generation_turn, "feed")]:
            await method("hello", session_key="s", conversation="c", instructions=value)
        assert len(probes) == 1
        assert [path for path, _ in posts] == ["/v1/runs"] + ["/v1/responses"] * 3
        assert [body["instructions"] for _, body in posts] == ["chat", "chat", "wake", "feed"]
        assert all(body["input"] == "hello" for _, body in posts)
        assert all(body["store"] is False for _, body in posts[2:])
    finally:
        await client.close()


@pytest.mark.parametrize("status", [404, 500, 200])
async def test_skills_unavailable(settings, status):
    transport = httpx.MockTransport(lambda request: httpx.Response(status, text="bad"))
    client = HermesClient(settings, transport=transport)
    try:
        assert await client.list_skills() is None
    finally:
        await client.close()
