import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api_client.dart';
import '../../../core/config.dart';
import '../../../core/db/app_database.dart';
import '../../../core/error_format.dart';
import '../../../core/models.dart';
import '../../../core/state/app_providers.dart';
import '../../chat/state/chat_controller.dart';

class FeedState {
  const FeedState({
    this.generation = 0,
    this.items = const [],
    this.unreadCount = 0,
    this.loading = false,
    this.error,
    this.errorDetail,
  });

  final int generation;
  final List<FeedItem> items;
  final int unreadCount;
  final bool loading;
  final String? error;
  final String? errorDetail;

  FeedState copyWith({
    int? generation,
    List<FeedItem>? items,
    int? unreadCount,
    bool? loading,
    Object? error,
    String? errorPrefix,
    bool clearError = false,
  }) {
    return FeedState(
      generation: generation ?? this.generation,
      items: items ?? this.items,
      unreadCount: unreadCount ?? this.unreadCount,
      loading: loading ?? this.loading,
      error: clearError
          ? null
          : error == null
          ? this.error
          : formatUserError(error, prefix: errorPrefix),
      errorDetail: clearError ? null : error?.toString() ?? errorDetail,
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
    if (api != null) return connectionCacheKey(api.config.baseUrl, api.config.token);
    final cfg = ref.read(configProvider);
    return connectionCacheKey(cfg.baseUrl, cfg.token);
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
    final serverKey = connectionCacheKey(api.config.baseUrl, api.config.token);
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
        state = state.copyWith(loading: false, error: preserveError && state.error != null ? null : e);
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
    final serverKey = connectionCacheKey(api.config.baseUrl, api.config.token);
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
      if (_current(gen)) state = state.copyWith(error: e);
    } finally {
      _endItemMutation(item.id, gen);
    }
  }

  Future<void> markReadBatch(
    Iterable<int> itemIds, {
    int? expectedGeneration,
  }) async {
    if (expectedGeneration != null && expectedGeneration != _generation) return;
    final api = _api();
    if (api == null) return;
    final gen = _generation;
    final serverKey = connectionCacheKey(api.config.baseUrl, api.config.token);
    final wanted = itemIds.toSet();
    final unreadIds = state.items
        .where((item) => wanted.contains(item.id) && !item.isRead)
        .map((item) => item.id)
        .toList(growable: false);
    if (unreadIds.isEmpty) return;
    for (final id in unreadIds) {
      _beginItemMutation(id);
    }
    final readSet = unreadIds.toSet();
    final nextItems = state.items
        .map((item) => readSet.contains(item.id)
            ? item.copyWith(isRead: true)
            : item)
        .toList(growable: false);
    final optimisticUnread = nextItems.where((item) => !item.isRead).length;
    state = state.copyWith(items: nextItems, unreadCount: optimisticUnread);
    _scheduleCache(
      FeedPage(items: nextItems, unreadCount: optimisticUnread),
      gen,
      serverKey,
    );
    try {
      // The response count is a snapshot that can arrive after newer writes.
      // Keep the badge and cache derived from the same visible items.
      final unread = await api.markFeedReadBatch(unreadIds);
      if (_current(gen) && unread != state.unreadCount) {
        _refreshNeededAfterMutations = true;
      }
    } catch (_) {
      // Passive reads are best-effort. Reconcile on the next regular refresh.
    } finally {
      for (final id in unreadIds) {
        _endItemMutation(id, gen);
      }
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
    final serverKey = connectionCacheKey(api.config.baseUrl, api.config.token);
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
            state = state.copyWith(error: e);
            if (e.statusCode == 409) _refreshNeededAfterMutations = true;
          }
          return false;
        } catch (e) {
          if (_current(gen)) state = state.copyWith(error: e);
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
    final serverKey = connectionCacheKey(api.config.baseUrl, api.config.token);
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
              state = state.copyWith(error: e);
              if (e.statusCode == 409) _refreshNeededAfterMutations = true;
            }
            return false;
          } catch (e) {
            if (_current(gen)) state = state.copyWith(error: e);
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
    final serverKey = connectionCacheKey(api.config.baseUrl, api.config.token);
    const fields = {'is_starred'};
    final opSeq = _beginItemMutation(item.id);
    try {
      final updated = await api.patchFeed(item.id, {'is_starred': !item.isStarred});
      if (!_current(gen)) return;
      _applyFieldMutation(updated, opSeq: opSeq, ownedFields: fields, gen: gen, serverKey: serverKey);
    } catch (e) {
      if (_current(gen)) state = state.copyWith(error: e);
    } finally {
      _endItemMutation(item.id, gen);
    }
  }

  Future<void> archive(FeedItem item, {int? expectedGeneration}) async {
    if (expectedGeneration != null && expectedGeneration != _generation) return;
    final api = _api();
    if (api == null) return;
    final gen = _generation;
    final serverKey = connectionCacheKey(api.config.baseUrl, api.config.token);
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
      if (_current(gen)) state = state.copyWith(error: e);
    } finally {
      _endItemMutation(item.id, gen);
    }
  }
}

final feedControllerProvider = NotifierProvider<FeedController, FeedState>(FeedController.new);

