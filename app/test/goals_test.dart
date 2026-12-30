import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/app.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/db/app_database.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/features/goals/goal_detail_page.dart';
import 'package:talaria/features/goals/goals_page.dart';

class GoalsTestApi extends TalariaApi {
  GoalsTestApi({
    List<GoalItem>? topLevel,
    Map<int, GoalDetail>? details,
    this.hasMore = false,
  })  : topLevel = topLevel ?? [],
        details = details ?? {},
        super(const AppConfig(serverUrl: 'http://fake.test', token: 'tok'));

  List<GoalItem> topLevel;
  Map<int, GoalDetail> details;
  bool hasMore;
  final List<String> listCalls = [];
  final List<Map<String, dynamic>> patchCalls = [];
  final List<int> detailCalls = [];
  (int?, String?)? lastCursor;
  final List<String> createdLogs = [];
  final List<(int, String, String?)> patchedLogs = [];
  final List<(int, int)> deletedLogs = [];
  int _nextLogId = 100;

  GoalItem _findGoal(int id) {
    for (final goal in topLevel) {
      if (goal.id == id) return goal;
      for (final sub in goal.subgoals) {
        if (sub.id == id) return sub;
      }
    }
    if (details[id] != null) return details[id]!.goal;
    return GoalItem(id: id, title: '目标 $id');
  }

  GoalItem _replaceGoal(GoalItem updated) {
    topLevel = topLevel.map((goal) {
      if (goal.id == updated.id) return updated;
      if (updated.parentId == goal.id) {
        final subs = goal.subgoals
            .map((sub) => sub.id == updated.id ? updated : sub)
            .toList();
        return goal.copyWith(subgoals: subs);
      }
      return goal;
    }).toList();
    details.forEach((key, detail) {
      if (detail.goal.id == updated.id) {
        details[key] = detail.copyWith(goal: updated);
      } else if (detail.goal.subgoals.any((sub) => sub.id == updated.id)) {
        details[key] = detail.copyWith(
          goal: detail.goal.copyWith(
            subgoals: detail.goal.subgoals
                .map((sub) => sub.id == updated.id ? updated : sub)
                .toList(),
          ),
        );
      }
    });
    return updated;
  }

  void addLog(GoalLog log) {
    final detail = details[log.goalId];
    if (detail != null) {
      details[log.goalId] = detail.copyWith(
        logs: [log, ...detail.logs.where((entry) => entry.id != log.id)],
      );
    }
    final updated = topLevel.map((goal) {
      final matches = goal.id == log.goalId ||
          goal.subgoals.any((sub) => sub.id == log.goalId);
      if (!matches) return goal;
      var next = goal.copyWith(
        logCount: goal.logCount + 1,
        latestLog: log,
        lastActivityAt: log.createdAt,
      );
      if (goal.id != log.goalId) {
        next = next.copyWith(
          subgoals: goal.subgoals.map((sub) {
            if (sub.id != log.goalId) return sub;
            return sub.copyWith(
              logCount: sub.logCount + 1,
              latestLog: log,
              lastActivityAt: log.createdAt,
            );
          }).toList(),
        );
      }
      return next;
    }).toList();
    topLevel = updated;
  }

  @override
  Future<List<Message>> getMessages({int limit = 300}) async => const [];

  @override
  Future<List<SlashCommand>> getCommands() async => const [];

  @override
  Future<ProfileInfo> getProfile() async => const ProfileInfo();

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async =>
      const FeedPage();

  @override
  Future<GoalsList> getGoals({String status = 'active'}) async {
    listCalls.add(status);
    final items = topLevel
        .where((goal) => status == 'all' || goal.status == status)
        .toList();
    return GoalsList(
      items: items,
      activeCount: topLevel.where((goal) => goal.isActive).length,
    );
  }

  @override
  Future<GoalDetail> getGoal(
    int goalId, {
    int limit = 30,
    int? beforeId,
    String? beforeCreatedAt,
  }) async {
    detailCalls.add(goalId);
    lastCursor = (beforeId, beforeCreatedAt);
    final existing = details[goalId];
    if (existing != null) {
      if (existing.logs.length > limit) {
        return existing.copyWith(
          logs: existing.logs.take(limit).toList(),
          hasMore: true,
        );
      }
      return existing.copyWith(hasMore: hasMore && beforeId == null);
    }
    return GoalDetail(goal: _findGoal(goalId));
  }

  @override
  Future<GoalItem> createGoal({
    required String title,
    String description = '',
    int? parentId,
    bool allowProactive = true,
    double? progress,
  }) async {
    final id = 500 + topLevel.length + _nextLogId;
    final goal = GoalItem(
      id: id,
      parentId: parentId,
      title: title,
      description: description,
      allowProactive: allowProactive,
      progress: progress,
      createdAt: DateTime.now().toUtc().toIso8601String(),
      updatedAt: DateTime.now().toUtc().toIso8601String(),
    );
    if (parentId == null) {
      topLevel = [...topLevel, goal];
    } else {
      final parent = _findGoal(parentId);
      _replaceGoal(parent.copyWith(subgoals: [...parent.subgoals, goal]));
    }
    return goal;
  }

  @override
  Future<GoalItem> patchGoal(int goalId, Map<String, dynamic> changes) async {
    patchCalls.add({'goal_id': goalId, ...changes});
    final existing = _findGoal(goalId);
    final updated = existing.copyWith(
      title: changes['title'] as String?,
      description: changes['description'] as String?,
      status: changes['status'] as String?,
      allowProactive: changes['allow_proactive'] as bool?,
    );
    return _replaceGoal(updated);
  }

  @override
  Future<Map<String, dynamic>> deleteGoal(int goalId) async {
    final ids = <int>{goalId};
    final goal = _findGoal(goalId);
    ids.addAll(goal.subgoals.map((sub) => sub.id));
    topLevel = topLevel.where((item) => !ids.contains(item.id)).toList();
    details.removeWhere((key, _) => ids.contains(key));
    return {
      'deleted': true,
      'goal_id': goalId,
      'deleted_goal_ids': ids.toList(),
      'active_count': topLevel.where((goal) => goal.isActive).length,
    };
  }

  @override
  Future<GoalLog> createGoalLog(
    int goalId, {
    required String contentMd,
    String entryType = 'note',
    String author = 'user',
  }) async {
    createdLogs.add(contentMd);
    final goal = _findGoal(goalId);
    final log = GoalLog(
      id: ++_nextLogId,
      goalId: goalId,
      contentMd: contentMd,
      author: author,
      entryType: entryType,
      createdAt: DateTime.now().toUtc().toIso8601String(),
      subgoalTitle: goal.isSubgoal ? goal.title : null,
    );
    addLog(log);
    return log;
  }

  @override
  Future<GoalLog> patchGoalLog(
    int goalId,
    int logId, {
    String? contentMd,
    String? entryType,
  }) async {
    patchedLogs.add((goalId, contentMd ?? '', entryType));
    final detail = details[goalId];
    final fallback = GoalLog(id: logId, goalId: goalId);
    final existing = detail == null
        ? fallback
        : detail.logs.firstWhere(
            (entry) => entry.id == logId,
            orElse: () => fallback,
          );
    final updated = GoalLog(
      id: existing.id,
      goalId: existing.goalId,
      contentMd: contentMd ?? existing.contentMd,
      author: existing.author,
      entryType: entryType ?? existing.entryType,
      createdAt: existing.createdAt,
      subgoalTitle: existing.subgoalTitle,
    );
    if (detail != null) {
      details[goalId] = detail.copyWith(
        logs: detail.logs
            .map((entry) => entry.id == logId ? updated : entry)
            .toList(),
      );
    }
    return updated;
  }

  @override
  Future<Map<String, dynamic>> deleteGoalLog(int goalId, int logId) async {
    deletedLogs.add((goalId, logId));
    final detail = details[goalId];
    if (detail != null) {
      details[goalId] = detail.copyWith(
        logs: detail.logs.where((entry) => entry.id != logId).toList(),
      );
    }
    return {
      'deleted': true,
      'goal_id': goalId,
      'log_id': logId,
      'active_count': topLevel.where((goal) => goal.isActive).length,
    };
  }
}

GoalItem _sampleGoal() {
  final now = DateTime.now().toUtc().toIso8601String();
  final yesterday = DateTime.now()
      .subtract(const Duration(days: 1))
      .toUtc()
      .toIso8601String();
  return GoalItem(
    id: 1,
    title: '长期保持精力稳定',
    description: '**初心**：白天有精神\n\n当前路径：先稳住睡眠，再慢慢加运动。',
    allowProactive: false,
    createdAt: yesterday,
    updatedAt: now,
    lastActivityAt: now,
    logCount: 2,
    subgoals: [
      const GoalItem(
        id: 2,
        parentId: 1,
        title: '每天散步',
        status: 'completed',
        logCount: 0,
      ),
      const GoalItem(
        id: 3,
        parentId: 1,
        title: '11 点前放下手机',
        logCount: 1,
      ),
    ],
    latestLog: GoalLog(
      id: 11,
      goalId: 3,
      contentMd: '今晚 10:50 就躺下了',
      author: 'agent',
      entryType: 'milestone',
      createdAt: now,
      subgoalTitle: '11 点前放下手机',
    ),
  );
}

GoalDetail _sampleDetail() {
  final now = DateTime.now().toUtc().toIso8601String();
  final yesterday = DateTime.now()
      .subtract(const Duration(days: 1))
      .toUtc()
      .toIso8601String();
  return GoalDetail(
    goal: _sampleGoal(),
    logs: [
      GoalLog(
        id: 11,
        goalId: 3,
        contentMd: '今晚 10:50 就躺下了',
        author: 'agent',
        entryType: 'milestone',
        createdAt: now,
        subgoalTitle: '11 点前放下手机',
      ),
      GoalLog(
        id: 10,
        goalId: 1,
        contentMd: '路径调整：先稳住睡眠，运动改到周末',
        author: 'user',
        entryType: 'adjustment',
        createdAt: yesterday,
      ),
    ],
  );
}

Future<ProviderContainer> _makeContainer(GoalsTestApi api) async {
  SharedPreferences.setMockInitialValues({
    'talaria.server_url': 'http://fake.test',
    'talaria.token': 'tok',
  });
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      apiProvider.overrideWithValue(api),
      cacheEnabledProvider.overrideWithValue(false),
      databaseProvider.overrideWithValue(null),
    ],
  );
  return container;
}

void main() {
  test('日志翻页使用上一页末条记录的原始时间和 ID', () async {
    final detail = _sampleDetail();
    final api = GoalsTestApi(
      topLevel: [detail.goal],
      details: {1: detail},
      hasMore: true,
    );
    addTearDown(api.close);
    final container = await _makeContainer(api);
    addTearDown(container.dispose);
    final controller = container.read(goalsControllerProvider.notifier);
    await controller.initialize();
    await controller.loadDetail(1);
    await controller.loadMoreLogs(1);
    final last = detail.logs.last;
    expect(api.lastCursor, (last.id, last.createdAt));
  });

  test('archived 和旧版 completed 都能识别为已完成目标', () {
    final goal = GoalItem.fromJson({
      'id': 1,
      'status': 'archived',
      'subgoals': [
        {'id': 2, 'status': 'archived'},
        {'id': 3, 'status': 'completed'},
        {'id': 4, 'status': 'active'},
      ],
    });
    expect(goal.isCompleted, isTrue);
    expect(goal.isActive, isFalse);
    expect(goal.completedSubgoalCount, 2);
    expect(goal.activeSubgoals.single.id, 4);
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  test('Goal models parse aggregation fields, logs, detail and goal quote ref', () {
    final detail = GoalDetail.fromJson({
      'id': 1,
      'parent_id': null,
      'title': '早期目标',
      'description': '描述',
      'status': 'active',
      'allow_proactive': 0,
      'progress': null,
      'created_at': '2026-12-01T00:00:00Z',
      'updated_at': '2026-12-02T00:00:00Z',
      'subgoals': [
        {
          'id': 2,
          'parent_id': 1,
          'title': '小步子',
          'status': 'completed',
          'allow_proactive': true,
        },
      ],
      'log_count': 3,
      'latest_log': {
        'id': 9,
        'goal_id': 2,
        'content_md': '完成一步',
        'author': 'agent',
        'entry_type': 'review',
        'created_at': '2026-12-03T00:00:00Z',
        'subgoal_title': '小步子',
      },
      'logs': [
        {
          'id': 9,
          'goal_id': 2,
          'content_md': '完成一步',
          'author': 'agent',
          'entry_type': 'review',
          'created_at': '2026-12-03T00:00:00Z',
          'subgoal_title': '小步子',
        },
      ],
      'has_more': true,
      'last_activity_at': '2026-12-03T00:00:00Z',
    });
    expect(detail.goal.title, '早期目标');
    expect(detail.goal.allowProactive, isFalse);
    expect(detail.goal.subgoals.single.isCompleted, isTrue);
    expect(detail.goal.completedSubgoalCount, 1);
    expect(detail.goal.logCount, 3);
    expect(detail.goal.latestLog?.entryType, 'review');
    expect(detail.goal.latestLog?.authorLabel, '助手整理');
    expect(detail.logs.single.subgoalTitle, '小步子');
    expect(detail.hasMore, isTrue);

    final quote = PendingQuote(
      title: '早期目标',
      content: '描述',
      goalId: 1,
    );
    expect(quote.toRef()['goal_id'], 1);
    expect(quote.toRef()['title'], '早期目标');
  });

  test('CachedMeta goals cache is isolated by server key', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final goal = _sampleGoal();
    await db.cacheGoals(
      GoalsList(items: [goal], activeCount: 1),
      status: 'active',
      serverKey: 'server-a#aaa',
    );
    expect(
      (await db.readCachedGoals(status: 'active', serverKey: 'server-a#aaa'))
          .items
          .single
          .title,
      goal.title,
    );
    expect(
      (await db.readCachedGoals(status: 'active', serverKey: 'server-b#bbb'))
          .items,
      isEmpty,
    );

    await db.cacheGoalDetail(_sampleDetail(), serverKey: 'server-a#aaa');
    final cached = await db.readCachedGoalDetail(1, serverKey: 'server-a#aaa');
    expect(cached?.logs.length, 2);
    expect(
      await db.readCachedGoalDetail(1, serverKey: 'server-b#bbb'),
      isNull,
    );
  });

  for (final realtime in [false, true]) {
    test('subgoal deletion cleans parent timeline (realtime: $realtime)', () async {
      final detail = _sampleDetail();
      final api = GoalsTestApi(topLevel: [detail.goal], details: {1: detail});
      addTearDown(api.close);
      final container = await _makeContainer(api);
      addTearDown(container.dispose);
      final controller = container.read(goalsControllerProvider.notifier);
      await controller.initialize();
      await controller.loadDetail(1);
      api.topLevel = [
        detail.goal.copyWith(
          subgoals: [detail.goal.subgoals.first],
          latestLog: detail.logs.last,
          logCount: 1,
        ),
      ];
      void notifyDeleted() => controller.applyRealtimeEvent({
            'type': 'goal.deleted',
            'payload': {
              'goal_id': 3,
              'parent_id': 1,
              'deleted_goal_ids': [3],
            },
          });
      if (realtime) {
        notifyDeleted();
      } else {
        await controller.deleteGoal(3);
      }
      for (var attempt = 0; attempt < 2; attempt++) {
        if (attempt == 1) notifyDeleted();
        await controller.waitForIdle();
        final parent = container.read(goalsControllerProvider).details[1]!;
        expect(parent.goal.subgoals.map((s) => s.id), [2]);
        expect(parent.logs.map((log) => log.id), [10]);
        expect(parent.goal.latestLog?.id, 10);
        expect(parent.goal.logCount, 1);
      }
    });
  }

  test('GoalsController applies goal timeline realtime events to list and detail',
      () async {
    final api = GoalsTestApi(
      topLevel: [_sampleGoal()],
      details: {1: _sampleDetail()},
    );
    addTearDown(api.close);
    final container = await _makeContainer(api);
    addTearDown(container.dispose);

    final controller = container.read(goalsControllerProvider.notifier);
    await controller.initialize();
    await controller.loadDetail(1);
    expect(container.read(goalsControllerProvider).activeCount, 1);
    expect(container.read(goalsControllerProvider).details[1]?.logs.length, 2);

    final newLog = GoalLog(
      id: 21,
      goalId: 3,
      contentMd: '刚刚又提前了十分钟',
      author: 'agent',
      entryType: 'note',
      createdAt: DateTime.now().toUtc().toIso8601String(),
      subgoalTitle: '11 点前放下手机',
    );
    api.addLog(newLog);
    controller.applyRealtimeEvent({
      'type': 'goal.log_created',
      'payload': {
        'goal_id': 3,
        'log_id': 21,
        'log': newLog.toJson(),
        'active_count': 1,
      },
    });
    final stateAfterLog = container.read(goalsControllerProvider);
    expect(stateAfterLog.details[1]?.logs.first.id, 21);
    expect(stateAfterLog.details[1]?.goal.logCount, 3);
    expect(stateAfterLog.items.first.latestLog?.id, 21);
    await controller.waitForIdle();

    final updatedLog = GoalLog(
      id: 21,
      goalId: 3,
      contentMd: '改：提前十分钟',
      author: 'agent',
      entryType: 'review',
      createdAt: newLog.createdAt,
      subgoalTitle: '11 点前放下手机',
    );
    controller.applyRealtimeEvent({
      'type': 'goal.log_updated',
      'payload': {'goal_id': 3, 'log_id': 21, 'log': updatedLog.toJson()},
    });
    expect(
      container.read(goalsControllerProvider).details[1]?.logs.first.entryType,
      'review',
    );
    await controller.waitForIdle();

    api.topLevel = [];
    api.details = {};
    controller.applyRealtimeEvent({
      'type': 'goal.deleted',
      'payload': {
        'goal_id': 1,
        'deleted_goal_ids': [1, 2, 3],
        'active_count': 0,
      },
    });
    final deleted = container.read(goalsControllerProvider);
    expect(deleted.items, isEmpty);
    expect(deleted.activeCount, 0);
    expect(deleted.details, isEmpty);
    await controller.waitForIdle();
  });

  testWidgets('GoalsPage renders cards, switches filters and creates through sheet',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final api = GoalsTestApi(
      topLevel: [_sampleGoal()],
      details: {1: _sampleDetail()},
    );
    addTearDown(api.close);
    final container = await _makeContainer(api);
    addTearDown(container.dispose);
    await container.read(goalsControllerProvider.notifier).initialize();

    var openedChat = false;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: Scaffold(
            body: GoalsPage(
              topContentPadding: 12,
              onOpenChat: () => openedChat = true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('长期保持精力稳定'), findsOneWidget);
    expect(find.text('静音跟进'), findsOneWidget);
    expect(find.textContaining('每天散步'), findsWidgets);
    expect(find.textContaining('今晚 10:50 就躺下了'), findsOneWidget);
    expect(find.text('进行中'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
    // No preset domain template cards.
    expect(find.text('健康'), findsNothing);
    expect(find.text('金融'), findsNothing);
    expect(find.text('人际'), findsNothing);
    expect(find.text('事业'), findsNothing);

    await tester.tap(find.text('已完成'));
    await tester.pumpAndSettle();
    expect(api.listCalls.last, 'completed');
    expect(find.text('还没有完成的目标'), findsOneWidget);

    await tester.tap(find.text('进行中'));
    await tester.pumpAndSettle();
    expect(api.listCalls.last, 'active');
    expect(find.text('长期保持精力稳定'), findsOneWidget);

    await tester.tap(find.text('长期保持精力稳定'));
    await tester.pumpAndSettle();
    expect(find.text('围绕此目标和助手聊聊'), findsOneWidget);
    expect(find.text('时间线动态'), findsOneWidget);
    expect(openedChat, isFalse);
  });

  testWidgets('GoalsPage empty state creates manually or starts chat creation',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final api = GoalsTestApi();
    addTearDown(api.close);
    final container = await _makeContainer(api);
    addTearDown(container.dispose);
    await container.read(goalsControllerProvider.notifier).initialize();

    var openedChat = false;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: Scaffold(
            body: GoalsPage(
              topContentPadding: 12,
              onOpenChat: () => openedChat = true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有进行中的目标'), findsOneWidget);
    expect(find.text('手动创建'), findsOneWidget);
    expect(find.text('和助手聊着建'), findsOneWidget);

    await tester.tap(find.text('和助手聊着建'));
    await tester.pumpAndSettle();
    expect(openedChat, isTrue);
    expect(container.read(draftProvider), contains('新目标'));

    await tester.tap(find.text('手动创建'));
    await tester.pumpAndSettle();
    expect(find.text('新建目标'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('goal-title-field')),
      '新主题',
    );
    await tester.enterText(
      find.byKey(const ValueKey('goal-description-field')),
      '一个长期想维护的主题',
    );
    await tester.tap(find.byKey(const ValueKey('goal-create-submit')));
    await tester.pumpAndSettle();
    expect(api.topLevel.single.title, '新主题');
    expect(find.text('新主题'), findsOneWidget);
  });

  testWidgets('GoalDetailPage renders timeline, quick-adds a log and quotes goal to chat',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(460, 1700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final api = GoalsTestApi(
      topLevel: [_sampleGoal()],
      details: {1: _sampleDetail()},
      hasMore: true,
    );
    addTearDown(api.close);
    final container = await _makeContainer(api);
    addTearDown(container.dispose);
    await container.read(goalsControllerProvider.notifier).initialize();

    var openedChat = false;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: GoalDetailPage(
            goalId: 1,
            initial: _sampleGoal(),
            onOpenChat: () => openedChat = true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(api.detailCalls, contains(1));
    expect(find.text('长期保持精力稳定'), findsOneWidget);
    expect(find.text('初心与当前路径'), findsOneWidget);
    expect(find.text('当前小步子'), findsOneWidget);
    expect(find.text('每天散步'), findsOneWidget);
    expect(find.text('11 点前放下手机'), findsOneWidget);
    expect(find.text('围绕此目标和助手聊聊'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('今晚 10:50 就躺下了'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('今晚 10:50 就躺下了'), findsOneWidget);
    expect(find.text('小步达成'), findsOneWidget);
    expect(find.text('助手整理'), findsOneWidget);
    expect(find.textContaining('11 点前放下手机'), findsWidgets);

    // Quick add writes to the timeline and appears immediately.
    await tester.enterText(
      find.byKey(const ValueKey('goal-quick-input')),
      '刚刚散步 15 分钟',
    );
    await tester.tap(find.byKey(const ValueKey('goal-quick-send')));
    await tester.pumpAndSettle();
    expect(api.createdLogs, ['刚刚散步 15 分钟']);
    expect(find.text('刚刚散步 15 分钟'), findsOneWidget);
    expect(
      container.read(goalsControllerProvider).details[1]?.logs.first.contentMd,
      '刚刚散步 15 分钟',
    );

    // Quote the goal back to chat with goal_id context.
    await tester.tap(find.byKey(const ValueKey('goal-talk-button')));
    await tester.pumpAndSettle();
    expect(openedChat, isTrue);
    final quote = container.read(pendingQuoteProvider);
    expect(quote?.goalId, 1);
    expect(quote?.title, '长期保持精力稳定');
    expect(quote?.content, contains('初心'));
  });

  testWidgets('GoalDetailPage edits and deletes a timeline log from its menu',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(460, 1700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final api = GoalsTestApi(
      topLevel: [_sampleGoal()],
      details: {1: _sampleDetail()},
    );
    addTearDown(api.close);
    final container = await _makeContainer(api);
    addTearDown(container.dispose);
    await container.read(goalsControllerProvider.notifier).initialize();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: GoalDetailPage(goalId: 1, initial: _sampleGoal()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('goal-log-menu-10')),
      250,
      scrollable: find.byType(Scrollable).first,
    );

    await tester.tap(find.byKey(const ValueKey('goal-log-menu-10')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('goal-log-edit-field')),
      '路径调整：先稳住睡眠，周末散步',
    );
    await tester.tap(find.byKey(const ValueKey('goal-log-edit-save')));
    await tester.pumpAndSettle();
    expect(api.patchedLogs.last.$1, 1);
    expect(api.patchedLogs.last.$2, contains('周末散步'));
    expect(find.textContaining('周末散步'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('goal-log-menu-10')),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('goal-log-menu-10')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '删除'));
    await tester.pumpAndSettle();
    expect(api.deletedLogs, [(1, 10)]);
    expect(find.textContaining('周末散步'), findsNothing);

    // Quote a log entry back to chat.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('goal-log-menu-11')),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('goal-log-menu-11')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('引用到聊天'));
    await tester.pumpAndSettle();
    final quote = container.read(pendingQuoteProvider);
    expect(quote?.goalId, 1);
    expect(quote?.content, '今晚 10:50 就躺下了');
  });

  testWidgets('HomeShell enables Goals entry with badge and top-bar create button',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    container.read(goalsControllerProvider.notifier).state =
        const GoalsState(activeCount: 2);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TalariaApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('打开导航'));
    await tester.pumpAndSettle();
    expect(find.text('目标'), findsOneWidget);
    expect(find.text('2'), findsWidgets);
    expect(find.text('即将推出'), findsOneWidget);

    await tester.tap(find.text('目标'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('新建目标'), findsOneWidget);
    await tester.tap(find.byTooltip('新建目标'));
    await tester.pumpAndSettle();
    expect(find.text('新建目标'), findsWidgets);
    expect(find.text('和助手聊着建'), findsWidgets);
  });
}
