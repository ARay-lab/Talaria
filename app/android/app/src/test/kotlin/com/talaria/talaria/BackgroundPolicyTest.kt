package com.talaria.talaria

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BackgroundPolicyTest {
    @Test
    fun lockedOrSleepingPhoneDoesNotSuppressAlertsForStaleForeground() {
        assertEquals(true, BackgroundPolicy.shouldNotify("background", true, true, true))
        assertEquals(true, BackgroundPolicy.shouldNotify("background", true, false, false))
        assertEquals(false, BackgroundPolicy.shouldNotify("background", true, true, false))
        assertEquals(false, BackgroundPolicy.shouldNotify("off", false, false, true))
        assertEquals(true, BackgroundPolicy.shouldNotify("always", true, true, false))
    }

    @Test
    fun slowInitialSnapshotWaitsAndZeroIsAValidSnapshot() {
        assertNull(BackgroundPolicy.connectionCursor("new", null, 0, null, null))
        assertNull(BackgroundPolicy.connectionCursor("new", null, 0, "new", -1))
        assertEquals(82L, BackgroundPolicy.connectionCursor("new", null, 0, "new", 82))
        assertEquals(0L, BackgroundPolicy.connectionCursor("new", null, 0, "new", 0))
    }

    @Test
    fun switchWaitsForMatchingServerButReconnectKeepsUnreadEvents() {
        assertNull(BackgroundPolicy.connectionCursor("new", "old", 500, "old", 501))
        assertEquals(8L, BackgroundPolicy.connectionCursor("new", "old", 500, "new", 8))
        assertEquals(8L, BackgroundPolicy.connectionCursor("new", "new", 8, "new", 42))
        assertEquals(0L, BackgroundPolicy.connectionCursor("new", "new", 0, "new", 42))
    }

    @Test
    fun backoffIsCappedAndExponential() {
        assertEquals(1L, BackgroundPolicy.backoffSeconds(0))
        assertEquals(2L, BackgroundPolicy.backoffSeconds(1))
        assertEquals(4L, BackgroundPolicy.backoffSeconds(2))
        assertEquals(8L, BackgroundPolicy.backoffSeconds(3))
        assertEquals(16L, BackgroundPolicy.backoffSeconds(4))
        assertEquals(30L, BackgroundPolicy.backoffSeconds(5))
        assertEquals(30L, BackgroundPolicy.backoffSeconds(99))
    }

    @Test
    fun wsUrlHandlesSchemesAndTrailingSlash() {
        assertEquals("ws://192.168.1.10:8765/api/v1/ws?since=0", BackgroundPolicy.wsUrl("http://192.168.1.10:8765/", 0))
        assertEquals("wss://lab.example.com/api/v1/ws?since=42", BackgroundPolicy.wsUrl("https://lab.example.com/", 42))
        assertEquals("ws://lab.local:8765/api/v1/ws?since=7", BackgroundPolicy.wsUrl("http://lab.local:8765///", 7))
    }

    @Test
    fun keepaliveReusesExistingChannelsIncludingBlockedOnes() {
        val legacy = BackgroundPolicy.LEGACY_CHANNEL_CONNECTION
        val current = BackgroundPolicy.CHANNEL_CONNECTION
        assertEquals(legacy, BackgroundPolicy.connectionChannelId(hasLegacy = true, hasCurrent = false))
        assertEquals(current, BackgroundPolicy.connectionChannelId(hasLegacy = false, hasCurrent = false))
        assertEquals(current, BackgroundPolicy.connectionChannelId(hasLegacy = false, hasCurrent = true))
        assertEquals(current, BackgroundPolicy.connectionChannelId(hasLegacy = true, hasCurrent = true))
    }

    @Test
    fun keepaliveSettingsWaitForForegroundNotificationAndAllowReenabling() {
        assertEquals(false, BackgroundPolicy.canOpenConnectionSettings(blocked = false, foregroundPosted = false))
        assertEquals(true, BackgroundPolicy.canOpenConnectionSettings(blocked = false, foregroundPosted = true))
        assertEquals(true, BackgroundPolicy.canOpenConnectionSettings(blocked = true, foregroundPosted = false))
    }

    @Test
    fun connectionKeepaliveChannelUsesDedicatedLowInterferenceIdAndDedupesUpdates() {
        assertTrue(BackgroundPolicy.CHANNEL_CONNECTION != BackgroundPolicy.LEGACY_CHANNEL_CONNECTION)
        assertEquals(true, BackgroundPolicy.shouldUpdateConnectionNotification(null, "保持消息实时接收"))
        assertEquals(false, BackgroundPolicy.shouldUpdateConnectionNotification("保持消息实时接收", "保持消息实时接收"))
        assertEquals(true, BackgroundPolicy.shouldUpdateConnectionNotification("保持消息实时接收", "正在恢复连接…"))
    }

    @Test
    fun notificationChannelMappingFollowsLevelsAndEventType() {
        assertNull(BackgroundPolicy.channelFor("chat.message", "silent"))
        assertNull(BackgroundPolicy.channelFor("chat.message", ""))
        assertEquals(BackgroundPolicy.CHANNEL_URGENT, BackgroundPolicy.channelFor("chat.message", "urgent"))
        assertEquals(BackgroundPolicy.CHANNEL_PROACTIVE, BackgroundPolicy.channelFor("chat.message", "normal"))
        assertNull(BackgroundPolicy.channelFor("feed.created", "important"))
        assertNull(BackgroundPolicy.channelFor("feed.created", "normal"))
        assertNull(BackgroundPolicy.channelFor("feed.created", "urgent"))
        assertEquals(BackgroundPolicy.CHANNEL_PROACTIVE, BackgroundPolicy.channelFor("chat.proactive", "important"))
    }

    @Test
    fun envelopeParserSkipsHeartbeatsAndReadsNotify() {
        assertNull(BackgroundPolicy.parseEnvelope("{\"type\":\"pong\"}"))
        assertNull(BackgroundPolicy.parseEnvelope("{\"type\":\"ping\"}"))
        assertNull(BackgroundPolicy.parseEnvelope("not json"))
        assertNull(BackgroundPolicy.parseEnvelope("{\"type\":\"\"}"))

        val parsed = BackgroundPolicy.parseEnvelope(
            """{"event_id":42,"type":"chat.proactive","notify":{"level":"important","title":"提醒","body":"该喝水了"},"payload":{"message_id":7}}""",
        )
        assertEquals(42L, parsed?.eventId)
        assertEquals("chat.proactive", parsed?.type)
        assertEquals("important", parsed?.notifyLevel)
        assertEquals("提醒", parsed?.notifyTitle)
        assertEquals("该喝水了", parsed?.notifyBody)

        val noNotify = BackgroundPolicy.parseEnvelope("{\"event_id\":7,\"type\":\"goal.updated\",\"payload\":{}}")
        assertEquals(7L, noNotify?.eventId)
        assertNull(noNotify?.notifyLevel)
    }

    @Test
    fun shareExtractsFirstUrlAndTrimsPunctuation() {
        assertEquals(
            "https://example.com/a?b=1",
            ShareInbox.extractUrl("看看这个 https://example.com/a?b=1。还有别的"),
        )
        assertEquals("", ShareInbox.extractUrl("没有链接的文本"))
        assertEquals(
            "http://192.168.1.4:8765/feed",
            ShareInbox.extractUrl("http://192.168.1.4:8765/feed)"),
        )
    }

    @Test
    fun shareSanitizesDangerousFileNames() {
        assertEquals("a_b_c.png", ShareInbox.safeFileName("a/b:c.png"))
        assertEquals("shared_file", ShareInbox.safeFileName("   "))
        assertEquals("shared_file", ShareInbox.safeFileName(".."))
    }

    @Test
    fun parseEnvelopeExtractsEventAndNotification() {
        val parsed = BackgroundPolicy.parseEnvelope(
            """{"event_id":42,"type":"chat.proactive","notify":{"level":"important","title":"提醒","body":"喝水"},"payload":{}}""",
        )
        assertEquals(42L, parsed?.eventId)
        assertEquals("chat.proactive", parsed?.type)
        assertEquals("important", parsed?.notifyLevel)
        assertEquals("提醒", parsed?.notifyTitle)
        assertEquals("喝水", parsed?.notifyBody)

        val silent = BackgroundPolicy.parseEnvelope(
            """{"event_id":43,"type":"feed.created","notify":{"level":"silent"},"payload":{}}""",
        )
        assertEquals("feed.created", silent?.type)
        assertEquals("silent", silent?.notifyLevel)

        val noNotify = BackgroundPolicy.parseEnvelope("""{"event_id":44,"type":"goal.updated","payload":{}}""")
        assertEquals(44L, noNotify?.eventId)
        assertNull(noNotify?.notifyLevel)
    }

    @Test
    fun parseEnvelopeSkipsHeartbeatsAndMalformedFrames() {
        assertNull(BackgroundPolicy.parseEnvelope("""{"type":"pong"}"""))
        assertNull(BackgroundPolicy.parseEnvelope("not json"))
        assertNull(BackgroundPolicy.parseEnvelope("""{"type":"chat.ready"}"""))
    }

    @Test
    fun channelMappingCoversAllServerNotifyLevels() {
        assertNull(BackgroundPolicy.channelFor("feed.created", "silent"))
        assertNull(BackgroundPolicy.channelFor("feed.created", "normal"))
        assertNull(BackgroundPolicy.channelFor("feed.created", "important"))
        assertNull(BackgroundPolicy.channelFor("feed.created", "urgent"))
        assertEquals(BackgroundPolicy.CHANNEL_URGENT, BackgroundPolicy.channelFor("chat.proactive", "urgent"))
        assertEquals(BackgroundPolicy.CHANNEL_PROACTIVE, BackgroundPolicy.channelFor("chat.proactive", "important"))
        assertEquals(BackgroundPolicy.CHANNEL_PROACTIVE, BackgroundPolicy.channelFor("chat.proactive", "normal"))
    }

    @Test
    fun staleConnectionDetectorIdentifiesHalfOpenSockets() {
        assertEquals(false, BackgroundPolicy.isConnectionStale(0L, 100_000L))
        assertEquals(false, BackgroundPolicy.isConnectionStale(10_000L, 74_999L, 65_000L))
        assertEquals(true, BackgroundPolicy.isConnectionStale(10_000L, 75_000L, 65_000L))
        assertEquals(true, BackgroundPolicy.isConnectionStale(10_000L, 120_000L, 65_000L))
    }

    @Test
    fun notificationPreviewStripsMarkdownNoiseAndTruncatesCleanly() {
        val raw = "## 今日摘要\n> 请查看 [Thysrael/Horizon](https://github.com/Thysrael/Horizon) 中的 **关键更新**、*斜体*、_下划线_ 与 `config.yaml` (keep_snake_case)"
        assertEquals(
            "今日摘要\n请查看 Thysrael/Horizon 中的 关键更新、斜体、下划线 与 config.yaml (keep_snake_case)",
            BackgroundPolicy.formatNotificationPreview(raw),
        )
        val longText = "a".repeat(300)
        val truncated = BackgroundPolicy.formatNotificationPreview(longText, maxChars = 20)
        assertEquals(20, truncated.length)
        assertEquals(true, truncated.endsWith("…"))
    }

    @Test
    fun avatarUrlResolutionAndBearerScopingProtectCredentials() {
        assertNull(BackgroundPolicy.resolveAvatarUrl("https://talaria.example", ""))
        assertNull(BackgroundPolicy.resolveAvatarUrl("https://talaria.example", "file:///tmp/a.png"))
        assertNull(BackgroundPolicy.resolveAvatarUrl("", "/api/v1/attachments/a1"))
        assertEquals(
            "https://talaria.example/api/v1/attachments/a1",
            BackgroundPolicy.resolveAvatarUrl("https://talaria.example/", "/api/v1/attachments/a1"),
        )
        assertEquals(
            "https://cdn.other.com/avatar.png",
            BackgroundPolicy.resolveAvatarUrl("https://talaria.example", "https://cdn.other.com/avatar.png"),
        )
        assertEquals(
            true,
            BackgroundPolicy.shouldAttachBearerToken(
                "https://talaria.example/",
                "https://talaria.example/api/v1/attachments/a1",
            ),
        )
        assertEquals(
            false,
            BackgroundPolicy.shouldAttachBearerToken(
                "https://talaria.example",
                "https://cdn.other.com/avatar.png",
            ),
        )
    }

    @Test
    fun approvalDeadlineUsesUtcAndFractionalSeconds() {
        fun parse(value: String) = BackgroundPolicy.parseEnvelope(
            """{"event_id":1,"type":"turn.approval_required","payload":{"turn_id":9,"approval":{"approval_id":null,"request_id":"req","expires_at":"$value"}}}"""
        )
        assertEquals("approval:9:req", parse("")?.approvalTag)
        assertEquals(1800000000000L, parse("2027-01-15T08:00:00Z")?.approvalDeadlineMs)
        assertEquals(1800000000500L, parse("2027-01-15T16:00:00.5+08:00")?.approvalDeadlineMs)
        assertEquals(1800000000123L, parse("2027-01-15T08:00:00.123456Z")?.approvalDeadlineMs)
        assertNull(parse("2027-02-30T08:00:00Z")?.approvalDeadlineMs)
    }

    @Test
    fun approvalRequiredEscalatesImportantLevelToUrgentChannel() {
        assertEquals(
            BackgroundPolicy.CHANNEL_URGENT,
            BackgroundPolicy.channelFor("turn.approval_required", "important"),
        )
        assertEquals(
            BackgroundPolicy.CHANNEL_URGENT,
            BackgroundPolicy.channelFor("turn.approval_required", "urgent"),
        )
        assertNull(BackgroundPolicy.channelFor("turn.approval_required", "silent"))
        assertNull(BackgroundPolicy.channelFor("turn.approval_required", ""))
    }

    @Test
    fun parseEnvelopeHandlesApprovalRequiredAndResolvedWithTurnFallback() {
        val req = BackgroundPolicy.parseEnvelope(
            """{"event_id":91,"type":"turn.approval_required","notify":{"level":"important","title":"Hermes 需要审批","body":"请求执行 execute_code：print(1)"},"payload":{"turn_id":55,"message_id":55,"approval":{"approval_id":"req_1"}}}""",
        )
        assertEquals(91L, req?.eventId)
        assertEquals("turn.approval_required", req?.type)
        assertEquals(55L, req?.targetId)
        assertEquals("important", req?.notifyLevel)
        assertEquals("Hermes 需要审批", req?.notifyTitle)
        assertEquals("请求执行 execute_code：print(1)", req?.notifyBody)

        val fallback = BackgroundPolicy.parseEnvelope(
            """{"event_id":92,"type":"turn.approval_resolved","payload":{"turn_id":55,"approval":{"approval_id":"req_1","status":"resolved"}}}""",
        )
        assertEquals(92L, fallback?.eventId)
        assertEquals("turn.approval_resolved", fallback?.type)
        assertEquals(55L, fallback?.targetId)
        assertNull(fallback?.notifyLevel)
        assertNull(BackgroundPolicy.channelFor("turn.approval_resolved", "urgent"))
        assertEquals("approval:55:req_1", req?.approvalTag)
        assertEquals(req?.approvalTag, fallback?.approvalTag)
        val second = BackgroundPolicy.parseEnvelope(
            """{"event_id":93,"type":"turn.approval_required","payload":{"turn_id":55,"approval":{"request_id":"req_2","expires_at":"2027-01-15T08:00:00.500+00:00"}}}""",
        )
        assertEquals("approval:55:req_2", second?.approvalTag)
        assertEquals(1800000000500L, second?.approvalDeadlineMs)
        assertEquals(
            BackgroundPolicy.urgentNotificationId(req!!.targetId),
            BackgroundPolicy.urgentNotificationId(fallback!!.targetId),
        )
    }
}
