import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api_client.dart';
import 'config.dart';
import 'db/app_database.dart';
import 'models.dart';

final apiProvider = Provider<TalariaApi?>((ref) {
  final config = ref.watch(configProvider);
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
    this.online = false,
    this.streamingText = '',
    this.streamingCommentary = '',
    this.streamingTools = const [],
    this.error,
  });

  final List<Message> messages;
  final bool loading;
  final bool streaming;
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

  TalariaApi? _api() => ref.read(apiProvider);
  AppDatabase? _db() => ref.read(databaseProvider);

  Future<void> resetAndLoad() async {
    _initialized = false;
    state = const ChatState();
    await initialize();
  }

  void setOnline(bool value) {
    if (state.online != value) state = state.copyWith(online: value);
  }

  void clearError() => state = state.copyWith(clearError: true);

  Future<void> initialize() async {
    if (_initialized) return;
    if (!ref.read(configProvider).isConfigured) return;
    _initialized = true;
    if (state.messages.isEmpty && ref.read(cacheEnabledProvider)) {
      final db = _db();
      if (db != null) {
        try {
          final cached = await db.readCachedMessages();
          if (cached.isNotEmpty) state = state.copyWith(messages: _sorted(cached));
        } catch (_) {}
      }
    }
    await refresh();
  }

  Future<void> refresh() async {
    final api = _api();
    if (api == null) return;
    state = state.copyWith(loading: state.messages.isEmpty);
    try {
      final messages = await api.getMessages();
      state = state.copyWith(messages: _sorted(messages), loading: false, clearError: true);
      unawaited(_cacheMessages(messages));
    } on TalariaApiException catch (e) {
      var messages = state.messages;
      final db = _db();
      if (messages.isEmpty && db != null) {
        try {
          messages = await db.readCachedMessages();
        } catch (_) {}
      }
      state = state.copyWith(messages: messages, loading: false, error: e.message);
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

  List<Message> _sorted(List<Message> input) {
    final copy = [...input]..sort((a, b) => a.id.compareTo(b.id));
    return copy;
  }

  void addIncomingMessage(Message message) {
    if (message.id <= 0) return;
    if (state.messages.any((m) => m.id == message.id)) return;
    final next = [...state.messages, message]..sort((a, b) => a.id.compareTo(b.id));
    state = state.copyWith(messages: next);
  }

  void applyRealtimeEvent(Map<String, dynamic> envelope) {
    final type = '${envelope['type'] ?? ''}';
    final payload = envelope['payload'];
    if (payload is Map) {
      final raw = payload['message'];
      if ((type == 'chat.message' || type == 'chat.proactive' || type == 'chat.divider' || type == 'chat.error' || type == 'chat.stopped' || type == 'chat.cancelled') && raw is Map) {
        addIncomingMessage(Message.fromJson(Map<String, dynamic>.from(raw)));
      }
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

  Future<void> sendMessage({
    required String text,
    Map<String, dynamic>? quoteRef,
    List<String> attachmentIds = const [],
  }) async {
    if (state.streaming) return;
    final api = _api();
    if (api == null) {
      state = state.copyWith(error: '请先在设置中配置服务器地址与 Token');
      return;
    }
    final trimmed = text.trim();
    if (trimmed.isEmpty && attachmentIds.isEmpty) return;

    if (trimmed.startsWith('/') && attachmentIds.isEmpty) {
      await executeCommand(trimmed);
      return;
    }

    final tempId = -DateTime.now().microsecondsSinceEpoch;
    final tempUser = Message(
      id: tempId,
      segmentId: 0,
      role: 'user',
      contentMd: trimmed,
      quoteRef: quoteRef,
      sourceType: 'user',
      createdAt: DateTime.now().toUtc().toIso8601String(),
    );
    state = state.copyWith(
      messages: [...state.messages, tempUser],
      streaming: true,
      streamingText: '',
      streamingCommentary: '',
      streamingTools: const [],
      clearError: true,
    );

    try {
      await for (final frame in api.streamMessage(
        text: trimmed,
        quoteRef: quoteRef,
        attachmentIds: attachmentIds,
      )) {
        final data = frame.data;
        final type = frame.event;
        switch (type) {
          case 'message.user':
            final raw = data['message'];
            if (raw is Map) {
              final real = Message.fromJson(Map<String, dynamic>.from(raw));
              state = state.copyWith(
                messages: _sorted([
                  ...state.messages.where((m) => m.id != tempId && m.id != real.id),
                  real,
                ]),
              );
            }
            break;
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
          case 'message.completed':
          case 'message.failed':
          case 'message.cancelled':
            final raw = data['message'];
            if (raw is Map) {
              addIncomingMessage(Message.fromJson(Map<String, dynamic>.from(raw)));
            }
            if (type == 'message.failed') {
              state = state.copyWith(error: '${data['error'] ?? 'Hermes 调用失败'}');
            }
            state = state.copyWith(
              streaming: false,
              streamingText: '',
              streamingCommentary: '',
              streamingTools: const [],
            );
            break;
        }
      }
      if (state.streaming) {
        state = state.copyWith(
          streaming: false,
          streamingText: '',
          streamingCommentary: '',
          streamingTools: const [],
        );
        await refresh();
      }
    } on TalariaApiException catch (e) {
      state = state.copyWith(
        streaming: false,
        streamingText: '',
        streamingCommentary: '',
        streamingTools: const [],
        error: e.message,
      );
    } catch (e) {
      state = state.copyWith(
        streaming: false,
        streamingText: '',
        streamingCommentary: '',
        streamingTools: const [],
        error: '发送失败：$e',
      );
    }
  }

  Future<void> executeCommand(String command) async {
    final api = _api();
    if (api == null) {
      state = state.copyWith(error: '请先在设置中配置服务器地址与 Token');
      return;
    }
    final trimmed = command.trim();
    if (!trimmed.startsWith('/') || trimmed.length <= 1) return;
    state = state.copyWith(clearError: true);
    try {
      await api.executeCommand(trimmed);
      await refresh();
    } on TalariaApiException catch (e) {
      state = state.copyWith(error: e.message);
    }
  }

  Future<void> stop() async {
    final api = _api();
    if (api == null) return;
    try {
      final stopped = await api.stopMessage();
      if (!stopped) state = state.copyWith(streaming: false);
    } on TalariaApiException catch (e) {
      state = state.copyWith(error: e.message);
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
    } on TalariaApiException catch (e) {
      state = state.copyWith(loading: false, error: e.message);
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
    } on TalariaApiException catch (e) {
      state = state.copyWith(error: e.message);
    }
  }

  Future<void> toggleStar(FeedItem item) async {
    final api = _api();
    if (api == null) return;
    try {
      final updated = await api.patchFeed(item.id, {'is_starred': !item.isStarred});
      _replace(updated);
    } on TalariaApiException catch (e) {
      state = state.copyWith(error: e.message);
    }
  }

  Future<void> archive(FeedItem item) async {
    final api = _api();
    if (api == null) return;
    try {
      await api.patchFeed(item.id, {'is_archived': true, 'is_read': true});
      _replace(item.copyWith(isArchived: true, isRead: true));
    } on TalariaApiException catch (e) {
      state = state.copyWith(error: e.message);
    }
  }
}

final feedControllerProvider = NotifierProvider<FeedController, FeedState>(FeedController.new);
