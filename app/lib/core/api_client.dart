import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpClient, File;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http_parser/http_parser.dart';

import 'config.dart';
import 'models.dart';
import 'media_cache.dart';

class TalariaApiException implements Exception {
  TalariaApiException(this.message, {this.statusCode, this.body});
  final String message;
  final int? statusCode;
  final Map<String, dynamic>? body;

  @override
  String toString() => message;
}

String _detail(http.Response response) {
  try {
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    if (body is Map && body['detail'] != null) return '${body['detail']}';
  } catch (_) {}
  return response.body.isEmpty
      ? 'HTTP ${response.statusCode}'
      : 'HTTP ${response.statusCode}: ${response.body}';
}

MediaType _resolveUploadMediaType(String filename, String? mimeType) {
  final raw = mimeType?.trim();
  if (raw != null && raw.isNotEmpty) {
    try {
      final parsed = MediaType.parse(raw);
      if (parsed.mimeType.toLowerCase() != 'application/octet-stream' ||
          parsed.parameters.isNotEmpty) {
        return parsed;
      }
    } on FormatException {
      // Fall back to filename-based inference below.
    }
  }
  return _mediaTypeFor(filename) ?? MediaType('application', 'octet-stream');
}

MediaType? _mediaTypeFor(String filename) {
  final lower = filename.toLowerCase();
  if (lower.endsWith('.png')) return MediaType('image', 'png');
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) {
    return MediaType('image', 'jpeg');
  }
  if (lower.endsWith('.webp')) return MediaType('image', 'webp');
  if (lower.endsWith('.gif')) return MediaType('image', 'gif');
  if (lower.endsWith('.pdf')) return MediaType('application', 'pdf');
  if (lower.endsWith('.csv')) return MediaType('text', 'csv');
  if (lower.endsWith('.tsv')) return MediaType('text', 'tab-separated-values');
  if (lower.endsWith('.json')) return MediaType('application', 'json');
  if (lower.endsWith('.xml')) return MediaType('application', 'xml');
  if (lower.endsWith('.yaml') || lower.endsWith('.yml')) {
    return MediaType('text', 'yaml');
  }
  if (lower.endsWith('.xlsx')) {
    return MediaType('application', 'vnd.openxmlformats-officedocument.spreadsheetml.sheet');
  }
  if (lower.endsWith('.xls')) return MediaType('application', 'vnd.ms-excel');
  if (lower.endsWith('.docx')) {
    return MediaType('application', 'vnd.openxmlformats-officedocument.wordprocessingml.document');
  }
  if (lower.endsWith('.zip')) return MediaType('application', 'zip');
  if (lower.endsWith('.txt') || lower.endsWith('.md') || lower.endsWith('.log')) {
    return MediaType('text', 'plain');
  }
  return MediaType('application', 'octet-stream');
}

/// Incrementally parses SSE lines (already newline-split) into frames.
Stream<SseFrame> parseSseLines(Stream<String> lines) async* {
  String? eventName;
  final dataLines = <String>[];

  SseFrame? buildFrame() {
    if (dataLines.isEmpty) return null;
    final raw = dataLines.join('\n');
    final name = eventName ?? '';
    eventName = null;
    dataLines.clear();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final data = decoded.cast<String, dynamic>();
        final type = name.isNotEmpty ? name : '${data['type'] ?? 'message'}';
        return SseFrame(type, data);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  await for (final rawLine in lines) {
    final line = rawLine.endsWith('\r')
        ? rawLine.substring(0, rawLine.length - 1)
        : rawLine;
    if (line.isEmpty) {
      final frame = buildFrame();
      if (frame != null) yield frame;
      continue;
    }
    if (line.startsWith(':')) continue;
    if (line.startsWith('event:')) {
      eventName = line.substring(6).trim();
    } else if (line.startsWith('data:')) {
      var value = line.substring(5);
      if (value.startsWith(' ')) value = value.substring(1);
      dataLines.add(value);
    }
  }
  final tail = buildFrame();
  if (tail != null) yield tail;
}

typedef HistoryHit = ({int id, String role, String createdAt, String snippet});

class TalariaApi {
  TalariaApi(
    this.config, {
    http.Client? client,
    this.feedbackTimeout = const Duration(seconds: 15),
  }) {
    _client = client ?? _newClient();
  }

  final AppConfig config;
  late http.Client _client;
  HttpClient? _pool;
  Completer<void>? _historyAbort;
  bool _resuming = false;

  IOClient _newClient() {
    final pool = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..idleTimeout = const Duration(seconds: 15);
    _pool = pool;
    return IOClient(pool);
  }

  // Network changes can leave keep-alive sockets silently blackholed.
  // Retire idle connections without interrupting uploads, writes or SSE.
  void resumeConnections() {
    _historyAbort?.complete();
    _historyAbort = null;
    _resuming = true;
    final previous = _pool;
    if (previous != null) {
      _client = _newClient();
      previous.close(force: false);
    }
  }

  final Duration feedbackTimeout;

  Map<String, String> get _auth => {'Authorization': 'Bearer ${config.token}'};

  void close() => _client.close();

  Future<dynamic> _decode(http.Response response) async {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      Map<String, dynamic>? body;
      try {
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        if (decoded is Map) body = decoded.cast<String, dynamic>();
      } catch (_) {}
      throw TalariaApiException(
        _detail(response),
        statusCode: response.statusCode,
        body: body,
      );
    }
    if (response.body.isEmpty) return null;
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  Future<void> testConnection() async {
    final health = await _client.get(config.endpoint('/health')).timeout(const Duration(seconds: 10));
    if (health.statusCode != 200) {
      throw TalariaApiException('健康检查失败：HTTP ${health.statusCode}', statusCode: health.statusCode);
    }
    await getProfile();
  }

  int? cursor;
  bool atomicInterrupt = false;
  bool turns = false;
  bool queueControls = false;
  bool? _legacyGoals;
  List<Map<String, dynamic>> pending = [];
  Set<String> submitted = {};
  Set<int> cancelledQueuedTurns = {};

  Future<Map<String, dynamic>> _request(String path, {Map<String, dynamic>? body}) async {
    final uri = config.endpoint(path);
    final response =
        await (body == null
                ? _client.get(uri, headers: _auth)
                : _client.post(
                    uri,
                    headers: {..._auth, 'Content-Type': 'application/json'},
                    body: jsonEncode(body),
                  ))
            .timeout(const Duration(seconds: 20));
    return (await _decode(response) as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> startTurn(Map<String, dynamic> body) => _request('/api/v1/turns', body: body);
  Future<Map<String, dynamic>> turn(int id) => _request('/api/v1/turns/$id');
  Future<Map<String, dynamic>> submitTurnApproval(
    int turnId, {
    required String decision,
    required String approvalId,
  }) {
    return _request(
      '/api/v1/turns/$turnId/approval',
      body: {
        'decision': decision,
        'approval_id': approvalId.trim(),
      },
    );
  }
  Future<Map<String, dynamic>> reorderTurns(List<int> turnIds) async {
    final response = await _client
        .post(
          config.endpoint('/api/v1/turns/reorder'),
          headers: {..._auth, 'Content-Type': 'application/json'},
          body: jsonEncode({'turn_ids': turnIds}),
        )
        .timeout(const Duration(seconds: 20));
    final data = await _decode(response);
    return data is Map ? data.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> sendQueuedTurnNow(int turnId) async {
    final response = await _client
        .post(
          config.endpoint('/api/v1/turns/$turnId/send-now'),
          headers: {..._auth, 'Content-Type': 'application/json'},
          body: jsonEncode(const <String, dynamic>{}),
        )
        .timeout(const Duration(seconds: 20));
    final data = await _decode(response);
    return data is Map ? data.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<Message> getMessage(int id) async =>
      Message.fromJson(await _request('/api/v1/messages/$id'));

  Future<Map<String, dynamic>> resources({
    String path = '', Map<String, String> query = const {}, bool post = false,
  }) => _request(Uri(path: '/api/v1/resources$path',
      queryParameters: query.isEmpty ? null : query).toString(), body: post ? {} : null);

  Future<void> evictResource(String id) async {
    final url = attachmentUri(id).toString();
    await MediaCache.shared.evict(url, _auth);
    await MediaCache.shared.evict('$url/thumbnail', _auth);
    await MediaCache.shared.evict('$url?preview=true', _auth);
  }

  Future<Uint8List> thumbnail(String id) {
    final uri = config.endpoint('/api/v1/attachments/$id/thumbnail');
    return MediaCache.shared.get(uri.toString(), _auth, () async {
      final response = await _client.get(uri, headers: _auth).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) throw TalariaApiException('缩略图不可用');
      return response.bodyBytes;
    });
  }

  Stream<SseFrame> follow(int id, int seq) async* {
    final request = http.Request('GET', config.endpoint('/api/v1/turns/$id/stream', {'since': '$seq'}));
    request.headers.addAll({..._auth, 'Accept': 'text/event-stream'});
    final response = await _client.send(request).timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      await response.stream.drain();
      throw TalariaApiException('无法恢复回复', statusCode: response.statusCode);
    }
    yield* parseSseLines(
      response.stream.timeout(const Duration(seconds: 40)).transform(utf8.decoder).transform(const LineSplitter()),
    );
  }

  Future<({List<HistoryHit> matches, bool more})> searchMessages(
    String query, {int? beforeId}
  ) async {
    final data = await _request('/api/v1/messages/search', body: {
      'query': query,
      if (beforeId != null) 'before_id': beforeId,
    });
    return (
      matches: [
        for (final m in data['matches'] as List)
          (id: m['id'] as int, role: m['role'] as String,
           createdAt: m['created_at'] as String, snippet: m['snippet'] as String),
      ],
      more: data['has_more'] == true,
    );
  }

  Future<List<Message>> messageContext(int id) async {
    final data = await _request('/api/v1/messages/$id/context');
    return (data['messages'] as List)
        .map((m) => Message.fromJson((m as Map).cast<String, dynamic>()))
        .toList();
  }

  int _snapshotSerial = 0;
  bool? hasMoreMessages;

  Future<http.Response> _fetchHistory(Uri uri) async {
    final abort = Completer<void>();
    _historyAbort = abort;
    final timeout = Duration(seconds: _resuming ? 8 : 30);
    _resuming = false;
    final request = http.AbortableRequest('GET', uri, abortTrigger: abort.future)
      ..headers.addAll(_auth);
    try {
      return await _client.send(request).then(http.Response.fromStream).timeout(timeout);
    } on TimeoutException {
      if (!abort.isCompleted) abort.complete();
      rethrow;
    } finally {
      if (identical(_historyAbort, abort)) _historyAbort = null;
    }
  }

  Future<({List<Message> messages, bool more})> _messagePage({
    required int limit,
    int? afterId,
    int? beforeId,
  }) async {
    final uri = config.endpoint('/api/v1/messages', {
      'limit': '$limit',
      if (afterId != null) 'after_id': '$afterId',
      if (beforeId != null) 'before_id': '$beforeId',
    });
    final serial = beforeId == null ? ++_snapshotSerial : null;
    final response = beforeId == null
        ? await _fetchHistory(uri)
        : await _client.get(uri, headers: _auth).timeout(const Duration(seconds: 30));
    final data = await _decode(response);
    if (data is! Map || data['messages'] is! List) {
      throw const FormatException('消息列表格式无效');
    }
    final messages = (data['messages'] as List)
        .map((e) => Message.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
    // Backward paging must not overwrite a newer live snapshot or WS cursor.
    if (serial == _snapshotSerial) {
      hasMoreMessages = data['has_more'] as bool?;
      cursor = data['latest_event_id'] as int?;
      atomicInterrupt = data['atomic_interrupt'] == true;
      turns = data['turn_protocol'] == 1;
      queueControls = data['queue_controls'] == true;
      pending = (data['pending'] as List? ?? []).cast<Map<String, dynamic>>();
      submitted = (data['submitted_cards'] as List? ?? []).cast<String>().toSet();
      cancelledQueuedTurns = (data['cancelled_queued_turns'] as List? ?? [])
          .whereType<num>()
          .map((e) => e.toInt())
          .toSet();
    }
    return (messages: messages, more: data['has_more'] == true);
  }

  Future<List<Message>> getMessages({int limit = 40, int? afterId}) async =>
      (await _messagePage(limit: limit, afterId: afterId)).messages;

  Future<({List<Message> messages, bool more})> getOlderMessages({
    required int beforeId,
    int limit = 40,
  }) => _messagePage(limit: limit, beforeId: beforeId);

  Stream<SseFrame> streamMessage({
    required String text,
    Map<String, dynamic>? quoteRef,
    List<String> attachmentIds = const [],
    String sourceType = 'user',
  }) async* {
    final request = http.Request('POST', config.endpoint('/api/v1/messages'));
    request.headers.addAll({..._auth, 'Content-Type': 'application/json', 'Accept': 'text/event-stream'});
    request.body = jsonEncode({
      'text': text,
      'quote_ref': quoteRef,
      'attachment_ids': attachmentIds,
      'source_type': sourceType,
    });
    final response = await _client.send(request).timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      final body = await response.stream.bytesToString();
      throw TalariaApiException('HTTP ${response.statusCode}: $body', statusCode: response.statusCode);
    }
    final lines = response.stream.transform(utf8.decoder).transform(const LineSplitter());
    yield* parseSseLines(lines);
  }

  Future<void> stopTurn(int id) async {
    await _request('/api/v1/messages/stop?turn_id=$id', body: {});
  }

  Future<bool> stopMessage() async {
    final response = await _client.post(config.endpoint('/api/v1/messages/stop'), headers: _auth);
    final data = await _decode(response);
    return data is Map && data['stopped'] == true;
  }

  Future<List<SlashCommand>> getCommands() async {
    final response = await _client.get(config.endpoint('/api/v1/commands'), headers: _auth);
    final data = await _decode(response);
    final list = (data is Map && data['commands'] is List) ? data['commands'] as List : const [];
    return list.whereType<Map>().map((e) => SlashCommand.fromJson(e.cast<String, dynamic>())).toList();
  }

  Future<Map<String, dynamic>> executeCommand(String command) async {
    final response = await _client
        .post(
          config.endpoint('/api/v1/commands/exec'),
          headers: {..._auth, 'Content-Type': 'application/json'},
          body: jsonEncode({'command': command}),
        )
        .timeout(const Duration(seconds: 20));
    final data = await _decode(response);
    return data is Map ? data.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<FeedPage> getFeed({bool includeArchived = false}) async {
    final response = await _client
        .get(
          config.endpoint('/api/v1/feed', {'include_archived': includeArchived ? 'true' : 'false'}),
          headers: _auth,
        )
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    if (data is! Map) return const FeedPage();
    final items = (data['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => FeedItem.fromJson(e.cast<String, dynamic>()))
        .toList();
    return FeedPage(items: items, unreadCount: (data['unread_count'] as num?)?.toInt() ?? 0);
  }

  Future<FeedItem> patchFeed(int id, Map<String, dynamic> changes) async {
    final response = await _client
        .patch(
          config.endpoint('/api/v1/feed/$id'),
          headers: {..._auth, 'Content-Type': 'application/json'},
          body: jsonEncode(changes),
        )
        .timeout(feedbackTimeout);
    final data = await _decode(response);
    return FeedItem.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) async {
    final body = <String, dynamic>{
      'feedback': feedback,
      if (expectedFeedbackRev != null) 'expected_feedback_rev': expectedFeedbackRev,
      if (clientId != null && clientSeq != null) ...{
        'client_id': clientId,
        'client_seq': clientSeq,
      },
    };
    final response = await _client
        .post(
          config.endpoint('/api/v1/feed/$id/feedback'),
          headers: {..._auth, 'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(feedbackTimeout);
    final data = await _decode(response);
    return FeedItem.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<FeedItem> markFeedRead(int id) async {
    final response = await _client
        .post(config.endpoint('/api/v1/feed/$id/read'), headers: _auth)
        .timeout(feedbackTimeout);
    final data = await _decode(response);
    return FeedItem.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<int> markFeedReadBatch(List<int> itemIds) async {
    final response = await _client
        .post(
          config.endpoint('/api/v1/feed/read-batch'),
          headers: {..._auth, 'Content-Type': 'application/json'},
          body: jsonEncode({'item_ids': itemIds}),
        )
        .timeout(feedbackTimeout);
    final data = await _decode(response);
    return data is Map ? (data['unread_count'] as num?)?.toInt() ?? 0 : 0;
  }

  Future<int> markAllFeedRead() async {
    final response = await _client
        .post(config.endpoint('/api/v1/feed/read-all'), headers: _auth)
        .timeout(feedbackTimeout);
    final data = await _decode(response);
    return data is Map ? (data['unread_count'] as num?)?.toInt() ?? 0 : 0;
  }

  Future<FeedAutonomyData> getFeedAutonomy() async {
    final response = await _client
        .get(config.endpoint('/api/v1/feed/autonomy'), headers: _auth)
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    return FeedAutonomyData.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<FeedAutonomyData> patchFeedAutonomy({required bool enabled}) async {
    final response = await _client
        .patch(
          config.endpoint('/api/v1/feed/autonomy'),
          headers: {..._auth, 'Content-Type': 'application/json'},
          body: jsonEncode({'enabled': enabled}),
        )
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    return FeedAutonomyData.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<FeedPreferences> deleteFeedPreferences() async {
    final response = await _client
        .delete(config.endpoint('/api/v1/feed/preferences'), headers: _auth)
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    return FeedPreferences.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<GoalsList> getGoals({String status = 'active'}) async {
    // Both server versions accept completed as an alias for archived.
    // Legacy lists have no archived_count, so derive it from the full list.
    final query = switch (status) {
      'archived' when _legacyGoals != false => 'completed',
      'active' when _legacyGoals == true => 'all',
      _ => status,
    };
    final response = await _client
        .get(config.endpoint('/api/v1/goals', {'status': query}), headers: _auth)
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    if (data is! Map || data['items'] is! List) {
      throw TalariaApiException('目标列表格式异常');
    }
    _legacyGoals = !data.containsKey('archived_count');
    if (status == 'active' && query == 'active' && _legacyGoals == true) {
      return getGoals(status: 'active');
    }
    final result = GoalsList.fromJson(data.cast<String, dynamic>());
    if (query != 'all' && _legacyGoals == false) return result;
    return GoalsList(
      items: status == 'active'
          ? result.items.where((goal) => goal.isActive).toList()
          : result.items,
      activeCount: result.activeCount,
      archivedCount: result.items.where((goal) => goal.isArchived).length,
    );
  }

  Future<GoalItem> createGoal({
    required String title,
    String description = '',
    int? parentId,
    bool allowProactive = true,
    double? progress,
  }) async {
    final data = await _request('/api/v1/goals', body: {
      'title': title,
      'description': description,
      if (parentId != null) 'parent_id': parentId,
      'allow_proactive': allowProactive,
      if (progress != null) 'progress': progress,
    });
    return GoalItem.fromJson(data);
  }

  Future<GoalDetail> getGoal(
    int goalId, {
    int limit = 30,
    int? beforeId,
    String? beforeCreatedAt,
  }) async {
    final query = {
      'limit': '$limit',
      if (beforeId != null) 'before_id': '$beforeId',
      if (beforeId != null && beforeCreatedAt != null && beforeCreatedAt.isNotEmpty)
        'before_created_at': beforeCreatedAt,
    };
    final response = await _client
        .get(config.endpoint('/api/v1/goals/$goalId', query), headers: _auth)
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    return GoalDetail.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<GoalItem> patchGoal(int goalId, Map<String, dynamic> changes) async {
    final response = await _client
        .patch(
          config.endpoint('/api/v1/goals/$goalId'),
          headers: {..._auth, 'Content-Type': 'application/json'},
          body: jsonEncode({
            ...changes,
            if (changes['status'] == 'archived' && _legacyGoals != false)
              'status': 'completed',
          }),
        )
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    return GoalItem.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<Map<String, dynamic>> deleteGoal(int goalId) async {
    final response = await _client
        .delete(config.endpoint('/api/v1/goals/$goalId'), headers: _auth)
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    return data is Map ? data.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<GoalLog> createGoalLog(
    int goalId, {
    required String contentMd,
    String entryType = 'note',
    String author = 'user',
  }) async {
    final response = await _client
        .post(
          config.endpoint('/api/v1/goals/$goalId/logs'),
          headers: {..._auth, 'Content-Type': 'application/json'},
          body: jsonEncode({
            'content_md': contentMd,
            'entry_type': entryType,
            'author': author,
          }),
        )
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    return GoalLog.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<GoalLog> patchGoalLog(
    int goalId,
    int logId, {
    String? contentMd,
    String? entryType,
  }) async {
    final response = await _client
        .patch(
          config.endpoint('/api/v1/goals/$goalId/logs/$logId'),
          headers: {..._auth, 'Content-Type': 'application/json'},
          body: jsonEncode({
            if (contentMd != null) 'content_md': contentMd,
            if (entryType != null) 'entry_type': entryType,
          }),
        )
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    return GoalLog.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<Map<String, dynamic>> deleteGoalLog(int goalId, int logId) async {
    final response = await _client
        .delete(
          config.endpoint('/api/v1/goals/$goalId/logs/$logId'),
          headers: _auth,
        )
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    return data is Map ? data.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> postInteraction({
    required String cardId,
    String? actionId,
    Map<String, dynamic> payload = const {},
    int? messageId,
    int? feedItemId,
  }) async {
    final response = await _client.post(
      config.endpoint('/api/v1/interactions'),
      headers: {..._auth, 'Content-Type': 'application/json'},
      body: jsonEncode({
        if (turns) 'client_request_id': 'card-$cardId',
        'card_id': cardId,
        if (actionId != null) 'action_id': actionId,
        'payload': payload,
        if (messageId != null) 'message_id': messageId,
        if (feedItemId != null) 'feed_item_id': feedItemId,
      }),
    );
    final data = await _decode(response);
    return data is Map ? data.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> assistant(String path, {Map<String, dynamic>? change}) async {
    final uri = config.endpoint('/api/v1/assistant/$path');
    final response = await (change == null
        ? _client.get(uri, headers: _auth)
        : _client.put(uri, headers: {..._auth, 'Content-Type': 'application/json'},
            body: jsonEncode(change))).timeout(const Duration(seconds: 18));
    return (await _decode(response) as Map).cast<String, dynamic>();
  }

  Future<ProfileInfo> getProfile() async {
    final response = await _client
        .get(config.endpoint('/api/v1/profile'), headers: _auth)
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    return ProfileInfo.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<ProfileInfo> patchProfile({
    String? name,
    String? avatarUrl,
    bool updateAvatar = false,
    String? themeMode,
  }) async {
    final body = <String, dynamic>{};
    if (name != null || updateAvatar) {
      body['assistant'] = {
        if (name != null) 'name': name,
        if (updateAvatar) 'avatar_url': avatarUrl,
      };
    }
    if (themeMode != null) body['theme'] = {'mode': themeMode};
    final response = await _client.patch(
      config.endpoint('/api/v1/profile'),
      headers: {..._auth, 'Content-Type': 'application/json'},
      body: jsonEncode(body),
    );
    final data = await _decode(response);
    return ProfileInfo.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<AttachmentInfo> uploadProfileAvatar({
    required String filename,
    required List<int> bytes,
    String? mimeType,
  }) async {
    final request = http.MultipartRequest('POST', config.endpoint('/api/v1/profile/avatar'));
    request.headers.addAll(_auth);
    request.files.add(http.MultipartFile.fromBytes(
      'file',
      Uint8List.fromList(bytes),
      filename: filename,
      contentType: _resolveUploadMediaType(filename, mimeType),
    ));
    final streamed = await _client.send(request).timeout(const Duration(seconds: 30));
    final response = await http.Response.fromStream(streamed);
    final data = await _decode(response);
    return AttachmentInfo.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<WakeupSettingsData> getWakeupSettings() async {
    final response = await _client
        .get(config.endpoint('/api/v1/settings/wakeup'), headers: _auth)
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    return WakeupSettingsData.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<WakeupSettingsData> patchWakeupSettings(Map<String, dynamic> changes) async {
    final response = await _client
        .patch(
          config.endpoint('/api/v1/settings/wakeup'),
          headers: {..._auth, 'Content-Type': 'application/json'},
          body: jsonEncode(changes),
        )
        .timeout(const Duration(seconds: 15));
    final data = await _decode(response);
    return WakeupSettingsData.fromJson((data as Map).cast<String, dynamic>());
  }

  // A timeout can leave the server running. Retry the same action with its
  // original identity until a result arrives, even if the page was reopened.
  final _pendingWakeups = <(bool, bool), String>{};

  Future<WakeupTriggerResult> triggerWakeup({
    bool dryRun = false,
    bool force = false,
  }) async {
    final action = (dryRun, force);
    final requestId = _pendingWakeups.putIfAbsent(
      action,
      () => 'wakeup-${DateTime.now().microsecondsSinceEpoch}',
    );
    final response = await _client
        .post(
          config.endpoint('/api/v1/settings/wakeup/trigger'),
          headers: {..._auth, 'Content-Type': 'application/json'},
          body: jsonEncode({
            'dry_run': dryRun,
            'force': force,
            'client_request_id': requestId,
          }),
        )
        .timeout(const Duration(minutes: 61));
    final data = (await _decode(response) as Map).cast<String, dynamic>();
    if (_pendingWakeups[action] == requestId) _pendingWakeups.remove(action);
    final rawLog = data['log'];
    return WakeupTriggerResult(
      data: WakeupSettingsData.fromJson(data),
      log: rawLog is Map
          ? WakeupLogEntry.fromJson(rawLog.cast<String, dynamic>())
          : null,
    );
  }

  Future<AttachmentInfo> uploadAttachment({
    required String filename,
    required List<int> bytes,
    String? mimeType,
  }) async {
    final request = http.MultipartRequest('POST', config.endpoint('/api/v1/attachments'));
    request.headers.addAll(_auth);
    request.files.add(http.MultipartFile.fromBytes(
      'file',
      Uint8List.fromList(bytes),
      filename: filename,
      contentType: _resolveUploadMediaType(filename, mimeType),
    ));
    final streamed = await _client.send(request);
    final response = await http.Response.fromStream(streamed);
    final data = await _decode(response);
    return AttachmentInfo.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<AttachmentInfo> uploadStream(String filename, int length, Stream<List<int>> input,
      {void Function(double)? onProgress, String? mimeType}) async {
    if (length <= 0) throw TalariaApiException('无法上传空文件');
    var sent = 0;
    final request = http.MultipartRequest('POST', config.endpoint('/api/v1/attachments'));
    request.headers.addAll(_auth);
    request.files.add(http.MultipartFile('file', input.map((chunk) {
      sent += chunk.length;
      onProgress?.call((sent / length).clamp(0, 1));
      return chunk;
    }), length, filename: filename, contentType: _resolveUploadMediaType(filename, mimeType)));
    final response = await http.Response.fromStream(await _client.send(request));
    return AttachmentInfo.fromJson((await _decode(response) as Map).cast<String, dynamic>());
  }

  Future<File> downloadFile(String id, {void Function(double)? onProgress}) {
    final uri = attachmentUri(id);
    return MediaCache.shared.download(uri.toString(), _auth, (tmp) async {
      final request = http.Request('GET', uri)..headers.addAll(_auth);
      final response = await _client.send(request).timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        await response.stream.drain<void>();
        throw TalariaApiException('附件下载失败（${response.statusCode}）', statusCode: response.statusCode);
      }
      final total = response.contentLength;
      var received = 0;
      await response.stream.timeout(const Duration(seconds: 45)).map((bytes) {
        received += bytes.length;
        if (total != null && total > 0) onProgress?.call((received / total).clamp(0, 1));
        return bytes;
      }).pipe(tmp.openWrite());
      if (received == 0 || (total != null && received != total)) {
        throw TalariaApiException('附件下载不完整，请重试');
      }
    });
  }

  Uri attachmentUri(String id) => config.endpoint('/api/v1/attachments/$id');

  Future<List<int>> downloadAttachment(String id) =>
      MediaCache.shared.get('${attachmentUri(id)}?preview=true', _auth, () => _download(id));

  Future<Uint8List> _download(String id) async {
    final response = await _client.get(attachmentUri(id).replace(queryParameters: {'preview':'true'}), headers: _auth).timeout(const Duration(seconds: 30));
    if (response.statusCode >= 400) {
      throw TalariaApiException(switch (response.statusCode) {
        401 => '附件鉴权失败',
        404 => '附件不存在',
        _ => '下载失败',
      }, statusCode: response.statusCode);
    }
    return response.bodyBytes;
  }

  Future<Map<String, dynamic>> share({
    required String target,
    String? requestId,
    String text = '',
    String? url,
    String? note,
    List<String> attachmentIds = const [],
  }) async {
    final response = await _client
        .post(
          config.endpoint('/api/v1/share'),
          headers: {..._auth, 'Content-Type': 'application/json'},
          body: jsonEncode({
            'target': target,
            if (requestId != null) 'client_request_id': requestId,
            'text': text,
            if (url != null && url.isNotEmpty) 'url': url,
            if (note != null && note.isNotEmpty) 'note': note,
            'attachment_ids': attachmentIds,
          }),
        )
        .timeout(const Duration(seconds: 25));
    final data = await _decode(response);
    return data is Map ? data.cast<String, dynamic>() : <String, dynamic>{};
  }
}
