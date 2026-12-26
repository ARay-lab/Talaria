import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import 'config.dart';
import 'models.dart';

class TalariaApiException implements Exception {
  TalariaApiException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

String _detail(http.Response response) {
  try {
    final body = jsonDecode(response.body);
    if (body is Map && body['detail'] != null) return '${body['detail']}';
  } catch (_) {}
  return response.body.isEmpty
      ? 'HTTP ${response.statusCode}'
      : 'HTTP ${response.statusCode}: ${response.body}';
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
  if (lower.endsWith('.txt') || lower.endsWith('.md')) {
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

class TalariaApi {
  TalariaApi(this.config, {http.Client? client}) : _client = client ?? http.Client();

  final AppConfig config;
  final http.Client _client;

  Map<String, String> get _auth => {'Authorization': 'Bearer ${config.token}'};

  void close() => _client.close();

  Future<dynamic> _decode(http.Response response) async {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw TalariaApiException(_detail(response), statusCode: response.statusCode);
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

  Future<List<Message>> getMessages({int limit = 300}) async {
    final response = await _client.get(config.endpoint('/api/v1/messages', {'limit': '$limit'}), headers: _auth);
    final data = await _decode(response);
    final list = (data is Map && data['messages'] is List) ? data['messages'] as List : const [];
    return list.whereType<Map>().map((e) => Message.fromJson(e.cast<String, dynamic>())).toList();
  }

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
    final response = await _client.post(
      config.endpoint('/api/v1/commands/exec'),
      headers: {..._auth, 'Content-Type': 'application/json'},
      body: jsonEncode({'command': command}),
    );
    final data = await _decode(response);
    return data is Map ? data.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<FeedPage> getFeed({bool includeArchived = false}) async {
    final response = await _client.get(
      config.endpoint('/api/v1/feed', {'include_archived': includeArchived ? 'true' : 'false'}),
      headers: _auth,
    );
    final data = await _decode(response);
    if (data is! Map) return const FeedPage();
    final items = (data['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => FeedItem.fromJson(e.cast<String, dynamic>()))
        .toList();
    return FeedPage(items: items, unreadCount: (data['unread_count'] as num?)?.toInt() ?? 0);
  }

  Future<FeedItem> patchFeed(int id, Map<String, bool> changes) async {
    final response = await _client.patch(
      config.endpoint('/api/v1/feed/$id'),
      headers: {..._auth, 'Content-Type': 'application/json'},
      body: jsonEncode(changes),
    );
    final data = await _decode(response);
    return FeedItem.fromJson((data as Map).cast<String, dynamic>());
  }

  Future<FeedItem> markFeedRead(int id) async {
    final response = await _client.post(config.endpoint('/api/v1/feed/$id/read'), headers: _auth);
    final data = await _decode(response);
    return FeedItem.fromJson((data as Map).cast<String, dynamic>());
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

  Future<ProfileInfo> getProfile() async {
    final response = await _client.get(config.endpoint('/api/v1/profile'), headers: _auth);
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
      contentType: _mediaTypeFor(filename),
    ));
    final streamed = await _client.send(request);
    final response = await http.Response.fromStream(streamed);
    final data = await _decode(response);
    return AttachmentInfo.fromJson((data as Map).cast<String, dynamic>());
  }

  Uri attachmentUri(String id) => config.endpoint('/api/v1/attachments/$id');

  Future<List<int>> downloadAttachment(String id) async {
    final response = await _client.get(attachmentUri(id), headers: _auth).timeout(const Duration(seconds: 30));
    if (response.statusCode >= 400) {
      throw TalariaApiException('下载失败', statusCode: response.statusCode);
    }
    return response.bodyBytes;
  }

  Future<Map<String, dynamic>> share({
    required String target,
    String text = '',
    String? url,
    String? note,
    List<String> attachmentIds = const [],
    int? spaceId,
  }) async {
    final response = await _client.post(
      config.endpoint('/api/v1/share'),
      headers: {..._auth, 'Content-Type': 'application/json'},
      body: jsonEncode({
        'target': target,
        'text': text,
        if (url != null && url.isNotEmpty) 'url': url,
        if (note != null && note.isNotEmpty) 'note': note,
        'attachment_ids': attachmentIds,
        if (spaceId != null) 'space_id': spaceId,
      }),
    );
    final data = await _decode(response);
    return data is Map ? data.cast<String, dynamic>() : <String, dynamic>{};
  }
}
