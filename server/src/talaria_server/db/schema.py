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
    tool_trace_json TEXT NOT NULL DEFAULT '[]',
    quote_ref_json TEXT,
    attachments_json TEXT NOT NULL DEFAULT '[]',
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
    card_id TEXT UNIQUE
);
CREATE INDEX IF NOT EXISTS idx_turns_status ON turns(status);
CREATE TABLE IF NOT EXISTS segment_keys (
    segment_id INTEGER PRIMARY KEY REFERENCES context_segments(id),
    session_key TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS hermes_sync_entries (
    segment_id INTEGER NOT NULL REFERENCES context_segments(id),
    hermes_session_id TEXT NOT NULL,
    remote_key TEXT NOT NULL,
    message_id INTEGER REFERENCES messages(id),
    created_at TEXT NOT NULL,
    PRIMARY KEY (segment_id, hermes_session_id, remote_key)
);

CREATE TABLE IF NOT EXISTS hermes_sync_state (
    segment_id INTEGER NOT NULL REFERENCES context_segments(id),
    hermes_session_id TEXT NOT NULL,
    last_window_json TEXT NOT NULL DEFAULT '[]',
    next_seq INTEGER NOT NULL DEFAULT 1,
    version INTEGER NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL,
    PRIMARY KEY (segment_id, hermes_session_id)
);

CREATE TABLE IF NOT EXISTS hermes_pending_turn_binds (
    turn_id INTEGER PRIMARY KEY REFERENCES turns(turn_id),
    segment_id INTEGER NOT NULL REFERENCES context_segments(id),
    result_id INTEGER NOT NULL REFERENCES messages(id),
    response_id TEXT,
    sent_input TEXT NOT NULL DEFAULT '',
    baseline_session_id TEXT,
    baseline_ids_json TEXT NOT NULL DEFAULT '[]',
    baseline_len INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL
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

CREATE TABLE IF NOT EXISTS feed_items (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    title TEXT NOT NULL,
    summary TEXT NOT NULL DEFAULT '',
    content_md TEXT NOT NULL DEFAULT '',
    openui_dsl TEXT,
    media_json TEXT NOT NULL DEFAULT '[]',
    source_tag TEXT NOT NULL DEFAULT 'agent',
    priority TEXT NOT NULL DEFAULT 'normal',
    is_read INTEGER NOT NULL DEFAULT 0,
    is_starred INTEGER NOT NULL DEFAULT 0,
    is_archived INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_feed_created ON feed_items(id DESC);

CREATE TABLE IF NOT EXISTS goals (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    category TEXT NOT NULL DEFAULT 'custom',
    title TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'active',
    progress REAL NOT NULL DEFAULT 0,
    milestones_json TEXT NOT NULL DEFAULT '[]',
    check_in_rule TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS ideas (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    origin TEXT NOT NULL DEFAULT 'user',
    title TEXT NOT NULL,
    pitch TEXT NOT NULL DEFAULT '',
    reason TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'new',
    converted_ref TEXT,
    created_at TEXT NOT NULL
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
"""
