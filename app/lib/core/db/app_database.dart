import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import '../models.dart';

part 'app_database.g.dart';

class CachedMessages extends Table {
  IntColumn get id => integer()();
  TextColumn get payload => text()();
  @override
  Set<Column> get primaryKey => {id};
}

class CachedFeeds extends Table {
  IntColumn get id => integer()();
  TextColumn get title => text()();
  TextColumn get summary => text().withDefault(const Constant(''))();
  TextColumn get contentMd => text().withDefault(const Constant(''))();
  TextColumn get openuiDsl => text().nullable()();
  TextColumn get sourceTag => text().withDefault(const Constant('agent'))();
  TextColumn get priority => text().withDefault(const Constant('normal'))();
  BoolColumn get isRead => boolean().withDefault(const Constant(false))();
  BoolColumn get isStarred => boolean().withDefault(const Constant(false))();
  BoolColumn get isArchived => boolean().withDefault(const Constant(false))();
  TextColumn get createdAt => text().withDefault(const Constant(''))();
  TextColumn get updatedAt => text().withDefault(const Constant(''))();
  @override
  Set<Column> get primaryKey => {id};
}

class CachedMeta extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();
  @override
  Set<Column> get primaryKey => {key};
}

@DriftDatabase(tables: [CachedMessages, CachedFeeds, CachedMeta])
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? driftDatabase(name: 'talaria_cache'));

  @override
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        // The old cache lacks token attribution and reply IDs. Refill just
        // the recent page, leaving feed, goals and preferences intact.
        await m.drop(cachedMessages);
        await m.createTable(cachedMessages);
        await (delete(cachedMeta)..where((t) => t.key.isIn([
          'cached_messages_server', 'message_interactions', 'message_content_blocks',
        ]))).go();
      }
    },
  );

  Future<void> cacheMessages(
    List<Message> messages, {
    String? serverKey,
    int? syncedThrough,
    bool replace = false,
  }) => transaction(() async {
    if (replace || (serverKey != null && await getMeta('cached_messages_server') != serverKey)) {
      await delete(cachedMessages).go();
      await setMeta('message_cursor', '');
      if (serverKey != null) await setMeta('cached_messages_server', serverKey);
    }
    await batch((batch) {
      batch.insertAllOnConflictUpdate(
        cachedMessages,
        messages.where((m) => m.id > 0).map((m) => CachedMessagesCompanion.insert(
          id: Value(m.id),
          payload: _jsonEncode(m.toJson()),
        )).toList(),
      );
    });
    // Live events can arrive ahead of missing rows. Only a completed
    // history request can advance the durable forward cursor.
    if (syncedThrough != null) await setMeta('message_cursor', '$syncedThrough');
  });

  Future<int?> messageCursor(String serverKey) => transaction(() async {
    if (await getMeta('cached_messages_server') != serverKey) return null;
    return int.tryParse(await getMeta('message_cursor') ?? '');
  });

  Future<void> deleteCachedMessages(Iterable<int> ids, {String? serverKey}) => transaction(() async {
    if (serverKey != null && await getMeta('cached_messages_server') != serverKey) return;
    await (delete(cachedMessages)..where((t) => t.id.isIn(ids))).go();
  });

  String _dismissedDockKey(String serverKey) => 'dismissed_dock_cards::$serverKey';

  Future<Set<String>> readDismissedDockCards(String serverKey) async {
    if (serverKey.isEmpty) return <String>{};
    final decoded = _decodeJson(await getMeta(_dismissedDockKey(serverKey)) ?? '[]', const []);
    if (decoded is! List) return <String>{};
    return decoded.whereType<String>().where((id) => id.isNotEmpty).toSet();
  }

  Future<void> cacheDismissedDockCards(String serverKey, Set<String> cardIds) async {
    if (serverKey.isEmpty) return;
    final sorted = cardIds.where((id) => id.isNotEmpty).toList()..sort();
    await setMeta(_dismissedDockKey(serverKey), _jsonEncode(sorted));
  }

  String _cancelledKey(String serverKey) => 'cancelled_queued_turns::$serverKey';

  Future<Set<int>> readCancelledQueuedTurns(String serverKey) async {
    if (serverKey.isEmpty) return <int>{};
    final decoded = _decodeJson(await getMeta(_cancelledKey(serverKey)) ?? '[]', const []);
    if (decoded is! List) return <int>{};
    return decoded.whereType<num>().map((e) => e.toInt()).where((id) => id > 0).toSet();
  }

  Future<void> cacheCancelledQueuedTurns(String serverKey, Set<int> ids) async {
    if (serverKey.isEmpty) return;
    final sorted = ids.where((id) => id > 0).toList()..sort();
    await setMeta(_cancelledKey(serverKey), _jsonEncode(sorted));
  }

  Future<List<Message>> readCachedMessages({
    int limit = 40,
    int? beforeId,
    String? serverKey,
  }) => transaction(() async {
    if (serverKey != null && await getMeta('cached_messages_server') != serverKey) {
      return <Message>[];
    }
    final query = select(cachedMessages)
      ..orderBy([(t) => OrderingTerm.desc(t.id)])
      ..limit(limit);
    if (beforeId != null) query.where((t) => t.id.isSmallerThanValue(beforeId));
    final rows = await query.get();
    return rows.reversed.map((r) => Message.fromJson(
      jsonDecode(r.payload) as Map<String, dynamic>,
    )).toList();
  });

  Future<void> cacheFeed(
    List<FeedItem> items, {
    int? unreadCount,
    String? serverKey,
  }) async {
    final db = this;
    final visible = items.where((f) => !f.isArchived && !f.isDisliked).toList();
    await db.transaction(() async {
      await delete(db.cachedFeeds).go();
      if (serverKey != null && serverKey.isNotEmpty) {
        await setMeta('cached_feed_server', serverKey);
      }
      if (visible.isNotEmpty) {
        await db.batch((batch) {
          batch.insertAllOnConflictUpdate(
            db.cachedFeeds,
            visible
                .map(
                  (f) => CachedFeedsCompanion.insert(
                    id: Value(f.id),
                    title: f.title,
                    summary: Value(f.summary),
                    contentMd: Value(f.contentMd),
                    openuiDsl: Value(f.openuiDsl),
                    sourceTag: Value(f.sourceTag),
                    priority: Value(f.priority),
                    isRead: Value(f.isRead),
                    isStarred: Value(f.isStarred),
                    isArchived: Value(f.isArchived),
                    createdAt: Value(f.createdAt),
                    updatedAt: Value(f.updatedAt),
                  ),
                )
                .toList(),
          );
        });
      }
      await setMeta('feed_media', _jsonEncode({for (final f in visible) f.id.toString(): f.media}));
      await setMeta(
        'feed_source_urls',
        _jsonEncode({
          for (final f in visible)
            if (f.sourceUrls.isNotEmpty) f.id.toString(): f.sourceUrls,
        }),
      );
      await setMeta(
        'feed_feedback',
        _jsonEncode({
          for (final f in visible)
            if (f.feedback != null) f.id.toString(): f.feedback,
        }),
      );
      await setMeta(
        'feed_feedback_rev',
        _jsonEncode({
          for (final f in visible)
            if (f.feedbackRev > 0) f.id.toString(): f.feedbackRev,
        }),
      );
      await setMeta(
        'feed_topics',
        _jsonEncode({
          for (final f in visible)
            if (f.topic != null && f.topic!.trim().isNotEmpty)
              f.id.toString(): f.topic!.trim(),
        }),
      );
      if (unreadCount != null) {
        await setMeta('unread_feed_count', '$unreadCount');
      }
    });
  }

  Future<FeedPage> readCachedFeedSnapshot({
    bool includeArchived = false,
    String? serverKey,
  }) async {
    return transaction(() async {
      if (serverKey != null && serverKey.isNotEmpty) {
        final currentServer = await getMeta('cached_feed_server');
        if (currentServer != serverKey) return const FeedPage();
      }
      final media = _decodeJson(await getMeta('feed_media') ?? '{}', {}) as Map;
      final sourceUrlsMap = _decodeJson(await getMeta('feed_source_urls') ?? '{}', {}) as Map;
      final feedbackMap = _decodeJson(await getMeta('feed_feedback') ?? '{}', {}) as Map;
      final feedbackRevMap = _decodeJson(await getMeta('feed_feedback_rev') ?? '{}', {}) as Map;
      final topicMap = _decodeJson(await getMeta('feed_topics') ?? '{}', {}) as Map;
      final rawUnread = await getMeta('unread_feed_count');
      final query = select(cachedFeeds)..orderBy([(t) => OrderingTerm.desc(t.id)]);
      if (!includeArchived) {
        query.where((t) => t.isArchived.equals(false));
      }
      final rows = await query.get();
      final items = rows
          .map(
            (r) {
              final fb = feedbackMap[r.id.toString()]?.toString();
              final rev = (feedbackRevMap[r.id.toString()] as num?)?.toInt() ?? 0;
              final topicRaw = topicMap[r.id.toString()]?.toString().trim();
              final rawUrls = sourceUrlsMap[r.id.toString()];
              final sourceUrls = rawUrls is List
                  ? rawUrls.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList()
                  : const <String>[];
              return FeedItem(
                id: r.id,
                title: r.title,
                summary: r.summary,
                contentMd: r.contentMd,
                openuiDsl: r.openuiDsl,
                media: (media[r.id.toString()] as List? ?? []).cast<Map<String, dynamic>>(),
                sourceUrls: sourceUrls,
                sourceTag: r.sourceTag,
                priority: r.priority,
                topic: topicRaw == null || topicRaw.isEmpty ? null : topicRaw,
                isRead: r.isRead,
                isStarred: r.isStarred,
                feedback: (fb == 'like' || fb == 'dislike') ? fb : null,
                feedbackRev: rev,
                isArchived: r.isArchived,
                createdAt: r.createdAt,
                updatedAt: r.updatedAt,
              );
            },
          )
          .where((f) => !f.isDisliked)
          .toList();
      final unread = int.tryParse(rawUnread ?? '') ?? items.where((f) => !f.isRead).length;
      return FeedPage(items: items, unreadCount: unread);
    });
  }

  Future<List<FeedItem>> readCachedFeed({
    bool includeArchived = false,
    String? serverKey,
  }) async {
    final snapshot = await readCachedFeedSnapshot(
      includeArchived: includeArchived,
      serverKey: serverKey,
    );
    return snapshot.items;
  }

  Future<int> readCachedUnreadCount({String? serverKey}) async {
    return transaction(() async {
      if (serverKey != null && serverKey.isNotEmpty) {
        final currentServer = await getMeta('cached_feed_server');
        if (currentServer != serverKey) return 0;
      }
      final raw = await getMeta('unread_feed_count');
      return int.tryParse(raw ?? '') ?? 0;
    });
  }

  String _goalsKey(String serverKey, String status) =>
      'goals::$serverKey::$status';
  String _goalDetailKey(String serverKey, int goalId) =>
      'goal_detail::$serverKey::$goalId';

  Future<void> cacheGoals(
    GoalsList result, {
    required String status,
    String? serverKey,
  }) async {
    if (serverKey == null || serverKey.isEmpty) return;
    await setMeta(_goalsKey(serverKey, status), _jsonEncode(result.toJson()));
  }

  Future<GoalsList> readCachedGoals({
    String status = 'active',
    String? serverKey,
  }) async {
    if (serverKey == null || serverKey.isEmpty) return const GoalsList();
    final raw = await getMeta(_goalsKey(serverKey, status));
    if (raw == null) return const GoalsList();
    final decoded = _decodeJson(raw, null);
    if (decoded is! Map) return const GoalsList();
    return GoalsList.fromJson(decoded.cast<String, dynamic>());
  }

  Future<void> cacheGoalDetail(GoalDetail detail, {String? serverKey}) async {
    if (serverKey == null || serverKey.isEmpty) return;
    await setMeta(
      _goalDetailKey(serverKey, detail.goal.id),
      _jsonEncode(detail.toJson()),
    );
  }

  Future<GoalDetail?> readCachedGoalDetail(int goalId, {String? serverKey}) async {
    if (serverKey == null || serverKey.isEmpty) return null;
    final raw = await getMeta(_goalDetailKey(serverKey, goalId));
    if (raw == null) return null;
    final decoded = _decodeJson(raw, null);
    if (decoded is! Map) return null;
    return GoalDetail.fromJson(decoded.cast<String, dynamic>());
  }

  Future<void> setMeta(String key, String value) async {
    await into(cachedMeta).insertOnConflictUpdate(CachedMetaCompanion.insert(key: key, value: value));
  }

  Future<String?> getMeta(String key) async {
    final row = await (select(cachedMeta)..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
  }
}

String _jsonEncode(Object? value) => const JsonCodec().encode(value);
Object? _decodeJson(String raw, Object? fallback) {
  try {
    return const JsonCodec().decode(raw);
  } catch (_) {
    return fallback;
  }
}
