import 'dart:async';
import 'dart:io';
import 'dart:math' show max, min;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' show ClientException;

import '../../../core/api_client.dart';
import '../../../core/config.dart';
import '../../../core/db/app_database.dart';
import '../../../core/error_format.dart';
import '../../../core/models.dart';
import '../../../core/state/app_providers.dart';

class ChatState {
  const ChatState({
    this.generation = 0,
    this.messages = const [],
    this.queuedMessages = const {},
    this.loading = false,
    this.hasOlder = false,
    this.loadingOlder = false,
    this.olderFailed = false,
    this.syncError = false,
    this.streaming = false,
    this.turns = const [],
    this.cards = const {},
    this.dismissedDockCards = const {},
    this.activity = '',
    this.command = '',
    this.accepting = false,
    this.supportsTurns = false,
    this.online = false,
    this.streamingText = '',
    this.streamingCommentary = '',
    this.streamingTools = const [],
    this.pendingApproval,
    this.submittingApproval = false,
    this.submittingApprovalDecision,
    this.error,
    this.errorDetail,
  });

  final int generation;
  final List<Message> messages;
  final Map<int, Message> queuedMessages;
  final bool loading;
  final bool hasOlder;
  final bool loadingOlder;
  final bool olderFailed;
  final bool syncError;
  final bool streaming;
  final List<int> turns;
  final Set<String> cards;
  final Set<String> dismissedDockCards;
  final String activity;
  final String command;
  final bool accepting;
  final bool supportsTurns;
  final bool online;
  final String streamingText;
  final String streamingCommentary;
  final List<ToolTraceEntry> streamingTools;
  final ToolApprovalRequest? pendingApproval;
  final bool submittingApproval;
  final String? submittingApprovalDecision;
  final String? error;
  final String? errorDetail;

  bool get isEmpty => messages.isEmpty && !streaming;

  List<int> get queuedTurnIds => turns.length > 1 ? turns.sublist(1) : const [];

  ChatState copyWith({
    int? generation,
    List<Message>? messages,
    Map<int, Message>? queuedMessages,
    bool? loading,
    bool? hasOlder,
    bool? loadingOlder,
    bool? olderFailed,
    bool syncError = false,
    bool? streaming,
    List<int>? turns,
    Set<String>? cards,
    Set<String>? dismissedDockCards,
    String? activity,
    String? command,
    bool? accepting,
    bool? supportsTurns,
    bool? online,
    String? streamingText,
    String? streamingCommentary,
    List<ToolTraceEntry>? streamingTools,
    ToolApprovalRequest? pendingApproval,
    bool clearPendingApproval = false,
    bool? submittingApproval,
    String? submittingApprovalDecision,
    bool clearSubmittingApprovalDecision = false,
    Object? error,
    String? errorPrefix,
    bool clearError = false,
  }) {
    return ChatState(
      generation: generation ?? this.generation,
      messages: messages ?? this.messages,
      queuedMessages: queuedMessages ?? this.queuedMessages,
      loading: loading ?? this.loading,
      hasOlder: hasOlder ?? this.hasOlder,
      loadingOlder: loadingOlder ?? this.loadingOlder,
      olderFailed: olderFailed ?? this.olderFailed,
      syncError: !clearError && (error == null ? this.syncError : syncError),
      streaming: streaming ?? this.streaming,
      turns: turns ?? this.turns,
      cards: cards ?? this.cards,
      dismissedDockCards: dismissedDockCards ?? this.dismissedDockCards,
      activity: activity ?? this.activity,
      command: command ?? this.command,
      accepting: accepting ?? this.accepting,
      supportsTurns: supportsTurns ?? this.supportsTurns,
      online: online ?? this.online,
      streamingText: streamingText ?? this.streamingText,
      streamingCommentary: streamingCommentary ?? this.streamingCommentary,
      streamingTools: streamingTools ?? this.streamingTools,
      pendingApproval: clearPendingApproval
          ? null
          : (pendingApproval ?? this.pendingApproval),
      submittingApproval: submittingApproval ?? this.submittingApproval,
      submittingApprovalDecision: clearSubmittingApprovalDecision
          ? null
          : (submittingApprovalDecision ?? this.submittingApprovalDecision),
      error: clearError
          ? null
          : error == null
          ? this.error
          : formatUserError(error, prefix: errorPrefix),
      errorDetail: clearError ? null : error?.toString() ?? errorDetail,
    );
  }
}

class ChatController extends Notifier<ChatState> {
  bool _initialized = false;

  @override
  ChatState build() {
    ref.onDispose(_cancelApprovalTimers);
    ref.onDispose(() => _retryTimer?.cancel());
    return const ChatState();
  }
  int _generation = 0;
  int _watch = 0;
  int _queueRevision = 0;
  final _ended = <int>{};
  final _cancelledQueued = <int>{};
  final _acceptedRequests = <String, int>{};
  final _settledApprovals = <(int, String)>{};
  Timer? _approvalExpiryTimer;
  Timer? _approvalCollapseTimer;
  static const _pageSize = 40;
  int? _syncedThrough;
  int? _oldest;
  int _window = 0;
  Timer? _retryTimer;
  int _retryCount = 0;
  bool _permanentSyncError = false;
  bool get _recoverableError => state.syncError && !_permanentSyncError;
  Future<void>? _refresh;
  int _syncEpoch = 0;
  bool _current(int gen) => ref.mounted && gen == _generation;

  void _cancelApprovalTimers() {
    _approvalExpiryTimer?.cancel();
    _approvalExpiryTimer = null;
    _approvalCollapseTimer?.cancel();
    _approvalCollapseTimer = null;
  }

  TalariaApi? _api() => ref.read(apiProvider);
  AppDatabase? _db() => ref.read(databaseProvider);
  String _serverKey() => _api()?.config.cacheKey ?? ref.read(configProvider).cacheKey;

  Future<void> resetAndLoad() async {
    _initialized = false;
    _generation++;
    _watch++;
    _refresh = null;
    _oldest = _syncedThrough = null;
    _window++;
    _retryTimer?.cancel();
    _retryCount = 0;
    _permanentSyncError = false;
    _ended.clear();
    _cancelledQueued.clear();
    _acceptedRequests.clear();
    _settledApprovals.clear();
    _cancelApprovalTimers();
    ref.read(activeTextSelectionProvider.notifier).setActive(false);
    ref.read(focusMessageProvider.notifier).clear();
    ref.read(pendingQuoteProvider.notifier).clear();
    ref.read(draftProvider.notifier).clear();
    state = ChatState(generation: _generation);
    await initialize();
  }

  void setOnline(bool value) {
    if (value && !state.online && state.activity == '等待恢复') _subscribe();
    if (state.online == value) return;
    state = state.copyWith(online: value);
    if (value && _initialized && (_retryCount > 0 || _api()?.cursor == null)) unawaited(refresh());
  }

  void clearError() => state = state.copyWith(clearError: true);

  final _postingCards = <(int, String)>{};

  Future<void> submitDockCard({
    required String cardId,
    required int messageId,
    required String actionId,
    required Map<String, dynamic> payload,
  }) async {
    final api = _api();
    if (api == null || !api.turns) throw StateError('请升级服务端');
    final gen = _generation;
    final key = (gen, cardId);
    if (!_postingCards.add(key)) return;
    try {
      final result = await api.postInteraction(
        cardId: cardId,
        actionId: actionId,
        payload: payload,
        messageId: messageId > 0 ? messageId : null,
      ).timeout(const Duration(seconds: 20));
      // An approval can temporarily replace and dispose the OpenUI widget.
      if (_current(gen) && identical(api, _api())) accept(result);
    } finally {
      _postingCards.remove(key);
    }
  }

  void dismissDockCard(String cardId) {
    if (_postingCards.contains((_generation, cardId))) return;
    final trimmed = cardId.trim();
    if (trimmed.isEmpty || state.dismissedDockCards.contains(trimmed)) return;
    final next = {...state.dismissedDockCards, trimmed};
    state = state.copyWith(dismissedDockCards: next);
    if (ref.read(cacheEnabledProvider)) {
      final db = _db();
      final serverKey = _serverKey();
      if (db != null && serverKey.isNotEmpty) {
        unawaited(db.cacheDismissedDockCards(serverKey, next));
      }
    }
  }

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
          final cached = await db.readCachedMessages(serverKey: serverKey, limit: _pageSize);
          int? through;
          if (cached.isNotEmpty) {
            try {
              through = await db.messageCursor(serverKey);
            } catch (_) {}
          }
          if (_current(gen)) {
            _cancelledQueued.addAll(cachedCancelled);
            final visible = _filterHiddenMessages(cached, _cancelledQueued);
            if (visible.isNotEmpty && state.messages.isEmpty) {
              _oldest = cached.map((m) => m.id).reduce(min);
              _syncedThrough = through;
              state = state.copyWith(
                messages: _sorted(visible, activeTurnId: state.turns.firstOrNull),
                hasOlder: _oldest! > 1,
              );
            }
          }
        } catch (_) {}
        try {
          final cachedDismissed = await db.readDismissedDockCards(serverKey);
          if (_current(gen) && cachedDismissed.isNotEmpty) {
            state = state.copyWith(
              dismissedDockCards: {...state.dismissedDockCards, ...cachedDismissed},
            );
          }
        } catch (_) {}
      }
    }
    if (_current(gen)) await refresh();
  }

  Future<void> loadOlder() async {
    final api = _api();
    final before = _oldest;
    if (api == null || before == null || !state.hasOlder || state.loadingOlder) return;
    final gen = _generation;
    final window = _window;
    final key = _serverKey();
    bool current() => _current(gen) && _window == window && identical(api, _api());
    state = state.copyWith(loadingOlder: true, olderFailed: false);
    try {
      List<Message> page = const [];
      if (ref.read(cacheEnabledProvider)) {
        try {
          page = await _db()?.readCachedMessages(
            serverKey: key, beforeId: before, limit: _pageSize,
          ) ?? const [];
        } catch (_) {}
      }
      if (!current()) return;
      var more = true;
      if (page.isEmpty) {
        final result = await api.getOlderMessages(beforeId: before, limit: _pageSize);
        if (!current()) return;
        page = result.messages.where((m) => m.id < before).toList();
        more = result.more;
        if (page.isNotEmpty) {
          unawaited(_cacheMessages(gen, key, _filterHiddenMessages(page, _cancelledQueued),
              cancelledSnapshot: Set.of(_cancelledQueued)));
        }
      }
      if (page.isNotEmpty) _oldest = page.map((m) => m.id).reduce(min);
      final merged = {
        for (final m in _filterHiddenMessages(page, _cancelledQueued))
          if (!state.queuedMessages.containsKey(m.id)) m.id: m,
        for (final m in state.messages) m.id: m,
      };
      state = state.copyWith(
        loadingOlder: false,
        hasOlder: more && page.isNotEmpty && _oldest! > 1,
        messages: _sorted(merged.values.toList(), activeTurnId: state.turns.firstOrNull),
      );
    } catch (_) {
      if (current()) state = state.copyWith(loadingOlder: false, olderFailed: true);
    }
  }

  Future<void> refresh() {
    final gen = _generation;
    final epoch = _syncEpoch;
    return _refresh ??= _load(gen, epoch).whenComplete(() {
      if (_current(gen) && epoch == _syncEpoch) _refresh = null;
    });
  }

  Future<void> _load(int gen, int epoch) async {
    final api = _api();
    if (api == null) return;
    final serverKey = api.config.cacheKey;
    final turnsBeforeLoad = state.turns.toSet();
    final approvalBeforeLoad = state.pendingApproval;
    final queueRevision = _queueRevision;
    if (state.messages.isEmpty) state = state.copyWith(loading: true);
    try {
      final after = _syncedThrough;
      var messages = await api.getMessages(limit: _pageSize, afterId: after);
      if (!_current(gen) || epoch != _syncEpoch || !identical(api, _api())) return;
      // A long absence must not turn a foreground refresh into an unbounded
      // catch-up. Rebase on the newest page and page backwards on demand.
      final rebase = after != null && api.hasMoreMessages == true;
      if (rebase) {
        messages = await api.getMessages(limit: _pageSize);
        if (!_current(gen) || epoch != _syncEpoch || !identical(api, _api())) return;
      }
      _retryTimer?.cancel();
      _retryCount = 0;
      _permanentSyncError = false;
      // A foreground sync usually has nothing to merge. Keep the existing
      // timeline and avoid a sort, rebuild, and disk writes for this case.
      if (after != null && !rebase && messages.isEmpty &&
          state.turns.isEmpty && api.pending.isEmpty &&
          state.cards.containsAll(api.submitted) &&
          _cancelledQueued.containsAll(api.cancelledQueuedTurns) &&
          state.supportsTurns == api.turns) {
        if (state.loading || state.syncError) {
          state = state.copyWith(loading: false, clearError: state.syncError);
        }
        return;
      }
      if (rebase) _window++;
      final ids = messages.map((m) => m.id).where((id) => id > 0);
      if (after == null || rebase) {
        _oldest = ids.isEmpty ? null : ids.reduce(min);
      } else if (ids.isNotEmpty) {
        _oldest = min(_oldest ?? ids.first, ids.reduce(min));
      }
      if (ids.isNotEmpty) _syncedThrough = ids.reduce(max);
      final hasOlder = after == null || rebase
          ? api.hasMoreMessages == true
          : state.hasOlder;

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

      final pendingIds = <int>[];
      final pendingSeen = <int>{};
      for (final t in api.pending) {
        final rawId = t['turn_id'];
        final id = rawId is int ? rawId : (rawId is num ? rawId.toInt() : null);
        if (id != null && !_ended.contains(id) && pendingSeen.add(id)) {
          pendingIds.add(id);
        }
      }
      final pendingSet = pendingIds.toSet();
      final previousActive = state.turns.firstOrNull;
      // Only reconcile turns that were already tracked before this HTTP snapshot started.
      // Turns accepted while the refresh was in flight must be preserved.
      final staleTurns = state.turns
          .where((t) => turnsBeforeLoad.contains(t) && !pendingSet.contains(t))
          .toList();
      if (staleTurns.contains(state.pendingApproval?.turnId)) {
        _cancelApprovalTimers();
        state = state.copyWith(
          clearPendingApproval: true,
          submittingApproval: false,
          clearSubmittingApprovalDecision: true,
        );
      }
      for (final stale in staleTurns) {
        _ended.add(stale);
      }
      final inFlightNewTurns = state.turns
          .where((t) => !turnsBeforeLoad.contains(t) && !pendingSet.contains(t) && !_ended.contains(t))
          .toList();
      // Keep the snapshot's membership, but never undo a more recent reorder.
      final liveIds = {...pendingIds, ...inFlightNewTurns};
      final liveTurns = queueRevision == _queueRevision
          ? liveIds.toList()
          : <int>[
              for (final id in state.turns)
                if (liveIds.remove(id)) id,
              ...liveIds,
            ];
      final liveQueuedIds = liveTurns.length > 1 ? liveTurns.skip(1).toSet() : const <int>{};

      final visibleExisting = _filterHiddenMessages([
        ...state.queuedMessages.values,
        ...state.messages.where((m) => !rebase || m.id > (_syncedThrough ?? 0)),
      ], _cancelledQueued);
      final visibleFetched = _filterHiddenMessages(messages, _cancelledQueued);
      final merged = {
        for (final m in [...visibleExisting, ...visibleFetched]) m.id: m,
      };
      final nextQueued = <int, Message>{};
      for (final qid in liveQueuedIds) {
        final msg = merged.remove(qid) ?? state.queuedMessages[qid];
        if (msg != null) nextQueued[qid] = msg;
      }

      final visibleMessages = _sorted(
        merged.values.toList(),
        activeTurnId: liveTurns.firstOrNull,
      );
      state = state.copyWith(
        messages: visibleMessages,
        hasOlder: hasOlder,
        loadingOlder: rebase ? false : null,
        olderFailed: rebase ? false : null,
        queuedMessages: nextQueued,
        turns: liveTurns,
        streaming: liveTurns.isNotEmpty && (state.streaming || previousActive != liveTurns.firstOrNull),
        loading: false,
        cards: {...state.cards, ...api.submitted},
        supportsTurns: api.turns,
        clearError: state.syncError,
      );
      final approvalUnchanged = identical(state.pendingApproval, approvalBeforeLoad);
      for (final turn in api.pending) {
        // A live approval event may have overtaken the HTTP snapshot.
        accept(approvalUnchanged || state.pendingApproval == null
            ? turn
            : (Map<String, dynamic>.of(turn)..remove('pending_approval')));
      }
      if (previousActive != state.turns.firstOrNull) {
        _subscribe();
      }
      final cacheable = visibleFetched;
      final cancelledSnapshot = Set<int>.of(_cancelledQueued);
      unawaited(
        _cacheMessages(
          gen,
          serverKey,
          cacheable,
          pruneIds: hiddenMessageIds,
          syncedThrough: _syncedThrough,
          replace: rebase,
          cancelledSnapshot: cancelledSnapshot,
        ),
      );
    } catch (e) {
      if (!_current(gen) || epoch != _syncEpoch || !identical(api, _api())) return;
      final transient = e is TimeoutException || e is SocketException || e is ClientException ||
          (e is TalariaApiException && (e.statusCode ?? 0) >= 500);
      _retryTimer?.cancel();
      if (!transient) _retryCount = 0;
      if (transient && _retryCount < 3) {
        _retryTimer = Timer(Duration(seconds: 2 << _retryCount++), () {
          if (_current(gen)) unawaited(refresh());
        });
      }
      if ((transient && state.messages.isNotEmpty) ||
          (state.error != null && !state.syncError)) {
        state = state.copyWith(loading: false);
      } else {
        _permanentSyncError = !transient;
        state = state.copyWith(loading: false, error: e, errorPrefix: '加载消息失败', syncError: true);
      }
    }
  }

  Future<void> _cacheMessages(
    int gen,
    String serverKey,
    List<Message> messages, {
    Set<int> pruneIds = const {},
    int? syncedThrough,
    bool replace = false,
    required Set<int> cancelledSnapshot,
  }) async {
    if (!ref.read(cacheEnabledProvider)) return;
    final db = _db();
    if (db == null) return;
    try {
      await db.cacheMessages(messages, serverKey: serverKey, syncedThrough: syncedThrough, replace: replace);
      if (!_current(gen)) return;
      await db.cacheCancelledQueuedTurns(serverKey, cancelledSnapshot);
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

  bool _turnListEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  List<int>? _extractTurnIdList(dynamic raw) {
    if (raw is! List) return null;
    final ids = <int>[];
    final seen = <int>{};
    for (final entry in raw) {
      int? id;
      if (entry is int) {
        id = entry;
      } else if (entry is num) {
        id = entry.toInt();
      } else if (entry is Map && entry['turn_id'] is num) {
        id = (entry['turn_id'] as num).toInt();
      }
      if (id != null && !_ended.contains(id) && seen.add(id)) {
        ids.add(id);
      }
    }
    return ids;
  }

  void _applyQueueOrderPayload(Map<String, dynamic> data) {
    final rawIds = _extractTurnIdList(data['turn_ids']) ??
        _extractTurnIdList(data['queued_turn_ids']) ??
        _extractTurnIdList(data['queue']) ??
        _extractTurnIdList(data['pending']);
    if (rawIds == null) return;
    _queueRevision++;
    if (state.turns.isEmpty) {
      // A reorder can arrive before the first message snapshot. The server
      // reports the running turn separately from queued_turn_ids.
      final running = data['active_turn_id'];
      final turns = <int>{
        if (running is int && !_ended.contains(running)) running,
        ...rawIds,
      };
      if (turns.isEmpty) return;
      state = state.copyWith(turns: turns.toList(), streaming: true);
      _subscribe();
      return;
    }
    final active = state.turns.first;
    final remaining = <int>[];
    final seen = <int>{active};
    for (final id in rawIds) {
      if (seen.add(id)) remaining.add(id);
    }
    for (final id in state.turns.skip(1)) {
      if (seen.add(id)) remaining.add(id);
    }
    final nextTurns = [active, ...remaining];
    if (_turnListEquals(nextTurns, state.turns)) return;
    state = state.copyWith(turns: nextTurns);
  }

  int _compareMessages(
    Message a,
    Message b, {
    required Map<int, int> orderByTurnId,
  }) {
    final aTurn = a.replyToTurnId ?? a.id;
    final bTurn = b.replyToTurnId ?? b.id;

    final aOrder = orderByTurnId[aTurn] ?? aTurn;
    final bOrder = orderByTurnId[bTurn] ?? bTurn;
    final orderCmp = aOrder.compareTo(bOrder);
    if (orderCmp != 0) return orderCmp;

    final turnCmp = aTurn.compareTo(bTurn);
    if (turnCmp != 0) return turnCmp;

    final aRank = a.replyToTurnId == null ? 0 : 1;
    final bRank = b.replyToTurnId == null ? 0 : 1;
    final rankCmp = aRank.compareTo(bRank);
    if (rankCmp != 0) return rankCmp;

    return a.id.compareTo(b.id);
  }

  List<Message> _sorted(List<Message> input, {int? activeTurnId}) {
    final replyOrderByTurnId = <int, int>{};
    for (final m in input) {
      final turnId = m.replyToTurnId;
      if (turnId == null) continue;
      final prev = replyOrderByTurnId[turnId];
      if (prev == null || m.id > prev) {
        replyOrderByTurnId[turnId] = m.id;
      }
    }

    // Order each turn by its effective execution start: max(turnId, prevReplyId).
    // Normal turns start at turnId, so interleaved standalone messages (such as
    // proactive pushes) never jump ahead of the active or completed turn, while
    // queued/reordered turns still follow the preceding completed turn's reply.
    final completedTurns = replyOrderByTurnId.entries.toList()
      ..sort((a, b) {
        final replyCmp = a.value.compareTo(b.value);
        return replyCmp != 0 ? replyCmp : a.key.compareTo(b.key);
      });
    final orderByTurnId = <int, int>{};
    int? prevReplyId;
    for (final entry in completedTurns) {
      final turnId = entry.key;
      orderByTurnId[turnId] =
          prevReplyId != null && prevReplyId > turnId ? prevReplyId : turnId;
      prevReplyId = entry.value;
    }
    if (activeTurnId != null && !replyOrderByTurnId.containsKey(activeTurnId)) {
      orderByTurnId[activeTurnId] =
          prevReplyId != null && prevReplyId > activeTurnId ? prevReplyId : activeTurnId;
    }

    final copy = [...input]
      ..sort(
        (a, b) => _compareMessages(
          a,
          b,
          orderByTurnId: orderByTurnId,
        ),
      );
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

  void addIncomingMessage(Message message, {int? activeTurnId}) {
    if (message.id <= 0) return;
    if (_recoverableError) clearError();
    if (state.messages.any((m) => m.id == message.id)) return;
    // A single notification lookup outside the loaded window must not
    // create a hole in the backward cache.
    if (_initialized && (_oldest == null || message.id >= _oldest!)) {
      unawaited(_cacheMessages(_generation, _serverKey(), [message],
          cancelledSnapshot: Set.of(_cancelledQueued)));
    }
    state = state.copyWith(
      messages: _sorted(
        [...state.messages, message],
        activeTurnId: activeTurnId ?? state.turns.firstOrNull,
      ),
    );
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
    final type = '${envelope['type'] ?? ''}';
    final data = envelope['payload'];
    if (data is! Map<String, dynamic>) return;
    if (type == 'chat.queue_reordered') {
      _applyQueueOrderPayload(data);
      return;
    }
    if (type == 'turn.approval_required' || type == 'turn.approval_resolved') {
      final rawTurnId = data['turn_id'];
      final turnId = rawTurnId is int
          ? rawTurnId
          : (rawTurnId is num ? rawTurnId.toInt() : null);
      final rawApproval = data['approval'];
      if (type == 'turn.approval_required' &&
          turnId != null &&
          !_ended.contains(turnId) &&
          !state.turns.contains(turnId)) {
        accept({
          'turn_id': turnId,
          'status': 'running',
          if (rawApproval is Map) 'pending_approval': rawApproval,
        });
        return;
      }
      if (rawApproval is Map) {
        _applyApprovalPayload(
          rawApproval.cast<String, dynamic>(),
          fallbackTurnId: turnId,
          resolvedEvent: type == 'turn.approval_resolved',
          nextPending: data['pending_approval'],
        );
      }
      return;
    }
    final turnId = data['turn_id'] is int ? data['turn_id'] as int : null;
    if (turnId != null) {
      accept(data);
    } else {
      _add(data['message']);
    }
  }

  void _scheduleApprovalExpiry(ToolApprovalRequest approval) {
    _approvalExpiryTimer?.cancel();
    _approvalExpiryTimer = null;
    if (!approval.isPending) return;
    final remaining = approval.remainingDuration();
    if (remaining == null) return;
    final gen = _generation;
    if (remaining <= Duration.zero) {
      _markApprovalExpiredLocally(approval.approvalId);
      return;
    }
    _approvalExpiryTimer = Timer(remaining, () {
      if (_current(gen)) {
        _markApprovalExpiredLocally(approval.approvalId);
      }
    });
  }

  void _scheduleApprovalCollapse(String approvalId) {
    _approvalCollapseTimer?.cancel();
    final gen = _generation;
    _approvalCollapseTimer = Timer(const Duration(milliseconds: 850), () {
      if (!_current(gen)) return;
      final current = state.pendingApproval;
      if (current != null &&
          current.approvalId == approvalId &&
          !current.isPending) {
        state = state.copyWith(
          clearPendingApproval: true,
          submittingApproval: false,
          clearSubmittingApprovalDecision: true,
        );
      }
    });
  }

  void _markApprovalExpiredLocally(String approvalId, {String reason = 'timeout'}) {
    final current = state.pendingApproval;
    if (current == null || current.approvalId != approvalId) return;
    if (!current.isPending) return;
    _approvalExpiryTimer?.cancel();
    _approvalExpiryTimer = null;
    _settledApprovals.add((current.turnId, approvalId));
    _scheduleApprovalCollapse(approvalId);
    state = state.copyWith(
      pendingApproval: current.copyWith(
        status: 'expired',
        reason: reason,
        resolvedAt: DateTime.now().toUtc().toIso8601String(),
      ),
      submittingApproval: false,
      clearSubmittingApprovalDecision: true,
    );
  }

  void expirePendingApprovalIfNeeded() {
    final current = state.pendingApproval;
    if (current != null && current.isPending && current.isPastExpiry()) {
      _markApprovalExpiredLocally(current.approvalId);
    }
  }

  void dismissSettledApproval() {
    final current = state.pendingApproval;
    if (current == null) return;
    if (current.isPending && !current.isPastExpiry()) return;
    _cancelApprovalTimers();
    state = state.copyWith(
      clearPendingApproval: true,
      submittingApproval: false,
      clearSubmittingApprovalDecision: true,
    );
  }

  void _applyApprovalPayload(
    Map<String, dynamic> raw, {
    int? fallbackTurnId,
    required bool resolvedEvent,
    dynamic nextPending,
  }) {
    final parsed = ToolApprovalRequest.fromJson(
      raw,
      fallbackTurnId: fallbackTurnId,
    );
    if (parsed.approvalId.isEmpty || parsed.turnId <= 0 ||
        (fallbackTurnId != null && parsed.turnId != fallbackTurnId)) {
      return;
    }
    final key = (parsed.turnId, parsed.approvalId);

    if (resolvedEvent || !parsed.isPending) {
      _settledApprovals.add(key);
      final current = state.pendingApproval;
      if (current != null && (current.approvalId != parsed.approvalId ||
          current.turnId != parsed.turnId)) {
        return;
      }
      if (nextPending is Map) {
        _applyApprovalPayload(
          nextPending.cast<String, dynamic>(),
          fallbackTurnId: parsed.turnId,
          resolvedEvent: false,
        );
        if (state.pendingApproval?.approvalId != parsed.approvalId) return;
      }
      if (current == null) return;

      _approvalExpiryTimer?.cancel();
      _approvalExpiryTimer = null;
      final settled = parsed.isPending
          ? parsed.copyWith(status: 'resolved')
          : parsed;
      final alreadyCollapsedPending =
          !current.isPending && current.approvalId == settled.approvalId && _approvalCollapseTimer != null;
      state = state.copyWith(
        pendingApproval: settled,
        submittingApproval: false,
        clearSubmittingApprovalDecision: true,
      );
      if (!alreadyCollapsedPending) {
        _scheduleApprovalCollapse(settled.approvalId);
      }
      return;
    }

    if (_settledApprovals.contains(key)) return;
    if (_ended.contains(parsed.turnId)) return;
    final current = state.pendingApproval;
    if (current != null && current.turnId == parsed.turnId && current.isPending &&
        !_settledApprovals.contains((current.turnId, current.approvalId))) {
      // SSE and WebSocket can both deliver the prompt, including during POST.
      if (current.approvalId == parsed.approvalId) return;
      final incomingTime = DateTime.tryParse(parsed.createdAt);
      final currentTime = DateTime.tryParse(current.createdAt);
      if (incomingTime != null && currentTime != null && incomingTime.isBefore(currentTime)) return;
    }

    _approvalCollapseTimer?.cancel();
    _approvalCollapseTimer = null;
    if (parsed.isPastExpiry()) {
      _settledApprovals.add(key);
      _scheduleApprovalCollapse(parsed.approvalId);
      state = state.copyWith(
        pendingApproval: parsed.copyWith(status: 'expired', reason: 'timeout'),
        submittingApproval: false,
        clearSubmittingApprovalDecision: true,
      );
      return;
    }
    state = state.copyWith(
      pendingApproval: parsed,
      submittingApproval: false,
      clearSubmittingApprovalDecision: true,
    );
    _scheduleApprovalExpiry(parsed);
  }

  Future<bool> submitApproval(String decision, {required ToolApprovalRequest displayed}) async {
    final api = _api();
    final approval = state.pendingApproval;
    if (api == null || approval == null || approval.turnId != displayed.turnId ||
        approval.approvalId != displayed.approvalId) {
      return false;
    }
    if (!approval.isPending || state.submittingApproval) return false;
    if (approval.isPastExpiry()) {
      _markApprovalExpiredLocally(approval.approvalId);
      return false;
    }
    if (!approval.allowedDecisions.contains(decision) ||
        (decision == 'allow_session' && !approval.canAllowSession)) {
      return false;
    }
    final gen = _generation;
    bool stillSubmitting() => _current(gen) && state.submittingApproval &&
        state.pendingApproval?.turnId == approval.turnId &&
        state.pendingApproval?.approvalId == approval.approvalId;
    state = state.copyWith(
      submittingApproval: true,
      submittingApprovalDecision: decision,
      clearError: true,
    );
    try {
      final data = await api.submitTurnApproval(
        approval.turnId,
        decision: decision,
        approvalId: approval.approvalId,
      );
      if (!_current(gen)) return false;
      final raw = data['approval'];
      if (raw is! Map || (raw['approval_id'] ?? raw['request_id']) != approval.approvalId ||
          raw['status'] != 'resolved') {
        throw const FormatException('未确认审批结果，请刷新核对');
      }
      _applyApprovalPayload(
        raw.cast<String, dynamic>(),
        fallbackTurnId: approval.turnId,
        resolvedEvent: true,
        nextPending: data['pending_approval'],
      );
      return true;
    } on TalariaApiException catch (e) {
      if (!stillSubmitting()) return false;
      if (e.statusCode == 404 || e.statusCode == 409) {
        _markApprovalExpiredLocally(approval.approvalId, reason: 'conflict');
        state = state.copyWith(
          submittingApproval: false,
          clearSubmittingApprovalDecision: true,
          error: e,
        );
        try {
          final latest = await _queryTurn(api, approval.turnId);
          if (_current(gen)) accept(latest);
        } catch (_) {}
        return false;
      }
      state = state.copyWith(
        submittingApproval: false,
        clearSubmittingApprovalDecision: true,
        error: e,
        errorPrefix: '提交审批失败',
      );
      return false;
    } catch (e) {
      if (stillSubmitting()) {
        state = state.copyWith(
          submittingApproval: false,
          clearSubmittingApprovalDecision: true,
          error: e,
          errorPrefix: '提交审批失败',
        );
      }
      return false;
    }
  }

  Future<Map<String, dynamic>> _queryTurn(TalariaApi api, int id) async {
    final before = state.pendingApproval;
    final snapshot = await api.turn(id);
    if (ref.mounted && !identical(before, state.pendingApproval)) {
      // A live event overtook this HTTP response. Keep terminal/message
      // updates but do not let an older null or prompt replace the Dock.
      return Map<String, dynamic>.of(snapshot)..remove('pending_approval');
    }
    return snapshot;
  }

  Future<void> refreshOnResume() async {
    expirePendingApprovalIfNeeded();
    final api = _api();
    if (api == null) return;
    final gen = _generation;
    final activeId = state.turns.firstOrNull;
    final epoch = ++_syncEpoch;
    _retryTimer?.cancel();
    _retryCount = 0;
    _refresh = null;
    api.resumeConnections();
    // A slow approval/status lookup must not delay the history delta.
    final sync = refresh();
    if (activeId != null) {
      try {
        final latest = await _queryTurn(api, activeId);
        if (_current(gen) && epoch == _syncEpoch) accept(latest);
      } catch (_) {}
    }
    await sync;
    if (_current(gen) && epoch == _syncEpoch &&
        state.activity == '等待恢复' && state.turns.isNotEmpty) {
      _subscribe();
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
    var turns = alreadyTracked ? state.turns : [...state.turns, turnId];
    if (status == 'running' && turns.length > 1 && turns.first != turnId) {
      // Server started this queued turn while previous turn's terminal event is still in flight;
      // ensure it sits directly behind turns[0] so it promotes next without demoting turns[0].
      turns = [turns.first, turnId, ...turns.skip(1).where((t) => t != turnId)];
    }
    final isQueued = turns.isNotEmpty && turns.first != turnId;

    if (incomingMessage != null) {
      if (isQueued && incomingMessage.isUser && incomingMessage.id == turnId) {
        _storeQueuedMessage(turnId, incomingMessage);
      } else {
        addIncomingMessage(incomingMessage, activeTurnId: turns.firstOrNull);
      }
    }
    if (incomingResult != null) {
      addIncomingMessage(incomingResult, activeTurnId: turns.firstOrNull);
    }

    if (alreadyTracked) {
      if (!_turnListEquals(turns, state.turns)) {
        state = state.copyWith(turns: turns);
      }
      _reconcileTurnApproval(data, turnId);
      if (state.activity == '等待恢复' && turnId == state.turns.first) _subscribe();
      return;
    }

    final start = turns.first == turnId;
    state = state.copyWith(turns: turns, streaming: true);
    _reconcileTurnApproval(data, turnId);
    if (start) _subscribe();
  }

  void _reconcileTurnApproval(Map<String, dynamic> data, int turnId) {
    if (!data.containsKey('pending_approval')) return;
    final rawPending = data['pending_approval'];
    final approvals = data['approvals'];
    if (approvals is List) {
      // Mark settled IDs before replaying the surviving prompt. It may have
      // been created earlier than the one displayed when the app went offline.
      for (final entry in approvals.whereType<Map>()) {
        if (entry['status'] != 'pending') {
          _applyApprovalPayload(
            entry.cast<String, dynamic>(),
            fallbackTurnId: turnId,
            resolvedEvent: true,
          );
        }
      }
    }
    if (rawPending is Map) {
      _applyApprovalPayload(
        rawPending.cast<String, dynamic>(),
        fallbackTurnId: turnId,
        resolvedEvent: false,
      );
    } else if (state.pendingApproval?.turnId == turnId && state.pendingApproval!.isPending) {
      _cancelApprovalTimers();
      state = state.copyWith(
        clearPendingApproval: true,
        submittingApproval: false,
        clearSubmittingApprovalDecision: true,
      );
    }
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
        nextMessages = _sorted(
          [...nextMessages, promoted],
          activeTurnId: turns.firstOrNull,
        );
      } else {
        nextMessages = _sorted(nextMessages, activeTurnId: turns.firstOrNull);
      }
    } else if (wasFirst) {
      nextMessages = _sorted(nextMessages, activeTurnId: null);
    }
    final clearApproval = state.pendingApproval?.turnId == id;
    if (clearApproval) _cancelApprovalTimers();
    state = state.copyWith(
      turns: turns,
      queuedMessages: nextQueued,
      messages: nextMessages,
      clearPendingApproval: clearApproval,
      submittingApproval: clearApproval ? false : state.submittingApproval,
      clearSubmittingApprovalDecision: clearApproval,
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
          if (state.activity == '正在恢复' || _recoverableError) {
            state = state.copyWith(activity: '', clearError: _recoverableError);
          }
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
            final rawApproval = data['approval'];
            if (rawApproval is Map) {
              _applyApprovalPayload(
                rawApproval.cast<String, dynamic>(),
                fallbackTurnId: id,
                resolvedEvent: false,
              );
            } else if (data.containsKey('approval') &&
                rawApproval == null &&
                state.pendingApproval?.turnId == id &&
                state.pendingApproval!.isPending) {
              _cancelApprovalTimers();
              state = state.copyWith(
                clearPendingApproval: true,
                submittingApproval: false,
                clearSubmittingApprovalDecision: true,
              );
            }
          } else if (['message.completed', 'message.failed', 'message.cancelled'].contains(frame.event)) {
            accept({
              ...data,
              'turn_id': id,
              'status': frame.event.substring('message.'.length),
            });
            return;
          } else {
            _frame(frame, turnId: id);
          }
        }
      } catch (_) {
        /* Query the original turn before reconnecting. */
      }
      if (!current()) return;
      state = state.copyWith(activity: '正在恢复');
      try {
        final result = await _queryTurn(api, id);
        if (!current()) return;
        accept(result);
        if (!current()) return;
        // A successful status lookup confirms the turn is still alive
        // even if a proxy keeps closing the event stream.
        failures = 0;
        state = state.copyWith(activity: '', clearError: _recoverableError);
      } catch (_) {
        if (!current()) return;
        failures++;
      }
      if (failures >= 3) {
        state = state.copyWith(streaming: false, activity: '等待恢复', syncError: true, error: '连接中断，回复可能仍在生成。请重新连接查看。');
        return;
      }
      await Future<void>.delayed(Duration(seconds: max(1, failures)));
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

  void _frame(SseFrame frame, {int? turnId}) {
    final data = frame.data;
    switch (frame.event) {
      case 'message.delta':
        state = state.copyWith(streamingText: state.streamingText + '${data['delta'] ?? ''}');
        break;
      case 'message.commentary':
        final text = '${data['text'] ?? ''}'.trim();
        if (text.isNotEmpty) state = state.copyWith(streamingCommentary: text);
        break;
      case 'turn.approval_required':
        final rawReq = data['approval'];
        if (rawReq is Map) {
          _applyApprovalPayload(
            rawReq.cast<String, dynamic>(),
            fallbackTurnId: turnId ?? (data['turn_id'] is int ? data['turn_id'] as int : null),
            resolvedEvent: false,
          );
        }
        break;
      case 'turn.approval_resolved':
        final rawRes = data['approval'];
        if (rawRes is Map) {
          _applyApprovalPayload(
            rawRes.cast<String, dynamic>(),
            fallbackTurnId: turnId ?? (data['turn_id'] is int ? data['turn_id'] as int : null),
            resolvedEvent: true,
            nextPending: data['pending_approval'],
          );
        }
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
          final acknowledged = await _queryTurn(api, known);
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
            final stopped = await _queryTurn(api, replacedId);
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
      if (_current(gen)) state = state.copyWith(error: e, errorPrefix: '发送未确认，请核对后重试');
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
      if (_current(gen)) state = state.copyWith(error: e is TimeoutException ? '指令超时，请先核对执行结果' : e);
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
          final status = await _queryTurn(api, id);
          if (_current(gen)) {
            accept(status);
            if (state.activity == '正在停止' && state.turns.firstOrNull == id) _subscribe();
          }
        } else if (state.activity == '正在停止') {
          state = state.copyWith(activity: '');
        }
      }
    } catch (e) {
      if (_current(gen)) state = state.copyWith(error: e, errorPrefix: '停止未确认', activity: '');
    }
  }

  Future<bool> reorderQueuedTurns(List<int> orderedQueuedIds) async {
    final api = _api();
    if (api == null || !api.queueControls || state.turns.length <= 2) return false;
    final active = state.turns.first;
    final currentQueued = state.turns.sublist(1);
    final currentQueuedSet = currentQueued.toSet();
    final nextQueued = <int>[];
    final seen = <int>{};
    for (final id in orderedQueuedIds) {
      if (currentQueuedSet.contains(id) && seen.add(id)) {
        nextQueued.add(id);
      }
    }
    for (final id in currentQueued) {
      if (seen.add(id)) nextQueued.add(id);
    }
    if (_turnListEquals(nextQueued, currentQueued)) return true;

    final gen = _generation;
    final previousTurns = List<int>.of(state.turns);
    final revision = ++_queueRevision;
    state = state.copyWith(turns: [active, ...nextQueued], clearError: true);
    try {
      final data = await api.reorderTurns(nextQueued);
      if (!_current(gen)) return false;
      if (revision == _queueRevision) _applyQueueOrderPayload(data);
      return true;
    } catch (e) {
      if (_current(gen) && revision == _queueRevision) {
        _queueRevision++;
        if (state.turns.length > 1) {
          final currentActive = state.turns.first;
          final liveQueued = state.turns.sublist(1);
          final liveQueuedSet = liveQueued.toSet();
          final restored = <int>[
            for (final id in previousTurns.skip(1))
              if (liveQueuedSet.contains(id)) id,
            for (final id in liveQueued)
              if (!previousTurns.contains(id)) id,
          ];
          state = state.copyWith(turns: [currentActive, ...restored], error: e, errorPrefix: '调整排队顺序失败');
        } else {
          state = state.copyWith(error: e, errorPrefix: '调整排队顺序失败');
        }
      }
      return false;
    }
  }

  Future<bool> sendQueuedTurnNow(int turnId) async {
    final api = _api();
    if (api == null || !api.queueControls) return false;
    if (!state.queuedTurnIds.contains(turnId)) return false;
    final gen = _generation;
    final previousActive = state.turns.first;
    state = state.copyWith(clearError: true);
    try {
      final data = await api.sendQueuedTurnNow(turnId);
      if (!_current(gen)) return false;

      // Move target turn to the front of the queue so it promotes immediately when active finishes.
      if (state.turns.length > 1 &&
          state.turns.first != turnId &&
          state.turns.contains(turnId)) {
        final promotedQueue = [
          state.turns.first,
          turnId,
          ...state.turns.skip(1).where((t) => t != turnId),
        ];
        if (!_turnListEquals(promotedQueue, state.turns)) {
          _queueRevision++;
          state = state.copyWith(turns: promotedQueue);
        }
      }

      _applyQueueOrderPayload(data);

      final responseTurnId = data['turn_id'] is int
          ? data['turn_id'] as int
          : (data['turn_id'] is num ? (data['turn_id'] as num).toInt() : null);
      final responseStatus = data['status'] as String?;

      if (responseTurnId == turnId && responseStatus == 'running') {
        if (state.turns.firstOrNull == previousActive &&
            previousActive != turnId &&
            !_ended.contains(previousActive)) {
          try {
            final prev = await _queryTurn(api, previousActive);
            if (!_current(gen)) return false;
            accept(prev);
          } catch (_) {}
          if (_current(gen) &&
              state.turns.firstOrNull == previousActive &&
              !_ended.contains(previousActive)) {
            _finish(previousActive);
          }
        }
        if (_current(gen)) accept(data);
        return true;
      }

      if (responseTurnId != null && responseStatus != null) {
        accept(data);
      }

      if (_current(gen) &&
          state.turns.firstOrNull == previousActive &&
          previousActive != turnId &&
          !_ended.contains(previousActive)) {
        try {
          final prev = await _queryTurn(api, previousActive);
          if (_current(gen)) {
            final prevStatus = prev['status'];
            if (['failed', 'cancelled', 'completed'].contains(prevStatus)) {
              accept(prev);
            }
          }
        } catch (_) {
          // Wait for realtime SSE/WS events to complete the turn transition.
        }
      }
      return true;
    } catch (e) {
      if (_current(gen)) state = state.copyWith(error: e, errorPrefix: '立即发送失败');
      return false;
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

