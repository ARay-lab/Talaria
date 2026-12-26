package com.talaria.talaria

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class BackgroundPolicyTest {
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
    fun notificationChannelMappingFollowsLevelsAndEventType() {
        assertNull(BackgroundPolicy.channelFor("chat.message", "silent"))
        assertNull(BackgroundPolicy.channelFor("chat.message", ""))
        assertEquals(BackgroundPolicy.CHANNEL_URGENT, BackgroundPolicy.channelFor("chat.message", "urgent"))
        assertEquals(BackgroundPolicy.CHANNEL_PROACTIVE, BackgroundPolicy.channelFor("chat.message", "normal"))
        assertEquals(BackgroundPolicy.CHANNEL_URGENT, BackgroundPolicy.channelFor("feed.created", "important"))
        assertEquals(BackgroundPolicy.CHANNEL_FEED, BackgroundPolicy.channelFor("feed.created", "normal"))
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
        assertEquals(BackgroundPolicy.CHANNEL_FEED, BackgroundPolicy.channelFor("feed.created", "normal"))
        assertEquals(BackgroundPolicy.CHANNEL_URGENT, BackgroundPolicy.channelFor("feed.created", "urgent"))
        assertEquals(BackgroundPolicy.CHANNEL_URGENT, BackgroundPolicy.channelFor("chat.proactive", "urgent"))
        assertEquals(BackgroundPolicy.CHANNEL_PROACTIVE, BackgroundPolicy.channelFor("chat.proactive", "important"))
        assertEquals(BackgroundPolicy.CHANNEL_PROACTIVE, BackgroundPolicy.channelFor("chat.proactive", "normal"))
    }
}
