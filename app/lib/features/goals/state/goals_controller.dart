import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api_client.dart';
import '../../../core/config.dart';
import '../../../core/db/app_database.dart';
import '../../../core/error_format.dart';
import '../../../core/models.dart';
import '../../../core/state/app_providers.dart';

class GoalsState {
  const GoalsState({
    this.generation = 0,
    this.filter = 'active',
    this.items = const [],
    this.archivedItems = const [],
    this.activeCount = 0,
    this.archivedCount = 0,
    this.loading = false,
    this.archivedLoading = false,
    this.archivedError,
    this.error,
    this.errorDetail,
    this.details = const {},
  });

  final int generation;
  final String filter;
  final List<GoalItem> items;
  final List<GoalItem> archivedItems;
  final int activeCount;
  final int archivedCount;
  final bool loading;
  final bool archivedLoading;
  final String? archivedError;
  final String? error;
  final String? errorDetail;
  final Map<int, GoalDetail> details;

  GoalsState copyWith({
    int? generation,
    String? filter,
    List<GoalItem>? items,
    List<GoalItem>? archivedItems,
    int? activeCount,
    int? archivedCount,
    bool? loading,
    bool? archivedLoading,
    String? archivedError,
    bool clearArchivedError = false,
    Object? error,
    String? errorPrefix,
    bool clearError = false,
    Map<int, GoalDetail>? details,
  }) {
    return GoalsState(
      generation: generation ?? this.generation,
      filter: filter ?? this.filter,
      items: items ?? this.items,
      archivedItems: archivedItems ?? this.archivedItems,
      activeCount: activeCount ?? this.activeCount,
      archivedCount: archivedCount ?? this.archivedCount,
      loading: loading ?? this.loading,
      archivedLoading: archivedLoading ?? this.archivedLoading,
      archivedError: clearArchivedError ? null : (archivedError ?? this.archivedError),
      error: clearError
          ? null
          : error == null
          ? this.error
          : formatUserError(error, prefix: errorPrefix),
      errorDetail: clearError ? null : error?.toString() ?? errorDetail,
      details: details ?? this.details,
    );
  }
}

int _goalActivityMs(GoalItem item) {
  final raw = item.sortedActivityAt;
  if (raw == null) return 0;
  return DateTime.tryParse(raw)?.millisecondsSinceEpoch ?? 0;
}

List<GoalItem> _sortedGoals(List<GoalItem> items) {
  final sorted = List<GoalItem>.of(items);
  sorted.sort((a, b) {
    final byTime = _goalActivityMs(b).compareTo(_goalActivityMs(a));
    if (byTime != 0) return byTime;
    return b.id.compareTo(a.id);
  });
  return sorted;
}

class GoalsController extends Notifier<GoalsState> {
  void clearError() => state = state.copyWith(clearError: true);
  bool _initialized = false;
  int _generation = 0;
  int _refreshSeq = 0;
  int _archiveSeq = 0;
  Future<void>? _activeRefresh;
  final Set<int> _loadingMore = {};

  @override
  GoalsState build() => const GoalsState();

  bool _current(int gen) => ref.mounted && gen == _generation;
  TalariaApi? _api() => ref.read(apiProvider);
  AppDatabase? _db() => ref.read(databaseProvider);
  String _serverKey() {
    final api = _api();
    if (api != null) {
      return connectionCacheKey(api.config.baseUrl, api.config.token);
    }
    final cfg = ref.read(configProvider);
    return connectionCacheKey(cfg.baseUrl, cfg.token);
  }

  Future<void> waitForIdle() async {
    while (_activeRefresh != null) {
      await _activeRefresh;
    }
  }

  Future<void> resetAndLoad() async {
    _initialized = false;
    _generation++;
    _refreshSeq = 0;
    _activeRefresh = null;
    _loadingMore.clear();
    state = GoalsState(generation: _generation);
    await initialize();
  }

  Future<void> initialize() async {
    if (_initialized) return;
    if (!ref.read(configProvider).isConfigured) return;
    _initialized = true;
    final gen = _generation;
    final serverKey = _serverKey();
    if (state.items.isEmpty && ref.read(cacheEnabledProvider)) {
      final db = _db();
      if (db != null) {
        try {
          final cached = await db.readCachedGoals(
            status: state.filter,
            serverKey: serverKey,
          );
          if (_current(gen) &&
              state.items.isEmpty &&
              (cached.items.isNotEmpty ||
                  cached.activeCount > 0 ||
                  cached.archivedCount > 0)) {
            state = state.copyWith(
              items: cached.items,
              activeCount: cached.activeCount,
              archivedCount: cached.archivedCount,
            );
          }
        } catch (_) {}
      }
    }
    if (_current(gen)) await refresh();
  }

  Future<void> setFilter(String status) async {
    if (status == state.filter) return;
    final gen = _generation;
    final serverKey = _serverKey();
    var cached = const GoalsList();
    if (ref.read(cacheEnabledProvider)) {
      final db = _db();
      if (db != null) {
        try {
          cached = await db.readCachedGoals(status: status, serverKey: serverKey);
        } catch (_) {}
      }
    }
    if (!_current(gen)) return;
    state = state.copyWith(
      filter: status,
      items: cached.items,
      activeCount: cached.activeCount > 0 || cached.items.isNotEmpty
          ? cached.activeCount
          : state.activeCount,
      archivedCount: cached.archivedCount > 0 || cached.items.isNotEmpty
          ? cached.archivedCount
          : state.archivedCount,
      loading: cached.items.isEmpty,
      clearError: true,
    );
    await refresh();
  }

  Future<void> loadArchived() async {
    final gen = _generation;
    final seq = ++_archiveSeq;
    bool current() => _current(gen) && seq == _archiveSeq;
    final serverKey = _serverKey();
    state = state.copyWith(archivedLoading: true, clearArchivedError: true);
    if (state.archivedItems.isEmpty && ref.read(cacheEnabledProvider)) {
      final db = _db();
      if (db != null) {
        try {
          final cached = await db.readCachedGoals(
            status: 'archived',
            serverKey: serverKey,
          );
          if (current() && cached.items.isNotEmpty) {
            state = state.copyWith(
              archivedItems: cached.items,
              archivedCount: cached.archivedCount > 0
                  ? cached.archivedCount
                  : cached.items.length,
            );
          }
        } catch (_) {}
      }
    }
    if (!current()) return;
    try {
      final api = _api();
      if (api == null) throw StateError('尚未连接服务器');
      final result = await api.getGoals(status: 'archived');
      if (!current()) return;
      state = state.copyWith(
        archivedItems: result.items,
        activeCount: result.activeCount > 0 || state.items.isEmpty
            ? result.activeCount
            : state.activeCount,
        archivedCount: result.archivedCount > 0 || result.items.isEmpty
            ? result.archivedCount
            : result.items.length,
        archivedLoading: false,
        clearArchivedError: true,
      );
      await _cacheGoals(result, 'archived', serverKey, gen);
    } catch (e) {
      if (current()) {
        state = state.copyWith(archivedLoading: false, archivedError: formatUserError(e));
      }
    }
  }

  // Apply the mutation to the persisted list even if this session has never
  // opened the archive. A partial in-memory list must not replace other rows.
  Future<void> _syncArchiveCache(
    List<GoalItem> Function(List<GoalItem>) apply, {
    (int, int)? deletedLog,
  }) async {
    final gen = _generation;
    final serverKey = _serverKey();
    final retry = state.archivedLoading;
    final seq = ++_archiveSeq;
    try {
      if (!ref.read(cacheEnabledProvider)) return;
      final db = _db();
      if (db == null) return;
      await db.transaction(() async {
        final cached = await db.readCachedGoals(status: 'archived', serverKey: serverKey);
        if (!_current(gen)) return;
        final items = apply(cached.items);
        if (deletedLog != null) {
          final (goalId, logId) = deletedLog;
          // The log may also appear on its parent's cached timeline, even
          // when neither detail has been opened in this session.
          final ids = {
            goalId,
            for (final goal in [...cached.items, ...state.items])
              if (goal.subgoals.any((sub) => sub.id == goalId)) goal.id,
          };
          for (final id in ids) {
            final detail = await db.readCachedGoalDetail(id, serverKey: serverKey);
            if (detail == null) continue;
            await db.cacheGoalDetail(
              _removeDetailLog(detail, goalId, logId),
              serverKey: serverKey,
            );
          }
          if (!_current(gen)) return;
        }
        await db.cacheGoals(
          GoalsList(items: items, activeCount: state.activeCount, archivedCount: items.length),
          status: 'archived',
          serverKey: serverKey,
        );
      });
    } catch (_) {
      // Cache failures must not undo a confirmed server mutation.
    } finally {
      if (retry && _current(gen) && seq == _archiveSeq && state.archivedLoading) {
        unawaited(loadArchived());
      }
    }
  }

  Future<void> refresh({bool preserveError = false}) {
    final future = _runRefresh(preserveError: preserveError);
    _activeRefresh = future;
    future.whenComplete(() {
      if (identical(_activeRefresh, future)) _activeRefresh = null;
    });
    return future;
  }

  Future<void> _runRefresh({required bool preserveError}) async {
    final api = _api();
    if (api == null) return;
    final gen = _generation;
    final filter = state.filter;
    final serverKey = _serverKey();
    final reqSeq = ++_refreshSeq;
    if (state.items.isEmpty && !state.loading) {
      state = state.copyWith(loading: true);
    }
    try {
      final result = await api.getGoals(status: filter);
      if (!_current(gen) || reqSeq < _refreshSeq || state.filter != filter) return;
      state = state.copyWith(
        items: result.items,
        activeCount: result.activeCount,
        archivedCount: result.archivedCount,
        loading: false,
        clearError: !preserveError,
      );
      await _cacheGoals(result, filter, serverKey, gen);
    } catch (e) {
      if (_current(gen) && reqSeq == _refreshSeq) {
        state = state.copyWith(loading: false, error: preserveError && state.error != null ? null : e);
      }
    }
  }

  Future<void> _cacheGoals(
    GoalsList result,
    String filter,
    String serverKey,
    int gen,
  ) async {
    if (!_current(gen) || !ref.read(cacheEnabledProvider)) return;
    final db = _db();
    if (db == null) return;
    try {
      await db.cacheGoals(result, status: filter, serverKey: serverKey);
    } catch (_) {}
  }

  Future<void> _cacheDetail(
    GoalDetail detail,
    String serverKey,
    int gen,
  ) async {
    if (!_current(gen) || !ref.read(cacheEnabledProvider)) return;
    final db = _db();
    if (db == null) return;
    try {
      await db.cacheGoalDetail(detail, serverKey: serverKey);
    } catch (_) {}
  }

  Future<void> loadDetail(int goalId, {bool refreshDetail = true, bool reportFailure = false}) async {
    final gen = _generation;
    final serverKey = _serverKey();
    if (!state.details.containsKey(goalId) &&
        ref.read(cacheEnabledProvider)) {
      final db = _db();
      if (db != null) {
        try {
          final cached = await db.readCachedGoalDetail(
            goalId,
            serverKey: serverKey,
          );
          if (_current(gen) &&
              cached != null &&
              !state.details.containsKey(goalId)) {
            state = state.copyWith(
              details: {...state.details, goalId: cached},
            );
          }
        } catch (_) {}
      }
    }
    if (!refreshDetail) return;
    final api = _api();
    if (api == null) {
      if (reportFailure) throw Exception('请先配置服务器');
      return;
    }
    try {
      final response = await api.getGoal(goalId);
      if (!_current(gen)) return;
      // Detail responses carry logs instead of the list endpoint's recent_logs.
      final detail = response.copyWith(
        goal: response.goal.copyWith(
          recentLogs: response.logs.take(2).toList(growable: false),
        ),
      );
      final details = Map<int, GoalDetail>.from(state.details)
        ..[goalId] = detail;
      var items = state.items;
      if (detail.goal.parentId == null) {
        items = _applyGoalToList(items, detail.goal, state.filter);
      }
      state = state.copyWith(details: details, items: items);
      await _cacheDetail(detail, serverKey, gen);
    } catch (e) {
      if (_current(gen) && reportFailure) rethrow;
    }
  }

  Future<void> loadMoreLogs(int goalId) async {
    if (_loadingMore.contains(goalId)) return;
    final detail = state.details[goalId];
    if (detail == null || !detail.hasMore) return;
    final api = _api();
    if (api == null) return;
    _loadingMore.add(goalId);
    final gen = _generation;
    final serverKey = _serverKey();
    try {
      final cursor = detail.logs.isNotEmpty ? detail.logs.last : null;
      final page = await api.getGoal(
        goalId,
        beforeId: cursor?.id,
        beforeCreatedAt: cursor?.createdAt,
      );
      if (!_current(gen)) return;
      final current = state.details[goalId];
      if (current == null) return;
      final existingIds = current.logs.map((log) => log.id).toSet();
      final merged = [
        ...current.logs,
        ...page.logs.where((log) => !existingIds.contains(log.id)),
      ];
      final updated = current.copyWith(
        goal: page.goal,
        logs: merged,
        hasMore: page.hasMore,
      );
      state = state.copyWith(
        details: {...state.details, goalId: updated},
      );
      await _cacheDetail(updated, serverKey, gen);
    } catch (e) {
      if (_current(gen)) rethrow;
    } finally {
      _loadingMore.remove(goalId);
    }
  }

  List<GoalItem> _applyGoalToList(
    List<GoalItem> items,
    GoalItem goal,
    String filter,
  ) {
    if (goal.parentId == null) {
      final next = List<GoalItem>.of(items);
      final index = next.indexWhere((item) => item.id == goal.id);
      final matchesFilter = (filter == 'active' && goal.isActive) ||
          ((filter == 'archived' || filter == 'completed') && goal.isArchived);
      if (index >= 0) {
        if (matchesFilter) {
          final existing = next[index];
          next[index] = goal.recentLogs.isEmpty && existing.recentLogs.isNotEmpty
              ? goal.copyWith(
                  recentLogs: existing.recentLogs,
                  latestLog: goal.latestLog ?? existing.latestLog,
                )
              : goal;
        } else {
          next.removeAt(index);
        }
      } else if (matchesFilter) {
        next.add(goal);
      }
      return _sortedGoals(next);
    }
    return items.map((item) {
      if (item.id != goal.parentId) return item;
      final subgoals = List<GoalItem>.of(item.subgoals);
      final index = subgoals.indexWhere((sub) => sub.id == goal.id);
      if (index >= 0) {
        subgoals[index] = goal;
      } else {
        subgoals.add(goal);
      }
      return item.copyWith(subgoals: subgoals);
    }).toList();
  }

  Map<int, GoalDetail> _applyGoalToDetails(
    Map<int, GoalDetail> details,
    GoalItem goal,
  ) {
    final next = Map<int, GoalDetail>.from(details);
    final own = next[goal.id];
    if (own != null) {
      final merged = goal.parentId == null && goal.subgoals.isEmpty
          ? goal.copyWith(subgoals: own.goal.subgoals)
          : goal;
      next[goal.id] = own.copyWith(goal: merged);
    }
    if (goal.parentId != null) {
      final parent = next[goal.parentId];
      if (parent != null) {
        final subgoals = List<GoalItem>.of(parent.goal.subgoals);
        final index = subgoals.indexWhere((sub) => sub.id == goal.id);
        if (index >= 0) {
          subgoals[index] = goal;
        } else {
          subgoals.add(goal);
        }
        next[goal.parentId!] = parent.copyWith(
          goal: parent.goal.copyWith(subgoals: subgoals),
        );
      }
    }
    return next;
  }

  Future<GoalItem> createGoal({
    required String title,
    String description = '',
    int? parentId,
    bool allowProactive = true,
  }) async {
    final api = _api();
    if (api == null) throw StateError('尚未连接服务器');
    final goal = await api.createGoal(
      title: title,
      description: description,
      parentId: parentId,
      allowProactive: allowProactive,
    );
    if (!ref.mounted) return goal;
    if (parentId != null && state.details.containsKey(parentId)) {
      await loadDetail(parentId);
    }
    await refresh(preserveError: true);
    return goal;
  }

  Future<GoalItem> updateGoal(
    int goalId,
    Map<String, dynamic> changes,
  ) async {
    final api = _api();
    if (api == null) throw StateError('尚未连接服务器');
    final gen = _generation;
    final goal = await api.patchGoal(goalId, changes);
    if (!_current(gen)) return goal;
    final nextItems = _applyGoalToList(state.items, goal, state.filter);
    final nextArchived = _applyGoalToList(state.archivedItems, goal, 'archived');
    state = state.copyWith(
      items: nextItems,
      archivedItems: nextArchived,
      details: _applyGoalToDetails(state.details, goal),
    );
    await _syncArchiveCache((items) => _applyGoalToList(items, goal, 'archived'));
    if (!_current(gen)) return goal;
    if (state.details.containsKey(goalId)) {
      await loadDetail(goalId);
    } else if (goal.parentId != null &&
        state.details.containsKey(goal.parentId)) {
      await loadDetail(goal.parentId!);
    }
    await refresh(preserveError: true);
    if (state.archivedItems.isNotEmpty || goal.isArchived) {
      unawaited(loadArchived());
    }
    return goal;
  }

  Future<void> deleteGoal(int goalId) async {
    final api = _api();
    if (api == null) throw StateError('尚未连接服务器');
    final gen = _generation;
    final result = await api.deleteGoal(goalId);
    if (!_current(gen)) return;
    final deletion = {...result, 'goal_id': goalId};
    state = _applyGoalDeletion(state, deletion);
    await _syncArchiveDeletion(deletion);
    if (!_current(gen)) return;
    _schedulePersistCache();
    await refresh(preserveError: true);
  }

  Future<void> _syncArchiveDeletion(Map<String, dynamic> deletion) =>
      _syncArchiveCache((items) => _applyGoalDeletion(
            GoalsState(archivedItems: items),
            deletion,
          ).archivedItems);

  GoalsState _applyGoalDeletion(GoalsState current, Map<String, dynamic> payload) {
    final rawIds = payload['deleted_goal_ids'];
    final ids = <int>{};
    for (final raw in [payload['goal_id'], if (rawIds is List) ...rawIds]) {
      final id = raw is num ? raw.toInt() : int.tryParse('$raw');
      if (id != null) ids.add(id);
    }

    GoalItem prune(GoalItem goal, List<GoalLog> remaining) {
      final removed = goal.subgoals.where((sub) => ids.contains(sub.id));
      final lostLatest = ids.contains(goal.latestLog?.goalId);
      final lostRecent = goal.recentLogs.any((log) => ids.contains(log.goalId));
      if (removed.isEmpty && !lostLatest && !lostRecent) return goal;
      final count = removed.fold<int>(0, (sum, sub) => sum + sub.logCount);
      final nextRecent = remaining.isNotEmpty
          ? remaining.take(2).toList(growable: false)
          : goal.recentLogs
              .where((log) => !ids.contains(log.goalId))
              .take(2)
              .toList(growable: false);
      return goal.copyWith(
        subgoals: goal.subgoals.where((sub) => !ids.contains(sub.id)).toList(),
        logCount: count > goal.logCount ? 0 : goal.logCount - count,
        latestLog: lostLatest ? (nextRecent.firstOrNull ?? remaining.firstOrNull) : null,
        clearLatestLog: lostLatest && nextRecent.isEmpty && remaining.isEmpty,
        recentLogs: nextRecent,
        clearRecentLogs: nextRecent.isEmpty,
      );
    }

    final details = <int, GoalDetail>{};
    for (final entry in current.details.entries) {
      if (ids.contains(entry.key)) continue;
      final detail = entry.value;
      final logs = detail.logs.where((log) => !ids.contains(log.goalId)).toList();
      details[entry.key] = detail.copyWith(
        goal: prune(detail.goal, logs),
        logs: logs,
      );
    }
    final activeCount = payload['active_count'];
    final archivedCount = payload['archived_count'];
    final nextArchivedItems = [
      for (final item in current.archivedItems)
        if (!ids.contains(item.id)) prune(item, details[item.id]?.logs ?? const []),
    ];
    return current.copyWith(
      items: [
        for (final item in current.items)
          if (!ids.contains(item.id)) prune(item, details[item.id]?.logs ?? const []),
      ],
      archivedItems: nextArchivedItems,
      details: details,
      activeCount: activeCount is num ? activeCount.toInt() : null,
      archivedCount: archivedCount is num
          ? archivedCount.toInt()
          : (current.archivedItems.length != nextArchivedItems.length
              ? (current.archivedCount -
                      (current.archivedItems.length - nextArchivedItems.length))
                  .clamp(0, 999999)
              : null),
    );
  }

  bool _detailIncludesGoal(GoalDetail detail, int goalId) =>
      detail.goal.id == goalId ||
      detail.goal.subgoals.any((sub) => sub.id == goalId);

  GoalItem _appendLogToGoal(GoalItem goal, GoalLog log) {
    final nextRecent = [
      log,
      ...goal.recentLogs.where((entry) => entry.id != log.id),
    ].take(2).toList(growable: false);
    var next = goal.copyWith(
      logCount: goal.logCount + 1,
      latestLog: log,
      recentLogs: nextRecent,
      lastActivityAt: log.createdAt,
    );
    if (goal.id != log.goalId) {
      final subgoals = goal.subgoals.map((sub) {
        if (sub.id != log.goalId) return sub;
        return sub.copyWith(
          logCount: sub.logCount + 1,
          latestLog: log,
          recentLogs: [log, ...sub.recentLogs.where((e) => e.id != log.id)]
              .take(2)
              .toList(growable: false),
          lastActivityAt: log.createdAt,
        );
      }).toList(growable: false);
      next = next.copyWith(subgoals: subgoals);
    }
    return next;
  }

  GoalsState _applyLogCreated(GoalsState current, GoalLog log) {
    final details = Map<int, GoalDetail>.from(current.details);
    details.forEach((key, detail) {
      if (!_detailIncludesGoal(detail, log.goalId)) return;
      if (detail.logs.any((existing) => existing.id == log.id)) return;
      details[key] = detail.copyWith(
        goal: _appendLogToGoal(detail.goal, log),
        logs: [log, ...detail.logs],
      );
    });
    final items = current.items.map((item) {
      if (item.id != log.goalId &&
          !item.subgoals.any((sub) => sub.id == log.goalId)) {
        return item;
      }
      return _appendLogToGoal(item, log);
    }).toList();
    return current.copyWith(details: details, items: _sortedGoals(items));
  }

  GoalsState _applyLogUpdated(GoalsState current, GoalLog log) {
    final details = Map<int, GoalDetail>.from(current.details);
    details.forEach((key, detail) {
      var changed = false;
      final logs = detail.logs.map((entry) {
        if (entry.id != log.id) return entry;
        changed = true;
        return log;
      }).toList(growable: false);
      var goal = detail.goal;
      if (goal.latestLog?.id == log.id) {
        goal = goal.copyWith(latestLog: log);
        changed = true;
      }
      if (detail.goal.id != log.goalId &&
          detail.goal.subgoals.any((sub) => sub.id == log.goalId)) {
        final subgoals = detail.goal.subgoals.map((sub) {
          if (sub.id != log.goalId) return sub;
          return sub.copyWith(latestLog: log);
        }).toList(growable: false);
        goal = goal.copyWith(subgoals: subgoals);
        changed = true;
      }
      if (changed) {
        details[key] = detail.copyWith(goal: goal, logs: logs);
      }
    });
    final items = current.items.map((item) {
      var changed = false;
      var latestLog = item.latestLog;
      if (latestLog?.id == log.id) {
        latestLog = log;
        changed = true;
      }
      var subgoals = item.subgoals;
      if (item.subgoals.any((sub) => sub.id == log.goalId)) {
        subgoals = item.subgoals.map((sub) {
          if (sub.id != log.goalId || sub.latestLog?.id != log.id) return sub;
          changed = true;
          return sub.copyWith(latestLog: log);
        }).toList(growable: false);
      }
      if (!changed) return item;
      return item.copyWith(latestLog: latestLog, subgoals: subgoals);
    }).toList();
    return current.copyWith(details: details, items: items);
  }

  GoalItem _removeLog(
    GoalItem goal,
    int goalId,
    int logId, {
    List<GoalLog>? remaining,
    bool removedFromDetail = false,
  }) {
    if (goal.id != goalId && !goal.subgoals.any((sub) => sub.id == goalId)) {
      return goal;
    }
    final removed = removedFromDetail ||
        goal.latestLog?.id == logId ||
        goal.recentLogs.any((log) => log.id == logId);
    final recent = (remaining ?? goal.recentLogs)
        .where((log) => log.id != logId)
        .take(2)
        .toList(growable: false);
    return goal.copyWith(
      logCount: removed && goal.logCount > 0 ? goal.logCount - 1 : goal.logCount,
      recentLogs: recent,
      latestLog: recent.firstOrNull,
      clearLatestLog: recent.isEmpty,
      subgoals: [
        for (final sub in goal.subgoals)
          if (sub.id == goalId) _removeLog(sub, goalId, logId) else sub,
      ],
    );
  }

  Future<void> _syncArchiveLogDeletion(int goalId, int logId) =>
      _syncArchiveCache(
        (items) => [for (final item in items) _removeLog(item, goalId, logId)],
        deletedLog: (goalId, logId),
      );

  GoalDetail _removeDetailLog(GoalDetail detail, int goalId, int logId) {
    final logs = detail.logs.where((log) => log.id != logId).toList(growable: false);
    return detail.copyWith(
      goal: _removeLog(
        detail.goal,
        goalId,
        logId,
        remaining: logs,
        removedFromDetail: logs.length != detail.logs.length,
      ),
      logs: logs,
    );
  }

  GoalsState _applyLogDeleted(GoalsState current, int goalId, int logId) {
    final details = Map<int, GoalDetail>.from(current.details);
    details.forEach((key, detail) {
      if (!_detailIncludesGoal(detail, goalId)) return;
      details[key] = _removeDetailLog(detail, goalId, logId);
    });
    GoalItem prune(GoalItem item) => _removeLog(
          item,
          goalId,
          logId,
          remaining: details[item.id]?.logs,
        );
    return current.copyWith(
      details: details,
      items: current.items.map(prune).toList(),
      archivedItems: current.archivedItems.map(prune).toList(),
    );
  }

  void _schedulePersistCache() {
    if (!ref.read(cacheEnabledProvider)) return;
    final gen = _generation;
    final serverKey = _serverKey();
    final filter = state.filter;
    final result = GoalsList(
      items: state.items,
      activeCount: state.activeCount,
      archivedCount: state.archivedCount,
    );
    final details = List<GoalDetail>.of(state.details.values);
    unawaited(() async {
      if (!_current(gen) || state.filter != filter) return;
      final db = _db();
      if (db == null) return;
      try {
        await db.cacheGoals(result, status: filter, serverKey: serverKey);
        for (final detail in details) {
          await db.cacheGoalDetail(detail, serverKey: serverKey);
        }
      } catch (_) {}
    }());
  }

  Future<GoalLog> addGoalLog(
    int goalId, {
    required String contentMd,
    String entryType = 'note',
  }) async {
    final api = _api();
    if (api == null) throw StateError('尚未连接服务器');
    final log = await api.createGoalLog(
      goalId,
      contentMd: contentMd,
      entryType: entryType,
    );
    if (!ref.mounted) return log;
    state = _applyLogCreated(state, log);
    _schedulePersistCache();
    await refresh(preserveError: true);
    return log;
  }

  Future<GoalLog> updateGoalLog(
    int goalId,
    int logId, {
    String? contentMd,
    String? entryType,
  }) async {
    final api = _api();
    if (api == null) throw StateError('尚未连接服务器');
    final log = await api.patchGoalLog(
      goalId,
      logId,
      contentMd: contentMd,
      entryType: entryType,
    );
    if (!ref.mounted) return log;
    state = _applyLogUpdated(state, log);
    _schedulePersistCache();
    await refresh(preserveError: true);
    return log;
  }

  Future<void> deleteGoalLog(int goalId, int logId) async {
    final api = _api();
    if (api == null) throw StateError('尚未连接服务器');
    final gen = _generation;
    await api.deleteGoalLog(goalId, logId);
    if (!_current(gen)) return;
    state = _applyLogDeleted(state, goalId, logId);
    await _syncArchiveLogDeletion(goalId, logId);
    if (!_current(gen)) return;
    _schedulePersistCache();
    await refresh(preserveError: true);
  }

  void applyRealtimeEvent(Map<String, dynamic> envelope) {
    if (!ref.mounted) return;
    final type = '${envelope['type'] ?? ''}';
    final rawPayload = envelope['payload'];
    if (rawPayload is! Map) return;
    final payload = rawPayload.cast<String, dynamic>();
    var next = state;
    final activeCount = payload['active_count'];
    if (activeCount is num) {
      next = next.copyWith(activeCount: activeCount.toInt());
    }
    final archivedCount = payload['archived_count'];
    if (archivedCount is num) {
      next = next.copyWith(archivedCount: archivedCount.toInt());
    }
    switch (type) {
      case 'goal.created':
      case 'goal.updated':
        final rawGoal = payload['goal'];
        if (rawGoal is Map) {
          final goal = GoalItem.fromJson(rawGoal.cast<String, dynamic>());
          unawaited(_syncArchiveCache((items) => _applyGoalToList(items, goal, 'archived')));
          next = next.copyWith(
            items: _applyGoalToList(next.items, goal, next.filter),
            archivedItems: _applyGoalToList(next.archivedItems, goal, 'archived'),
            details: _applyGoalToDetails(next.details, goal),
          );
        }
        break;
      case 'goal.deleted':
        next = _applyGoalDeletion(next, payload);
        unawaited(_syncArchiveDeletion(payload));
        break;
      case 'goal.log_created':
        final rawLog = payload['log'];
        if (rawLog is Map) {
          next = _applyLogCreated(
            next,
            GoalLog.fromJson(rawLog.cast<String, dynamic>()),
          );
        }
        break;
      case 'goal.log_updated':
        final rawLog = payload['log'];
        if (rawLog is Map) {
          next = _applyLogUpdated(
            next,
            GoalLog.fromJson(rawLog.cast<String, dynamic>()),
          );
        }
        break;
      case 'goal.log_deleted':
        final goalIdRaw = payload['goal_id'];
        final logIdRaw = payload['log_id'];
        if (goalIdRaw is num && logIdRaw is num) {
          final goalId = goalIdRaw.toInt();
          final logId = logIdRaw.toInt();
          next = _applyLogDeleted(next, goalId, logId);
          unawaited(_syncArchiveLogDeletion(goalId, logId));
        }
        break;
      default:
        return;
    }
    state = next;
    _schedulePersistCache();
    if (type.startsWith('goal.')) unawaited(refresh());
  }
}

final goalsControllerProvider =
    NotifierProvider<GoalsController, GoalsState>(GoalsController.new);
