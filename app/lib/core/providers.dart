import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api_client.dart';
import 'config.dart';
import 'db/app_database.dart';
import 'models.dart';

final apiProvider = Provider<TalariaApi?>((ref) {
  ref.watch(configProvider.select((c) => (c.baseUrl, c.token)));
  final config = ref.read(configProvider);
  if (!config.isConfigured) return null;
  final api = TalariaApi(config);
  ref.onDispose(api.close);
  return api;
});

final cacheEnabledProvider = Provider<bool>((ref) => true);

final databaseProvider = Provider<AppDatabase?>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

final commandsProvider = FutureProvider<List<SlashCommand>>((ref) async {
  final api = ref.watch(apiProvider);
  if (api == null) return const [];
  try {
    return await api.getCommands();
  } on TalariaApiException {
    return const [];
  }
});

final profileProvider = FutureProvider<ProfileInfo?>((ref) async {
  final api = ref.watch(apiProvider);
  if (api == null) return null;
  try {
    return await api.getProfile();
  } on TalariaApiException {
    return null;
  }
});

class PendingQuote {
  const PendingQuote({
    required this.title,
    this.content = '',
    this.feedItemId,
    this.messageId,
  });

  final String title;
  final String content;
  final int? feedItemId;
  final int? messageId;

  Map<String, dynamic> toRef() => {
        'title': title,
        'content_md': content,
        if (feedItemId != null) 'feed_item_id': feedItemId,
        if (messageId != null) 'message_id': messageId,
      };
}

class PendingQuoteNotifier extends Notifier<PendingQuote?> {
  @override
  PendingQuote? build() => null;

  void set(PendingQuote? quote) => state = quote;
  void clear() => state = null;
}

final pendingQuoteProvider =
    NotifierProvider<PendingQuoteNotifier, PendingQuote?>(PendingQuoteNotifier.new);

class DraftNotifier extends Notifier<String> {
  @override
  String build() => '';

  void set(String value) => state = value;
  void clear() => state = '';
}

final draftProvider = NotifierProvider<DraftNotifier, String>(DraftNotifier.new);

class ChatState {
  const ChatState({
    this.messages = const [],
    this.loading = false,
    this.streaming = false,
    this.turns = const [],
    this.cards = const {},
    this.activity = '',
    this.command = '',
    this.accepting = false,
    this.supportsTurns = false,
    this.online = false,
    this.streamingText = '',
    this.streamingCommentary = '',
    this.streamingTools = const [],
    this.error,
  });

  final List<Message> messages;
  final bool loading;
  final bool streaming;
  final List<int> turns;
  final Set<String> cards;
  final String activity;
  final String command;
  final bool accepting;
  final bool supportsTurns;
  final bool online;
  final String streamingText;
  final String streamingCommentary;
  final List<ToolTraceEntry> streamingTools;
  final String? error;

  bool get isEmpty => messages.isEmpty && !streaming;

  ChatState copyWith({
    List<Message>? messages,
    bool? loading,
    bool? streaming,
    List<int>? turns,
    Set<String>? cards,
    String? activity,
    String? command,
    bool? accepting,
    bool? supportsTurns,
    bool? online,
    String? streamingText,
    String? streamingCommentary,
    List<ToolTraceEntry>? streamingTools,
    String? error,
    bool clearError = false,
  }) {
    return ChatState(
      messages: messages ?? this.messages,
      loading: loading ?? this.loading,
      streaming: streaming ?? this.streaming,
      turns: turns ?? this.turns,
      cards: cards ?? this.cards,
      activity: activity ?? this.activity,
      command: command ?? this.command,
      accepting: accepting ?? this.accepting,
      supportsTurns: supportsTurns ?? this.supportsTurns,
      online: online ?? this.online,
      streamingText: streamingText ?? this.streamingText,
      streamingCommentary: streamingCommentary ?? this.streamingCommentary,
      streamingTools: streamingTools ?? this.streamingTools,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class ChatController extends Notifier<ChatState> {
  bool _initialized = false;

  @override
  ChatState build() => const ChatState();
  int _generation = 0;
  int _watch = 0;
  final _ended = <int>{};
  final _acceptedRequests = <String, int>{};
  Future<void>? _refresh;
  bool _current(int gen) => ref.mounted && gen == _generation;

  TalariaApi? _api() => ref.read(apiProvider);
  AppDatabase? _db() => ref.read(databaseProvider);

  Future<void> resetAndLoad() async {
    _initialized = false;
    _generation++;
    _watch++;
    _refresh = null;
    _ended.clear();
    _acceptedRequests.clear();
    state = const ChatState();
    await initialize();
  }

  void setOnline(bool value) {
    if (value && !state.online && state.activity == '等待恢复') _subscribe();
    if (state.online != value) state = state.copyWith(online: value);
  }

  void clearError() => state = state.copyWith(clearError: true);

  Future<void> initialize() async {
    if (_initialized) return;
    if (!ref.read(configProvider).isConfigured) return;
    _initialized = true;
    final gen = _generation;
    if (state.messages.isEmpty && ref.read(cacheEnabledProvider)) {
      final db = _db();
      if (db != null) {
        try {
          final cached = await db.readCachedMessages();
          if (_current(gen) && cached.isNotEmpty && state.messages.isEmpty) {
            state = state.copyWith(messages: _sorted(cached));
          }
        } catch (_) {}
      }
    }
    if (_current(gen)) await refresh();
  }

  Future<void> refresh() {
    final gen = _generation;
    return _refresh ??= _load(gen).whenComplete(() {
      if (_current(gen)) _refresh = null;
    });
  }

  Future<void> _load(int gen) async {
    final api = _api();
    if (api == null) return;
    state = state.copyWith(loading: state.messages.isEmpty);
    try {
      final messages = await api.getMessages();
      if (!_current(gen)) return;
      final merged = {
        for (final m in [...state.messages, ...messages]) m.id: m,
      };
      state = state.copyWith(
        messages: _sorted(merged.values.toList()),
        loading: false,
        cards: {...state.cards, ...api.submitted},
        supportsTurns: api.turns,
        clearError: true,
      );
      for (final turn in api.pending) {
        accept(turn);
      }
      unawaited(_cacheMessages(messages));
    } catch (e) {
      if (_current(gen)) state = state.copyWith(loading: false, error: '加载消息失败：$e');
    }
  }

  Future<void> _cacheMessages(List<Message> messages) async {
    if (!ref.read(cacheEnabledProvider)) return;
    final db = _db();
    if (db == null) return;
    try {
      await db.cacheMessages(messages);
    } catch (_) {}
  }

  int _compareMessages(Message a, Message b) {
    final aAnchor = a.replyToTurnId ?? a.id;
    final bAnchor = b.replyToTurnId ?? b.id;
    final anchorCmp = aAnchor.compareTo(bAnchor);
    if (anchorCmp != 0) return anchorCmp;
    final aRank = a.replyToTurnId == null ? 0 : 1;
    final bRank = b.replyToTurnId == null ? 0 : 1;
    final rankCmp = aRank.compareTo(bRank);
    if (rankCmp != 0) return rankCmp;
    return a.id.compareTo(b.id);
  }

  List<Message> _sorted(List<Message> input) {
    final copy = [...input]..sort(_compareMessages);
    return copy;
  }

  Future<Message?> notificationMessage(int id) async {
    final cached = state.messages.where((m) => m.id == id).firstOrNull;
    if (cached != null) return cached;
    final api = _api();
    if (api == null || id <= 0) return null;
    final gen = _generation;
    final message = await api.getMessage(id);
    if (!_current(gen) || message.id != id) return null;
    return message;
  }

  void addIncomingMessage(Message message) {
    if (message.id <= 0) return;
    if (state.messages.any((m) => m.id == message.id)) return;
    state = state.copyWith(messages: _sorted([...state.messages, message]));
  }

  void _add(dynamic raw, {int? replyToTurnId}) {
    if (raw is! Map) return;
    final map = raw.cast<String, dynamic>();
    final msgId = map['id'];
    final attachReply = replyToTurnId != null &&
        map['reply_to_turn_id'] == null &&
        map['role'] != 'user' &&
        msgId is int &&
        msgId != replyToTurnId;
    addIncomingMessage(Message.fromJson(
      attachReply ? {...map, 'reply_to_turn_id': replyToTurnId} : map,
    ));
  }

  void applyRealtimeEvent(Map<String, dynamic> envelope) {
    final data = envelope['payload'];
    if (data is! Map<String, dynamic>) return;
    final turnId = data['turn_id'] is int ? data['turn_id'] as int : null;
    _add(data['message'], replyToTurnId: turnId);
    if (turnId != null) accept(data);
  }

  void accept(Map<String, dynamic> data) {
    final id = data['turn_id'];
    final turnId = id is int ? id : null;
    _add(data['message'], replyToTurnId: turnId);
    _add(data['result'], replyToTurnId: turnId);
    final card = data['card_id'];
    if (card is String) state = state.copyWith(cards: {...state.cards, card});
    if (turnId == null) return;
    final requestId = data['request_id'];
    if (requestId is String) _acceptedRequests[requestId] = turnId;
    if (_ended.contains(turnId)) return;
    if (['failed', 'cancelled', 'completed'].contains(data['status'])) {
      _finish(turnId, error: data['error'] as String?);
      return;
    }
    if (state.turns.contains(turnId)) {
      if (state.activity == '等待恢复' && turnId == state.turns.first) _subscribe();
      return;
    }
    final turns = [...state.turns, turnId]..sort();
    final start = turns.first == turnId;
    state = state.copyWith(turns: turns, streaming: true);
    if (start) _subscribe();
  }

  void _finish(int id, {String? error}) {
    _ended.add(id);
    final wasFirst = state.turns.firstOrNull == id;
    final turns = state.turns.where((t) => t != id).toList();
    state = state.copyWith(turns: turns, error: error);
    if (wasFirst) _subscribe();
  }

  void _subscribe() {
    final ticket = ++_watch;
    final id = state.turns.firstOrNull;
    state = state.copyWith(
      streaming: id != null,
      activity: '',
      streamingText: '',
      streamingCommentary: '',
      streamingTools: const [],
    );
    if (id != null) unawaited(_observe(id, ticket));
  }

  void retryConnection() {
    if (state.turns.isNotEmpty) _subscribe();
    unawaited(refresh());
  }

  Future<void> _observe(int id, int ticket) async {
    final api = _api()!;
    bool current() => ref.mounted && ticket == _watch;
    var seq = 0;
    var failures = 0;
    while (current()) {
      try {
        await for (final frame in api.follow(id, seq)) {
          if (!current()) return;
          final data = frame.data;
          if (data['seq'] is int) seq = data['seq'];
          if (state.activity == '正在恢复') state = state.copyWith(activity: '');
          failures = 0;
          if (frame.event == 'message.snapshot') {
            state = state.copyWith(
              streamingText: data['text'],
              streamingCommentary: data['commentary'],
              streamingTools: (data['tools'] as List)
                  .cast<Map<String, dynamic>>()
                  .map(ToolTraceEntry.fromJson)
                  .toList(),
            );
          } else if (['message.completed', 'message.failed', 'message.cancelled'].contains(frame.event)) {
            _add(data['message'], replyToTurnId: id);
            _finish(id, error: data['error'] as String?);
            return;
          } else {
            _frame(frame);
          }
        }
      } catch (_) {
        /* Query the original turn before reconnecting. */
      }
      if (!current()) return;
      state = state.copyWith(activity: '正在恢复');
      try {
        final result = await api.turn(id);
        if (!current()) return;
        accept(result);
        if (!current()) return;
      } catch (_) {}
      if (++failures >= 3) {
        state = state.copyWith(streaming: false, activity: '等待恢复', error: '连接中断，回复可能仍在生成。请重新连接查看。');
        return;
      }
      await Future<void>.delayed(Duration(seconds: failures));
    }
  }

  Future<void> toggleQuoteFromFeed(FeedItem item) async {
    final current = ref.read(pendingQuoteProvider);
    if (current?.feedItemId == item.id) {
      ref.read(pendingQuoteProvider.notifier).clear();
      return;
    }
    ref.read(pendingQuoteProvider.notifier).set(
          PendingQuote(
            title: item.title,
            content: item.contentMd.isEmpty ? item.summary : item.contentMd,
            feedItemId: item.id,
          ),
        );
  }

  void _frame(SseFrame frame) {
    final data = frame.data;
    switch (frame.event) {
      case 'message.delta':
        state = state.copyWith(streamingText: state.streamingText + '${data['delta'] ?? ''}');
        break;
      case 'message.commentary':
        final text = '${data['text'] ?? ''}'.trim();
        if (text.isNotEmpty) state = state.copyWith(streamingCommentary: text);
        break;
      case 'tool.progress':
        final raw = data['tool'];
        if (raw is Map) {
          final updated = ToolTraceEntry.fromJson(Map<String, dynamic>.from(raw));
          final tools = [...state.streamingTools];
          final idx = tools.indexWhere(
            (t) => t.id == updated.id || (updated.callId != null && t.callId == updated.callId),
          );
          if (idx >= 0) {
            tools[idx] = updated;
          } else {
            tools.add(updated);
          }
          state = state.copyWith(streamingTools: tools);
        }
        break;
    }
  }

  Future<bool> sendMessage({
    required String text,
    Map<String, dynamic>? quoteRef,
    List<String> attachmentIds = const [],
    bool interrupt = false,
    String? requestId,
  }) async {
    final api = _api();
    if (api == null || state.accepting || state.command.isNotEmpty) return false;
    final trimmed = text.trim();
    if (attachmentIds.isEmpty && trimmed.isEmpty) return false;
    if (attachmentIds.isEmpty && trimmed.startsWith('/')) return executeCommand(trimmed);
    final gen = _generation;
    state = state.copyWith(accepting: true, clearError: true);
    try {
      if (api.turns) {
        // WS may acknowledge a request even when its HTTP response was lost.
        final known = _acceptedRequests[requestId];
        if (known != null) {
          final acknowledged = await api.turn(known);
          if (!_current(gen)) return false;
          accept(acknowledged);
          return true;
        }
        final replace = interrupt && state.turns.isNotEmpty;
        if (replace && state.turns.length > 1) throw TalariaApiException('请先取消排队的消息');
        if (replace && !api.atomicInterrupt) {
          throw TalariaApiException('请升级服务端以使用直接插嘴，或改为排队发送');
        }
        final replacedId = replace ? state.turns.first : null;
        final data = await api.startTurn({
          if (replace) 'interrupt_turn_id': replacedId,
          'text': trimmed,
          'attachment_ids': attachmentIds,
          'quote_ref': quoteRef,
          'client_request_id': requestId ?? DateTime.now().microsecondsSinceEpoch.toString(),
        });
        if (!_current(gen)) return false;
        if (replacedId != null && data['turn_id'] != replacedId && !_ended.contains(replacedId)) {
          try {
            final stopped = await api.turn(replacedId);
            if (!_current(gen)) return false;
            accept(stopped);
          } catch (_) {
            _finish(replacedId);
          }
        }
        accept(data);
      } else {
        if (state.streaming) return false;
        state = state.copyWith(streaming: true);
        try {
          await for (final frame in api.streamMessage(
            text: trimmed,
            quoteRef: quoteRef,
            attachmentIds: attachmentIds,
          )) {
            if (!_current(gen)) return false;
            _add(frame.data['message']);
            _frame(frame);
            if (frame.event == 'message.failed') state = state.copyWith(error: frame.data['error']);
          }
        } finally {
          if (_current(gen)) _subscribe();
        }
      }
      return true;
    } catch (e) {
      if (_current(gen)) state = state.copyWith(error: '发送未确认，请核对后重试：$e');
      return false;
    } finally {
      if (_current(gen)) state = state.copyWith(accepting: false);
    }
  }

  Future<bool> executeCommand(String command) async {
    final api = _api();
    if (api == null || state.command.isNotEmpty) return false;
    if (!api.turns && command.trim() != '/new') {
      state = state.copyWith(error: '当前服务端尚未支持安全指令，请升级后重试');
      return false;
    }
    if (command.trim().contains('\n')) {
      state = state.copyWith(error: '请分开发送指令');
      return false;
    }
    final gen = _generation;
    state = state.copyWith(command: command.split(' ').first, clearError: true);
    try {
      final result = await api.executeCommand(command).timeout(const Duration(seconds: 20));
      if (!_current(gen)) return false;
      _add(result['message']);
      await refresh();
      return true;
    } catch (e) {
      if (_current(gen)) state = state.copyWith(error: e is TimeoutException ? '指令超时，请先核对执行结果' : '$e');
      return false;
    } finally {
      if (_current(gen)) state = state.copyWith(command: '');
    }
  }

  Future<void> stop([int? turn]) async {
    final api = _api();
    if (api == null) return;
    final id = turn ?? state.turns.firstOrNull;
    final gen = _generation;
    try {
      if (id == null) {
        if (!api.turns) await api.stopMessage().timeout(const Duration(seconds: 10));
        if (_current(gen)) _subscribe();
      } else {
        if (state.turns.firstOrNull == id) state = state.copyWith(activity: '正在停止');
        await api.stopTurn(id);
        final status = await api.turn(id);
        if (_current(gen)) {
          accept(status);
          if (state.activity == '正在停止' && state.turns.firstOrNull == id) _subscribe();
        }
      }
    } catch (e) {
      if (_current(gen)) state = state.copyWith(error: '停止未确认：$e', activity: '');
    }
  }

  Future<AttachmentInfo> uploadAttachment(String filename, List<int> bytes) async {
    final api = _api();
    if (api == null) throw TalariaApiException('请先配置服务器');
    return api.uploadAttachment(filename: filename, bytes: bytes);
  }
}

final chatControllerProvider = NotifierProvider<ChatController, ChatState>(ChatController.new);

class FeedState {
  const FeedState({
    this.items = const [],
    this.unreadCount = 0,
    this.loading = false,
    this.error,
  });

  final List<FeedItem> items;
  final int unreadCount;
  final bool loading;
  final String? error;

  FeedState copyWith({
    List<FeedItem>? items,
    int? unreadCount,
    bool? loading,
    String? error,
    bool clearError = false,
  }) {
    return FeedState(
      items: items ?? this.items,
      unreadCount: unreadCount ?? this.unreadCount,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class FeedController extends Notifier<FeedState> {
  bool _initialized = false;

  @override
  FeedState build() => const FeedState();

  TalariaApi? _api() => ref.read(apiProvider);
  AppDatabase? _db() => ref.read(databaseProvider);

  Future<void> resetAndLoad() async {
    _initialized = false;
    state = const FeedState();
    await initialize();
  }

  Future<void> initialize() async {
    if (_initialized) return;
    if (!ref.read(configProvider).isConfigured) return;
    _initialized = true;
    if (state.items.isEmpty && ref.read(cacheEnabledProvider)) {
      final db = _db();
      if (db != null) {
        try {
          final cached = await db.readCachedFeed();
          final unread = await db.readCachedUnreadCount();
          if (cached.isNotEmpty) state = state.copyWith(items: cached, unreadCount: unread);
        } catch (_) {}
      }
    }
    await refresh();
  }

  Future<void> refresh() async {
    final api = _api();
    if (api == null) return;
    state = state.copyWith(loading: state.items.isEmpty);
    try {
      final result = await api.getFeed();
      state = state.copyWith(
        items: result.items,
        unreadCount: result.unreadCount,
        loading: false,
        clearError: true,
      );
      unawaited(_cache(result));
    } catch (e) {
      state = state.copyWith(loading: false, error: '$e');
    }
  }

  Future<void> _cache(FeedPage result) async {
    if (!ref.read(cacheEnabledProvider)) return;
    final db = _db();
    if (db == null) return;
    try {
      await db.cacheFeed(result.items, unreadCount: result.unreadCount);
    } catch (_) {}
  }

  void _replace(FeedItem item) {
    final items = state.items
        .map((f) => f.id == item.id ? item : f)
        .where((f) => !f.isArchived)
        .toList();
    final unread = items.where((f) => !f.isRead).length;
    state = state.copyWith(items: items, unreadCount: unread);
  }

  Future<void> markRead(FeedItem item) async {
    final api = _api();
    if (api == null) return;
    try {
      final updated = await api.markFeedRead(item.id);
      _replace(updated);
    } catch (e) {
      state = state.copyWith(error: '$e');
    }
  }

  Future<void> toggleStar(FeedItem item) async {
    final api = _api();
    if (api == null) return;
    try {
      final updated = await api.patchFeed(item.id, {'is_starred': !item.isStarred});
      _replace(updated);
    } catch (e) {
      state = state.copyWith(error: '$e');
    }
  }

  Future<void> archive(FeedItem item) async {
    final api = _api();
    if (api == null) return;
    try {
      await api.patchFeed(item.id, {'is_archived': true, 'is_read': true});
      _replace(item.copyWith(isArchived: true, isRead: true));
    } catch (e) {
      state = state.copyWith(error: '$e');
    }
  }
}

final feedControllerProvider = NotifierProvider<FeedController, FeedState>(FeedController.new);
