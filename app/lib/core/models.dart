import 'dart:convert';

int _asInt(dynamic v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse('$v') ?? fallback;
}

double _asDouble(dynamic v, [double fallback = 0]) {
  if (v is num) return v.toDouble();
  return double.tryParse('$v') ?? fallback;
}

bool _asBool(dynamic v) => v == true || v == 1 || v == '1' || v == 'true';

String? _parseOptionalString(dynamic v) {
  if (v == null) return null;
  final value = '$v'.trim();
  return value.isEmpty ? null : value;
}

Map<String, dynamic> _asMap(dynamic v) {
  if (v is Map<String, dynamic>) return v;
  if (v is Map) return v.cast<String, dynamic>();
  if (v is String && v.isNotEmpty) {
    try {
      final decoded = jsonDecode(v);
      if (decoded is Map) return decoded.cast<String, dynamic>();
    } catch (_) {}
  }
  return <String, dynamic>{};
}

List<Map<String, dynamic>> _asMapList(dynamic v) {
  if (v is List) {
    return v.map(_asMap).where((e) => e.isNotEmpty).toList();
  }
  if (v is String && v.isNotEmpty) {
    try {
      final decoded = jsonDecode(v);
      if (decoded is List) return decoded.map(_asMap).toList();
    } catch (_) {}
  }
  return <Map<String, dynamic>>[];
}

class ToolTraceEntry {
  const ToolTraceEntry({
    required this.id,
    required this.name,
    this.callId,
    this.arguments = '',
    this.status = 'running',
    this.output = '',
    this.error,
    this.startedAt,
    this.finishedAt,
  });

  final String id;
  final String? callId;
  final String name;
  final String arguments;
  final String status;
  final String output;
  final String? error;
  final String? startedAt;
  final String? finishedAt;

  bool get isRunning => status == 'running';
  bool get isError => status == 'error' || status == 'failed';

  factory ToolTraceEntry.fromJson(Map<String, dynamic> json) {
    return ToolTraceEntry(
      id: '${json['id'] ?? json['call_id'] ?? ''}',
      callId: json['call_id']?.toString(),
      name: '${json['name'] ?? 'tool'}',
      arguments: '${json['arguments'] ?? ''}',
      status: '${json['status'] ?? 'completed'}',
      output: '${json['output'] ?? ''}',
      error: json['error']?.toString(),
      startedAt: json['started_at']?.toString(),
      finishedAt: json['finished_at']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'call_id': callId,
        'name': name,
        'arguments': arguments,
        'status': status,
        'output': output,
        'error': error,
        'started_at': startedAt,
        'finished_at': finishedAt,
      };
}

class AttachmentInfo {
  const AttachmentInfo({
    required this.id,
    required this.filename,
    this.mimeType = 'application/octet-stream',
    this.size = 0,
    this.kind = 'file',
    this.url = '',
  });

  final String id;
  final String filename;
  final String mimeType;
  final int size;
  final String kind;
  final String url;

  bool get isImage => kind == 'image' || mimeType.startsWith('image/');

  factory AttachmentInfo.fromJson(Map<String, dynamic> json) {
    return AttachmentInfo(
      id: '${json['id'] ?? ''}',
      filename: '${json['filename'] ?? 'file'}',
      mimeType: '${json['mime_type'] ?? 'application/octet-stream'}',
      size: _asInt(json['size']),
      kind: '${json['kind'] ?? 'file'}',
      url: '${json['url'] ?? ''}',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'filename': filename,
        'mime_type': mimeType,
        'size': size,
        'kind': kind,
        'url': url,
      };
}

class MessageContentBlock {
  const MessageContentBlock({
    required this.type,
    this.content = '',
    this.dsl = '',
  });

  final String type;
  final String content;
  final String dsl;

  bool get isMarkdown => type == 'markdown';
  bool get isOpenUI => type == 'openui';

  factory MessageContentBlock.fromJson(Map<String, dynamic> json) {
    return MessageContentBlock(
      type: '${json['type'] ?? 'markdown'}',
      content: '${json['content'] ?? ''}',
      dsl: '${json['dsl'] ?? ''}',
    );
  }

  Map<String, dynamic> toJson() => {
        'type': type,
        if (content.isNotEmpty) 'content': content,
        if (dsl.isNotEmpty) 'dsl': dsl,
      };
}

class Message {
  const Message({
    required this.id,
    required this.segmentId,
    required this.role,
    required this.contentMd,
    this.openuiDsl,
    this.contentBlocks = const [],
    this.toolTrace = const [],
    this.quoteRef,
    this.attachments = const [],
    this.interaction,
    this.sourceType = 'user',
    this.segmentExternalId,
    this.replyToTurnId,
    this.createdAt = '',
  });

  final int id;
  final int segmentId;
  final String role;
  final String contentMd;
  final String? openuiDsl;
  final List<MessageContentBlock> contentBlocks;
  final List<ToolTraceEntry> toolTrace;
  final Map<String, dynamic>? quoteRef;
  final List<AttachmentInfo> attachments;
  final Map<String, dynamic>? interaction;
  final String sourceType;
  final String? segmentExternalId;
  final int? replyToTurnId;
  final String createdAt;

  bool get isUser => role == 'user';
  bool get isSystem => role == 'system';
  bool get isInteraction => isUser && sourceType == 'interaction';

  factory Message.fromJson(Map<String, dynamic> json) {
    final rawTrace = _asMapList(json['tool_trace'] ?? json['tool_trace_json']);
    final rawBlocks = _asMapList(json['content_blocks'] ?? json['content_blocks_json']);
    final rawReplyTo = json['reply_to_turn_id'];
    final replyTo = rawReplyTo == null ? null : _asInt(rawReplyTo, 0);
    final rawInteraction = json['interaction'] ?? json['interaction_json'];
    final parsedInteraction = rawInteraction == null ? null : _asMap(rawInteraction);
    return Message(
      id: _asInt(json['id']),
      segmentId: _asInt(json['segment_id']),
      role: '${json['role'] ?? 'assistant'}',
      contentMd: '${json['content_md'] ?? ''}',
      openuiDsl: json['openui_dsl']?.toString(),
      contentBlocks: rawBlocks.map(MessageContentBlock.fromJson).toList(),
      toolTrace: rawTrace.map(ToolTraceEntry.fromJson).toList(),
      quoteRef: json['quote_ref'] == null ? null : _asMap(json['quote_ref']),
      attachments:
          _asMapList(json['attachments']).map(AttachmentInfo.fromJson).toList(),
      interaction:
          parsedInteraction != null && parsedInteraction.isNotEmpty ? parsedInteraction : null,
      sourceType: '${json['source_type'] ?? 'user'}',
      segmentExternalId: json['segment_external_id']?.toString(),
      replyToTurnId: replyTo != null && replyTo > 0 ? replyTo : null,
      createdAt: '${json['created_at'] ?? ''}',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'segment_id': segmentId,
        'role': role,
        'content_md': contentMd,
        'openui_dsl': openuiDsl,
        if (contentBlocks.isNotEmpty)
          'content_blocks': contentBlocks.map((b) => b.toJson()).toList(),
        'tool_trace': toolTrace.map((t) => t.toJson()).toList(),
        'quote_ref': quoteRef,
        'attachments': attachments.map((a) => a.toJson()).toList(),
        if (interaction != null) 'interaction': interaction,
        'source_type': sourceType,
        'segment_external_id': segmentExternalId,
        if (replyToTurnId != null) 'reply_to_turn_id': replyToTurnId,
        'created_at': createdAt,
      };
}

class FeedItem {
  const FeedItem({
    required this.id,
    required this.title,
    this.summary = '',
    this.contentMd = '',
    this.openuiDsl,
    this.media = const [],
    this.sourceUrls = const [],
    this.sourceTag = 'agent',
    this.priority = 'normal',
    this.topic,
    this.isRead = false,
    this.isStarred = false,
    this.feedback,
    this.feedbackRev = 0,
    this.isArchived = false,
    this.createdAt = '',
    this.updatedAt = '',
  });

  final int id;
  final String title;
  final String summary;
  final String contentMd;
  final String? openuiDsl;
  final List<Map<String, dynamic>> media;
  final List<String> sourceUrls;
  final String sourceTag;
  final String priority;
  final String? topic;
  final bool isRead;
  final bool isStarred;
  final String? feedback;
  final int feedbackRev;
  final bool isArchived;
  final String createdAt;
  final String updatedAt;

  bool get isLiked => feedback == 'like';
  bool get isDisliked => feedback == 'dislike';

  static String? _parseFeedback(dynamic raw) {
    final value = raw?.toString();
    if (value == 'like' || value == 'dislike') return value;
    return null;
  }

  factory FeedItem.fromJson(Map<String, dynamic> json) {
    return FeedItem(
      id: _asInt(json['id']),
      title: '${json['title'] ?? ''}',
      summary: '${json['summary'] ?? ''}',
      contentMd: '${json['content_md'] ?? ''}',
      openuiDsl: json['openui_dsl']?.toString(),
      media: _asMapList(json['media']),
      sourceUrls: _asStringList(json['source_urls']),
      sourceTag: '${json['source_tag'] ?? 'agent'}',
      priority: '${json['priority'] ?? 'normal'}',
      topic: _parseOptionalString(json['topic']),
      isRead: _asBool(json['is_read']),
      isStarred: _asBool(json['is_starred']),
      feedback: _parseFeedback(json['feedback']),
      feedbackRev: _asInt(json['feedback_rev']),
      isArchived: _asBool(json['is_archived']),
      createdAt: '${json['created_at'] ?? ''}',
      updatedAt: '${json['updated_at'] ?? ''}',
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'summary': summary,
    'content_md': contentMd,
    'openui_dsl': openuiDsl,
    'media': media,
    'source_urls': sourceUrls,
    'source_tag': sourceTag,
    'priority': priority,
    'topic': topic,
    'is_read': isRead,
    'is_starred': isStarred,
    'feedback': feedback,
    'feedback_rev': feedbackRev,
    'is_archived': isArchived,
    'created_at': createdAt,
    'updated_at': updatedAt,
  };

  FeedItem copyWith({
    List<String>? sourceUrls,
    bool? isRead,
    bool? isStarred,
    String? feedback,
    bool clearFeedback = false,
    int? feedbackRev,
    bool? isArchived,
    String? updatedAt,
  }) {
    return FeedItem(
      id: id,
      title: title,
      summary: summary,
      contentMd: contentMd,
      openuiDsl: openuiDsl,
      media: media,
      sourceUrls: sourceUrls ?? this.sourceUrls,
      sourceTag: sourceTag,
      priority: priority,
      topic: topic,
      isRead: isRead ?? this.isRead,
      isStarred: isStarred ?? this.isStarred,
      feedback: clearFeedback ? null : (feedback ?? this.feedback),
      feedbackRev: feedbackRev ?? this.feedbackRev,
      isArchived: isArchived ?? this.isArchived,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

class FeedPage {
  const FeedPage({this.items = const [], this.unreadCount = 0});
  final List<FeedItem> items;
  final int unreadCount;
}

List<String> _asStringList(dynamic value) {
  if (value is List) {
    return value
        .map((e) => '$e'.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
  }
  return const [];
}

class FeedPreferences {
  const FeedPreferences({
    this.revision = 1,
    this.boostTopics = const [],
    this.mutedTopics = const [],
    this.styleNotes = '',
  });

  final int revision;
  final List<String> boostTopics;
  final List<String> mutedTopics;
  final String styleNotes;

  bool get isEmpty =>
      boostTopics.isEmpty && mutedTopics.isEmpty && styleNotes.trim().isEmpty;

  factory FeedPreferences.fromJson(Map<String, dynamic> json) {
    return FeedPreferences(
      revision: _asInt(json['revision'], 1),
      boostTopics: _asStringList(json['boost_topics']),
      mutedTopics: _asStringList(json['muted_topics']),
      styleNotes: '${json['style_notes'] ?? ''}',
    );
  }

  Map<String, dynamic> toJson() => {
        'revision': revision,
        'boost_topics': boostTopics,
        'muted_topics': mutedTopics,
        'style_notes': styleNotes,
      };
}

class FeedAutonomyRun {
  const FeedAutonomyRun({
    required this.runId,
    this.jobType = '',
    this.triggerSource = '',
    this.status = '',
    this.startedAt = '',
    this.finishedAt,
    this.publishedCount = 0,
    this.outcome = '',
    this.errorCode,
    this.details = const {},
  });

  final String runId;
  final String jobType;
  final String triggerSource;
  final String status;
  final String startedAt;
  final String? finishedAt;
  final int publishedCount;
  final String outcome;
  final String? errorCode;
  final Map<String, dynamic> details;

  String get outcomeLabel {
    if (status == 'unknown' || outcome == 'unknown') return '状态未知';
    if (publishedCount > 0) return '生成 $publishedCount 条';
    return switch (outcome) {
      'empty' => '暂无合适内容',
      'skipped_unread_backlog' => '未读已满跳过',
      'skipped_daily_limit' => '今日额度已满',
      'skipped_cooldown' => '冷却中跳过',
      'skipped_disabled' => '自动生成已关闭',
      'skipped_active_chat' => '主对话进行中，已让路',
      'error' => '生成异常',
      'published' => '已生成',
      _ => status == 'running'
          ? '生成中…'
          : outcome.isEmpty
              ? '未知'
              : outcome,
    };
  }

  factory FeedAutonomyRun.fromJson(Map<String, dynamic> json) {
    return FeedAutonomyRun(
      runId: '${json['run_id'] ?? ''}',
      jobType: '${json['job_type'] ?? ''}',
      triggerSource: '${json['trigger_source'] ?? ''}',
      status: '${json['status'] ?? ''}',
      startedAt: '${json['started_at'] ?? ''}',
      finishedAt: _parseOptionalString(json['finished_at']),
      publishedCount: _asInt(json['published_count']),
      outcome: '${json['outcome'] ?? ''}',
      errorCode: _parseOptionalString(json['error_code']),
      details: _asMap(json['details'] ?? json['details_json']),
    );
  }
}

class FeedAutonomyData {
  const FeedAutonomyData({
    this.enabled = true,
    this.policy = const {},
    this.recentRuns = const [],
    this.preferences = const FeedPreferences(),
  });

  final bool enabled;
  final Map<String, dynamic> policy;
  final List<FeedAutonomyRun> recentRuns;
  final FeedPreferences preferences;

  String get summaryLabel => enabled ? '已开启 · 静默生成' : '已关闭';

  factory FeedAutonomyData.fromJson(Map<String, dynamic> json) {
    final rawPrefs = _asMap(json['preferences']);
    return FeedAutonomyData(
      enabled: json['enabled'] != false,
      policy: _asMap(json['policy']),
      recentRuns: _asMapList(json['recent_runs'])
          .map(FeedAutonomyRun.fromJson)
          .toList(growable: false),
      preferences: rawPrefs.isEmpty
          ? const FeedPreferences()
          : FeedPreferences.fromJson(rawPrefs),
    );
  }

  FeedAutonomyData copyWith({
    bool? enabled,
    Map<String, dynamic>? policy,
    List<FeedAutonomyRun>? recentRuns,
    FeedPreferences? preferences,
  }) {
    return FeedAutonomyData(
      enabled: enabled ?? this.enabled,
      policy: policy ?? this.policy,
      recentRuns: recentRuns ?? this.recentRuns,
      preferences: preferences ?? this.preferences,
    );
  }
}

class SlashCommand {
  const SlashCommand({
    required this.name,
    this.description = '',
    this.args = '',
    this.source = 'builtin',
  });

  final String name;
  final String description;
  final String args;
  final String source;

  String get slash => '/$name';

  factory SlashCommand.fromJson(Map<String, dynamic> json) {
    return SlashCommand(
      name: '${json['name'] ?? ''}',
      description: '${json['description'] ?? ''}',
      args: '${json['args'] ?? ''}',
      source: '${json['source'] ?? 'builtin'}',
    );
  }
}

class ProfileInfo {
  const ProfileInfo({
    this.assistantName = 'Hermes',
    this.avatarUrl,
    this.themeMode = 'system',
    this.unreadFeedCount = 0,
    this.hermesStatus = 'unknown',
    this.hermesReachable = false,
    this.hermesError,
    this.model = 'hermes-agent',
  });

  final String assistantName;
  final String? avatarUrl;
  final String themeMode;
  final int unreadFeedCount;
  final String hermesStatus;
  final bool hermesReachable;
  final String? hermesError;
  final String model;

  factory ProfileInfo.fromJson(Map<String, dynamic> json) {
    final assistant = _asMap(json['assistant']);
    final theme = _asMap(json['theme']);
    final server = _asMap(json['server']);
    final health = _asMap(server['health']);
    return ProfileInfo(
      assistantName: '${assistant['name'] ?? 'Hermes'}',
      avatarUrl: _parseOptionalString(assistant['avatar_url']),
      themeMode: '${theme['mode'] ?? 'system'}',
      unreadFeedCount: _asInt(json['unread_feed_count']),
      hermesStatus: '${health['status'] ?? 'unknown'}',
      hermesReachable: _asBool(health['reachable']),
      hermesError: _parseOptionalString(health['error']),
      model: '${server['model'] ?? json['model'] ?? 'hermes-agent'}',
    );
  }

  Map<String, dynamic> toJson() => {
        'assistant_name': assistantName,
        'avatar_url': avatarUrl,
        'theme_mode': themeMode,
        'unread_feed_count': unreadFeedCount,
        'hermes_status': hermesStatus,
        'hermes_reachable': hermesReachable,
        'hermes_error': hermesError,
        'model': model,
      };
}

class ServerHealthStatus {
  const ServerHealthStatus({
    this.hermesReachable = false,
    this.hermesStatus = 'unknown',
    this.error,
  });

  final bool hermesReachable;
  final String hermesStatus;
  final String? error;

  factory ServerHealthStatus.fromJson(Map<String, dynamic> json) {
    return ServerHealthStatus(
      hermesReachable: _asBool(json['hermes_reachable'] ?? json['reachable']),
      hermesStatus: '${json['hermes_status'] ?? json['status'] ?? 'unknown'}',
      error: _parseOptionalString(json['error']),
    );
  }

  factory ServerHealthStatus.fromProfile(ProfileInfo? profile) {
    if (profile == null) return const ServerHealthStatus();
    return ServerHealthStatus(
      hermesReachable: profile.hermesReachable,
      hermesStatus: profile.hermesStatus,
      error: profile.hermesError,
    );
  }
}

String? serverConnectionAnomalyDetail(
  ServerConnectionStatus status,
  ServerHealthStatus health, {
  bool configured = true,
}) {
  if (!configured) return null;
  return switch (status) {
    ServerConnectionStatus.online => null,
    ServerConnectionStatus.degraded => hermesHealthLabel(health),
    ServerConnectionStatus.offline => 'Talaria Server 未连接',
  };
}

enum ServerConnectionStatus { online, degraded, offline }

String hermesHealthLabel(ServerHealthStatus health) {
  if (health.hermesReachable) return 'Hermes 正常';
  final status = health.hermesStatus.trim().toLowerCase();
  if (status.isEmpty || status == 'unknown' || status == 'unreachable') {
    return 'Hermes 未连接';
  }
  return 'Hermes 异常';
}

String serverConnectionTitle(ServerConnectionStatus status, {bool configured = true}) {
  if (!configured) return '未配置';
  return status == ServerConnectionStatus.online ? '正常' : '异常';
}

class WakeupConfig {
  const WakeupConfig({
    this.enabled = true,
    this.timezone = 'Asia/Shanghai',
    this.quietStart = '23:00',
    this.quietEnd = '08:30',
    this.maxWakeupsPerDay = 4,
    this.maxMessagesPerDay = 4,
    this.cooldownHours = 3.0,
    this.probability = 0.2,
    this.recentChatGraceMinutes = 30,
    this.customPrompt = '',
  });

  final bool enabled;
  final String timezone;
  final String quietStart;
  final String quietEnd;
  final int maxWakeupsPerDay;
  final int maxMessagesPerDay;
  final double cooldownHours;
  final double probability;
  final int recentChatGraceMinutes;
  final String customPrompt;

  String get summaryLabel =>
      enabled ? '已开启 · $quietStart–$quietEnd 静默' : '已关闭';

  static int _maxWakeupsFromJson(Map<String, dynamic> json) {
    final direct = json['max_wakeups_per_day'];
    if (direct != null) return _asInt(direct, 4);
    final legacy = json['max_wakeups_per_half_day'];
    if (legacy != null) {
      final converted = _asInt(legacy, 2) * 2;
      return converted.clamp(1, 20);
    }
    return 4;
  }

  factory WakeupConfig.fromJson(Map<String, dynamic> json) {
    return WakeupConfig(
      enabled: json['enabled'] == null ? true : _asBool(json['enabled']),
      timezone: '${json['timezone'] ?? 'Asia/Shanghai'}',
      quietStart: '${json['quiet_start'] ?? '23:00'}',
      quietEnd: '${json['quiet_end'] ?? '08:30'}',
      maxWakeupsPerDay: _maxWakeupsFromJson(json),
      maxMessagesPerDay: _asInt(json['max_messages_per_day'], 4),
      cooldownHours: _asDouble(json['cooldown_hours'], 3.0),
      probability: _asDouble(json['probability'], 0.2),
      recentChatGraceMinutes: _asInt(json['recent_chat_grace_minutes'], 30),
      customPrompt: '${json['custom_prompt'] ?? ''}',
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'timezone': timezone,
        'quiet_start': quietStart,
        'quiet_end': quietEnd,
        'max_wakeups_per_day': maxWakeupsPerDay,
        'max_messages_per_day': maxMessagesPerDay,
        'cooldown_hours': cooldownHours,
        'probability': probability,
        'recent_chat_grace_minutes': recentChatGraceMinutes,
        'custom_prompt': customPrompt,
      };

  WakeupConfig copyWith({
    bool? enabled,
    String? timezone,
    String? quietStart,
    String? quietEnd,
    int? maxWakeupsPerDay,
    int? maxMessagesPerDay,
    double? cooldownHours,
    double? probability,
    int? recentChatGraceMinutes,
    String? customPrompt,
  }) {
    return WakeupConfig(
      enabled: enabled ?? this.enabled,
      timezone: timezone ?? this.timezone,
      quietStart: quietStart ?? this.quietStart,
      quietEnd: quietEnd ?? this.quietEnd,
      maxWakeupsPerDay: maxWakeupsPerDay ?? this.maxWakeupsPerDay,
      maxMessagesPerDay: maxMessagesPerDay ?? this.maxMessagesPerDay,
      cooldownHours: cooldownHours ?? this.cooldownHours,
      probability: probability ?? this.probability,
      recentChatGraceMinutes: recentChatGraceMinutes ?? this.recentChatGraceMinutes,
      customPrompt: customPrompt ?? this.customPrompt,
    );
  }
}

class WakeupState {
  const WakeupState({
    this.dayKey = '',
    this.dailyWakeups = 0,
    this.dailySent = 0,
    this.lastWakeupAt,
    this.lastSentAt,
    this.lastCheckAt,
    this.updatedAt,
    this.timezone,
  });

  final String dayKey;
  final int dailyWakeups;
  final int dailySent;
  final String? lastWakeupAt;
  final String? lastSentAt;
  final String? lastCheckAt;
  final String? updatedAt;
  final String? timezone;

  factory WakeupState.fromJson(Map<String, dynamic> json) {
    final direct = json['daily_wakeups'];
    final dailyWakeups = direct != null
        ? _asInt(direct)
        : _asInt(json['am_wakeups']) + _asInt(json['pm_wakeups']);
    return WakeupState(
      dayKey: '${json['day_key'] ?? ''}',
      dailyWakeups: dailyWakeups,
      dailySent: _asInt(json['daily_sent']),
      lastWakeupAt: _parseOptionalString(json['last_wakeup_at']),
      lastSentAt: _parseOptionalString(json['last_sent_at']),
      lastCheckAt: _parseOptionalString(json['last_check_at']),
      updatedAt: _parseOptionalString(json['updated_at']),
      timezone: _parseOptionalString(json['timezone']),
    );
  }
}

class WakeupLogEntry {
  const WakeupLogEntry({
    required this.id,
    this.checkedAt = '',
    this.triggered = false,
    this.outcome = '',
    this.reason = '',
    this.sentMessageId,
    this.details = const {},
  });

  final int id;
  final String checkedAt;
  final bool triggered;
  final String outcome;
  final String reason;
  final int? sentMessageId;
  final Map<String, dynamic> details;

  String get outcomeLabel => switch (outcome) {
        'woken_sent' => '已发送',
        'woken_silent' => '保持静默',
        'woken_error' => '唤醒异常',
        'skipped_disabled' => '已关闭',
        'skipped_unconfigured' => '唤醒服务未配置',
        'skipped_config_changed' => '配置已变更',
        'skipped_active_chat' => '活跃对话避让',
        'skipped_quiet_hours' => '静默时段',
        'skipped_daily_limit' => '每日上限',
        'skipped_daily_wakeup_limit' => '每日唤醒上限',
        'skipped_half_day_limit' => '半天上限',
        'skipped_cooldown' => '冷却中',
        'skipped_probability' => '概率未命中',
        'dry_run_ready' => '预检通过',
        _ => outcome.isEmpty ? '未知' : outcome,
      };

  bool get isSent => outcome == 'woken_sent';
  bool get isError => outcome == 'woken_error';
  bool get isSilent => outcome == 'woken_silent';

  factory WakeupLogEntry.fromJson(Map<String, dynamic> json) {
    final rawSent = json['sent_message_id'];
    final sent = rawSent == null ? null : _asInt(rawSent);
    return WakeupLogEntry(
      id: _asInt(json['id']),
      checkedAt: '${json['checked_at'] ?? ''}',
      triggered: _asBool(json['triggered']),
      outcome: '${json['outcome'] ?? ''}',
      reason: '${json['reason'] ?? ''}',
      sentMessageId: sent != null && sent > 0 ? sent : null,
      details: _asMap(json['details'] ?? json['details_json']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'checked_at': checkedAt,
        'triggered': triggered,
        'outcome': outcome,
        'reason': reason,
        'sent_message_id': sentMessageId,
        'details': details,
      };
}

class WakeupSettingsData {
  const WakeupSettingsData({
    this.configured = true,
    this.config = const WakeupConfig(),
    this.state = const WakeupState(),
    this.recentLogs = const [],
  });

  final bool configured;
  final WakeupConfig config;
  final WakeupState state;
  final List<WakeupLogEntry> recentLogs;

  factory WakeupSettingsData.fromJson(Map<String, dynamic> json) {
    final rawConfig = _asMap(json['config']);
    return WakeupSettingsData(
      configured: json['configured'] != false,
      config: rawConfig.isEmpty ? const WakeupConfig() : WakeupConfig.fromJson(rawConfig),
      state: WakeupState.fromJson(_asMap(json['state'])),
      recentLogs:
          _asMapList(json['recent_logs']).map(WakeupLogEntry.fromJson).toList(),
    );
  }
}

class WakeupTriggerResult {
  const WakeupTriggerResult({required this.data, this.log});

  final WakeupSettingsData data;
  final WakeupLogEntry? log;
}

class GoalLog {
  const GoalLog({
    required this.id,
    required this.goalId,
    this.contentMd = '',
    this.author = 'user',
    this.entryType = 'note',
    this.createdAt = '',
    this.subgoalTitle,
  });

  final int id;
  final int goalId;
  final String contentMd;
  final String author;
  final String entryType;
  final String createdAt;
  final String? subgoalTitle;

  bool get isAgent => author == 'agent';
  String get authorLabel => isAgent ? '助手整理' : '我';
  String get entryTypeLabel => switch (entryType) {
        'milestone' => '小步达成',
        'adjustment' => '路径调整',
        'review' => '阶段复盘',
        _ => '',
      };

  factory GoalLog.fromJson(Map<String, dynamic> json) {
    return GoalLog(
      id: _asInt(json['id']),
      goalId: _asInt(json['goal_id']),
      contentMd: '${json['content_md'] ?? ''}',
      author: '${json['author'] ?? 'user'}',
      entryType: '${json['entry_type'] ?? 'note'}',
      createdAt: '${json['created_at'] ?? ''}',
      subgoalTitle: _parseOptionalString(json['subgoal_title']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'goal_id': goalId,
        'content_md': contentMd,
        'author': author,
        'entry_type': entryType,
        'created_at': createdAt,
        'subgoal_title': subgoalTitle,
      };
}

class GoalItem {
  const GoalItem({
    required this.id,
    this.parentId,
    this.category = 'custom',
    required this.title,
    this.description = '',
    this.status = 'active',
    this.progress,
    this.allowProactive = true,
    this.createdAt = '',
    this.updatedAt = '',
    this.subgoals = const [],
    this.latestLog,
    List<GoalLog>? recentLogs,
    this.logCount = 0,
    this.lastActivityAt,
  }) : _recentLogs = recentLogs ?? const [];

  final int id;
  final int? parentId;
  final String category;
  final String title;
  final String description;
  final String status;
  final double? progress;
  final bool allowProactive;
  final String createdAt;
  final String updatedAt;
  final List<GoalItem> subgoals;
  final GoalLog? latestLog;
  final List<GoalLog> _recentLogs;
  final int logCount;
  final String? lastActivityAt;

  List<GoalLog> get recentLogs {
    if (_recentLogs.isNotEmpty) return _recentLogs;
    if (latestLog != null) return [latestLog!];
    return const [];
  }

  bool get isActive => status == 'active';
  bool get isCompleted => status == 'completed' || status == 'archived';
  bool get isSubgoal => parentId != null;
  List<GoalItem> get activeSubgoals =>
      subgoals.where((s) => s.isActive).toList(growable: false);
  int get completedSubgoalCount => subgoals.where((s) => s.isCompleted).length;
  bool get isArchived => isCompleted;
  String? get sortedActivityAt =>
      (lastActivityAt != null && lastActivityAt!.isNotEmpty)
          ? lastActivityAt
          : (updatedAt.isNotEmpty ? updatedAt : createdAt);

  factory GoalItem.fromJson(Map<String, dynamic> json) {
    final rawProgress = json['progress'];
    final rawLatest = json['latest_log'];
    final latestMap = rawLatest == null ? null : _asMap(rawLatest);
    final parsedLatest =
        latestMap != null && latestMap.isNotEmpty ? GoalLog.fromJson(latestMap) : null;
    final parsedRecent = _asMapList(json['recent_logs'])
        .map(GoalLog.fromJson)
        .toList(growable: false);
    return GoalItem(
      id: _asInt(json['id']),
      parentId: json['parent_id'] == null ? null : _asInt(json['parent_id']),
      category: '${json['category'] ?? 'custom'}',
      title: '${json['title'] ?? ''}',
      description: '${json['description'] ?? ''}',
      status: '${json['status'] ?? 'active'}',
      progress: rawProgress == null ? null : _asDouble(rawProgress),
      allowProactive: json['allow_proactive'] == null
          ? true
          : _asBool(json['allow_proactive']),
      createdAt: '${json['created_at'] ?? ''}',
      updatedAt: '${json['updated_at'] ?? ''}',
      subgoals: _asMapList(json['subgoals'])
          .map((e) => GoalItem.fromJson(e))
          .toList(growable: false),
      latestLog: parsedLatest ?? parsedRecent.firstOrNull,
      recentLogs: parsedRecent,
      logCount: _asInt(json['log_count']),
      lastActivityAt: _parseOptionalString(json['last_activity_at']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'parent_id': parentId,
        'category': category,
        'title': title,
        'description': description,
        'status': status,
        'progress': progress,
        'allow_proactive': allowProactive,
        'created_at': createdAt,
        'updated_at': updatedAt,
        'subgoals': subgoals.map((s) => s.toJson()).toList(),
        'latest_log': latestLog?.toJson(),
        'recent_logs': recentLogs.map((l) => l.toJson()).toList(),
        'log_count': logCount,
        'last_activity_at': lastActivityAt,
      };

  GoalItem copyWith({
    int? parentId,
    String? title,
    String? description,
    String? status,
    double? progress,
    bool? allowProactive,
    String? createdAt,
    String? updatedAt,
    List<GoalItem>? subgoals,
    GoalLog? latestLog,
    bool clearLatestLog = false,
    List<GoalLog>? recentLogs,
    bool clearRecentLogs = false,
    int? logCount,
    String? lastActivityAt,
  }) {
    return GoalItem(
      id: id,
      parentId: parentId ?? this.parentId,
      category: category,
      title: title ?? this.title,
      description: description ?? this.description,
      status: status ?? this.status,
      progress: progress ?? this.progress,
      allowProactive: allowProactive ?? this.allowProactive,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      subgoals: subgoals ?? this.subgoals,
      latestLog: clearLatestLog ? null : (latestLog ?? this.latestLog),
      recentLogs: clearRecentLogs ? const [] : (recentLogs ?? _recentLogs),
      logCount: logCount ?? this.logCount,
      lastActivityAt: lastActivityAt ?? this.lastActivityAt,
    );
  }
}

class GoalsList {
  const GoalsList({
    this.items = const [],
    this.activeCount = 0,
    this.archivedCount = 0,
  });
  final List<GoalItem> items;
  final int activeCount;
  final int archivedCount;

  factory GoalsList.fromJson(Map<String, dynamic> json) {
    return GoalsList(
      items: _asMapList(json['items'])
          .map((e) => GoalItem.fromJson(e))
          .toList(growable: false),
      activeCount: _asInt(json['active_count']),
      archivedCount: _asInt(json['archived_count']),
    );
  }

  Map<String, dynamic> toJson() => {
        'items': items.map((e) => e.toJson()).toList(),
        'active_count': activeCount,
        'archived_count': archivedCount,
      };
}

class GoalDetail {
  const GoalDetail({
    required this.goal,
    this.logs = const [],
    this.hasMore = false,
  });

  final GoalItem goal;
  final List<GoalLog> logs;
  final bool hasMore;

  factory GoalDetail.fromJson(Map<String, dynamic> json) {
    return GoalDetail(
      goal: GoalItem.fromJson(json),
      logs: _asMapList(json['logs'])
          .map((e) => GoalLog.fromJson(e))
          .toList(growable: false),
      hasMore: _asBool(json['has_more']),
    );
  }

  Map<String, dynamic> toJson() => {
        ...goal.toJson(),
        'logs': logs.map((e) => e.toJson()).toList(),
        'has_more': hasMore,
      };

  GoalDetail copyWith({
    GoalItem? goal,
    List<GoalLog>? logs,
    bool? hasMore,
  }) {
    return GoalDetail(
      goal: goal ?? this.goal,
      logs: logs ?? this.logs,
      hasMore: hasMore ?? this.hasMore,
    );
  }
}

class ToolApprovalRequest {
  const ToolApprovalRequest({
    required this.approvalId,
    required this.requestId,
    required this.turnId,
    this.runId = '',
    this.toolName = 'dangerous_tool',
    this.approvalKind = '',
    this.command = '',
    this.description = '',
    this.why = '',
    this.patternKey = '',
    this.allowSession = true,
    this.allowedDecisions = const ['deny', 'allow_once', 'allow_session'],
    this.status = 'pending',
    this.decision,
    this.reason,
    this.timeoutSeconds,
    this.expiresAt,
    this.createdAt = '',
    this.resolvedAt,
  });

  final String approvalId;
  final String requestId;
  final int turnId;
  final String runId;
  final String toolName;
  final String approvalKind;
  final String command;
  final String description;
  final String why;
  final String patternKey;
  final bool allowSession;
  final List<String> allowedDecisions;
  final String status;
  final String? decision;
  final String? reason;
  final int? timeoutSeconds;
  final String? expiresAt;
  final String createdAt;
  final String? resolvedAt;

  bool get isPending => status == 'pending';
  bool get isResolved => status == 'resolved';
  bool get isCancelled => status == 'cancelled';
  bool get isEdit => approvalKind == 'edit';
  bool get isClarify => approvalKind == 'clarify';

  DateTime? get expiresAtDateTime =>
      expiresAt == null ? null : DateTime.tryParse(expiresAt!)?.toUtc();

  bool isPastExpiry([DateTime? now]) {
    final deadline = expiresAtDateTime;
    if (deadline == null) return false;
    final current = (now ?? DateTime.now()).toUtc();
    return !current.isBefore(deadline);
  }

  bool get isExpired => status == 'expired' || (isPending && isPastExpiry());

  Duration? remainingDuration([DateTime? now]) {
    final deadline = expiresAtDateTime;
    if (deadline == null) return null;
    final diff = deadline.difference((now ?? DateTime.now()).toUtc());
    return diff.isNegative ? Duration.zero : diff;
  }

  bool get canDeny =>
      allowedDecisions.isEmpty || allowedDecisions.contains('deny');

  bool get canAllowOnce =>
      allowedDecisions.isEmpty || allowedDecisions.contains('allow_once');

  bool get canAllowSession =>
      allowSession &&
      (allowedDecisions.isEmpty || allowedDecisions.contains('allow_session'));

  String get decisionLabel => switch (decision) {
        'allow_once' => '已允许本次',
        'allow_session' => '本会话已允许',
        'deny' => '已拒绝',
        _ => switch (status) {
            'expired' => '已超时失效',
            'cancelled' => '已取消',
            'resolved' => '已处理',
            _ => '等待审批',
          },
      };

  factory ToolApprovalRequest.fromJson(
    Map<String, dynamic> json, {
    int? fallbackTurnId,
  }) {
    final reqId =
        '${json['request_id'] ?? json['approval_id'] ?? ''}'.trim();
    final apprId =
        '${json['approval_id'] ?? json['request_id'] ?? ''}'.trim();
    final rawAllowed = _asStringList(json['allowed_decisions']);
    final allowSession = json.containsKey('allow_session')
        ? _asBool(json['allow_session'])
        : (rawAllowed.isEmpty || rawAllowed.contains('allow_session'));
    final allowed = rawAllowed.isNotEmpty
        ? rawAllowed
        : <String>['deny', 'allow_once', if (allowSession) 'allow_session'];
    final rawTimeout = json['timeout_seconds'];
    final parsedTimeout = rawTimeout == null ? null : _asInt(rawTimeout, 0);
    return ToolApprovalRequest(
      approvalId: apprId.isNotEmpty ? apprId : reqId,
      requestId: reqId.isNotEmpty ? reqId : apprId,
      turnId: _asInt(json['turn_id'], fallbackTurnId ?? 0),
      runId: '${json['run_id'] ?? ''}',
      toolName: _parseOptionalString(json['tool_name']) ?? 'dangerous_tool',
      approvalKind: _parseOptionalString(json['approval_kind']) ?? '',
      command: '${json['command'] ?? ''}',
      description: '${json['description'] ?? ''}'.trim(),
      why: '${json['why'] ?? ''}'.trim(),
      patternKey: '${json['pattern_key'] ?? ''}'.trim(),
      allowSession: allowSession,
      allowedDecisions: allowed,
      status: _parseOptionalString(json['status']) ?? 'pending',
      decision: _parseOptionalString(json['decision']),
      reason: _parseOptionalString(json['reason']),
      timeoutSeconds:
          parsedTimeout != null && parsedTimeout > 0 ? parsedTimeout : null,
      expiresAt: _parseOptionalString(json['expires_at']),
      createdAt: '${json['created_at'] ?? ''}',
      resolvedAt: _parseOptionalString(json['resolved_at']),
    );
  }

  Map<String, dynamic> toJson() => {
        'approval_id': approvalId,
        'request_id': requestId,
        'turn_id': turnId,
        'run_id': runId,
        'tool_name': toolName,
        if (approvalKind.isNotEmpty) 'approval_kind': approvalKind,
        'command': command,
        'description': description,
        'why': why,
        'pattern_key': patternKey,
        'allow_session': allowSession,
        'allowed_decisions': allowedDecisions,
        'status': status,
        'decision': decision,
        'reason': reason,
        'timeout_seconds': timeoutSeconds,
        'expires_at': expiresAt,
        'created_at': createdAt,
        'resolved_at': resolvedAt,
      };

  ToolApprovalRequest copyWith({
    String? status,
    String? decision,
    String? reason,
    String? resolvedAt,
  }) {
    return ToolApprovalRequest(
      approvalId: approvalId,
      requestId: requestId,
      turnId: turnId,
      runId: runId,
      toolName: toolName,
      approvalKind: approvalKind,
      command: command,
      description: description,
      why: why,
      patternKey: patternKey,
      allowSession: allowSession,
      allowedDecisions: allowedDecisions,
      status: status ?? this.status,
      decision: decision ?? this.decision,
      reason: reason ?? this.reason,
      timeoutSeconds: timeoutSeconds,
      expiresAt: expiresAt,
      createdAt: createdAt,
      resolvedAt: resolvedAt ?? this.resolvedAt,
    );
  }
}

class SseFrame {
  const SseFrame(this.event, this.data);
  final String event;
  final Map<String, dynamic> data;
}

typedef ChatMessage = Message;
typedef ChatCommand = SlashCommand;
typedef ServerProfile = ProfileInfo;
typedef FeedResult = FeedPage;
