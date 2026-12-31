from talaria_server import channel_skill as skill


def test_stable_versioned_scenario_instructions():
    assert skill.SKILL_VERSION
    for build, body in (
        (skill.chat_instructions, skill.CHAT_CORE),
        (skill.wakeup_instructions, skill.WAKEUP_SKILL),
        (skill.feed_autonomy_instructions, skill.FEED_AUTONOMY_SKILL),
    ):
        result = build()
        assert result.encode() == build().encode()
        assert skill.SKILL_VERSION in result and body in result
        assert "wakeup_id=" not in result and "request_key=" not in result
    chat = skill.chat_instructions()
    assert skill.CHAT_EXTENDED in chat
    assert all(
        word in chat
        for word in (
            "```openui",
            "审批",
            "active",
            "archived",
            "MEDIA:",
            "talaria_update_feed_preferences",
        )
    )
    assert "JSON" in skill.wakeup_instructions()
    assert "http/https" in skill.feed_autonomy_instructions()
    assert "不推送" in skill.feed_autonomy_instructions()
    assert "preferences_update" in skill.feed_autonomy_instructions()
