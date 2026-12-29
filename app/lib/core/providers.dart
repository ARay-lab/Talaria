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

class ServerHealthNotifier extends Notifier<ServerHealthStatus> {
  @override
  ServerHealthStatus build() => const ServerHealthStatus();

  void syncFromProfile(ProfileInfo? profile) {
    if (profile == null) return;
    state = ServerHealthStatus.fromProfile(profile);
  }

  void applyEvent(Map<String, dynamic> payload) {
    state = ServerHealthStatus.fromJson(payload);
  }

  void reset() => state = const ServerHealthStatus();
}

final serverHealthProvider =
    NotifierProvider<ServerHealthNotifier, ServerHealthStatus>(ServerHealthNotifier.new);

final profileProvider = FutureProvider<ProfileInfo?>((ref) async {
  final api = ref.watch(apiProvider);
  if (api == null) return null;
  try {
    final profile = await api.getProfile();
    ref.read(serverHealthProvider.notifier).syncFromProfile(profile);
    return profile;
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
    this.chatGeneration,
  });

  final String title;
  final String content;
  final int? feedItemId;
  final int? messageId;
  final int? chatGeneration;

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

class FocusMessageRequest {
  const FocusMessageRequest({required this.messageId, required this.nonce});

  final int messageId;
  final int nonce;
}

class FocusMessageNotifier extends Notifier<FocusMessageRequest?> {
  int _nonce = 0;

  @override
  FocusMessageRequest? build() => null;

  void focus(int messageId) {
    if (messageId <= 0) return;
    state = FocusMessageRequest(messageId: messageId, nonce: ++_nonce);
  }

  void clear() => state = null;
}

final focusMessageProvider =
    NotifierProvider<FocusMessageNotifier, FocusMessageRequest?>(FocusMessageNotifier.new);

class ActiveTextSelectionNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void setActive(bool value) {
    if (state != value) state = value;
  }
}

final activeTextSelectionProvider =
    NotifierProvider<ActiveTextSelectionNotifier, bool>(ActiveTextSelectionNotifier.new);

enum FeedFilter { all, unread, liked }

class FeedFilterNotifier extends Notifier<FeedFilter> {
  @override
  FeedFilter build() => FeedFilter.all;

  void set(FeedFilter filter) => state = filter;
  void reset() => state = FeedFilter.all;
}

final feedFilterProvider = NotifierProvider<FeedFilterNotifier, FeedFilter>(FeedFilterNotifier.new);

class ChatState {
  const ChatState({
    this.generation = 0,
    this.messages = const [],
    this.queuedMessages = const {},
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

  final int generation;
  final List<Message> messages;
  final Map<int, Message> queuedMessages;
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

  List<int> get queuedTurnIds => turns.length > 1 ? turns.sublist(1) : const [];

  ChatState copyWith({
    int? generation,
    List<Message>? messages,
    Map<int, Message>? queuedMessages,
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
      generation: generation ?? this.generation,
      messages: messages ?? this.messages,
      queuedMessages: queuedMessages ?? this.queuedMessages,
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
  final _cancelledQueued = <int>{};
  final _acceptedRequests = <String, int>{};
  Future<void>? _refresh;
  bool _current(int gen) => ref.mounted && gen == _generation;

  TalariaApi? _api() => ref.read(apiProvider);
  AppDatabase? _db() => ref.read(databaseProvider);
  String _serverKey() => _api()?.config.baseUrl ?? ref.read(configProvider).baseUrl;

  Future<void> resetAndLoad() async {
    _initialized = false;
    _generation++;
    _watch++;
    _refresh = null;
    _ended.clear();
    _cancelledQueued.clear();
    _acceptedRequests.clear();
    ref.read(activeTextSelectionProvider.notifier).setActive(false);
    ref.read(focusMessageProvider.notifier).clear();
    ref.read(pendingQuoteProvider.notifier).clear();
    ref.read(draftProvider.notifier).clear();
    state = ChatState(generation: _generation);
    await initialize();
  }

  void setOnline(bool value) {
    if (value && !state.online && state.activity == '等待恢复') _subscribe();
    if (state.online != value) state = state.copyWith(online: value);
  }

  void clearError() => state = state.copyWith(clearError: true);

  List<Message> _filterHiddenMessages(List<Message> input, Set<int> hiddenTurnIds) {
    final hidden = <int>{...hiddenTurnIds};
    for (final m in input) {
      if (m.sourceType == 'cancelled_queued' && m.replyToTurnId != null) {
        hidden.add(m.replyToTurnId!);
      }
    }
    return input.where((m) {
      if (m.sourceType == 'cancelled_queued') return false;
      if (hidden.contains(m.id)) return false;
      if (m.replyToTurnId != null && hidden.contains(m.replyToTurnId)) return false;
      return true;
    }).toList();
  }

  Future<void> initialize() async {
    if (_initialized) return;
    if (!ref.read(configProvider).isConfigured) return;
    _initialized = true;
    final gen = _generation;
    final serverKey = _serverKey();
    if (state.messages.isEmpty && ref.read(cacheEnabledProvider)) {
      final db = _db();
      if (db != null) {
        try {
          final cachedCancelled = await db.readCancelledQueuedTurns(serverKey);
          final cached = await db.readCachedMessages(serverKey: serverKey);
          if (_current(gen)) {
            _cancelledQueued.addAll(cachedCancelled);
            final visible = _filterHiddenMessages(cached, _cancelledQueued);
            if (visible.isNotEmpty && state.messages.isEmpty) {
              state = state.copyWith(messages: _sorted(visible));
            }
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
    final serverKey = api.config.baseUrl;
    final turnsBeforeLoad = state.turns.toSet();
    state = state.copyWith(loading: state.messages.isEmpty);
    try {
      final messages = await api.getMessages();
      if (!_current(gen)) return;

      for (final id in api.cancelledQueuedTurns) {
        _cancelledQueued.add(id);
      }
      for (final m in messages) {
        if (m.sourceType == 'cancelled_queued' && m.replyToTurnId != null) {
          _cancelledQueued.add(m.replyToTurnId!);
        }
      }

      final hiddenMessageIds = <int>{
        ..._cancelledQueued,
        for (final m in messages)
          if (m.sourceType == 'cancelled_queued' ||
              _cancelledQueued.contains(m.id) ||
              (m.replyToTurnId != null && _cancelledQueued.contains(m.replyToTurnId)))
            m.id,
      };

      final pendingIds = [
        for (final t in api.pending)
          if (t['turn_id'] is int && !_ended.contains(t['turn_id'])) t['turn_id'] as int,
      ]..sort();
      final pendingSet = pendingIds.toSet();
      final previousActive = state.turns.firstOrNull;
      // Only reconcile turns that were already tracked before this HTTP snapshot started.
      // Turns accepted while the refresh was in flight must be preserved.
      final staleTurns = state.turns
          .where((t) => turnsBeforeLoad.contains(t) && !pendingSet.contains(t))
          .toList();
      for (final stale in staleTurns) {
        _ended.add(stale);
      }
      final staleSet = staleTurns.toSet();
      final reconciledTurns = state.turns.where((t) => !staleSet.contains(t)).toList();
      final liveTurns = {...reconciledTurns, ...pendingIds}.toList()..sort();
      final liveQueuedIds = liveTurns.length > 1 ? liveTurns.skip(1).toSet() : const <int>{};

      final visibleExisting = _filterHiddenMessages(state.messages, _cancelledQueued);
      final visibleFetched = _filterHiddenMessages(messages, _cancelledQueued);
      final merged = {
        for (final m in [...visibleExisting, ...visibleFetched]) m.id: m,
      };
      final nextQueued = <int, Message>{};
      for (final qid in liveQueuedIds) {
        final msg = merged.remove(qid) ?? state.queuedMessages[qid];
        if (msg != null) nextQueued[qid] = msg;
      }

      final visibleMessages = _sorted(merged.values.toList());
      state = state.copyWith(
        messages: visibleMessages,
        queuedMessages: nextQueued,
        turns: reconciledTurns,
        streaming: reconciledTurns.isNotEmpty && state.streaming,
        loading: false,
        cards: {...state.cards, ...api.submitted},
        supportsTurns: api.turns,
        clearError: true,
      );
      for (final turn in api.pending) {
        accept(turn);
      }
      if (previousActive != null && previousActive != state.turns.firstOrNull) {
        _subscribe();
      }
      final cacheable = visibleFetched.where((m) => !liveQueuedIds.contains(m.id)).toList();
      final cancelledSnapshot = Set<int>.of(_cancelledQueued);
      unawaited(
        _cacheMessages(
          gen,
          serverKey,
          cacheable,
          pruneIds: hiddenMessageIds,
          cancelledSnapshot: cancelledSnapshot,
        ),
      );
    } catch (e) {
      if (_current(gen)) state = state.copyWith(loading: false, error: '加载消息失败：$e');
    }
  }

  Future<void> _cacheMessages(
    int gen,
    String serverKey,
    List<Message> messages, {
    Set<int> pruneIds = const {},
    required Set<int> cancelledSnapshot,
  }) async {
    if (!ref.read(cacheEnabledProvider)) return;
    final db = _db();
    if (db == null) return;
    try {
      await db.cacheCancelledQueuedTurns(serverKey, cancelledSnapshot);
      if (!_current(gen)) return;
      await db.cacheMessages(messages, serverKey: serverKey);
      if (!_current(gen)) return;
      if (pruneIds.isNotEmpty) {
        await db.deleteCachedMessages(pruneIds, serverKey: serverKey);
      }
    } catch (_) {}
  }

  Future<void> _persistCancelledQueued(
    int gen,
    String serverKey,
    int turnId, {
    int? resultId,
    required Set<int> cancelledSnapshot,
  }) async {
    if (!ref.read(cacheEnabledProvider)) return;
    final db = _db();
    if (db == null) return;
    try {
      await db.cacheCancelledQueuedTurns(serverKey, cancelledSnapshot);
      if (!_current(gen)) return;
      await db.deleteCachedMessages(
        [turnId, if (resultId != null) resultId],
        serverKey: serverKey,
      );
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
    if (turnId != null) {
      accept(data);
    } else {
      _add(data['message']);
    }
  }

  Message? _parseMessage(dynamic raw, {int? replyToTurnId}) {
    if (raw is! Map) return null;
    final map = raw.cast<String, dynamic>();
    final msgId = map['id'];
    final attachReply = replyToTurnId != null &&
        map['reply_to_turn_id'] == null &&
        map['role'] != 'user' &&
        msgId is int &&
        msgId != replyToTurnId;
    return Message.fromJson(
      attachReply ? {...map, 'reply_to_turn_id': replyToTurnId} : map,
    );
  }

  void _storeQueuedMessage(int turnId, Message msg) {
    if (msg.id <= 0) return;
    final nextQueued = {...state.queuedMessages, turnId: msg};
    final filtered = state.messages.any((m) => m.id == msg.id)
        ? state.messages.where((m) => m.id != msg.id).toList()
        : state.messages;
    state = state.copyWith(messages: filtered, queuedMessages: nextQueued);
  }

  void _applyCancelledQueued(int turnId, {int? resultId}) {
    _cancelledQueued.add(turnId);
    final filtered = state.messages.where((m) {
      if (m.id == turnId) return false;
      if (resultId != null && m.id == resultId) return false;
      if (m.replyToTurnId == turnId) return false;
      if (m.sourceType == 'cancelled_queued' && m.replyToTurnId == turnId) return false;
      return true;
    }).toList();
    final nextQueued = Map<int, Message>.of(state.queuedMessages)..remove(turnId);
    if (filtered.length != state.messages.length ||
        nextQueued.length != state.queuedMessages.length) {
      state = state.copyWith(messages: filtered, queuedMessages: nextQueued);
    }
    final gen = _generation;
    final serverKey = _serverKey();
    final snapshot = Set<int>.of(_cancelledQueued);
    unawaited(
      _persistCancelledQueued(
        gen,
        serverKey,
        turnId,
        resultId: resultId,
        cancelledSnapshot: snapshot,
      ),
    );
  }

  void accept(Map<String, dynamic> data) {
    final id = data['turn_id'];
    final turnId = id is int ? id : null;
    final card = data['card_id'];
    if (card is String) state = state.copyWith(cards: {...state.cards, card});
    final status = data['status'];
    final isTerminal = ['failed', 'cancelled', 'completed'].contains(status);

    if (turnId == null) {
      _add(data['message']);
      _add(data['result']);
      return;
    }

    final requestId = data['request_id'];
    if (requestId is String) _acceptedRequests[requestId] = turnId;

    final wasQueued = (state.turns.length > 1 &&
            state.turns.first != turnId &&
            state.turns.contains(turnId)) ||
        state.queuedMessages.containsKey(turnId);
    final incomingMessage = _parseMessage(data['message'], replyToTurnId: turnId);
    final incomingResult = _parseMessage(data['result'], replyToTurnId: turnId);
    final explicitQueuedCancel = data['cancelled_queued'] == true ||
        incomingMessage?.sourceType == 'cancelled_queued' ||
        incomingResult?.sourceType == 'cancelled_queued';
    final resultId = incomingResult?.id ??
        (incomingMessage != null && !incomingMessage.isUser ? incomingMessage.id : null);

    if (_ended.contains(turnId)) {
      if (explicitQueuedCancel) {
        _applyCancelledQueued(turnId, resultId: resultId);
      } else if (!_cancelledQueued.contains(turnId)) {
        if (incomingMessage != null && !incomingMessage.isUser) {
          addIncomingMessage(incomingMessage);
        }
        if (incomingResult != null) {
          addIncomingMessage(incomingResult);
        }
      }
      return;
    }

    if (isTerminal) {
      final cancelledWhileQueued = status == 'cancelled' && (wasQueued || explicitQueuedCancel);
      if (cancelledWhileQueued) {
        _applyCancelledQueued(turnId, resultId: resultId);
      } else {
        if (incomingMessage != null) addIncomingMessage(incomingMessage);
        if (incomingResult != null) addIncomingMessage(incomingResult);
      }
      _finish(turnId, error: data['error'] as String?);
      return;
    }

    final alreadyTracked = state.turns.contains(turnId);
    final turns = alreadyTracked ? state.turns : ([...state.turns, turnId]..sort());
    final isQueued = turns.isNotEmpty && turns.first != turnId;

    if (incomingMessage != null) {
      if (isQueued && incomingMessage.isUser && incomingMessage.id == turnId) {
        _storeQueuedMessage(turnId, incomingMessage);
      } else {
        addIncomingMessage(incomingMessage);
      }
    }
    if (incomingResult != null) addIncomingMessage(incomingResult);

    if (alreadyTracked) {
      if (state.activity == '等待恢复' && turnId == state.turns.first) _subscribe();
      return;
    }

    final start = turns.first == turnId;
    state = state.copyWith(turns: turns, streaming: true);
    if (start) _subscribe();
  }

  void _finish(int id, {String? error}) {
    _ended.add(id);
    final wasFirst = state.turns.firstOrNull == id;
    final turns = state.turns.where((t) => t != id).toList();
    final nextQueued = Map<int, Message>.of(state.queuedMessages)..remove(id);
    var nextMessages = state.messages;
    if (wasFirst && turns.isNotEmpty) {
      final promoted = nextQueued.remove(turns.first);
      if (promoted != null && promoted.id > 0 && !nextMessages.any((m) => m.id == promoted.id)) {
        nextMessages = _sorted([...nextMessages, promoted]);
      }
    }
    state = state.copyWith(
      turns: turns,
      queuedMessages: nextQueued,
      messages: nextMessages,
      error: error,
    );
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
            accept({
              ...data,
              'turn_id': id,
              'status': frame.event.substring('message.'.length),
            });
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
            chatGeneration: state.generation,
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
        if (!_current(gen)) return;
        if (!_ended.contains(id)) {
          final status = await api.turn(id);
          if (_current(gen)) {
            accept(status);
            if (state.activity == '正在停止' && state.turns.firstOrNull == id) _subscribe();
          }
        } else if (state.activity == '正在停止') {
          state = state.copyWith(activity: '');
        }
      }
    } catch (e) {
      if (_current(gen)) state = state.copyWith(error: '停止未确认：$e', activity: '');
    }
  }

  Future<AttachmentInfo> uploadAttachment(
    String filename,
    List<int> bytes, {
    String? mimeType,
  }) async {
    final api = _api();
    if (api == null) throw TalariaApiException('请先配置服务器');
    return api.uploadAttachment(filename: filename, bytes: bytes, mimeType: mimeType);
  }
}

final chatControllerProvider = NotifierProvider<ChatController, ChatState>(ChatController.new);

final serverConnectionStatusProvider = Provider<ServerConnectionStatus>((ref) {
  final wsOnline = ref.watch(chatControllerProvider.select((state) => state.online));
  final health = ref.watch(serverHealthProvider);
  if (!wsOnline) return ServerConnectionStatus.offline;
  return health.hermesReachable
      ? ServerConnectionStatus.online
      : ServerConnectionStatus.degraded;
});

String _connectionCacheKey(String baseUrl, String token) {
  final normalizedUrl = baseUrl.trim();
  if (normalizedUrl.isEmpty) return '';
  var hash = 0x811c9dc5;
  for (final code in token.codeUnits) {
    hash ^= code;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return '$normalizedUrl#${hash.toRadixString(16).padLeft(8, '0')}';
}

class FeedState {
  const FeedState({
    this.generation = 0,
    this.items = const [],
    this.unreadCount = 0,
    this.loading = false,
    this.error,
  });

  final int generation;
  final List<FeedItem> items;
  final int unreadCount;
  final bool loading;
  final String? error;

  FeedState copyWith({
    int? generation,
    List<FeedItem>? items,
    int? unreadCount,
    bool? loading,
    String? error,
    bool clearError = false,
  }) {
    return FeedState(
      generation: generation ?? this.generation,
      items: items ?? this.items,
      unreadCount: unreadCount ?? this.unreadCount,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class FeedController extends Notifier<FeedState> {
  static int _sessionCounter = 0;

  bool _initialized = false;
  int _generation = 0;
  int _mutationStartSeq = 0;
  int _mutationDoneSeq = 0;
  int _refreshSeq = 0;
  int _cacheSeq = 0;
  int _lastSafeRefreshStartSeq = 0;
  int _totalInFlightMutations = 0;
  int _queuedFeedbackOps = 0;
  bool _refreshNeededAfterMutations = false;
  String _feedbackClientId = _nextFeedbackClientId();
  int _feedbackClientSeq = 0;
  Future<void> _pendingCache = Future<void>.value();
  Future<void>? _activeRefresh;
  final Map<(int, String), int> _committedFieldSeq = {};
  final Map<int, int> _inFlightByItem = {};
  final Set<int> _hadOverlapByItem = {};
  final Set<int> _pendingDislikeIds = {};
  final Map<int, Future<void>> _feedbackQueueByItem = {};
  // A conflict invalidates only taps already queued for this item.
  final Map<int, int> _feedbackEpochByItem = {};

  static String _nextFeedbackClientId() =>
      'feed-${DateTime.now().microsecondsSinceEpoch}-${++_sessionCounter}';

  @override
  FeedState build() => const FeedState();

  bool _current(int gen) => ref.mounted && gen == _generation;
  TalariaApi? _api() => ref.read(apiProvider);
  AppDatabase? _db() => ref.read(databaseProvider);
  String _serverKey() {
    final api = _api();
    if (api != null) return _connectionCacheKey(api.config.baseUrl, api.config.token);
    final cfg = ref.read(configProvider);
    return _connectionCacheKey(cfg.baseUrl, cfg.token);
  }

  /// Waits for any queued Drift cache writes to finish (for deterministic tests).
  Future<void> waitForPendingCache() => _pendingCache;

  /// Waits for queued feedback mutations, active follow-up refreshes, and Drift writes to settle.
  Future<void> waitForIdle() async {
    while (true) {
      if (_feedbackQueueByItem.isNotEmpty) {
        final pendingFeedback = List<Future<void>>.of(_feedbackQueueByItem.values);
        await Future.wait(pendingFeedback);
        continue;
      }
      final refreshFuture = _activeRefresh;
      if (refreshFuture != null) {
        await refreshFuture;
        continue;
      }
      final cacheFuture = _pendingCache;
      await cacheFuture;
      if (_feedbackQueueByItem.isEmpty &&
          _activeRefresh == null &&
          identical(_pendingCache, cacheFuture)) {
        break;
      }
    }
  }

  void clearError() => state = state.copyWith(clearError: true);

  Future<void> resetAndLoad() async {
    _initialized = false;
    _generation++;
    _mutationStartSeq = 0;
    _mutationDoneSeq = 0;
    _refreshSeq = 0;
    _lastSafeRefreshStartSeq = 0;
    _totalInFlightMutations = 0;
    _queuedFeedbackOps = 0;
    _refreshNeededAfterMutations = false;
    _feedbackClientId = _nextFeedbackClientId();
    _feedbackClientSeq = 0;
    _activeRefresh = null;
    _committedFieldSeq.clear();
    _inFlightByItem.clear();
    _hadOverlapByItem.clear();
    _pendingDislikeIds.clear();
    _feedbackQueueByItem.clear();
    _feedbackEpochByItem.clear();
    ref.read(pendingQuoteProvider.notifier).clear();
    ref.read(draftProvider.notifier).clear();
    state = FeedState(generation: _generation);
    await initialize();
  }

  Future<void> initialize() async {
    if (_initialized) return;
    if (!ref.read(configProvider).isConfigured) return;
    _initialized = true;
    final gen = _generation;
    final serverKey = _serverKey();
    final startMutation = _mutationStartSeq;
    if (state.items.isEmpty && ref.read(cacheEnabledProvider)) {
      final db = _db();
      if (db != null) {
        try {
          final snapshot = await db.readCachedFeedSnapshot(serverKey: serverKey);
          if (_current(gen) &&
              _mutationStartSeq == startMutation &&
              state.items.isEmpty &&
              snapshot.items.isNotEmpty) {
            state = state.copyWith(
              items: snapshot.items,
              unreadCount: snapshot.unreadCount,
            );
          }
        } catch (_) {}
      }
    }
    if (_current(gen)) await refresh();
  }

  Future<void> refresh({bool preserveError = false}) {
    final future = _runRefresh(preserveError: preserveError);
    _activeRefresh = future;
    future.whenComplete(() {
      if (identical(_activeRefresh, future)) {
        _activeRefresh = null;
      }
    });
    return future;
  }

  Future<void> _runRefresh({required bool preserveError}) async {
    final api = _api();
    if (api == null) return;
    final gen = _generation;
    final serverKey = _connectionCacheKey(api.config.baseUrl, api.config.token);
    final reqSeq = ++_refreshSeq;
    final startStartSeq = _mutationStartSeq;
    final startDoneSeq = _mutationDoneSeq;
    final inFlightAtStart = _totalInFlightMutations;
    state = state.copyWith(loading: state.items.isEmpty);
    try {
      final result = await api.getFeed();
      if (!_current(gen) || reqSeq < _refreshSeq) return;
      if (_mutationDoneSeq != startDoneSeq || _mutationStartSeq != startStartSeq) {
        // A write started or completed while this GET was in flight; discard stale snapshot
        // and schedule a post-commit refresh that preserves any user-facing write error.
        if (_totalInFlightMutations > 0) {
          _refreshNeededAfterMutations = true;
        } else {
          unawaited(refresh(preserveError: true));
        }
        return;
      }
      if (inFlightAtStart == 0 && _totalInFlightMutations == 0) {
        _lastSafeRefreshStartSeq = startStartSeq;
      } else {
        // GET overlapped with an in-flight write: reconcile once all writes finish so
        // remote updates from other clients cannot be overwritten by a late write reply.
        _refreshNeededAfterMutations = true;
      }
      final visible = result.items.where((f) => !f.isArchived && !f.isDisliked).toList();
      final unread = result.unreadCount;
      state = state.copyWith(
        items: visible,
        unreadCount: unread,
        loading: false,
        clearError: !preserveError,
      );
      _scheduleCache(FeedPage(items: visible, unreadCount: unread), gen, serverKey);
    } catch (e) {
      if (_current(gen) && reqSeq == _refreshSeq) {
        state = state.copyWith(
          loading: false,
          error: preserveError && state.error != null ? state.error : '$e',
        );
      }
    }
  }

  void _scheduleCache(FeedPage result, int gen, String serverKey) {
    final ticket = ++_cacheSeq;
    _pendingCache = _pendingCache.then((_) => _cache(result, gen, serverKey, ticket));
  }

  Future<void> _cache(FeedPage result, int gen, String serverKey, int ticket) async {
    if (!_current(gen) || ticket != _cacheSeq) return;
    if (!ref.read(cacheEnabledProvider)) return;
    final db = _db();
    if (db == null) return;
    try {
      await db.cacheFeed(
        result.items,
        unreadCount: result.unreadCount,
        serverKey: serverKey,
      );
    } catch (_) {}
  }

  int _beginItemMutation(int itemId) {
    final opSeq = ++_mutationStartSeq;
    _totalInFlightMutations++;
    final nextCount = (_inFlightByItem[itemId] ?? 0) + 1;
    _inFlightByItem[itemId] = nextCount;
    if (nextCount > 1) {
      _hadOverlapByItem.add(itemId);
    }
    return opSeq;
  }

  void _endItemMutation(int itemId, int gen) {
    if (!_current(gen)) return;
    _mutationDoneSeq++;
    if (_totalInFlightMutations > 0) {
      _totalInFlightMutations--;
    }
    final remaining = (_inFlightByItem[itemId] ?? 1) - 1;
    if (remaining <= 0) {
      _inFlightByItem.remove(itemId);
      if (_hadOverlapByItem.remove(itemId)) {
        _refreshNeededAfterMutations = true;
      }
    } else {
      _inFlightByItem[itemId] = remaining;
    }
    if (_totalInFlightMutations == 0 &&
        _queuedFeedbackOps == 0 &&
        _refreshNeededAfterMutations) {
      _refreshNeededAfterMutations = false;
      unawaited(refresh(preserveError: true));
    }
  }

  bool _isStaleServerTimestamp(String incomingUpdatedAt, String currentUpdatedAt) {
    if (incomingUpdatedAt.isEmpty || currentUpdatedAt.isEmpty) return false;
    return incomingUpdatedAt.compareTo(currentUpdatedAt) < 0;
  }

  bool _isStrictlyNewerServerTimestamp(String incomingUpdatedAt, String currentUpdatedAt) {
    if (incomingUpdatedAt.isEmpty || currentUpdatedAt.isEmpty) return false;
    return incomingUpdatedAt.compareTo(currentUpdatedAt) > 0;
  }

  void _applyFieldMutation(
    FeedItem updated, {
    required int opSeq,
    required Set<String> ownedFields,
    required int gen,
    required String serverKey,
    bool preserveExistingError = false,
  }) {
    if (!_current(gen)) return;
    if (opSeq <= _lastSafeRefreshStartSeq) {
      // A clean authoritative GET started after this mutation already synced newer state.
      return;
    }
    var changed = false;
    final nextItems = <FeedItem>[];
    for (final current in state.items) {
      if (current.id != updated.id) {
        nextItems.add(current);
        continue;
      }
      if (_isStaleServerTimestamp(updated.updatedAt, current.updatedAt) &&
          updated.feedbackRev <= current.feedbackRev) {
        // Memory already holds a strictly newer server version (e.g. updated by another client).
        nextItems.add(current);
        continue;
      }
      var merged = current;
      final strictlyNewerTimestamp =
          _isStrictlyNewerServerTimestamp(updated.updatedAt, current.updatedAt);
      final strictlyNewerFeedbackRev = updated.feedbackRev > current.feedbackRev;
      if ((strictlyNewerTimestamp && updated.feedbackRev >= current.feedbackRev) ||
          (strictlyNewerFeedbackRev &&
              !_isStaleServerTimestamp(updated.updatedAt, current.updatedAt))) {
        // Incoming response is a strictly newer authoritative full-row server snapshot,
        // so absorb all confirmed server fields atomically (e.g., an earlier read already
        // committed before this like).
        merged = merged.copyWith(
          isRead: updated.isRead,
          isStarred: updated.isStarred,
          isArchived: updated.isArchived,
          feedback: updated.feedback,
          clearFeedback: updated.feedback == null,
          feedbackRev: updated.feedbackRev,
          updatedAt: updated.updatedAt.isNotEmpty ? updated.updatedAt : merged.updatedAt,
        );
        for (final field in const ['is_read', 'is_starred', 'is_archived', 'feedback']) {
          final prev = _committedFieldSeq[(updated.id, field)] ?? 0;
          if (opSeq > prev) {
            _committedFieldSeq[(updated.id, field)] = opSeq;
          }
        }
        changed = true;
      } else {
        if (ownedFields.contains('is_read') &&
            opSeq > (_committedFieldSeq[(updated.id, 'is_read')] ?? 0)) {
          merged = merged.copyWith(isRead: updated.isRead);
          _committedFieldSeq[(updated.id, 'is_read')] = opSeq;
          changed = true;
        }
        if (ownedFields.contains('is_starred') &&
            opSeq > (_committedFieldSeq[(updated.id, 'is_starred')] ?? 0)) {
          merged = merged.copyWith(isStarred: updated.isStarred);
          _committedFieldSeq[(updated.id, 'is_starred')] = opSeq;
          changed = true;
        }
        if (ownedFields.contains('is_archived') &&
            opSeq > (_committedFieldSeq[(updated.id, 'is_archived')] ?? 0)) {
          merged = merged.copyWith(isArchived: updated.isArchived);
          _committedFieldSeq[(updated.id, 'is_archived')] = opSeq;
          changed = true;
        }
        if (ownedFields.contains('feedback') &&
            updated.feedbackRev >= merged.feedbackRev &&
            opSeq > (_committedFieldSeq[(updated.id, 'feedback')] ?? 0)) {
          merged = (updated.feedback == null
                  ? merged.copyWith(clearFeedback: true)
                  : merged.copyWith(feedback: updated.feedback))
              .copyWith(feedbackRev: updated.feedbackRev);
          _committedFieldSeq[(updated.id, 'feedback')] = opSeq;
          changed = true;
        }
        if (changed &&
            updated.updatedAt.isNotEmpty &&
            (merged.updatedAt.isEmpty || updated.updatedAt.compareTo(merged.updatedAt) >= 0)) {
          merged = merged.copyWith(updatedAt: updated.updatedAt);
        }
      }
      if (!merged.isArchived && !merged.isDisliked) {
        nextItems.add(merged);
      }
    }
    if (!changed) return;
    final unread = nextItems.where((f) => !f.isRead).length;
    state = state.copyWith(
      items: nextItems,
      unreadCount: unread,
      clearError: !preserveExistingError && !_hadOverlapByItem.contains(updated.id),
    );
    _scheduleCache(FeedPage(items: nextItems, unreadCount: unread), gen, serverKey);
  }

  Future<void> submitOpenUIAction({
    required FeedItem item,
    required int expectedGeneration,
    required String actionId,
    required Map<String, dynamic> payload,
  }) async {
    if (expectedGeneration != _generation) return;
    final api = _api();
    if (api == null || !api.turns) throw StateError('请升级服务端');
    final chatGen = ref.read(chatControllerProvider).generation;
    final response = await api.postInteraction(
      cardId: 'feed-${item.id}',
      feedItemId: item.id,
      actionId: actionId,
      payload: payload,
    );
    if (!_current(expectedGeneration)) return;
    if (!identical(ref.read(apiProvider), api)) return;
    if (ref.read(chatControllerProvider).generation != chatGen) return;
    ref.read(chatControllerProvider.notifier).accept(response);
  }

  Future<void> markRead(FeedItem item, {int? expectedGeneration}) async {
    if (expectedGeneration != null && expectedGeneration != _generation) return;
    final api = _api();
    if (api == null) return;
    final gen = _generation;
    final serverKey = _connectionCacheKey(api.config.baseUrl, api.config.token);
    const fields = {'is_read'};
    final opSeq = _beginItemMutation(item.id);
    try {
      final updated = await api.markFeedRead(item.id);
      if (!_current(gen)) return;
      _applyFieldMutation(
        updated,
        opSeq: opSeq,
        ownedFields: fields,
        gen: gen,
        serverKey: serverKey,
        preserveExistingError: true,
      );
    } catch (e) {
      if (_current(gen)) state = state.copyWith(error: '$e');
    } finally {
      _endItemMutation(item.id, gen);
    }
  }

  Future<T> _serializeItemFeedback<T>(
    int itemId,
    int gen,
    Future<T> Function() action, {
    required T cancelledResult,
  }) {
    _queuedFeedbackOps++;
    final prev = _feedbackQueueByItem[itemId] ?? Future<void>.value();
    final completer = Completer<T>();
    late final Future<void> tail;
    tail = prev.whenComplete(() async {
      try {
        if (!_current(gen)) {
          completer.complete(cancelledResult);
          return;
        }
        final result = await action();
        completer.complete(result);
      } catch (e, st) {
        completer.completeError(e, st);
      } finally {
        if (_current(gen)) {
          if (_queuedFeedbackOps > 0) _queuedFeedbackOps--;
          if (identical(_feedbackQueueByItem[itemId], tail)) {
            _feedbackQueueByItem.remove(itemId);
            _feedbackEpochByItem.remove(itemId);
          }
          if (_totalInFlightMutations == 0 &&
              _queuedFeedbackOps == 0 &&
              _refreshNeededAfterMutations) {
            _refreshNeededAfterMutations = false;
            unawaited(refresh(preserveError: true));
          }
        }
      }
    });
    _feedbackQueueByItem[itemId] = tail;
    return completer.future;
  }

  FeedItem? _handleFeedbackConflict(int itemId, TalariaApiException e) {
    if (e.statusCode != 409) return null;
    _feedbackEpochByItem[itemId] = (_feedbackEpochByItem[itemId] ?? 0) + 1;
    final raw = e.body?['feed_item'];
    if (raw is Map) {
      return FeedItem.fromJson(raw.cast<String, dynamic>());
    }
    return null;
  }

  Future<bool> toggleLike(FeedItem item, {int? expectedGeneration}) async {
    if (expectedGeneration != null && expectedGeneration != _generation) return false;
    final api = _api();
    if (api == null) return false;
    final gen = _generation;
    final serverKey = _connectionCacheKey(api.config.baseUrl, api.config.token);
    // Capture explicit user intent from the button state at tap time so repeated taps
    // while the first request is in flight never flip the preference back.
    final desiredFeedback = item.isLiked ? null : 'like';
    final clientId = _feedbackClientId;
    final clientSeq = ++_feedbackClientSeq;
    final epoch = _feedbackEpochByItem[item.id];
    return _serializeItemFeedback<bool>(
      item.id,
      gen,
      () async {
        if (!_current(gen) || !identical(_api(), api)) return false;
        if (epoch != _feedbackEpochByItem[item.id]) return false;
        final latest = state.items.where((f) => f.id == item.id).firstOrNull;
        if (latest == null) return false;
        if (latest.feedback == desiredFeedback) return true;
        const fields = {'feedback'};
        final opSeq = _beginItemMutation(item.id);
        try {
          final updated = await api
              .setFeedFeedback(
                item.id,
                desiredFeedback,
                expectedFeedbackRev: latest.feedbackRev,
                clientId: clientId,
                clientSeq: clientSeq,
              )
              .timeout(api.feedbackTimeout);
          if (!_current(gen)) return false;
          _applyFieldMutation(
            updated,
            opSeq: opSeq,
            ownedFields: fields,
            gen: gen,
            serverKey: serverKey,
          );
          return true;
        } on TimeoutException {
          if (_current(gen)) state = state.copyWith(error: '操作超时，请稍后重试');
          return false;
        } on TalariaApiException catch (e) {
          if (!_current(gen)) return false;
          final conflictItem = _handleFeedbackConflict(item.id, e);
          if (conflictItem != null) {
            final alreadyMatched = conflictItem.feedback == desiredFeedback;
            _applyFieldMutation(
              conflictItem,
              opSeq: opSeq,
              ownedFields: const {'feedback', 'is_read', 'is_starred', 'is_archived'},
              gen: gen,
              serverKey: serverKey,
              preserveExistingError: !alreadyMatched,
            );
            if (alreadyMatched) return true;
            state = state.copyWith(error: '动态状态已在其他设备更新，请重试');
            return false;
          }
          if (_current(gen)) {
            state = state.copyWith(error: '$e');
            if (e.statusCode == 409) _refreshNeededAfterMutations = true;
          }
          return false;
        } catch (e) {
          if (_current(gen)) state = state.copyWith(error: '$e');
          return false;
        } finally {
          _endItemMutation(item.id, gen);
        }
      },
      cancelledResult: false,
    );
  }

  Future<bool> dislike(FeedItem item, {int? expectedGeneration}) async {
    if (expectedGeneration != null && expectedGeneration != _generation) return false;
    if (_pendingDislikeIds.contains(item.id)) return false;
    final api = _api();
    if (api == null) return false;
    final gen = _generation;
    final serverKey = _connectionCacheKey(api.config.baseUrl, api.config.token);
    final clientId = _feedbackClientId;
    final clientSeq = ++_feedbackClientSeq;
    final epoch = _feedbackEpochByItem[item.id];
    _pendingDislikeIds.add(item.id);
    return _serializeItemFeedback<bool>(
      item.id,
      gen,
      () async {
        try {
          if (!_current(gen) || !identical(_api(), api)) return false;
          if (epoch != _feedbackEpochByItem[item.id]) return false;
          final latest = state.items.where((f) => f.id == item.id).firstOrNull;
          final expectedRev = latest?.feedbackRev ?? item.feedbackRev;
          const fields = {'feedback', 'is_read'};
          final opSeq = _beginItemMutation(item.id);
          try {
            final updated = await api
                .setFeedFeedback(
                  item.id,
                  'dislike',
                  expectedFeedbackRev: expectedRev,
                  clientId: clientId,
                  clientSeq: clientSeq,
                )
                .timeout(api.feedbackTimeout);
            if (!_current(gen)) return false;
            _applyFieldMutation(
              updated.copyWith(feedback: 'dislike', isRead: true),
              opSeq: opSeq,
              ownedFields: fields,
              gen: gen,
              serverKey: serverKey,
            );
            return true;
          } on TimeoutException {
            if (_current(gen)) state = state.copyWith(error: '操作超时，请稍后重试');
            return false;
          } on TalariaApiException catch (e) {
            if (!_current(gen)) return false;
            final conflictItem = _handleFeedbackConflict(item.id, e);
            if (conflictItem != null) {
              final alreadyDisliked = conflictItem.isDisliked;
              _applyFieldMutation(
                conflictItem,
                opSeq: opSeq,
                ownedFields: const {'feedback', 'is_read', 'is_starred', 'is_archived'},
                gen: gen,
                serverKey: serverKey,
                preserveExistingError: !alreadyDisliked,
              );
              if (alreadyDisliked) return true;
              state = state.copyWith(error: '动态状态已在其他设备更新，请重试');
              return false;
            }
            if (_current(gen)) {
              state = state.copyWith(error: '$e');
              if (e.statusCode == 409) _refreshNeededAfterMutations = true;
            }
            return false;
          } catch (e) {
            if (_current(gen)) state = state.copyWith(error: '$e');
            return false;
          } finally {
            _endItemMutation(item.id, gen);
          }
        } finally {
          if (_current(gen)) {
            _pendingDislikeIds.remove(item.id);
          }
        }
      },
      cancelledResult: false,
    );
  }

  Future<void> toggleStar(FeedItem item, {int? expectedGeneration}) async {
    if (expectedGeneration != null && expectedGeneration != _generation) return;
    final api = _api();
    if (api == null) return;
    final gen = _generation;
    final serverKey = _connectionCacheKey(api.config.baseUrl, api.config.token);
    const fields = {'is_starred'};
    final opSeq = _beginItemMutation(item.id);
    try {
      final updated = await api.patchFeed(item.id, {'is_starred': !item.isStarred});
      if (!_current(gen)) return;
      _applyFieldMutation(updated, opSeq: opSeq, ownedFields: fields, gen: gen, serverKey: serverKey);
    } catch (e) {
      if (_current(gen)) state = state.copyWith(error: '$e');
    } finally {
      _endItemMutation(item.id, gen);
    }
  }

  Future<void> archive(FeedItem item, {int? expectedGeneration}) async {
    if (expectedGeneration != null && expectedGeneration != _generation) return;
    final api = _api();
    if (api == null) return;
    final gen = _generation;
    final serverKey = _connectionCacheKey(api.config.baseUrl, api.config.token);
    const fields = {'is_archived', 'is_read'};
    final opSeq = _beginItemMutation(item.id);
    try {
      final updated = await api.patchFeed(item.id, {'is_archived': true, 'is_read': true});
      if (!_current(gen)) return;
      _applyFieldMutation(
        updated.copyWith(isArchived: true, isRead: true),
        opSeq: opSeq,
        ownedFields: fields,
        gen: gen,
        serverKey: serverKey,
      );
    } catch (e) {
      if (_current(gen)) state = state.copyWith(error: '$e');
    } finally {
      _endItemMutation(item.id, gen);
    }
  }
}

final feedControllerProvider = NotifierProvider<FeedController, FeedState>(FeedController.new);
