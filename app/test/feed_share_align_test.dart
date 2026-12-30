import 'dart:async';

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
import 'package:talaria/features/chat/message_bubble.dart';
import 'package:talaria/features/feed/feed_page.dart' as feed_ui;

class _FeedTestApi extends TalariaApi {
  _FeedTestApi(
    this.items, {
    AppConfig config = const AppConfig(serverUrl: 'http://fake.test', token: 'tok'),
  }) : super(config);

  final List<FeedItem> items;
  final List<(int, String?)> feedbackCalls = [];
  final List<int> readCalls = [];
  final feedbackGates = <int, Completer<void>>{};

  @override
  Future<List<Message>> getMessages({int limit = 300}) async => const [];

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
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) async {
    feedbackCalls.add((id, feedback));
    final gate = feedbackGates.remove(id);
    if (gate != null) await gate.future;
    final idx = items.indexWhere((i) => i.id == id);
    final updated = feedback == null
        ? items[idx].copyWith(clearFeedback: true, feedbackRev: items[idx].feedbackRev + 1)
        : items[idx].copyWith(
            feedback: feedback,
            feedbackRev: items[idx].feedbackRev + 1,
            isRead: feedback == 'dislike' ? true : items[idx].isRead,
          );
    items[idx] = updated;
    return updated;
  }
}

void main() {
  testWidgets('Feed empty state and top direction bar reflect v1.1 copy without monitor wording',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _FeedTestApi([]);
    addTearDown(api.close);

    var openedChat = false;
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: Scaffold(
            body: feed_ui.FeedPage(onOpenChat: () => openedChat = true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('监控变化'), findsNothing);
    expect(find.text('暂无动态'), findsOneWidget);
    expect(find.text('新动态会出现在这里'), findsOneWidget);
    expect(find.textContaining('调整动态方向'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('全部'), findsNothing);
    expect(find.text('未读'), findsNothing);
    expect(find.text('喜欢'), findsNothing);
    expect(openedChat, isFalse);
  });

  testWidgets('Feed list shows summary only, opens detail page for full markdown, and supports like/dislike & quote',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _FeedTestApi([
      const FeedItem(
        id: 1,
        title: '早间慢读简报',
        summary: '这是一段精炼摘要',
        contentMd: '## 完整正文标题\n\n这里是仅在详情页完整展开的长文段落内容。',
        sourceTag: 'briefing',
      ),
      const FeedItem(
        id: 2,
        title: '不太感兴趣的推送',
        summary: '将被划掉隐藏',
        sourceTag: 'agent',
      ),
    ]);
    addTearDown(api.close);

    var openedChat = false;
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);

    await container.read(feedControllerProvider.notifier).refresh();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: Scaffold(
            body: feed_ui.FeedPage(onOpenChat: () => openedChat = true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // List view shows summary and hides full long markdown body until detail is opened.
    expect(find.text('早间慢读简报'), findsOneWidget);
    expect(find.text('这是一段精炼摘要'), findsOneWidget);
    expect(find.textContaining('仅在详情页完整展开'), findsNothing);
    expect(find.text('全文 ›'), findsOneWidget);
    expect(find.text('已收藏'), findsNothing);
    // Filter pills are removed; cards still expose like/dislike icon actions.
    expect(find.text('全部'), findsNothing);
    expect(find.text('喜欢'), findsNothing);
    expect(find.byTooltip('喜欢'), findsWidgets);

    // Like first item.
    await tester.tap(find.byTooltip('喜欢').first);
    await tester.pumpAndSettle();
    expect(api.feedbackCalls.last, (1, 'like'));
    expect(container.read(feedControllerProvider).items.first.isLiked, isTrue);

    // Dislike second item via overflow menu -> removed from list immediately.
    await tester.tap(find.byTooltip('更多').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('不感兴趣（减少同类推荐）'));
    await tester.pumpAndSettle();
    expect(api.feedbackCalls.last, (2, 'dislike'));
    expect(find.text('不太感兴趣的推送'), findsNothing);

    // Tap first card to open detail page -> marks read and renders full markdown.
    await tester.tap(find.text('早间慢读简报'));
    await tester.pumpAndSettle();
    expect(api.readCalls, contains(1));
    expect(find.text('动态详情'), findsOneWidget);
    expect(find.textContaining('仅在详情页完整展开'), findsOneWidget);

    // Quote to chat from detail page.
    await tester.tap(find.text('讨论'));
    await tester.pumpAndSettle();
    expect(openedChat, isTrue);
    expect(container.read(pendingQuoteProvider)?.feedItemId, 1);
  });

  testWidgets('Drawer enables Goals and keeps Ideas as the only placeholder',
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

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TalariaApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('打开导航'));
    await tester.pumpAndSettle();

    expect(find.text('即将推出'), findsOneWidget);
    expect(find.textContaining('Phase 2'), findsNothing);
    expect(find.textContaining('灵感沉淀'), findsNothing);
    expect(find.text('长期目标追踪 · Phase 2'), findsNothing);
    expect(find.textContaining('飞鞋'), findsNothing);
    expect(find.textContaining('实时连接'), findsNothing);
    expect(find.byTooltip('设置'), findsOneWidget);
  });

  testWidgets('MessageBubble places copy, reply, and time outside below the bubble container',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: Scaffold(
            body: ListView(
              children: const [
                MessageBubble(
                  message: Message(
                    id: 1,
                    segmentId: 1,
                    role: 'user',
                    contentMd: '用户提问内容',
                    createdAt: '2026-12-28T10:00:00Z',
                  ),
                ),
                MessageBubble(
                  message: Message(
                    id: 2,
                    segmentId: 1,
                    role: 'assistant',
                    contentMd: '助手回复内容',
                    createdAt: '2026-12-28T10:01:00Z',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bubbles = find.byType(AnimatedContainer);
    final copies = find.byTooltip('复制消息内容');
    final replies = find.byTooltip('引用并回复');
    expect(bubbles, findsNWidgets(2));
    expect(copies, findsNWidgets(2));
    expect(replies, findsNWidgets(2));

    // Footer actions must sit outside and below each bubble container.
    for (var i = 0; i < 2; i++) {
      expect(
        find.descendant(of: bubbles.at(i), matching: find.byTooltip('复制消息内容')),
        findsNothing,
      );
      expect(
        find.descendant(of: bubbles.at(i), matching: find.byTooltip('引用并回复')),
        findsNothing,
      );
      final bubbleBottom = tester.getBottomLeft(bubbles.at(i)).dy;
      final copyTop = tester.getTopLeft(copies.at(i)).dy;
      expect(copyTop, greaterThanOrEqualTo(bubbleBottom));
    }
  });

  test('Switching servers isolates real Drift feed cache, same-URL token change, and hides plaintext token',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    // Seed unattributed legacy cache and prove offline initialization never reuses it.
    await db.cacheFeed(
      const [FeedItem(id: 99, title: '旧版未归属条目', feedback: 'like')],
      unreadCount: 1,
    );
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://server-a.test',
      'talaria.token': 'secret-token-a',
    });
    final prefsLegacy = await SharedPreferences.getInstance();
    final offlineA = _OfflineFeedApi(
      const AppConfig(serverUrl: 'http://server-a.test', token: 'secret-token-a'),
    );
    addTearDown(offlineA.close);
    final containerLegacy = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefsLegacy),
        apiProvider.overrideWithValue(offlineA),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(containerLegacy.dispose);
    await containerLegacy.read(feedControllerProvider.notifier).initialize();
    expect(containerLegacy.read(feedControllerProvider).items, isEmpty);
    expect(containerLegacy.read(feedControllerProvider).unreadCount, 0);

    // Online load on Server A caches item #1 under hashed connection key.
    final apiA = _FeedTestApi(
      [const FeedItem(id: 1, title: 'Server A 条目', summary: '来自 A', feedback: 'like')],
      config: const AppConfig(serverUrl: 'http://server-a.test', token: 'secret-token-a'),
    );
    addTearDown(apiA.close);
    final containerA = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefsLegacy),
        apiProvider.overrideWithValue(apiA),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(containerA.dispose);

    await containerA.read(feedControllerProvider.notifier).initialize();
    String? storedKey;
    for (var i = 0; i < 20 && storedKey == null; i++) {
      storedKey = await db.getMeta('cached_feed_server');
      if (storedKey == null) await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(containerA.read(feedControllerProvider).items.single.title, 'Server A 条目');
    expect(storedKey, isNotNull);
    expect(storedKey, startsWith('http://server-a.test#'));
    expect(storedKey, isNot(contains('secret-token-a')));

    // Same URL with a different token while offline must NOT read Server A's cache.
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://server-a.test',
      'talaria.token': 'secret-token-a2',
    });
    final prefsSameUrlOtherToken = await SharedPreferences.getInstance();
    final apiA2 = _OfflineFeedApi(
      const AppConfig(serverUrl: 'http://server-a.test', token: 'secret-token-a2'),
    );
    addTearDown(apiA2.close);
    final containerA2 = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefsSameUrlOtherToken),
        apiProvider.overrideWithValue(apiA2),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(containerA2.dispose);
    await containerA2.read(feedControllerProvider.notifier).initialize();
    expect(containerA2.read(feedControllerProvider).items, isEmpty);
    expect(containerA2.read(feedControllerProvider).unreadCount, 0);

    // Switch to Server B while offline: must NOT show Server A cached item or unread count.
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://server-b.test',
      'talaria.token': 'secret-token-b',
    });
    final prefsB = await SharedPreferences.getInstance();
    final apiB = _OfflineFeedApi(
      const AppConfig(serverUrl: 'http://server-b.test', token: 'secret-token-b'),
    );
    addTearDown(apiB.close);
    final containerB = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefsB),
        apiProvider.overrideWithValue(apiB),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(containerB.dispose);

    await containerB.read(feedControllerProvider.notifier).initialize();
    expect(containerB.read(feedControllerProvider).items, isEmpty);
    expect(containerB.read(feedControllerProvider).unreadCount, 0);
  });

  test('AppDatabase readCachedFeedSnapshot is atomic against concurrent cacheFeed overwrites',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    for (var i = 0; i < 10; i++) {
      await db.cacheFeed(
        const [
          FeedItem(
            id: 1,
            title: 'Title A',
            media: [
              {'id': 'att-a', 'filename': 'a.png'},
            ],
            feedback: 'like',
          ),
        ],
        unreadCount: 1,
        serverKey: 'server-a',
      );
      final readFuture = db.readCachedFeedSnapshot(serverKey: 'server-a');
      final writeFuture = db.cacheFeed(
        const [
          FeedItem(
            id: 1,
            title: 'Title B',
            media: [
              {'id': 'att-b', 'filename': 'b.png'},
            ],
          ),
        ],
        unreadCount: 2,
        serverKey: 'server-b',
      );
      final snap = await readFuture;
      await writeFuture;
      if (snap.items.isNotEmpty) {
        expect(snap.items.single.title, 'Title A');
        expect(snap.items.single.media.single['id'], 'att-a');
        expect(snap.items.single.feedback, 'like');
        expect(snap.unreadCount, 1);
      } else {
        expect(snap.unreadCount, 0);
      }
    }
  });

  test('Out-of-order markRead and toggleLike responses preserve both fields in memory and Drift',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://order.test',
      'talaria.token': 'tok-order',
    });
    final prefs = await SharedPreferences.getInstance();

    // Direction 1: markRead hangs -> toggleLike returns -> WS GET returns true/like -> stale markRead returns true/null.
    final api1 = _OrderedMutationApi();
    addTearDown(api1.close);
    final c1 = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api1),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(c1.dispose);
    final f1 = c1.read(feedControllerProvider.notifier);
    await f1.refresh();

    final readCompleter = Completer<FeedItem>();
    api1.nextReadCompleter = readCompleter;
    final readFuture = f1.markRead(c1.read(feedControllerProvider).items.single);

    await f1.toggleLike(c1.read(feedControllerProvider).items.single);
    api1.serverIsRead = true;
    await f1.refresh();
    expect(c1.read(feedControllerProvider).items.single.isRead, isTrue);
    expect(c1.read(feedControllerProvider).items.single.isLiked, isTrue);

    readCompleter.complete(const FeedItem(id: 1, title: '顺序测试', isRead: true, feedback: null));
    await readFuture;
    await f1.waitForPendingCache();

    expect(c1.read(feedControllerProvider).items.single.isRead, isTrue);
    expect(c1.read(feedControllerProvider).items.single.isLiked, isTrue);
    final key1 = await db.getMeta('cached_feed_server');
    final cached1 = await db.readCachedFeedSnapshot(serverKey: key1);
    expect(cached1.items.single.isRead, isTrue);
    expect(cached1.items.single.isLiked, isTrue);

    // Direction 2: toggleLike hangs -> markRead returns (unread=0) -> late toggleLike returns false/like.
    final api2 = _OrderedMutationApi();
    addTearDown(api2.close);
    final c2 = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api2),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(c2.dispose);
    final f2 = c2.read(feedControllerProvider.notifier);
    await f2.refresh();

    final likeCompleter = Completer<FeedItem>();
    api2.nextFeedbackCompleter = likeCompleter;
    final likeFuture = f2.toggleLike(c2.read(feedControllerProvider).items.single);

    await f2.markRead(c2.read(feedControllerProvider).items.single);
    expect(c2.read(feedControllerProvider).items.single.isRead, isTrue);
    expect(c2.read(feedControllerProvider).unreadCount, 0);

    api2.serverFeedback = 'like';
    likeCompleter.complete(const FeedItem(id: 1, title: '顺序测试', isRead: false, feedback: 'like'));
    await likeFuture;
    await f2.waitForPendingCache();

    expect(c2.read(feedControllerProvider).items.single.isRead, isTrue);
    expect(c2.read(feedControllerProvider).items.single.isLiked, isTrue);
    expect(c2.read(feedControllerProvider).unreadCount, 0);
    final cached2 = await db.readCachedFeedSnapshot(serverKey: await db.getMeta('cached_feed_server'));
    expect(cached2.items.single.isRead, isTrue);
    expect(cached2.items.single.isLiked, isTrue);
    expect(cached2.unreadCount, 0);
  });

  test('Pre-commit GET started after single like/dislike cannot erase persisted feedback in either completion order',
      () async {
    for (final isDislike in [false, true]) {
      for (final getFinishesFirst in [true, false]) {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        SharedPreferences.setMockInitialValues({
          'talaria.server_url': 'http://single-race.test',
          'talaria.token': 'tok-single',
        });
        final prefs = await SharedPreferences.getInstance();
        final api = _SingleWriteGetRaceApi();
        addTearDown(api.close);

        final c = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            apiProvider.overrideWithValue(api),
            databaseProvider.overrideWithValue(db),
          ],
        );
        addTearDown(c.dispose);
        final notifier = c.read(feedControllerProvider.notifier);
        await notifier.refresh();
        await notifier.waitForPendingCache();

        // Start a write that has not yet committed on server.
        final writeCompleter = Completer<FeedItem>();
        api.nextWriteCompleter = writeCompleter;
        final writeFuture = isDislike
            ? notifier.dislike(c.read(feedControllerProvider).items.single)
            : notifier.toggleLike(c.read(feedControllerProvider).items.single);

        // Start a GET before write commits (captures stale pre-write snapshot).
        final staleGetCompleter = Completer<FeedPage>();
        api.nextGetCompleter = staleGetCompleter;
        final getFuture = notifier.refresh();

        const staleSnapshot = FeedPage(
          items: [FeedItem(id: 1, title: '单写竞态', isRead: false, feedback: null)],
          unreadCount: 1,
        );
        final committedItem = FeedItem(
          id: 1,
          title: '单写竞态',
          isRead: isDislike,
          feedback: isDislike ? 'dislike' : 'like',
        );

        if (getFinishesFirst) {
          staleGetCompleter.complete(staleSnapshot);
          await getFuture;
          api.committedFeedback = committedItem.feedback;
          writeCompleter.complete(committedItem);
          expect(await writeFuture, isTrue);
        } else {
          api.committedFeedback = committedItem.feedback;
          writeCompleter.complete(committedItem);
          expect(await writeFuture, isTrue);
          staleGetCompleter.complete(staleSnapshot);
          await getFuture;
        }
        await notifier.waitForPendingCache();

        final state = c.read(feedControllerProvider);
        final serverKey = await db.getMeta('cached_feed_server');
        final cached = await db.readCachedFeedSnapshot(serverKey: serverKey);

        if (isDislike) {
          expect(state.items, isEmpty);
          expect(state.unreadCount, 0);
          expect(cached.items, isEmpty);
          expect(cached.unreadCount, 0);
        } else {
          expect(state.items.single.feedback, 'like');
          expect(state.unreadCount, 1);
          expect(cached.items.single.feedback, 'like');
          expect(cached.unreadCount, 1);
        }
      }
    }
  });

  testWidgets(
      'Switching URL or token destroys old list OpenUI form state so A input never leaks to B payload',
      (tester) async {
    for (final sameUrlDifferentToken in [false, true]) {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      SharedPreferences.setMockInitialValues({
        'talaria.server_url': 'http://server-a.test',
        'talaria.token': 'tok-a',
      });
      final prefs = await SharedPreferences.getInstance();

      final bPayloads = <Map<String, dynamic>>[];
      final apiA = _SwitchableOpenUiApi(
        config: const AppConfig(serverUrl: 'http://server-a.test', token: 'tok-a'),
        item: const FeedItem(
          id: 1,
          title: 'A 动态',
          summary: 'A 摘要',
          openuiDsl:
              'root = Card([QuickForm([Field("name", "名称")], submit_label: "提交A")])',
          isRead: true,
        ),
        recordedPayloads: [],
      );
      final configB = sameUrlDifferentToken
          ? const AppConfig(serverUrl: 'http://server-a.test', token: 'tok-b')
          : const AppConfig(serverUrl: 'http://server-b.test', token: 'tok-b');
      final apiB = _SwitchableOpenUiApi(
        config: configB,
        item: const FeedItem(
          id: 1,
          title: 'B 动态',
          summary: 'B 摘要',
          openuiDsl:
              'root = Card([ActionButtons([Action("go", "确认B", style: "primary")])])',
          isRead: true,
        ),
        recordedPayloads: bPayloads,
      );
      addTearDown(apiA.close);
      addTearDown(apiB.close);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          databaseProvider.overrideWithValue(db),
          apiProvider.overrideWith((ref) {
            final cfg = ref.watch(configProvider);
            if (!cfg.isConfigured) return null;
            return cfg.token == 'tok-b' ? apiB : apiA;
          }),
        ],
      );
      addTearDown(container.dispose);

      await container.read(feedControllerProvider.notifier).initialize();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: TalariaTheme.light(),
            home: Scaffold(body: feed_ui.FeedPage(onOpenChat: () {})),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Type secret input into Server A's QuickForm without submitting.
      final formFields = find.byType(TextField);
      await tester.enterText(formFields.last, 'A-private');
      await tester.pump();

      // Switch config to Server B (either new URL+token or same URL with new token).
      await container.read(configProvider.notifier).saveConfig(configB);
      await Future.wait([
        container.read(chatControllerProvider.notifier).resetAndLoad(),
        container.read(feedControllerProvider.notifier).resetAndLoad(),
      ]);
      await tester.pumpAndSettle();

      expect(find.text('B 动态'), findsOneWidget);
      expect(find.text('确认B'), findsOneWidget);
      expect(find.text('A-private'), findsNothing);

      // Tap B's button and assert B never receives A's form values.
      await tester.tap(find.text('确认B'));
      await tester.pumpAndSettle();

      expect(bPayloads.length, 1);
      final sent = bPayloads.single;
      expect(sent['action_id'], 'go');
      final values = sent['payload'] as Map<String, dynamic>? ?? const {};
      expect(values.toString(), isNot(contains('A-private')));
    }
  });

  testWidgets('Popping FeedDetailPage within same connection preserves in-flight OpenUI response',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://server-a.test',
      'talaria.token': 'tok-a',
    });
    final prefs = await SharedPreferences.getInstance();
    final openUiCompleter = Completer<Map<String, dynamic>>();
    final api = _OpenUiHangingApi(openUiCompleter);
    addTearDown(api.close);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);

    await container.read(feedControllerProvider.notifier).refresh();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: Scaffold(body: feed_ui.FeedPage(onOpenChat: () {})),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Enter detail, trigger OpenUI action, pop back to list before response arrives.
    await tester.tap(find.text('含交互卡片动态'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认执行'));
    await tester.pump();

    Navigator.of(tester.element(find.text('动态详情'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('动态详情'), findsNothing);

    // Complete response under same connection -> Chat accepts it and list reflects submitted state.
    openUiCompleter.complete({
      'card_id': 'feed-1',
      'turn_id': 77,
      'status': 'completed',
      'message': {
        'id': 77,
        'segment_id': 1,
        'role': 'assistant',
        'content_md': 'same-connection-result',
      },
    });
    await tester.pumpAndSettle();

    expect(container.read(chatControllerProvider).cards, contains('feed-1'));
    expect(
      container.read(chatControllerProvider).messages.any((m) => m.contentMd == 'same-connection-result'),
      isTrue,
    );
    expect(find.text('已提交'), findsOneWidget);
  });

  test('Newer feedback read by overlapping GET is not overwritten by stale earlier POST reply',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://replay.test',
      'talaria.token': 'tok-replay',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _TimestampReplayApi();
    addTearDown(api.close);

    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(c.dispose);
    final notifier = c.read(feedControllerProvider.notifier);
    await notifier.refresh();
    await notifier.waitForIdle();

    // Start POST like (.541) and hold its reply while another client cancels to null (.552).
    final staleLikeCompleter = Completer<FeedItem>();
    api.nextFeedbackCompleter = staleLikeCompleter;
    final likeFuture = notifier.toggleLike(c.read(feedControllerProvider).items.single);

    // Two overlapping GET refreshes observe the newer null (.552).
    api.serverItem = const FeedItem(
      id: 1,
      title: '跨端并发动态',
      feedback: null,
      updatedAt: '2026-12-28T15:51:43.552Z',
    );
    await notifier.refresh();
    await notifier.refresh();
    expect(c.read(feedControllerProvider).items.single.feedback, isNull);

    // Now release the older like reply (.541) -> must NOT overwrite newer null (.552).
    staleLikeCompleter.complete(
      const FeedItem(
        id: 1,
        title: '跨端并发动态',
        feedback: 'like',
        updatedAt: '2026-12-28T15:51:43.541Z',
      ),
    );
    await likeFuture;
    await notifier.waitForIdle();

    expect(c.read(feedControllerProvider).items.single.feedback, isNull);
    expect(
      c.read(feedControllerProvider).items.single.updatedAt,
      '2026-12-28T15:51:43.552Z',
    );
    final cached =
        await db.readCachedFeedSnapshot(serverKey: await db.getMeta('cached_feed_server'));
    expect(cached.items.single.feedback, isNull);
  });

  test('Overlapping markRead + failing dislike (with offline follow-up GET) preserves committed read and error',
      () async {
    for (final secondFailsFirst in [true, false]) {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      SharedPreferences.setMockInitialValues({
        'talaria.server_url': 'http://overlap-fail.test',
        'talaria.token': 'tok-overlap',
      });
      final prefs = await SharedPreferences.getInstance();
      final api = _OverlapFailureApi();
      addTearDown(api.close);

      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          apiProvider.overrideWithValue(api),
          databaseProvider.overrideWithValue(db),
        ],
      );
      addTearDown(c.dispose);
      final notifier = c.read(feedControllerProvider.notifier);
      await notifier.refresh();
      await notifier.waitForIdle();

      final readC = Completer<FeedItem>();
      final dislikeC = Completer<FeedItem>();
      api.nextReadCompleter = readC;
      api.completers = [dislikeC];
      api.failNextGet = true;

      final fRead = notifier.markRead(c.read(feedControllerProvider).items.single);
      final fDislike = notifier.dislike(c.read(feedControllerProvider).items.single);

      // Duplicate dislike while first dislike is in flight is deduplicated.
      expect(await notifier.dislike(c.read(feedControllerProvider).items.single), isFalse);
      expect(api.feedbackCallCount, 1);

      const readDone = FeedItem(
        id: 1,
        title: '重叠失败测试',
        isRead: true,
        updatedAt: '2026-12-28T16:00:01.000Z',
      );
      if (secondFailsFirst) {
        dislikeC.completeError(TalariaApiException('dislike failed'));
        expect(await fDislike, isFalse);
        readC.complete(readDone);
        await fRead;
      } else {
        readC.complete(readDone);
        await fRead;
        dislikeC.completeError(TalariaApiException('dislike failed'));
        expect(await fDislike, isFalse);
      }
      await notifier.waitForIdle();

      expect(c.read(feedControllerProvider).items.single.isRead, isTrue);
      expect(c.read(feedControllerProvider).unreadCount, 0);
      expect(c.read(feedControllerProvider).error, contains('dislike failed'));
      final cached =
          await db.readCachedFeedSnapshot(serverKey: await db.getMeta('cached_feed_server'));
      expect(cached.items.single.isRead, isTrue);
      expect(cached.unreadCount, 0);
    }
  });

  test(
      'Per-item feedback serialization guarantees earlier like/unlike cannot overtake later dislike on server, refresh, or MCP',
      () async {
    for (final scenario in ['like_then_dislike', 'unlike_then_dislike', 'failed_like_then_dislike']) {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      SharedPreferences.setMockInitialValues({
        'talaria.server_url': 'http://serial-fb.test',
        'talaria.token': 'tok-serial',
      });
      final prefs = await SharedPreferences.getInstance();
      final startLiked = scenario == 'unlike_then_dislike';
      final api = _SerializedServerRaceApi(initialFeedback: startLiked ? 'like' : null);
      addTearDown(api.close);

      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          apiProvider.overrideWithValue(api),
          databaseProvider.overrideWithValue(db),
        ],
      );
      addTearDown(c.dispose);
      final notifier = c.read(feedControllerProvider.notifier);
      await notifier.refresh();
      await notifier.waitForIdle();

      // Hold the first like/unlike HTTP request in flight.
      final firstGate = Completer<void>();
      api.holdFirstFeedbackGate = firstGate;
      final item = c.read(feedControllerProvider).items.single;
      final firstFuture = notifier.toggleLike(item);
      await api.firstRequestEntered.future;

      // User immediately taps "不感兴趣" while earlier like/unlike is still in flight.
      final dislikeFuture = notifier.dislike(item);
      await Future<void>.delayed(Duration.zero);

      // Dislike MUST wait behind the earlier feedback request so it can never be overtaken on the server.
      expect(api.arrivedFeedbackOrder, [startLiked ? null : 'like']);

      // Complete (or fail) the first request -> dislike now sends and commits last.
      if (scenario == 'failed_like_then_dislike') {
        firstGate.completeError(TalariaApiException('temporary error'));
        expect(await firstFuture, isFalse);
      } else {
        firstGate.complete();
        expect(await firstFuture, isTrue);
      }
      expect(await dislikeFuture, isTrue);
      await notifier.waitForIdle();

      expect(
        api.arrivedFeedbackOrder,
        [startLiked ? null : 'like', 'dislike'],
        reason: 'scenario=$scenario',
      );

      // Refresh from server -> disliked item stays hidden and MCP sees final 'dislike'.
      await notifier.refresh();
      await notifier.waitForIdle();
      expect(c.read(feedControllerProvider).items, isEmpty, reason: 'scenario=$scenario');
      expect(c.read(feedControllerProvider).unreadCount, 0, reason: 'scenario=$scenario');
      final cached =
          await db.readCachedFeedSnapshot(serverKey: await db.getMeta('cached_feed_server'));
      expect(cached.items, isEmpty, reason: 'scenario=$scenario');
      expect(api.mcpFeedbackSnapshot(), [
        {'id': 1, 'feedback': 'dislike'},
      ], reason: 'scenario=$scenario');
    }
  });

  test(
      'Hanging earlier like times out, recovers queue for dislike, allows retry on hanging dislike, and late arrival cannot overwrite confirmed dislike',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://hang.test',
      'talaria.token': 'tok-hang',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _HangingTimeoutRaceApi(
      feedbackTimeout: const Duration(milliseconds: 40),
    );
    addTearDown(api.close);

    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(c.dispose);
    final notifier = c.read(feedControllerProvider.notifier);
    await notifier.refresh();
    await notifier.waitForIdle();

    // Case 1: Earlier like hangs indefinitely (proxy stalls), user taps dislike while hung.
    api.hangNextFeedback = true;
    final item = c.read(feedControllerProvider).items.single;
    final hangingLike = notifier.toggleLike(item);
    await api.lastHungEntered.future;

    // Dislike queues behind hanging like; once like hits timeout, queue recovers and sends dislike.
    final queuedDislike = notifier.dislike(item);
    expect(await hangingLike, isFalse);
    expect(c.read(feedControllerProvider).error, contains('超时'));
    expect(await queuedDislike, isTrue);
    await notifier.waitForIdle();

    expect(c.read(feedControllerProvider).items, isEmpty);
    expect(c.read(feedControllerProvider).unreadCount, 0);
    expect(api.serverFeedback, 'dislike');

    // Now simulate the timed-out earlier like request finally arriving late at the server!
    final lateResult = api.deliverLateHungRequestsToServer();
    expect(lateResult, isNotEmpty);
    expect(api.serverFeedback, 'dislike');

    // Refresh from server -> item stays hidden and MCP sees 'dislike'.
    await notifier.refresh();
    await notifier.waitForIdle();
    expect(c.read(feedControllerProvider).items, isEmpty);
    expect(c.read(feedControllerProvider).unreadCount, 0);
    final cached =
        await db.readCachedFeedSnapshot(serverKey: await db.getMeta('cached_feed_server'));
    expect(cached.items, isEmpty);
    expect(api.mcpFeedbackSnapshot(), [
      {'id': 1, 'feedback': 'dislike'},
    ]);

    // Case 2: A hanging dislike itself times out, notifies user, releases pending guard, and retry succeeds.
    api.resetServerItemForRetryTest();
    await notifier.refresh();
    await notifier.waitForIdle();
    expect(c.read(feedControllerProvider).items.length, 1);

    api.hangNextFeedback = true;
    final item2 = c.read(feedControllerProvider).items.single;
    expect(await notifier.dislike(item2), isFalse);
    expect(c.read(feedControllerProvider).error, contains('超时'));
    expect(c.read(feedControllerProvider).items.length, 1);

    // User retries dislike -> must NOT stay blocked by _pendingDislikeIds.
    expect(await notifier.dislike(item2), isTrue);
    await notifier.waitForIdle();
    expect(c.read(feedControllerProvider).items, isEmpty);

    // Even if the first timed-out dislike (seq smaller) arrives late, server remains consistent.
    api.deliverLateHungRequestsToServer();
    expect(api.serverFeedback, 'dislike');
  });

  testWidgets(
      'Repeated taps on like or unlike while first POST is delayed preserve tap intent in list and detail, refresh, and MCP',
      (tester) async {
    for (final inDetail in [false, true]) {
      for (final startLiked in [false, true]) {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        SharedPreferences.setMockInitialValues({
          'talaria.server_url': 'http://serial-fb.test',
          'talaria.token': 'tok-serial',
        });
        final prefs = await SharedPreferences.getInstance();
        final api = _SerializedServerRaceApi(initialFeedback: startLiked ? 'like' : null);
        addTearDown(api.close);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            apiProvider.overrideWithValue(api),
            databaseProvider.overrideWithValue(db),
          ],
        );
        addTearDown(container.dispose);
        await container.read(feedControllerProvider.notifier).refresh();
        await container.read(feedControllerProvider.notifier).waitForIdle();

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: TalariaTheme.light(),
              home: Scaffold(body: feed_ui.FeedPage(onOpenChat: () {})),
            ),
          ),
        );
        await tester.pumpAndSettle();

        if (inDetail) {
          await tester.tap(find.text('串行竞态动态'));
          await tester.pumpAndSettle();
        }

        final gate = Completer<void>();
        api.holdFirstFeedbackGate = gate;
        final tooltip = startLiked ? '取消喜欢' : '喜欢';

        // Tap once (in flight) and tap the same still-unchanged button a second time.
        await tester.tap(find.byTooltip(tooltip));
        await tester.pump();
        await api.firstRequestEntered.future;
        await tester.tap(find.byTooltip(tooltip));
        await tester.pump();

        // Release first POST; second tap must preserve original intent rather than flipping it.
        gate.complete();
        await container.read(feedControllerProvider.notifier).waitForIdle();
        await tester.pumpAndSettle();

        final expectedFeedback = startLiked ? null : 'like';
        expect(api.arrivedFeedbackOrder, [expectedFeedback],
            reason: 'inDetail=$inDetail startLiked=$startLiked');

        // Verify persisted state after refresh and MCP snapshot.
        await container.read(feedControllerProvider.notifier).refresh();
        await container.read(feedControllerProvider.notifier).waitForIdle();
        await tester.pumpAndSettle();

        expect(
          container.read(feedControllerProvider).items.single.feedback,
          expectedFeedback,
          reason: 'inDetail=$inDetail startLiked=$startLiked',
        );
        expect(
          api.mcpFeedbackSnapshot(),
          expectedFeedback == null
              ? isEmpty
              : [
                  {'id': 1, 'feedback': 'like'},
                ],
          reason: 'inDetail=$inDetail startLiked=$startLiked',
        );
      }
    }
  });

  for (final inDetail in [false, true]) {
    for (final startLiked in [false, true]) {
      testWidgets('Feedback conflict discards queued taps (detail=$inDetail, liked=$startLiked)',
          (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        SharedPreferences.setMockInitialValues({
          'talaria.server_url': 'http://rev.test',
          'talaria.token': 'tok-rev',
        });
        final prefs = await SharedPreferences.getInstance();
        final initial = startLiked ? 'like' : null;
        final target = startLiked ? null : 'like';
        final server = _RevBackedFeedServer()
          ..isRead = true
          ..feedback = initial;
        final api = _RevBackedFeedApi(server, feedbackTimeout: const Duration(seconds: 10));
        addTearDown(api.close);

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            apiProvider.overrideWithValue(api),
            databaseProvider.overrideWithValue(db),
          ],
        );
        addTearDown(container.dispose);
        await container.read(feedControllerProvider.notifier).refresh();
        await container.read(feedControllerProvider.notifier).waitForIdle();

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: TalariaTheme.light(),
              home: Scaffold(body: feed_ui.FeedPage(onOpenChat: () {})),
            ),
          ),
        );
        await tester.pumpAndSettle();

        if (inDetail) {
          await tester.tap(find.text('跨设备修订号动态'));
          await tester.pumpAndSettle();
        }

        final gate = Completer<void>();
        api.holdFirstFeedbackGate = gate;
        final tooltip = startLiked ? '取消喜欢' : '喜欢';

        // Tap once (in flight) and tap the same still-unchanged button a second time.
        await tester.tap(find.byTooltip(tooltip));
        await tester.pump();
        expect(api.requests, [target]);
        await tester.tap(find.byTooltip(tooltip));
        await tester.pump();

        // B changes the preference twice while A's first request is delayed.
        server.applyOrThrow409(1, target);
        server.applyOrThrow409(1, initial);
        gate.complete();
        final controller = container.read(feedControllerProvider.notifier);
        await controller.waitForIdle();
        await tester.pumpAndSettle();
        expect(api.requests, [target]);
        expect(server.emittedEvents, 2);
        expect(container.read(feedControllerProvider).items.single.feedbackRev, 2);

        await controller.refresh();
        await controller.waitForIdle();
        await tester.pumpAndSettle();
        expect(container.read(feedControllerProvider).items.single.feedback, initial);
        expect(server.mcpFeedbackSnapshot(), [
          if (startLiked) {'id': 1, 'feedback': 'like'},
        ]);
        if (!inDetail) {
          expect(find.text('跨设备修订号动态'), findsOneWidget);
          expect(
            find.byTooltip(startLiked ? '取消喜欢' : '喜欢'),
            findsOneWidget,
          );
        }

        // Only a fresh tap may use B's revision.
        await tester.tap(find.byTooltip(tooltip));
        await tester.pump();
        await controller.waitForIdle();
        await tester.pumpAndSettle();
        expect(api.requests, [target, target]);
        expect(server.emittedEvents, 3);
        expect(server.feedback, target);
      });
    }
  }

  test('Conflict cancels queued dislike only for the affected item and permits retry', () async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    const first = FeedItem(id: 1, title: 'First');
    const second = FeedItem(id: 2, title: 'Second');
    final api = _FeedTestApi([first, second]);
    addTearDown(api.close);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      apiProvider.overrideWithValue(api),
      cacheEnabledProvider.overrideWithValue(false),
      databaseProvider.overrideWithValue(null),
    ]);
    addTearDown(container.dispose);
    final controller = container.read(feedControllerProvider.notifier);
    await controller.refresh();
    await controller.waitForIdle();

    final gate1 = api.feedbackGates[1] = Completer<void>();
    final gate2 = api.feedbackGates[2] = Completer<void>();
    final like1 = controller.toggleLike(first);
    final like2 = controller.toggleLike(second);
    final dislike1 = controller.dislike(first);
    final dislike2 = controller.dislike(second);
    await Future<void>.delayed(Duration.zero);
    expect(api.feedbackCalls, unorderedEquals([(1, 'like'), (2, 'like')]));

    api.items[0] = first.copyWith(feedbackRev: 2);
    gate1.completeError(TalariaApiException('Conflict',
        statusCode: 409, body: {'feed_item': api.items[0].toJson()}));
    expect(await like1, isFalse);
    expect(await dislike1, isFalse);
    gate2.complete();
    expect(await like2, isTrue);
    expect(await dislike2, isTrue);
    await controller.waitForIdle();
    expect(api.feedbackCalls.where((call) => call.$2 == 'dislike'), [(2, 'dislike')]);
    expect(await controller.dislike(container.read(feedControllerProvider).items.single), isTrue);
    expect(api.feedbackCalls.last, (1, 'dislike'));
    await controller.waitForIdle();
  });

  testWidgets('FeedPage omits direction input bar and reloads cleanly on server switch',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://server-a.test',
      'talaria.token': 'tok-a',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _FeedTestApi(
      [const FeedItem(id: 1, title: '旧动态')],
      config: const AppConfig(serverUrl: 'http://server-a.test', token: 'tok-a'),
    );
    addTearDown(api.close);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    await container.read(feedControllerProvider.notifier).refresh();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: Scaffold(body: feed_ui.FeedPage(onOpenChat: () {})),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsNothing);
    expect(find.text('旧动态'), findsOneWidget);

    api.items.clear();
    await container.read(feedControllerProvider.notifier).resetAndLoad();
    await tester.pumpAndSettle();
    expect(find.text('旧动态'), findsNothing);
    expect(find.text('暂无动态'), findsOneWidget);
  });

  test('Disposing ProviderContainer while cache queue is pending does not throw', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://dispose.test',
      'talaria.token': 'tok-dispose',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _FeedTestApi(
      const [FeedItem(id: 1, title: '测试销毁')],
      config: const AppConfig(serverUrl: 'http://dispose.test', token: 'tok-dispose'),
    );
    addTearDown(api.close);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        databaseProvider.overrideWithValue(db),
      ],
    );

    final notifier = container.read(feedControllerProvider.notifier);
    await notifier.refresh();
    final pending = notifier.waitForPendingCache();
    container.dispose();
    await pending;
  });

  test('All 8 timestamped markRead+toggleLike commit/reply/refresh-failure combinations preserve true/like/unread=0',
      () async {
    for (final readCommitsFirst in [true, false]) {
      for (final reverseReplies in [false, true]) {
        for (final followupGetFails in [false, true]) {
          final db = AppDatabase(NativeDatabase.memory());
          addTearDown(db.close);
          SharedPreferences.setMockInitialValues({
            'talaria.server_url': 'http://matrix8.test',
            'talaria.token': 'tok-matrix8',
          });
          final prefs = await SharedPreferences.getInstance();
          final api = _TimestampMatrixApi(followupGetFails: followupGetFails);
          addTearDown(api.close);

          final c = ProviderContainer(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              apiProvider.overrideWithValue(api),
              databaseProvider.overrideWithValue(db),
            ],
          );
          addTearDown(c.dispose);
          final notifier = c.read(feedControllerProvider.notifier);
          await notifier.refresh();
          await notifier.waitForIdle();

          final readC = Completer<FeedItem>();
          final likeC = Completer<FeedItem>();
          api.nextReadCompleter = readC;
          api.nextLikeCompleter = likeC;

          final item0 = c.read(feedControllerProvider).items.single;
          final fRead = notifier.markRead(item0);
          final fLike = notifier.toggleLike(item0);

          final FeedItem readResp;
          final FeedItem likeResp;
          if (readCommitsFirst) {
            readResp = const FeedItem(
              id: 1,
              title: '八组矩阵',
              isRead: true,
              feedback: null,
              updatedAt: '2026-12-28T17:00:01.000Z',
            );
            likeResp = const FeedItem(
              id: 1,
              title: '八组矩阵',
              isRead: true,
              feedback: 'like',
              updatedAt: '2026-12-28T17:00:02.000Z',
            );
          } else {
            likeResp = const FeedItem(
              id: 1,
              title: '八组矩阵',
              isRead: false,
              feedback: 'like',
              updatedAt: '2026-12-28T17:00:01.000Z',
            );
            readResp = const FeedItem(
              id: 1,
              title: '八组矩阵',
              isRead: true,
              feedback: 'like',
              updatedAt: '2026-12-28T17:00:02.000Z',
            );
          }
          api.finalServerItem = const FeedItem(
            id: 1,
            title: '八组矩阵',
            isRead: true,
            feedback: 'like',
            updatedAt: '2026-12-28T17:00:02.000Z',
          );

          final firstCompleter = readCommitsFirst ? readC : likeC;
          final firstResp = readCommitsFirst ? readResp : likeResp;
          final secondCompleter = readCommitsFirst ? likeC : readC;
          final secondResp = readCommitsFirst ? likeResp : readResp;

          if (reverseReplies) {
            secondCompleter.complete(secondResp);
            await Future<void>.delayed(Duration.zero);
            firstCompleter.complete(firstResp);
          } else {
            firstCompleter.complete(firstResp);
            await Future<void>.delayed(Duration.zero);
            secondCompleter.complete(secondResp);
          }

          await Future.wait([fRead, fLike]);
          await notifier.waitForIdle();

          final state = c.read(feedControllerProvider);
          expect(state.items.single.isRead, isTrue,
              reason: 'readFirst=$readCommitsFirst rev=$reverseReplies failGet=$followupGetFails');
          expect(state.items.single.feedback, 'like',
              reason: 'readFirst=$readCommitsFirst rev=$reverseReplies failGet=$followupGetFails');
          expect(state.unreadCount, 0,
              reason: 'readFirst=$readCommitsFirst rev=$reverseReplies failGet=$followupGetFails');

          final cached =
              await db.readCachedFeedSnapshot(serverKey: await db.getMeta('cached_feed_server'));
          expect(cached.items.single.isRead, isTrue);
          expect(cached.items.single.feedback, 'like');
          expect(cached.unreadCount, 0);
        }
      }
    }
  });

  testWidgets(
      'Switching server clears pending quote, removes stale detail route under overlay, and drops stale OpenUI reply',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://server-a.test',
      'talaria.token': 'tok-a',
    });
    final prefs = await SharedPreferences.getInstance();
    final openUiCompleter = Completer<Map<String, dynamic>>();
    final apiA = _OpenUiHangingApi(openUiCompleter);
    addTearDown(apiA.close);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(apiA),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);

    await container.read(feedControllerProvider.notifier).refresh();
    container.read(pendingQuoteProvider.notifier).set(
          PendingQuote(
            title: 'A 标题',
            content: 'private-a',
            feedItemId: 1,
            chatGeneration: container.read(chatControllerProvider).generation,
          ),
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: Scaffold(body: feed_ui.FeedPage(onOpenChat: () {})),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Open detail page and trigger in-flight OpenUI action.
    await tester.tap(find.text('含交互卡片动态'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认执行'));
    await tester.pump();

    // Push an extra route above FeedDetailPage, then switch server (reset controllers).
    final nav = Navigator.of(tester.element(find.text('动态详情')));
    nav.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('顶层设置页'))));
    await tester.pumpAndSettle();
    expect(find.text('顶层设置页'), findsOneWidget);

    await Future.wait([
      container.read(chatControllerProvider.notifier).resetAndLoad(),
      container.read(feedControllerProvider.notifier).resetAndLoad(),
    ]);
    await tester.pumpAndSettle();

    // Pending quote cleared and top overlay route remains intact while stale detail route is removed.
    expect(container.read(pendingQuoteProvider), isNull);
    expect(find.text('顶层设置页'), findsOneWidget);

    // Popping the top overlay lands back on FeedPage (stale FeedDetailPage is gone).
    nav.pop();
    await tester.pumpAndSettle();
    expect(find.text('动态详情'), findsNothing);

    // Late OpenUI response from old connection must be ignored and not pollute new ChatState.
    openUiCompleter.complete({
      'card_id': 'feed-1',
      'turn_id': 99,
      'status': 'completed',
      'message': {
        'id': 99,
        'segment_id': 1,
        'role': 'assistant',
        'content_md': 'leaked-from-a',
      },
    });
    await tester.pumpAndSettle();
    expect(container.read(chatControllerProvider).cards, isEmpty);
    expect(
      container.read(chatControllerProvider).messages.any((m) => m.contentMd == 'leaked-from-a'),
      isFalse,
    );
  });

  test('Stale in-flight GET refresh cannot resurrect a disliked feed item or overwrite Drift cache',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://race.test',
      'talaria.token': 'tok-race',
    });
    final prefs = await SharedPreferences.getInstance();
    final staleGet = Completer<FeedPage>();
    final api = _RaceFeedApi(staleGet);
    addTearDown(api.close);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(feedControllerProvider.notifier);
    // Initial load puts item #1 in state and Drift cache.
    await notifier.refresh();
    expect(container.read(feedControllerProvider).items.map((e) => e.id), [1]);

    // Start a slow refresh that will return stale item #1.
    api.holdNextGet = true;
    final slowRefresh = notifier.refresh();

    // User dislikes item #1 while slow GET is in flight.
    final disliked = await notifier.dislike(container.read(feedControllerProvider).items.single);
    expect(disliked, isTrue);
    expect(container.read(feedControllerProvider).items, isEmpty);
    expect(container.read(feedControllerProvider).unreadCount, 0);

    // Deliver stale GET response containing item #1.
    staleGet.complete(
      const FeedPage(
        items: [FeedItem(id: 1, title: '竞态条目')],
        unreadCount: 1,
      ),
    );
    await slowRefresh;
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(container.read(feedControllerProvider).items, isEmpty);
    expect(container.read(feedControllerProvider).unreadCount, 0);
    final serverKey = await db.getMeta('cached_feed_server');
    expect(await db.readCachedFeed(serverKey: serverKey), isEmpty);
    expect(await db.readCachedUnreadCount(serverKey: serverKey), 0);
  });

  testWidgets('Markdown preview expands link/image labels without \$1, detail avoids long sourceTag overflow and surfaces errors',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final longSource = List.filled(20, 'source-').join();
    final api = _FailingFeedbackFeedApi([
      FeedItem(
        id: 7,
        title: '无摘要链接卡片',
        summary: '',
        contentMd: '参考 [标签](https://x.org) 以及 ![图片](https://x.org/a.png)',
        sourceTag: longSource,
        isRead: true,
      ),
    ]);
    addTearDown(api.close);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    await container.read(feedControllerProvider.notifier).refresh();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: Scaffold(body: feed_ui.FeedPage(onOpenChat: () {})),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining(r'$1'), findsNothing);
    expect(find.textContaining('标签'), findsOneWidget);
    expect(find.textContaining('图片'), findsOneWidget);

    await tester.tap(find.text('无摘要链接卡片'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Trigger failing like inside detail page -> error banner must be visible on detail page.
    await tester.tap(find.byTooltip('喜欢'));
    await tester.pumpAndSettle();
    expect(find.textContaining('网络中断'), findsOneWidget);

    await tester.tap(find.byTooltip('关闭提示'));
    await tester.pumpAndSettle();
    expect(find.textContaining('网络中断'), findsNothing);
  });

  test('Cross-device and reconnect stale feedback writes are rejected via feedback_rev while live updates succeed', () async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://rev.test',
      'talaria.token': 'tok-rev',
    });
    final prefs = await SharedPreferences.getInstance();
    final sharedBackend = _RevBackedFeedServer();

    // --- Scenario 1: Device A like(seq=1) hangs & times out; Device A dislikes(seq=2);
    // Device B (stale list, rev=0) taps dislike; Device A's delayed like arrives -> rejected 409.
    final apiA = _RevBackedFeedApi(
      sharedBackend,
      feedbackTimeout: const Duration(milliseconds: 40),
    );
    final apiB = _RevBackedFeedApi(
      sharedBackend,
      feedbackTimeout: const Duration(milliseconds: 40),
    );
    addTearDown(apiA.close);
    addTearDown(apiB.close);

    final containerA = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(apiA),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ],
    );
    final containerB = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(apiB),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ],
    );
    addTearDown(containerA.dispose);
    addTearDown(containerB.dispose);

    final ctrlA = containerA.read(feedControllerProvider.notifier);
    final ctrlB = containerB.read(feedControllerProvider.notifier);
    await ctrlA.refresh();
    await ctrlB.refresh();
    expect(containerA.read(feedControllerProvider).items.single.feedbackRev, 0);
    expect(containerB.read(feedControllerProvider).items.single.feedbackRev, 0);

    // A's like stalls in proxy and times out locally.
    apiA.hangNextFeedback = true;
    final likeOk = await ctrlA.toggleLike(containerA.read(feedControllerProvider).items.single);
    expect(likeOk, isFalse);

    // A dislikes -> commits rev=1.
    final dislikeAOk = await ctrlA.dislike(containerA.read(feedControllerProvider).items.single);
    expect(dislikeAOk, isTrue);
    expect(sharedBackend.feedback, 'dislike');
    expect(sharedBackend.feedbackRev, 1);

    // B still holds stale rev=0 and taps dislike -> receives 409 with already-disliked item,
    // converges cleanly (returns true, hides item, no error).
    final dislikeBOk = await ctrlB.dislike(containerB.read(feedControllerProvider).items.single);
    expect(dislikeBOk, isTrue);
    expect(containerB.read(feedControllerProvider).items, isEmpty);
    expect(containerB.read(feedControllerProvider).error, isNull);

    // Deliver A's delayed like -> rejected 409, no extra event, feed hidden, MCP still dislike.
    final eventsBeforeLate = sharedBackend.emittedEvents;
    final lateStatuses = sharedBackend.deliverStalledRequests();
    expect(lateStatuses, [409]);
    expect(sharedBackend.emittedEvents, eventsBeforeLate);
    expect(sharedBackend.feedback, 'dislike');
    expect(sharedBackend.mcpFeedbackSnapshot(), [
      {'id': 1, 'feedback': 'dislike'},
    ]);

    // --- Scenario 2: Reconnect / restart with new session ID after old session's like hung.
    sharedBackend.reset();
    await ctrlA.resetAndLoad();
    expect(containerA.read(feedControllerProvider).items.single.feedbackRev, 0);

    apiA.hangNextFeedback = true;
    expect(
      await ctrlA.toggleLike(containerA.read(feedControllerProvider).items.single),
      isFalse,
    );

    // Simulate reconnect/restart creating a fresh session client_id.
    await ctrlA.resetAndLoad();
    expect(
      await ctrlA.dislike(containerA.read(feedControllerProvider).items.single),
      isTrue,
    );
    expect(sharedBackend.feedback, 'dislike');
    expect(sharedBackend.feedbackRev, 1);
    final eventsBeforeOldSession = sharedBackend.emittedEvents;

    // Old session's delayed like arrives -> rejected 409 despite different client_id.
    expect(sharedBackend.deliverStalledRequests(), [409]);
    expect(sharedBackend.emittedEvents, eventsBeforeOldSession);
    expect(sharedBackend.feedback, 'dislike');
    await ctrlA.refresh();
    expect(containerA.read(feedControllerProvider).items, isEmpty);
    expect(sharedBackend.mcpFeedbackSnapshot(), [
      {'id': 1, 'feedback': 'dislike'},
    ]);

    // --- Scenario 3: Conflict with differing remote feedback updates local state & allows retry.
    sharedBackend.reset();
    await ctrlA.resetAndLoad();
    await ctrlB.resetAndLoad();
    expect(await ctrlA.toggleLike(containerA.read(feedControllerProvider).items.single), isTrue);
    expect(sharedBackend.feedback, 'like');
    expect(sharedBackend.feedbackRev, 1);

    // B still at rev=0 taps dislike -> 409 syncs B to like(rev=1) with conflict hint;
    // user's second tap sends rev=1 and succeeds (rev=2).
    expect(await ctrlB.dislike(containerB.read(feedControllerProvider).items.single), isFalse);
    expect(containerB.read(feedControllerProvider).items.single.feedback, 'like');
    expect(containerB.read(feedControllerProvider).items.single.feedbackRev, 1);
    expect(containerB.read(feedControllerProvider).error, contains('其他设备更新'));

    expect(await ctrlB.dislike(containerB.read(feedControllerProvider).items.single), isTrue);
    expect(containerB.read(feedControllerProvider).items, isEmpty);
    expect(sharedBackend.feedback, 'dislike');
    expect(sharedBackend.feedbackRev, 2);
  });
}

class _OfflineFeedApi extends TalariaApi {
  _OfflineFeedApi(super.config);

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async {
    throw TalariaApiException('offline');
  }
}

class _RaceFeedApi extends TalariaApi {
  _RaceFeedApi(this.staleCompleter)
      : super(const AppConfig(serverUrl: 'http://race.test', token: 'tok-race'));

  final Completer<FeedPage> staleCompleter;
  bool holdNextGet = false;
  bool dislikedOnServer = false;

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) {
    if (holdNextGet) {
      holdNextGet = false;
      return staleCompleter.future;
    }
    if (dislikedOnServer) return Future.value(const FeedPage(items: [], unreadCount: 0));
    return Future.value(
      const FeedPage(
        items: [FeedItem(id: 1, title: '竞态条目')],
        unreadCount: 1,
      ),
    );
  }

  @override
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) async {
    if (feedback == 'dislike') dislikedOnServer = true;
    return FeedItem(
      id: id,
      title: '竞态条目',
      feedback: feedback,
      isRead: feedback == 'dislike',
    );
  }
}

class _FailingFeedbackFeedApi extends _FeedTestApi {
  _FailingFeedbackFeedApi(super.items);

  @override
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) async {
    throw TalariaApiException('网络中断');
  }
}

class _OrderedMutationApi extends TalariaApi {
  _OrderedMutationApi()
      : super(const AppConfig(serverUrl: 'http://order.test', token: 'tok-order'));

  bool serverIsRead = false;
  String? serverFeedback;
  Completer<FeedItem>? nextReadCompleter;
  Completer<FeedItem>? nextFeedbackCompleter;

  FeedItem _snapshot() => FeedItem(
        id: 1,
        title: '顺序测试',
        isRead: serverIsRead,
        feedback: serverFeedback,
      );

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async {
    final item = _snapshot();
    return FeedPage(items: [item], unreadCount: item.isRead ? 0 : 1);
  }

  @override
  Future<FeedItem> markFeedRead(int id) {
    final c = nextReadCompleter;
    if (c != null) {
      nextReadCompleter = null;
      return c.future;
    }
    serverIsRead = true;
    return Future.value(_snapshot());
  }

  @override
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) {
    final c = nextFeedbackCompleter;
    if (c != null) {
      nextFeedbackCompleter = null;
      return c.future;
    }
    serverFeedback = feedback;
    return Future.value(_snapshot());
  }
}

class _OpenUiHangingApi extends TalariaApi {
  _OpenUiHangingApi(this.completer)
      : super(const AppConfig(serverUrl: 'http://server-a.test', token: 'tok-a')) {
    turns = true;
  }

  final Completer<Map<String, dynamic>> completer;

  @override
  Future<List<Message>> getMessages({int limit = 300}) async => const [];

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async => const FeedPage(
        items: [
          FeedItem(
            id: 1,
            title: '含交互卡片动态',
            summary: '摘要',
            openuiDsl: 'root = Card([ActionButtons([Action("ok", "确认执行", style: "primary")])])',
            isRead: true,
          ),
        ],
        unreadCount: 0,
      );

  @override
  Future<Map<String, dynamic>> postInteraction({
    required String cardId,
    String? actionId,
    Map<String, dynamic> payload = const {},
    int? messageId,
    int? feedItemId,
  }) =>
      completer.future;
}

class _SingleWriteGetRaceApi extends TalariaApi {
  _SingleWriteGetRaceApi()
      : super(const AppConfig(serverUrl: 'http://single-race.test', token: 'tok-single'));

  String? committedFeedback;
  Completer<FeedItem>? nextWriteCompleter;
  Completer<FeedPage>? nextGetCompleter;

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) {
    final c = nextGetCompleter;
    if (c != null) {
      nextGetCompleter = null;
      return c.future;
    }
    if (committedFeedback == 'dislike') {
      return Future.value(const FeedPage(items: [], unreadCount: 0));
    }
    return Future.value(
      FeedPage(
        items: [FeedItem(id: 1, title: '单写竞态', isRead: false, feedback: committedFeedback)],
        unreadCount: 1,
      ),
    );
  }

  @override
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) {
    final c = nextWriteCompleter;
    if (c != null) {
      nextWriteCompleter = null;
      return c.future;
    }
    committedFeedback = feedback;
    return Future.value(
      FeedItem(id: id, title: '单写竞态', isRead: feedback == 'dislike', feedback: feedback),
    );
  }
}

class _SwitchableOpenUiApi extends TalariaApi {
  _SwitchableOpenUiApi({
    required AppConfig config,
    required this.item,
    required this.recordedPayloads,
  }) : super(config) {
    turns = true;
  }

  final FeedItem item;
  final List<Map<String, dynamic>> recordedPayloads;

  @override
  Future<List<Message>> getMessages({int limit = 300}) async => const [];

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async =>
      FeedPage(items: [item], unreadCount: item.isRead ? 0 : 1);

  @override
  Future<Map<String, dynamic>> postInteraction({
    required String cardId,
    String? actionId,
    Map<String, dynamic> payload = const {},
    int? messageId,
    int? feedItemId,
  }) async {
    recordedPayloads.add({
      'card_id': cardId,
      'action_id': actionId,
      'payload': payload,
      'feed_item_id': feedItemId,
    });
    return {'card_id': cardId, 'turn_id': 1, 'status': 'completed'};
  }
}

class _TimestampReplayApi extends TalariaApi {
  _TimestampReplayApi()
      : super(const AppConfig(serverUrl: 'http://replay.test', token: 'tok-replay'));

  FeedItem serverItem = const FeedItem(
    id: 1,
    title: '跨端并发动态',
    feedback: null,
    updatedAt: '2026-12-28T15:51:43.500Z',
  );
  Completer<FeedItem>? nextFeedbackCompleter;

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async =>
      FeedPage(items: [serverItem], unreadCount: serverItem.isRead ? 0 : 1);

  @override
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) {
    final c = nextFeedbackCompleter;
    if (c != null) {
      nextFeedbackCompleter = null;
      return c.future;
    }
    return Future.value(serverItem);
  }
}

class _OverlapFailureApi extends TalariaApi {
  _OverlapFailureApi()
      : super(const AppConfig(serverUrl: 'http://overlap-fail.test', token: 'tok-overlap'));

  List<Completer<FeedItem>> completers = [];
  Completer<FeedItem>? nextReadCompleter;
  int feedbackCallCount = 0;
  bool failNextGet = false;

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async {
    if (failNextGet) {
      throw TalariaApiException('offline');
    }
    return const FeedPage(
      items: [FeedItem(id: 1, title: '重叠失败测试', updatedAt: '2026-12-28T16:00:00.000Z')],
      unreadCount: 1,
    );
  }

  @override
  Future<FeedItem> markFeedRead(int id) {
    final c = nextReadCompleter;
    if (c != null) {
      nextReadCompleter = null;
      return c.future;
    }
    return Future.value(FeedItem(id: id, title: '重叠失败测试', isRead: true));
  }

  @override
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) {
    feedbackCallCount++;
    if (completers.isNotEmpty) {
      return completers.removeAt(0).future;
    }
    return Future.value(FeedItem(id: id, title: '重叠失败测试', feedback: feedback));
  }
}

class _SerializedServerRaceApi extends TalariaApi {
  _SerializedServerRaceApi({String? initialFeedback})
      : _serverFeedback = initialFeedback,
        super(const AppConfig(serverUrl: 'http://serial-fb.test', token: 'tok-serial'));

  String? _serverFeedback;
  bool _serverIsRead = false;
  int _tick = 0;
  Completer<void>? holdFirstFeedbackGate;
  final Completer<void> firstRequestEntered = Completer<void>();
  final List<String?> arrivedFeedbackOrder = [];

  String _nextTs() => '2026-12-28T18:00:0${++_tick}.000Z';

  List<Map<String, dynamic>> mcpFeedbackSnapshot() => [
        if (_serverFeedback != null) {'id': 1, 'feedback': _serverFeedback},
      ];

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async {
    if (_serverFeedback == 'dislike') {
      return const FeedPage(items: [], unreadCount: 0);
    }
    return FeedPage(
      items: [
        FeedItem(
          id: 1,
          title: '串行竞态动态',
          isRead: _serverIsRead,
          feedback: _serverFeedback,
          updatedAt: '2026-12-28T18:00:0$_tick.000Z',
        ),
      ],
      unreadCount: _serverIsRead ? 0 : 1,
    );
  }

  @override
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) async {
    arrivedFeedbackOrder.add(feedback);
    final gate = holdFirstFeedbackGate;
    if (gate != null) {
      holdFirstFeedbackGate = null;
      if (!firstRequestEntered.isCompleted) firstRequestEntered.complete();
      await gate.future;
    }
    _serverFeedback = feedback;
    if (feedback == 'dislike') _serverIsRead = true;
    return FeedItem(
      id: id,
      title: '串行竞态动态',
      isRead: _serverIsRead,
      feedback: _serverFeedback,
      updatedAt: _nextTs(),
    );
  }
}

class _TimestampMatrixApi extends TalariaApi {
  _TimestampMatrixApi({required this.followupGetFails})
      : super(const AppConfig(serverUrl: 'http://matrix8.test', token: 'tok-matrix8'));

  final bool followupGetFails;
  bool initialLoaded = false;
  FeedItem finalServerItem = const FeedItem(
    id: 1,
    title: '八组矩阵',
    isRead: false,
    feedback: null,
    updatedAt: '2026-12-28T17:00:00.000Z',
  );
  Completer<FeedItem>? nextReadCompleter;
  Completer<FeedItem>? nextLikeCompleter;

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async {
    if (!initialLoaded) {
      initialLoaded = true;
      return FeedPage(items: [finalServerItem], unreadCount: 1);
    }
    if (followupGetFails) {
      throw TalariaApiException('offline');
    }
    return FeedPage(
      items: [finalServerItem],
      unreadCount: finalServerItem.isRead ? 0 : 1,
    );
  }

  @override
  Future<FeedItem> markFeedRead(int id) {
    final c = nextReadCompleter;
    if (c != null) {
      nextReadCompleter = null;
      return c.future;
    }
    return Future.value(finalServerItem);
  }

  @override
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) {
    final c = nextLikeCompleter;
    if (c != null) {
      nextLikeCompleter = null;
      return c.future;
    }
    return Future.value(finalServerItem);
  }
}

class _HangingTimeoutRaceApi extends TalariaApi {
  _HangingTimeoutRaceApi({required super.feedbackTimeout})
      : super(
          const AppConfig(serverUrl: 'http://hang.test', token: 'tok-hang'),
        );

  String? serverFeedback;
  bool serverIsRead = false;
  int serverFeedbackRev = 0;
  String? serverClientId;
  int? serverClientSeq;
  final Map<String, int> serverClientSeqs = {};
  int _tick = 0;
  bool hangNextFeedback = false;
  Completer<void> lastHungEntered = Completer<void>();
  final List<(int, String?, int?, String?, int?)> _stalledRequests = [];

  void resetServerItemForRetryTest() {
    serverFeedback = null;
    serverIsRead = false;
    serverFeedbackRev = 0;
    serverClientId = null;
    serverClientSeq = null;
    serverClientSeqs.clear();
    _stalledRequests.clear();
    lastHungEntered = Completer<void>();
  }

  List<Map<String, dynamic>> mcpFeedbackSnapshot() => [
        if (serverFeedback != null) {'id': 1, 'feedback': serverFeedback},
      ];

  FeedItem _currentItem(int id) => FeedItem(
        id: id,
        title: '超时挂起动态',
        isRead: serverIsRead,
        feedback: serverFeedback,
        feedbackRev: serverFeedbackRev,
        updatedAt: '2026-12-28T19:00:0$_tick.000Z',
      );

  FeedItem _applyOnServer(
    int id,
    String? feedback,
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  ) {
    if (clientId != null && clientSeq != null) {
      final seen = serverClientSeqs[clientId];
      if (seen != null && clientSeq <= seen) {
        return _currentItem(id);
      }
    }
    if (expectedFeedbackRev != null && expectedFeedbackRev != serverFeedbackRev) {
      final sameSessionContinuation = expectedFeedbackRev < serverFeedbackRev &&
          clientId != null &&
          clientSeq != null &&
          serverClientId == clientId &&
          serverClientSeq != null &&
          clientSeq > serverClientSeq!;
      if (!sameSessionContinuation) {
        return _currentItem(id);
      }
    }
    serverFeedback = feedback;
    if (feedback == 'dislike') serverIsRead = true;
    serverFeedbackRev++;
    serverClientId = clientId;
    serverClientSeq = clientSeq;
    if (clientId != null && clientSeq != null) {
      serverClientSeqs[clientId] = clientSeq;
    }
    _tick++;
    return _currentItem(id);
  }

  List<FeedItem> deliverLateHungRequestsToServer() {
    final delivered = <FeedItem>[];
    for (final req in List<(int, String?, int?, String?, int?)>.of(_stalledRequests)) {
      delivered.add(_applyOnServer(req.$1, req.$2, req.$3, req.$4, req.$5));
    }
    _stalledRequests.clear();
    return delivered;
  }

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async {
    if (serverFeedback == 'dislike') {
      return const FeedPage(items: [], unreadCount: 0);
    }
    return FeedPage(
      items: [_currentItem(1)],
      unreadCount: serverIsRead ? 0 : 1,
    );
  }

  @override
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) {
    if (hangNextFeedback) {
      hangNextFeedback = false;
      _stalledRequests.add((id, feedback, expectedFeedbackRev, clientId, clientSeq));
      if (!lastHungEntered.isCompleted) lastHungEntered.complete();
      // Never completes -> simulates stalled proxy / TCP hang until client timeout triggers.
      return Completer<FeedItem>().future;
    }
    return Future.value(_applyOnServer(id, feedback, expectedFeedbackRev, clientId, clientSeq));
  }
}

class _RevBackedFeedServer {
  String? feedback;
  bool isRead = false;
  int feedbackRev = 0;
  String? lastClientId;
  int? lastClientSeq;
  final Map<String, int> clientSeqs = {};
  int emittedEvents = 0;
  int _tick = 0;
  final List<(int, String?, int?, String?, int?)> stalled = [];

  void reset() {
    feedback = null;
    isRead = false;
    feedbackRev = 0;
    lastClientId = null;
    lastClientSeq = null;
    clientSeqs.clear();
    emittedEvents = 0;
    stalled.clear();
  }

  FeedItem currentItem() => FeedItem(
        id: 1,
        title: '跨设备修订号动态',
        isRead: isRead,
        feedback: feedback,
        feedbackRev: feedbackRev,
        updatedAt: '2026-12-28T20:00:${_tick.toString().padLeft(2, '0')}.000Z',
      );

  List<Map<String, dynamic>> mcpFeedbackSnapshot() => [
        if (feedback != null) {'id': 1, 'feedback': feedback},
      ];

  FeedItem applyOrThrow409(
    int id,
    String? nextFeedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) {
    if (clientId != null && clientSeq != null) {
      final seen = clientSeqs[clientId];
      if (seen != null && clientSeq <= seen) {
        throw TalariaApiException(
          'Stale feedback revision',
          statusCode: 409,
          body: {'code': 'stale_feedback', 'feed_item': currentItem().toJson()},
        );
      }
    }
    if (expectedFeedbackRev != null && expectedFeedbackRev != feedbackRev) {
      final sameSessionContinuation = expectedFeedbackRev < feedbackRev &&
          clientId != null &&
          clientSeq != null &&
          lastClientId == clientId &&
          lastClientSeq != null &&
          clientSeq > lastClientSeq!;
      if (!sameSessionContinuation) {
        throw TalariaApiException(
          'Stale feedback revision',
          statusCode: 409,
          body: {'code': 'stale_feedback', 'feed_item': currentItem().toJson()},
        );
      }
    }
    feedback = nextFeedback;
    if (nextFeedback == 'dislike') isRead = true;
    feedbackRev++;
    lastClientId = clientId;
    lastClientSeq = clientSeq;
    if (clientId != null && clientSeq != null) {
      clientSeqs[clientId] = clientSeq;
    }
    emittedEvents++;
    _tick++;
    return currentItem();
  }

  List<int> deliverStalledRequests() {
    final statuses = <int>[];
    for (final req in List<(int, String?, int?, String?, int?)>.of(stalled)) {
      try {
        applyOrThrow409(
          req.$1,
          req.$2,
          expectedFeedbackRev: req.$3,
          clientId: req.$4,
          clientSeq: req.$5,
        );
        statuses.add(200);
      } on TalariaApiException catch (e) {
        statuses.add(e.statusCode ?? 500);
      }
    }
    stalled.clear();
    return statuses;
  }
}

class _RevBackedFeedApi extends TalariaApi {
  _RevBackedFeedApi(this.server, {required super.feedbackTimeout})
      : super(const AppConfig(serverUrl: 'http://rev.test', token: 'tok-rev'));

  final _RevBackedFeedServer server;
  final List<String?> requests = [];
  Completer<void>? holdFirstFeedbackGate;
  bool hangNextFeedback = false;

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async {
    if (server.feedback == 'dislike') {
      return const FeedPage(items: [], unreadCount: 0);
    }
    return FeedPage(
      items: [server.currentItem()],
      unreadCount: server.isRead ? 0 : 1,
    );
  }

  @override
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) async {
    requests.add(feedback);
    final gate = holdFirstFeedbackGate;
    holdFirstFeedbackGate = null;
    if (gate != null) await gate.future;
    if (hangNextFeedback) {
      hangNextFeedback = false;
      server.stalled.add((id, feedback, expectedFeedbackRev, clientId, clientSeq));
      return Completer<FeedItem>().future;
    }
    return Future.value(
      server.applyOrThrow409(
        id,
        feedback,
        expectedFeedbackRev: expectedFeedbackRev,
        clientId: clientId,
        clientSeq: clientSeq,
      ),
    );
  }
}
