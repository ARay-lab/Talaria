import 'dart:convert';

int _asInt(dynamic v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse('$v') ?? fallback;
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

class Message {
  const Message({
    required this.id,
    required this.segmentId,
    required this.role,
    required this.contentMd,
    this.openuiDsl,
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
    this.model = 'hermes-agent',
  });

  final String assistantName;
  final String? avatarUrl;
  final String themeMode;
  final int unreadFeedCount;
  final String hermesStatus;
  final bool hermesReachable;
  final String model;

  factory ProfileInfo.fromJson(Map<String, dynamic> json) {
    final assistant = _asMap(json['assistant']);
    final theme = _asMap(json['theme']);
    final server = _asMap(json['server']);
    final health = _asMap(server['health']);
    return ProfileInfo(
      assistantName: '${assistant['name'] ?? 'Hermes'}',
      avatarUrl: assistant['avatar_url']?.toString(),
      themeMode: '${theme['mode'] ?? 'system'}',
      unreadFeedCount: _asInt(json['unread_feed_count']),
      hermesStatus: '${health['status'] ?? 'unknown'}',
      hermesReachable: _asBool(health['reachable']),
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
        'model': model,
      };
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
