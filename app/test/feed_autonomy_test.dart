import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/features/feed/feed_page.dart' as feed_ui;
import 'package:talaria/features/settings/settings_page.dart';

class _FeedAutonomyApi extends TalariaApi {
  _FeedAutonomyApi({
    List<FeedItem>? items,
    FeedAutonomyData? autonomy,
  })  : items = items ?? [],
        autonomy = autonomy ?? const FeedAutonomyData(),
        super(const AppConfig(serverUrl: 'http://fake.test', token: 'tok'));

  final List<FeedItem> items;
  FeedAutonomyData autonomy;
  final List<int> readCalls = [];
  final List<List<int>> batchReadCalls = [];
  final List<(int, String?)> feedbackCalls = [];
  final List<bool> patchCalls = [];
  int deletePreferencesCalls = 0;
  Completer<void>? batchGate;

  @override
  Future<List<Message>> getMessages({int limit = 40, int? afterId}) async => const [];

  @override
  Future<List<SlashCommand>> getCommands() async => const [];

  @override
  Future<ProfileInfo> getProfile() async => const ProfileInfo();

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async {
    final visible = items.where((i) => !i.isArchived && !i.isDisliked).toList();
    return FeedPage(
      items: visible,
      unreadCount: visible.where((i) => !i.isRead).length,
    );
  }

  @override
  Future<FeedItem> markFeedRead(int id) async {
    readCalls.add(id);
    final idx = items.indexWhere((i) => i.id == id);
    final updated = items[idx].copyWith(isRead: true);
    items[idx] = updated;
    return updated;
  }

  @override
  Future<int> markFeedReadBatch(List<int> itemIds) async {
    batchReadCalls.add(List<int>.of(itemIds));
    final gate = batchGate;
    batchGate = null;
    for (final id in itemIds) {
      final idx = items.indexWhere((i) => i.id == id);
      if (idx >= 0) items[idx] = items[idx].copyWith(isRead: true);
    }
    final unread = items.where((i) => !i.isArchived && !i.isDisliked && !i.isRead).length;
    if (gate != null) await gate.future;
    return unread;
  }

  @override
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) async {
    feedbackCalls.add((id, feedback));
    final idx = items.indexWhere((i) => i.id == id);
    final updated = items[idx].copyWith(
      feedback: feedback,
      feedbackRev: items[idx].feedbackRev + 1,
    );
    items[idx] = updated;
    return updated;
  }

  @override
  Future<FeedAutonomyData> getFeedAutonomy() async => autonomy;

  @override
  Future<FeedAutonomyData> patchFeedAutonomy({required bool enabled}) async {
    patchCalls.add(enabled);
    autonomy = autonomy.copyWith(enabled: enabled);
    return autonomy;
  }

  @override
  Future<FeedPreferences> deleteFeedPreferences() async {
    deletePreferencesCalls++;
    autonomy = autonomy.copyWith(preferences: const FeedPreferences(revision: 5));
    return autonomy.preferences;
  }

  @override
  Future<WakeupSettingsData> getWakeupSettings() async =>
      const WakeupSettingsData();
}

Future<ProviderContainer> _pumpFeed(
  WidgetTester tester,
  _FeedAutonomyApi api, {
  Size size = const Size(390, 844),
  ValueNotifier<int>? tab,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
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
  addTearDown(container.dispose);
  addTearDown(api.close);
  await container.read(feedControllerProvider.notifier).refresh();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: TalariaTheme.light(),
        home: Scaffold(
          body: tab == null
              ? feed_ui.FeedPage(onOpenChat: () {})
              : ValueListenableBuilder<int>(
                  valueListenable: tab,
                  builder: (_, index, _) => IndexedStack(
                    index: index,
                    children: [
                      const SizedBox.expand(),
                      feed_ui.FeedPage(active: index == 1, onOpenChat: () {}),
                    ],
                  ),
                ),
        ),
      ),
    ),
  );
  await tester.pump();
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Feed autonomy models parse runs, preferences and friendly outcome labels', () {
    final data = FeedAutonomyData.fromJson({
      'enabled': false,
      'policy': {'max_unread_backlog': 6},
      'recent_runs': [
        {
          'run_id': 'r1',
          'status': 'completed',
          'outcome': 'published',
          'published_count': 1,
        },
        {
          'run_id': 'r2',
          'status': 'completed',
          'outcome': 'empty',
          'published_count': 0,
        },
        {
          'run_id': 'r3',
          'status': 'skipped',
          'outcome': 'skipped_unread_backlog',
        },
        {'run_id': 'r4', 'status': 'unknown', 'outcome': 'unknown'},
      ],
      'preferences': {
        'revision': 3,
        'boost_topics': ['ai'],
        'muted_topics': ['sport'],
        'style_notes': '简洁',
      },
    });
    expect(data.enabled, isFalse);
    expect(data.summaryLabel, '已关闭');
    expect(data.preferences.revision, 3);
    expect(data.preferences.boostTopics, ['ai']);
    expect(data.preferences.mutedTopics, ['sport']);
    expect(data.preferences.styleNotes, '简洁');
    expect(data.recentRuns.map((run) => run.outcomeLabel).toList(), [
      '生成 1 条',
      '暂无合适内容',
      '未读已满跳过',
      '状态未知',
    ]);
  });

  test('TalariaApi supports batch read and feed autonomy endpoints', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.url.path == '/api/v1/feed/read-batch') {
        return http.Response(
          jsonEncode({'updated': 2, 'unread_count': 3}),
          200,
        );
      }
      if (request.url.path == '/api/v1/feed/read-all') {
        return http.Response(jsonEncode({'updated': 3, 'unread_count': 0}), 200);
      }
      if (request.url.path == '/api/v1/feed/autonomy' &&
          request.method == 'GET') {
        return http.Response(
          jsonEncode({
            'enabled': true,
            'policy': {'cooldown_hours': 6},
            'recent_runs': [],
            'preferences': {'revision': 1, 'boost_topics': [], 'muted_topics': [], 'style_notes': ''},
          }),
          200,
        );
      }
      if (request.url.path == '/api/v1/feed/autonomy' &&
          request.method == 'PATCH') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'enabled': body['enabled'],
            'policy': {},
            'recent_runs': [],
            'preferences': {'revision': 1},
          }),
          200,
        );
      }
      if (request.url.path == '/api/v1/feed/preferences' &&
          request.method == 'DELETE') {
        return http.Response(
          jsonEncode({
            'revision': 9,
            'boost_topics': [],
            'muted_topics': [],
            'style_notes': '',
          }),
          200,
        );
      }
      return http.Response('{}', 404);
    });
    final api = TalariaApi(
      const AppConfig(serverUrl: 'http://fake.test', token: 'tok'),
      client: client,
    );
    addTearDown(api.close);

    expect(await api.markFeedReadBatch([1, 2]), 3);
    expect(requests.last.method, 'POST');
    expect(requests.last.url.path, '/api/v1/feed/read-batch');
    expect(jsonDecode(requests.last.body), {'item_ids': [1, 2]});

    expect(await api.markAllFeedRead(), 0);
    expect(requests.last.url.path, '/api/v1/feed/read-all');

    final fetched = await api.getFeedAutonomy();
    expect(fetched.enabled, isTrue);
    expect(fetched.policy['cooldown_hours'], 6);

    final patched = await api.patchFeedAutonomy(enabled: false);
    expect(requests.last.method, 'PATCH');
    expect(jsonDecode(requests.last.body), {'enabled': false});
    expect(patched.enabled, isFalse);

    final cleared = await api.deleteFeedPreferences();
    expect(requests.last.method, 'DELETE');
    expect(cleared.revision, 9);
  });

  testWidgets('unread feed auto-marks read on like, talk and source link tap', (tester) async {
    for (final action in ['like', 'talk', 'source']) {
      final api = _FeedAutonomyApi(
        items: [
          const FeedItem(
            id: 1,
            title: '未读动态',
            summary: '短帖内容',
            sourceUrls: ['https://arxiv.org/abs/2501.00001'],
            topic: 'ai',
          ),
        ],
      );
      final container = await _pumpFeed(tester, api);
      expect(container.read(feedControllerProvider).unreadCount, 1);

      if (action == 'like') {
        await tester.tap(find.byTooltip('喜欢').first);
        await tester.pumpAndSettle();
        expect(api.feedbackCalls.last, (1, 'like'));
        expect(api.readCalls, contains(1));
      } else if (action == 'talk') {
        await tester.tap(find.text('聊聊'));
        await tester.pumpAndSettle();
        expect(api.readCalls, contains(1));
        expect(container.read(pendingQuoteProvider)?.feedItemId, 1);
      } else {
        await tester.tap(find.text('未读动态'));
        await tester.pumpAndSettle();
        expect(api.readCalls, contains(1));
      }
      expect(container.read(feedControllerProvider).unreadCount, 0);
      expect(container.read(feedControllerProvider).items.single.isRead, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  });

  testWidgets('visible unread cards batch mark read after 1.5s dwell', (tester) async {
    final api = _FeedAutonomyApi(
      items: [
        const FeedItem(
          id: 1,
          title: '第一条未读',
          summary: '短帖内容一',
          topic: 'ai',
        ),
        const FeedItem(
          id: 2,
          title: '第二条未读',
          summary: '短帖内容二',
          topic: 'tech',
        ),
      ],
    );
    final container = await _pumpFeed(tester, api);
    expect(container.read(feedControllerProvider).unreadCount, 2);

    // Not marked before the dwell threshold.
    await tester.pump(const Duration(milliseconds: 1000));
    expect(api.batchReadCalls, isEmpty);

    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(api.batchReadCalls, isNotEmpty);
    expect(api.batchReadCalls.expand((ids) => ids).toSet(), {1, 2});
    expect(container.read(feedControllerProvider).unreadCount, 0);
  });

  testWidgets('hidden tabs, covered routes and background time do not count as dwell',
      (tester) async {
    final api = _FeedAutonomyApi(items: [const FeedItem(id: 1, title: '未读')]);
    final tab = ValueNotifier(0);
    addTearDown(tab.dispose);
    await _pumpFeed(tester, api, tab: tab);

    Future<void> waitHidden() async {
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 300));
      expect(api.batchReadCalls, isEmpty);
    }

    await waitHidden();
    tab.value = 1;
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    tab.value = 0;
    await tester.pump();
    await waitHidden();
    tab.value = 1;
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(nav.push<void>(MaterialPageRoute(builder: (_) => const Scaffold())));
    await tester.pumpAndSettle();
    await waitHidden();
    nav.pop();
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    await waitHidden();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1400));
    expect(api.batchReadCalls, isEmpty);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 300));
    expect(api.batchReadCalls, [[1]]);
  });

  testWidgets('late batch response cannot restore a stale badge after refresh', (tester) async {
    final gate = Completer<void>();
    final api = _FeedAutonomyApi(items: [
      const FeedItem(id: 1, title: '第一条'),
      const FeedItem(id: 2, title: '第二条'),
    ])..batchGate = gate;
    final container = await _pumpFeed(tester, api);
    final controller = container.read(feedControllerProvider.notifier);
    final first = controller.markReadBatch([1]);
    await controller.markReadBatch([2]);
    await controller.refresh();
    gate.complete();
    await first;
    final state = container.read(feedControllerProvider);
    expect(state.items.every((item) => item.isRead), isTrue);
    expect(state.unreadCount, 0);
    await tester.pumpAndSettle();
    expect(container.read(feedControllerProvider).unreadCount, 0);
  });

  testWidgets('quick scrolling past unread cards does not mark them read', (tester) async {
    final api = _FeedAutonomyApi(
      items: [
        for (var i = 1; i <= 12; i++)
          FeedItem(
            id: i,
            title: '未读卡片 $i',
            summary: '这是一段较长的短帖内容，用于让卡片在视口中占据足够高度。' * 2,
            topic: 'ai',
          ),
      ],
    );
    final container = await _pumpFeed(tester, api, size: const Size(390, 640));
    await tester.pump(const Duration(milliseconds: 900));
    expect(api.batchReadCalls, isEmpty);

    // Swipe quickly while the dwell timer is still running; no card should be marked yet.
    await tester.drag(find.byType(ListView), const Offset(0, -1400));
    await tester.pump(const Duration(milliseconds: 300));
    expect(api.batchReadCalls, isEmpty);
    expect(container.read(feedControllerProvider).unreadCount, 12);
  });

  testWidgets('FeedPage has no manual generate or refresh button', (tester) async {
    final api = _FeedAutonomyApi(
      items: [
        const FeedItem(
          id: 1,
          title: '阅读流动态',
          summary: '短帖',
          isRead: true,
        ),
      ],
    );
    await _pumpFeed(tester, api);
    await tester.pumpAndSettle();
    expect(find.text('生成动态'), findsNothing);
    expect(find.text('立即生成'), findsNothing);
    expect(find.text('刷新动态'), findsNothing);
    expect(find.byIcon(Icons.refresh_rounded), findsNothing);
    expect(find.byIcon(Icons.auto_awesome_outlined), findsNothing);
  });

  testWidgets('settings exposes minimal Feed autonomy switch, runs and read-only preferences',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _FeedAutonomyApi(
      autonomy: const FeedAutonomyData(
        enabled: true,
        preferences: FeedPreferences(
          revision: 2,
          boostTopics: ['ai'],
          mutedTopics: ['sport'],
          styleNotes: '克制清晰',
        ),
        recentRuns: [
          FeedAutonomyRun(
            runId: 'r1',
            status: 'completed',
            outcome: 'published',
            publishedCount: 1,
            startedAt: '2026-12-30T04:00:00.000Z',
          ),
          FeedAutonomyRun(
            runId: 'r2',
            status: 'completed',
            outcome: 'empty',
            startedAt: '2026-12-30T03:00:00.000Z',
          ),
          FeedAutonomyRun(
            runId: 'r3',
            status: 'skipped',
            outcome: 'skipped_unread_backlog',
            startedAt: '2026-12-30T02:00:00.000Z',
          ),
          FeedAutonomyRun(
            runId: 'r4',
            status: 'unknown',
            outcome: 'unknown',
            startedAt: '2026-12-30T01:00:00.000Z',
          ),
        ],
      ),
    );
    addTearDown(api.close);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-assistant-card')));
    await tester.pumpAndSettle();
    expect(find.text('动态自主生成'), findsOneWidget);

    await tester.drag(find.text('模型与推理'), const Offset(0,-350));
    await tester.pumpAndSettle();
    await tester.tap(find.text('动态自主生成'));
    await tester.pumpAndSettle();
    expect(find.text('自动生成动态'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('冷却'), findsNothing);
    expect(find.textContaining('未读水位'), findsNothing);
    expect(find.textContaining('每日上限'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('feed-autonomy-switch')));
    await tester.pumpAndSettle();
    expect(api.patchCalls, [false]);
    expect(tester.widget<Switch>(find.byKey(const ValueKey('feed-autonomy-switch'))).value,
        isFalse);

    // Recent runs are folded until expanded.
    expect(find.text('生成 1 条'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('feed-autonomy-runs-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('生成 1 条'), findsOneWidget);
    expect(find.text('暂无合适内容'), findsOneWidget);
    expect(find.text('未读已满跳过'), findsOneWidget);
    expect(find.text('状态未知'), findsOneWidget);

    // Taste profile is read-only, with only a clear action.
    expect(find.text('偏好主题'), findsOneWidget);
    expect(find.text('屏蔽主题'), findsOneWidget);
    expect(find.text('ai'), findsOneWidget);
    expect(find.text('sport'), findsOneWidget);
    expect(find.text('风格说明'), findsOneWidget);
    expect(find.text('克制清晰'), findsOneWidget);
    expect(find.text('清空偏好'), findsOneWidget);

    await tester.tap(find.text('清空偏好'));
    await tester.pumpAndSettle();
    expect(find.text('清空动态口味偏好？'), findsOneWidget);
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(api.deletePreferencesCalls, 1);
    expect(
      find.text('通过日常点赞、不感兴趣或在对话中告诉助手即可自动调整'),
      findsOneWidget,
    );
  });
}
