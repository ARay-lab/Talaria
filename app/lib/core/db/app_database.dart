import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import '../models.dart';

part 'app_database.g.dart';

class CachedMessages extends Table {
  IntColumn get id => integer()();
  IntColumn get segmentId => integer()();
  TextColumn get role => text()();
  TextColumn get contentMd => text()();
  TextColumn get openuiDsl => text().nullable()();
  TextColumn get toolTraceJson => text().withDefault(const Constant('[]'))();
  TextColumn get quoteRefJson => text().nullable()();
  TextColumn get attachmentsJson => text().withDefault(const Constant('[]'))();
  TextColumn get sourceType => text().withDefault(const Constant('user'))();
  TextColumn get createdAt => text()();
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
  int get schemaVersion => 1;

  Future<void> cacheMessages(List<Message> messages, {String? serverKey}) async {
    final db = this;
    await db.transaction(() async {
      var switchedServer = false;
      if (serverKey != null && serverKey.isNotEmpty) {
        final previousServer = await getMeta('cached_messages_server');
        if (previousServer != serverKey) {
          switchedServer = true;
          await delete(db.cachedMessages).go();
        }
        await setMeta('cached_messages_server', serverKey);
      }
      await db.batch((batch) {
        batch.insertAllOnConflictUpdate(
          db.cachedMessages,
          messages
              .where((m) => m.id > 0)
              .map(
                (m) => CachedMessagesCompanion.insert(
                  id: Value(m.id),
                  segmentId: m.segmentId,
                  role: m.role,
                  contentMd: m.contentMd,
                  openuiDsl: Value(m.openuiDsl),
                  toolTraceJson: Value(_encodeTools(m)),
                  quoteRefJson: Value(m.quoteRef == null ? null : _jsonEncode(m.quoteRef!)),
                  attachmentsJson: Value(_jsonEncode(m.attachments.map((a) => {
                        'id': a.id,
                        'filename': a.filename,
                        'mime_type': a.mimeType,
                        'size': a.size,
                        'kind': a.kind,
                        'url': a.url,
                      }).toList())),
                  sourceType: Value(m.sourceType),
                  createdAt: m.createdAt,
                ),
              )
              .toList(),
        );
      });
      final existingRaw = switchedServer ? null : await getMeta('message_interactions');
      final existingDecoded = _decodeJson(existingRaw ?? '{}', const {});
      final interactionMap = existingDecoded is Map
          ? Map<String, dynamic>.from(existingDecoded)
          : <String, dynamic>{};
      var interactionChanged = switchedServer;
      for (final m in messages) {
        if (m.id <= 0) continue;
        final key = m.id.toString();
        if (m.interaction != null) {
          interactionMap[key] = m.interaction;
          interactionChanged = true;
        } else if (interactionMap.containsKey(key)) {
          interactionMap.remove(key);
          interactionChanged = true;
        }
      }
      if (interactionChanged) {
        await setMeta('message_interactions', _jsonEncode(interactionMap));
      }
      final existingBlocksRaw = switchedServer ? null : await getMeta('message_content_blocks');
      final existingBlocksDecoded = _decodeJson(existingBlocksRaw ?? '{}', const {});
      final blocksMap = existingBlocksDecoded is Map
          ? Map<String, dynamic>.from(existingBlocksDecoded)
          : <String, dynamic>{};
      var blocksChanged = switchedServer;
      for (final m in messages) {
        if (m.id <= 0) continue;
        final key = m.id.toString();
        if (m.contentBlocks.isNotEmpty) {
          blocksMap[key] = m.contentBlocks.map((b) => b.toJson()).toList();
          blocksChanged = true;
        } else if (blocksMap.containsKey(key)) {
          blocksMap.remove(key);
          blocksChanged = true;
        }
      }
      if (blocksChanged) {
        await setMeta('message_content_blocks', _jsonEncode(blocksMap));
      }
    });
  }

  Future<void> deleteCachedMessages(Iterable<int> ids, {String? serverKey}) async {
    final list = ids.where((id) => id > 0).toList();
    if (list.isEmpty) return;
    if (serverKey != null && serverKey.isNotEmpty) {
      final currentServer = await getMeta('cached_messages_server');
      if (currentServer != serverKey) return;
    }
    await (delete(cachedMessages)..where((t) => t.id.isIn(list))).go();
    final raw = await getMeta('message_interactions');
    final decoded = _decodeJson(raw ?? '{}', const {});
    if (decoded is Map && decoded.isNotEmpty) {
      final next = Map<String, dynamic>.from(decoded);
      var removed = false;
      for (final id in list) {
        if (next.remove(id.toString()) != null) removed = true;
      }
      if (removed) {
        await setMeta('message_interactions', _jsonEncode(next));
      }
    }
    final rawBlocks = await getMeta('message_content_blocks');
    final decodedBlocks = _decodeJson(rawBlocks ?? '{}', const {});
    if (decodedBlocks is Map && decodedBlocks.isNotEmpty) {
      final nextBlocks = Map<String, dynamic>.from(decodedBlocks);
      var removedBlocks = false;
      for (final id in list) {
        if (nextBlocks.remove(id.toString()) != null) removedBlocks = true;
      }
      if (removedBlocks) {
        await setMeta('message_content_blocks', _jsonEncode(nextBlocks));
      }
    }
  }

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

  Future<List<Message>> readCachedMessages({int limit = 300, String? serverKey}) async {
    if (serverKey != null && serverKey.isNotEmpty) {
      final currentServer = await getMeta('cached_messages_server');
      if (currentServer != serverKey) return const [];
    }
    final query = select(cachedMessages)..orderBy([(t) => OrderingTerm.desc(t.id)])..limit(limit);
    final rows = await query.get();
    final interactionsDecoded = _decodeJson(await getMeta('message_interactions') ?? '{}', const {});
    final interactionsMap = interactionsDecoded is Map ? interactionsDecoded : const <String, dynamic>{};
    final blocksDecoded = _decodeJson(await getMeta('message_content_blocks') ?? '{}', const {});
    final blocksMap = blocksDecoded is Map ? blocksDecoded : const <String, dynamic>{};
    final reversed = rows.reversed.toList();
    return reversed.map((r) {
      Message base = Message.fromJson({
        'id': r.id,
        'segment_id': r.segmentId,
        'role': r.role,
        'content_md': r.contentMd,
        'openui_dsl': r.openuiDsl,
        'content_blocks': blocksMap[r.id.toString()],
        'tool_trace': _decodeJson(r.toolTraceJson, const []),
        'quote_ref': r.quoteRefJson == null ? null : _decodeJson(r.quoteRefJson!, null),
        'attachments': _decodeJson(r.attachmentsJson, const []),
        'interaction': interactionsMap[r.id.toString()],
        'source_type': r.sourceType,
        'created_at': r.createdAt,
      });
      return base;
    }).toList();
  }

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

String _encodeTools(Message m) => _jsonEncode(m.toolTrace.map((t) => t.toJson()).toList());
