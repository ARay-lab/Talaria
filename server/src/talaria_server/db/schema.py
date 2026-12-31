SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS context_segments (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    external_id TEXT NOT NULL UNIQUE,
    title TEXT,
    status TEXT NOT NULL DEFAULT 'active',
    created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS messages (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    segment_id INTEGER NOT NULL REFERENCES context_segments(id),
    role TEXT NOT NULL CHECK(role IN ('user','assistant','system')),
    content_md TEXT NOT NULL DEFAULT '',
    openui_dsl TEXT,
    content_blocks_json TEXT,
    tool_trace_json TEXT NOT NULL DEFAULT '[]',
    quote_ref_json TEXT,
    attachments_json TEXT NOT NULL DEFAULT '[]',
    interaction_json TEXT,
    source_type TEXT NOT NULL DEFAULT 'user',
    context_consumed_at TEXT,
    created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_messages_segment ON messages(segment_id, id);

CREATE TABLE IF NOT EXISTS turns (
    turn_id INTEGER PRIMARY KEY REFERENCES messages(id),
    request_id TEXT NOT NULL UNIQUE,
    status TEXT NOT NULL,
    response_id TEXT,
    result_id INTEGER REFERENCES messages(id),
    interaction_id INTEGER REFERENCES interactions(id),
    card_id TEXT UNIQUE,
    queue_order INTEGER,
    outcome TEXT,
    injected_context_json TEXT
);
CREATE INDEX IF NOT EXISTS idx_turns_status ON turns(status);
CREATE TABLE IF NOT EXISTS turn_approvals (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    turn_id INTEGER NOT NULL REFERENCES turns(turn_id) ON DELETE CASCADE,
    run_id TEXT NOT NULL,
    request_id TEXT NOT NULL,
    tool_name TEXT NOT NULL DEFAULT '',
    command TEXT NOT NULL DEFAULT '',
    description TEXT NOT NULL DEFAULT '',
    why TEXT NOT NULL DEFAULT '',
    pattern_key TEXT NOT NULL DEFAULT '',
    acp_options_json TEXT,
    allow_session INTEGER NOT NULL DEFAULT 1,
    status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','resolved','expired','cancelled')),
    decision TEXT,
    reason TEXT,
    timeout_seconds INTEGER,
    expires_at TEXT,
    created_at TEXT NOT NULL,
    resolved_at TEXT,
    UNIQUE(turn_id, request_id)
);
CREATE INDEX IF NOT EXISTS idx_turn_approvals_turn ON turn_approvals(turn_id, id DESC);
CREATE TABLE IF NOT EXISTS segment_keys (
    segment_id INTEGER PRIMARY KEY REFERENCES context_segments(id),
    session_key TEXT NOT NULL,
    runtime_backend TEXT NOT NULL DEFAULT 'acp',
    upstream_session_id TEXT
);

CREATE TABLE IF NOT EXISTS share_receipts (
    target TEXT NOT NULL,
    request_id TEXT NOT NULL,
    response_json TEXT NOT NULL,
    PRIMARY KEY (target, request_id)
);

CREATE TABLE IF NOT EXISTS attachments (
    id TEXT PRIMARY KEY,
    filename TEXT NOT NULL,
    mime_type TEXT NOT NULL DEFAULT 'application/octet-stream',
    size INTEGER NOT NULL DEFAULT 0,
    path TEXT NOT NULL,
    kind TEXT NOT NULL DEFAULT 'file',
    created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS resource_state (
    digest TEXT PRIMARY KEY,
    description TEXT NOT NULL DEFAULT '',
    trashed_at TEXT
);
CREATE TABLE IF NOT EXISTS resource_deleted (
    attachment_id TEXT PRIMARY KEY,
    pending_path TEXT
);
CREATE TABLE IF NOT EXISTS resource_links (
    message_id INTEGER NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    attachment_id TEXT NOT NULL REFERENCES attachments(id) ON DELETE CASCADE,
    PRIMARY KEY(message_id, attachment_id)
);
CREATE INDEX IF NOT EXISTS idx_resource_attachment ON resource_links(attachment_id);
CREATE TABLE IF NOT EXISTS resource_files (
    attachment_id TEXT PRIMARY KEY REFERENCES attachments(id) ON DELETE CASCADE,
    digest TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_resource_digest ON resource_files(digest);
CREATE TABLE IF NOT EXISTS resource_cursor (
    id INTEGER PRIMARY KEY CHECK(id=1),
    through_id INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS feed_items (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    title TEXT NOT NULL,
    summary TEXT NOT NULL DEFAULT '',
    content_md TEXT NOT NULL DEFAULT '',
    openui_dsl TEXT,
    media_json TEXT NOT NULL DEFAULT '[]',
    source_tag TEXT NOT NULL DEFAULT 'agent',
    priority TEXT NOT NULL DEFAULT 'normal',
    topic TEXT,
    is_read INTEGER NOT NULL DEFAULT 0,
    is_starred INTEGER NOT NULL DEFAULT 0,
    feedback TEXT CHECK(feedback IS NULL OR feedback IN ('like','dislike')),
    feedback_updated_at TEXT,
    feedback_rev INTEGER NOT NULL DEFAULT 0,
    feedback_client_id TEXT,
    feedback_client_seq INTEGER,
    feedback_client_seqs_json TEXT NOT NULL DEFAULT '{}',
    is_archived INTEGER NOT NULL DEFAULT 0,
    origin TEXT NOT NULL DEFAULT 'external',
    dedup_hash TEXT,
    source_urls_json TEXT NOT NULL DEFAULT '[]',
    read_at TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_feed_created ON feed_items(id DESC);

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
);
CREATE INDEX IF NOT EXISTS idx_autonomous_runs_started ON autonomous_runs(started_at DESC);
CREATE INDEX IF NOT EXISTS idx_autonomous_runs_status ON autonomous_runs(status);

CREATE TABLE IF NOT EXISTS goals (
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
);

CREATE TABLE IF NOT EXISTS goal_logs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    goal_id INTEGER NOT NULL REFERENCES goals(id) ON DELETE CASCADE,
    content_md TEXT NOT NULL DEFAULT '',
    author TEXT NOT NULL DEFAULT 'user' CHECK(author IN ('user','agent')),
    entry_type TEXT NOT NULL DEFAULT 'note' CHECK(entry_type IN ('note','milestone','adjustment','review')),
    created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_goal_logs_goal ON goal_logs(goal_id, id);

CREATE TABLE IF NOT EXISTS ideas (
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
);

CREATE TABLE IF NOT EXISTS spaces (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL UNIQUE,
    type TEXT NOT NULL DEFAULT 'openui',
    description TEXT NOT NULL DEFAULT '',
    icon TEXT,
    pinned INTEGER NOT NULL DEFAULT 0,
    sort_order INTEGER NOT NULL DEFAULT 0,
    bundle_path TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS space_kv (
    space_id INTEGER NOT NULL REFERENCES spaces(id) ON DELETE CASCADE,
    key TEXT NOT NULL,
    value_json TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    PRIMARY KEY (space_id, key)
);

CREATE TABLE IF NOT EXISTS events (
    event_id INTEGER PRIMARY KEY AUTOINCREMENT,
    type TEXT NOT NULL,
    payload_json TEXT NOT NULL DEFAULT '{}',
    notify_json TEXT,
    created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_events_type ON events(type);

CREATE TABLE IF NOT EXISTS profile (
    id INTEGER PRIMARY KEY CHECK(id = 1),
    name TEXT NOT NULL,
    avatar_url TEXT,
    theme_mode TEXT NOT NULL DEFAULT 'system',
    updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS interactions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    card_id TEXT NOT NULL,
    message_id INTEGER,
    feed_item_id INTEGER,
    action_id TEXT,
    payload_json TEXT NOT NULL DEFAULT '{}',
    created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS app_settings (
    key TEXT PRIMARY KEY,
    value_json TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS wakeup_state (
    id INTEGER PRIMARY KEY CHECK(id = 1),
    day_key TEXT NOT NULL,
    daily_wakeups INTEGER NOT NULL DEFAULT 0,
    daily_sent INTEGER NOT NULL DEFAULT 0,
    last_wakeup_at TEXT,
    last_sent_at TEXT,
    last_check_at TEXT,
    updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS wakeup_requests (
    request_id TEXT PRIMARY KEY,
    checked_at TEXT NOT NULL,
    forced INTEGER NOT NULL,
    sent_message_id INTEGER
);

CREATE TABLE IF NOT EXISTS wakeup_logs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    checked_at TEXT NOT NULL,
    triggered INTEGER NOT NULL DEFAULT 0,
    outcome TEXT NOT NULL,
    reason TEXT NOT NULL DEFAULT "",
    sent_message_id INTEGER,
    details_json TEXT NOT NULL DEFAULT '{}'
);
"""
