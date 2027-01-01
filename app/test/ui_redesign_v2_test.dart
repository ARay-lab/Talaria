import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/brand.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/native_bridge.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/core/ui_primitives.dart';
import 'package:talaria/features/chat/chat_page.dart';
import 'package:talaria/features/chat/markdown_view.dart';
import 'package:talaria/features/chat/message_bubble.dart';
import 'package:talaria/features/feed/feed_page.dart' as feed_ui;
import 'package:talaria/features/feed/feed_widgets.dart';
import 'package:talaria/features/home_shell.dart';
import 'package:talaria/features/settings/settings_page.dart';
import 'package:talaria/features/settings/settings_subpages.dart';
import 'package:talaria/features/share/share_intake_sheet.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _RecordingFeedBrowser extends UrlLauncherPlatform {
  final List<String> launchedUrls = [];

  @override
  Null get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launchedUrls.add(url);
    return true;
  }
}

class _QueueAndFeedTestApi extends TalariaApi {
  _QueueAndFeedTestApi({
    this.messagesToReturn = const [],
    this.pendingToReturn = const [],
    this.feedItems = const [],
  }) : super(const AppConfig(serverUrl: 'http://fake.test', token: 'tok')) {
    turns = true;
    queueControls = true;
  }

  Completer<void>? messagesGate;
  List<Message> messagesToReturn;
  List<Map<String, dynamic>> pendingToReturn;
  List<FeedItem> feedItems;
  final List<List<int>> reorderCalls = [];
  final List<int> sendNowCalls = [];
  final List<int> readFeedIds = [];
  bool failReorder = false;
  Map<String, dynamic> Function(int turnId)? sendNowResponder;
  Map<int, Map<String, dynamic>> turnSnapshots = {};
  final StreamController<SseFrame> sseController = StreamController<SseFrame>.broadcast();

  @override
  Future<List<Message>> getMessages({int limit = 40, int? afterId}) async {
    turns = true;
    if (messagesGate != null) await messagesGate!.future;
    pending = pendingToReturn;
    return messagesToReturn;
  }

  @override
  Stream<SseFrame> follow(int id, int seq) => sseController.stream;

  @override
  Future<Map<String, dynamic>> turn(int id) async =>
      turnSnapshots[id] ?? {'turn_id': id, 'status': 'running'};

  @override
  Future<Map<String, dynamic>> reorderTurns(List<int> turnIds) async {
    reorderCalls.add(List<int>.of(turnIds));
    if (failReorder) throw TalariaApiException('reorder failed', statusCode: 500);
    return {'turn_ids': turnIds};
  }

  @override
  Future<Map<String, dynamic>> sendQueuedTurnNow(int turnId) async {
    sendNowCalls.add(turnId);
    return sendNowResponder?.call(turnId) ?? {'ok': true};
  }

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async {
    return FeedPage(
      items: feedItems,
      unreadCount: feedItems.where((i) => !i.isRead).length,
    );
  }

  @override
  Future<FeedItem> markFeedRead(int id) async {
    readFeedIds.add(id);
    final idx = feedItems.indexWhere((i) => i.id == id);
    final updated = feedItems[idx].copyWith(isRead: true);
    feedItems = [...feedItems]..[idx] = updated;
    return updated;
  }

  @override
  Future<List<SlashCommand>> getCommands() async => const [];

  @override
  Future<ProfileInfo> getProfile() async => const ProfileInfo(assistantName: '小飞翼');

  @override
  void close() {
    unawaited(sseController.close());
    super.close();
  }
}

class _RedesignV2Api extends TalariaApi {
  _RedesignV2Api({this.imageBytes})
      : super(const AppConfig(serverUrl: 'http://fake.test', token: 'tok'));

  final Uint8List? imageBytes;
  final List<Map<String, dynamic>> sentTurns = [];

  @override
  Future<List<Message>> getMessages({int limit = 40, int? afterId}) async {
    turns = true;
    return const [];
  }

  @override
  Future<ProfileInfo> getProfile() async => const ProfileInfo(
        assistantName: '小飞翼',
        avatarUrl: '/api/v1/attachments/avatar-1',
        model: 'gpt-5',
        hermesStatus: 'ok',
        hermesReachable: true,
      );

  @override
  Future<List<SlashCommand>> getCommands() async => const [];

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async =>
      const FeedPage();

  @override
  Future<GoalsList> getGoals({String status = 'active'}) async =>
      const GoalsList();

  @override
  Future<WakeupSettingsData> getWakeupSettings() async =>
      const WakeupSettingsData();

  @override
  Future<FeedAutonomyData> getFeedAutonomy() async => const FeedAutonomyData();

  @override
  Future<Map<String, dynamic>> startTurn(Map<String, dynamic> body) async {
    sentTurns.add(body);
    return {
      'turn_id': 99,
      'status': 'queued',
      'message': {
        'id': 99,
        'segment_id': 1,
        'role': 'user',
        'content_md': body['text'],
      },
    };
  }

  @override
  Future<List<int>> downloadAttachment(String id) async {
    if (imageBytes == null) {
      throw TalariaApiException('附件不存在', statusCode: 404);
    }
    return imageBytes!;
  }
}

Future<Uint8List> _makePng(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF4F5FD5),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Composer hot-switches IME setClient between send and newline on expand/shrink while preserving focus and selection',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _RedesignV2Api()..turns = true;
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
    await container.read(chatControllerProvider.notifier).initialize();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const Scaffold(body: ChatPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final fieldFinder = find.byType(TextField);
    await tester.tap(fieldFinder);
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    tester.binding.handleMetricsChanged();
    await tester.pump();
    addTearDown(tester.view.resetViewInsets);

    const draft = '第一行\n第二行';
    await tester.enterText(fieldFinder, draft);
    await tester.pumpAndSettle();

    // Place caret in the middle of the text.
    final controller = tester.widget<TextField>(fieldFinder).controller!;
    controller.selection = const TextSelection.collapsed(offset: 3);
    await tester.pump();

    tester.testTextInput.log.clear();

    // Expand composer -> must issue a fresh TextInput.setClient with newline action.
    await tester.tap(find.byTooltip('放大输入框'));
    await tester.pump();
    // Simulate a transient keyboard inset drop during IME restart: must NOT unfocus.
    tester.view.viewInsets = FakeViewPadding.zero;
    tester.binding.handleMetricsChanged();
    await tester.pumpAndSettle();

    final setClientCalls = tester.testTextInput.log
        .where((call) => call.method == 'TextInput.setClient')
        .toList();
    expect(setClientCalls, isNotEmpty);
    final expandConfig = setClientCalls.last.arguments[1] as Map<dynamic, dynamic>;
    expect(expandConfig['inputAction'], 'TextInputAction.newline');

    // Focus and caret selection are preserved seamlessly.
    final expandedField = tester.widget<TextField>(fieldFinder);
    expect(expandedField.focusNode!.hasFocus, isTrue);
    expect(expandedField.controller!.selection, const TextSelection.collapsed(offset: 3));

    // Pressing newline in expanded mode must NOT trigger send.
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pumpAndSettle();
    expect(api.sentTurns, isEmpty);

    // Shrink composer -> must issue a fresh TextInput.setClient with send action.
    tester.testTextInput.log.clear();
    await tester.tap(find.byTooltip('缩小输入框'));
    await tester.pumpAndSettle();

    final shrinkCalls = tester.testTextInput.log
        .where((call) => call.method == 'TextInput.setClient')
        .toList();
    expect(shrinkCalls, isNotEmpty);
    final shrinkConfig = shrinkCalls.last.arguments[1] as Map<dynamic, dynamic>;
    expect(shrinkConfig['inputAction'], 'TextInputAction.send');
    expect(tester.widget<TextField>(fieldFinder).focusNode!.hasFocus, isTrue);
  });

  testWidgets('MarkdownView renders hosted and external images with preview and gracefully degrades unsafe URLs',
      (tester) async {
    late Uint8List bytes;
    await tester.runAsync(() async {
      bytes = await _makePng(200, 120);
    });
    final api = _RedesignV2Api(imageBytes: bytes);
    addTearDown(api.close);
    final container = ProviderContainer(
      overrides: [apiProvider.overrideWithValue(api)],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const Scaffold(
            body: SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: MarkdownView(
                '![托管图](/api/v1/attachments/img_42)\n\n'
                '![外链图](https://cdn.example.com/pic.png)\n\n'
                '![非法图](javascript:alert(1))',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Hosted attachment renders as MemoryImage and opens fullscreen preview on tap.
    final images = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(images, hasLength(2));
    expect(images.first.image, isA<MemoryImage>());
    expect(images.last.image, isA<NetworkImage>());
    expect((images.last.image as NetworkImage).url, 'https://cdn.example.com/pic.png');
    // Unsafe URL degrades to [alt] text without attempting to load an Image.
    expect(find.textContaining('[非法图]', findRichText: true), findsOneWidget);

    await tester.tap(find.byType(Image).first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('image-preview-canvas')), findsOneWidget);
  });

  testWidgets('SegmentedPill renders compact 34-36px track height with flush inner thumb',
      (tester) async {
    var selected = 'system';
    await tester.pumpWidget(
      MaterialApp(
        theme: TalariaTheme.light(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Center(
              child: SegmentedPill<String>(
                compact: true,
                value: selected,
                options: const [('system', '自动'), ('light', '浅色'), ('dark', '深色')],
                onChanged: (v) => setState(() => selected = v),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final trackContainer = find.descendant(
      of: find.byType(SegmentedPill<String>),
      matching: find.byType(Container),
    ).first;
    final trackHeight = tester.getSize(trackContainer).height;
    // Track height must be compact (34-36px), NOT bloated to 54px.
    expect(trackHeight, inInclusiveRange(33.0, 38.0));

    final thumbFinder = find.descendant(
      of: find.byType(SegmentedPill<String>),
      matching: find.byType(AnimatedContainer),
    ).first;
    final thumbHeight = tester.getSize(thumbFinder).height;
    // Inner thumb sits flush inside the 3px padding (within ~7.5px of outer track height).
    expect(trackHeight - thumbHeight, lessThanOrEqualTo(8.0));

    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(selected, 'dark');
  });

  testWidgets('SettingsPage merges Appearance & Chat into 通用与外观 and opens AssistantIdentity from circular header card',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _RedesignV2Api();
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

    final avatar = tester.widget<AssistantAvatar>(find.byType(AssistantAvatar).first);
    expect(avatar.circular, isTrue);
    expect(find.text('小飞翼'), findsOneWidget);
    expect(find.text('助手形象'), findsNothing);
    expect(find.text('通用与外观'), findsOneWidget);
    expect(find.text('外观'), findsNothing);
    expect(find.text('对话'), findsNothing);

    // Tap unified header card -> AssistantIdentitySettingsPage.
    await tester.tap(find.byKey(const ValueKey('settings-assistant-card')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-assistant-card')));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantIdentitySettingsPage), findsOneWidget);
    expect(find.byKey(const ValueKey('avatar-preview-tap')), findsOneWidget);
    // Manual URL field is collapsed by default.
    expect(find.text('头像地址'), findsNothing);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();

    // Open merged General & Appearance page.
    await tester.tap(find.text('通用与外观'));
    await tester.pumpAndSettle();
    expect(find.byType(GeneralAppearanceSettingsPage), findsOneWidget);
    expect(find.text('显示与阅读'), findsOneWidget);
    expect(find.text('对话交互'), findsOneWidget);
    expect(find.text('主题'), findsOneWidget);
    expect(find.text('字号'), findsOneWidget);
    expect(find.text('工具调用'), findsOneWidget);
    expect(find.text('生成时发送'), findsOneWidget);

    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(container.read(configProvider).themeMode, 'dark');

    await tester.tap(find.text('直接插嘴'));
    await tester.pumpAndSettle();
    expect(container.read(displayPrefs)['interrupt'], '直接插嘴');
  });

  testWidgets('ShareIntakeSheet uses real assistant name and circular AssistantAvatar',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _RedesignV2Api();
    addTearDown(api.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          apiProvider.overrideWithValue(api),
        ],
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const Scaffold(
            body: ShareIntakeSheet(content: SharedContent(text: 'hello')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('分享给 小飞翼'), findsOneWidget);
    expect(find.text('分享给 Hermes'), findsNothing);
    final avatar = tester.widget<AssistantAvatar>(find.byType(AssistantAvatar));
    expect(avatar.circular, isTrue);
  });

  testWidgets('HomeShell omits duplicate EmptyChat badge and forwards assistantAvatarUrl to NativeBridge',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _RedesignV2Api();
    addTearDown(api.close);

    final syncPayloads = <Map<dynamic, dynamic>>[];
    const nativeChannel = MethodChannel('talaria.native');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(nativeChannel, (call) async {
      if (call.method == 'syncConfig' && call.arguments is Map) {
        syncPayloads.add(Map<dynamic, dynamic>.from(call.arguments as Map));
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(nativeChannel, null),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          apiProvider.overrideWithValue(api),
          cacheEnabledProvider.overrideWithValue(false),
          databaseProvider.overrideWithValue(null),
        ],
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const HomeShell(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // EmptyChat has no 64px duplicate TalariaAppBadge; only header AssistantAvatar renders.
    expect(find.text('和 小飞翼 聊聊吧'), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => w is TalariaAppBadge && w.size == 64),
      findsNothing,
    );
    expect(
      syncPayloads.any(
        (m) =>
            m['assistantName'] == '小飞翼' &&
            m['assistantAvatarUrl'] == 'http://fake.test/api/v1/attachments/avatar-1',
      ),
      isTrue,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('NotificationSettingsPage updates mode hint dynamically and uses de-jargonized permission copy',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    const nativeChannel = MethodChannel('talaria.native');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(nativeChannel, (call) async {
      switch (call.method) {
        case 'isNotificationPermissionGranted':
          return true;
        case 'isBatteryOptimizationIgnored':
          return false;
        case 'canOpenConnectionSettings':
          return true;
        default:
          return null;
      }
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(nativeChannel, null),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const NotificationSettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('通知与后台'), findsOneWidget);
    expect(find.text('离开应用或锁屏时提醒，打开应用后自动清除'), findsOneWidget);

    await tester.tap(find.text('每条'));
    await tester.pumpAndSettle();
    expect(find.text('应用在前台时也弹出系统提醒'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('不弹出系统消息提醒'), findsOneWidget);

    expect(find.text('后台与系统权限'), findsOneWidget);
    expect(find.text('通知权限'), findsOneWidget);
    expect(find.text('已开启'), findsOneWidget);
    expect(find.text('后台运行权限'), findsOneWidget);
    expect(find.text('允许后台不受限运行，避免漏收消息'), findsOneWidget);
    expect(find.text('去开启'), findsOneWidget);
    expect(find.text('「后台运行」状态通知'), findsOneWidget);
    expect(find.text('可在系统设置中隐藏状态栏常驻提示'), findsOneWidget);
    expect(find.text('电池白名单'), findsNothing);
    expect(find.text('后台保活通知'), findsNothing);
  });

  for (final modern in [true, false]) {
    test('queue capabilities and archive status with modern=$modern', () async {
      final archived = modern ? 'archived' : 'completed';
      final client = MockClient((request) async {
        if (request.url.path == '/api/v1/messages') {
          return http.Response(jsonEncode({
            'turn_protocol': 1,
            'messages': [],
            if (modern) 'queue_controls': true,
          }), 200);
        }
        if (request.method == 'PATCH') {
          expect(jsonDecode(request.body)['status'], archived);
          return http.Response(jsonEncode({'id': 2, 'status': archived}), 200);
        }
        final status = request.url.queryParameters['status'];
        expect(status, isIn(['active', 'all', archived]));
        return http.Response(jsonEncode({
          'items': [
            if (status != archived) {'id': 1, 'status': 'active'},
            if (status != 'active') {'id': 2, 'status': archived},
          ],
          'active_count': 1,
          if (modern) 'archived_count': 1,
        }), 200);
      });
      final api = TalariaApi(
        const AppConfig(serverUrl: 'http://fake.test', token: 'tok'),
        client: client,
      );
      addTearDown(api.close);
      await api.getMessages();
      expect(api.queueControls, modern);
      final active = await api.getGoals();
      expect(active.items.single.id, 1);
      expect(active.archivedCount, 1);
      expect((await api.getGoals(status: 'archived')).items.single.id, 2);
      expect((await api.patchGoal(2, {'status': 'archived'})).isArchived, isTrue);
    });
  }

  test('TalariaApi.reorderTurns and sendQueuedTurnNow hit expected endpoints and payloads', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.url.path == '/api/v1/turns/reorder') {
        return http.Response(jsonEncode({'turn_ids': [12, 11]}), 200);
      }
      if (request.url.path == '/api/v1/turns/12/send-now') {
        return http.Response(jsonEncode({'turn_id': 12, 'status': 'queued'}), 200);
      }
      return http.Response('{}', 404);
    });
    final api = TalariaApi(
      const AppConfig(serverUrl: 'http://fake.test', token: 'tok'),
      client: client,
    );
    addTearDown(api.close);

    final reorderRes = await api.reorderTurns([12, 11]);
    final sendNowRes = await api.sendQueuedTurnNow(12);

    expect(requests, hasLength(2));
    expect(requests[0].method, 'POST');
    expect(requests[0].url.path, '/api/v1/turns/reorder');
    expect(jsonDecode(requests[0].body), {'turn_ids': [12, 11]});
    expect(reorderRes['turn_ids'], [12, 11]);

    expect(requests[1].method, 'POST');
    expect(requests[1].url.path, '/api/v1/turns/12/send-now');
    expect(sendNowRes['turn_id'], 12);
  });

  for (final cold in [false, true]) {
    test('realtime order survives an older refresh and new turns (cold=$cold)', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final api = _QueueAndFeedTestApi(
        pendingToReturn: [
          for (final id in [10, 11, 12])
            {'turn_id': id, 'status': id == 10 ? 'running' : 'queued'},
        ],
      );
      addTearDown(api.close);
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ]);
      addTearDown(container.dispose);
      final chat = container.read(chatControllerProvider.notifier);
      if (!cold) await chat.refresh();
      api.messagesGate = Completer<void>();
      final loading = chat.refresh();
      chat.applyRealtimeEvent({
        'type': 'chat.queue_reordered',
        'payload': {
          'active_turn_id': 10,
          'queued_turn_ids': [12, 11],
        },
      });
      expect(container.read(chatControllerProvider).turns, [10, 12, 11]);
      chat.accept({'turn_id': 13, 'status': 'queued'});
      api.messagesGate!.complete();
      await loading;
      expect(container.read(chatControllerProvider).turns, [10, 12, 11, 13]);

      // A later refresh with no intervening event is authoritative again.
      api.pendingToReturn = [
        ...api.pendingToReturn,
        {'turn_id': 13, 'status': 'queued'},
      ];
      await chat.refresh();
      expect(container.read(chatControllerProvider).turns, [10, 11, 12, 13]);
    });
  }

  test('ChatController preserves server pending order, handles chat.queue_reordered, rolls back failed reorder, and switches active turn on sendQueuedTurnNow',
      () async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _QueueAndFeedTestApi(
      messagesToReturn: const [
        Message(id: 10, segmentId: 1, role: 'user', contentMd: 'active-10', sourceType: 'user'),
        Message(id: 11, segmentId: 1, role: 'user', contentMd: 'queued-11', sourceType: 'user'),
        Message(id: 12, segmentId: 1, role: 'user', contentMd: 'queued-12', sourceType: 'user'),
      ],
      pendingToReturn: const [
        {
          'turn_id': 10,
          'status': 'running',
          'message': {'id': 10, 'segment_id': 1, 'role': 'user', 'content_md': 'active-10'},
        },
        {
          'turn_id': 12,
          'status': 'queued',
          'message': {'id': 12, 'segment_id': 1, 'role': 'user', 'content_md': 'queued-12'},
        },
        {
          'turn_id': 11,
          'status': 'queued',
          'message': {'id': 11, 'segment_id': 1, 'role': 'user', 'content_md': 'queued-11'},
        },
      ],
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

    final chat = container.read(chatControllerProvider.notifier);
    await chat.refresh();

    // Preserves server pending order [10, 12, 11] instead of sorting ascending.
    expect(container.read(chatControllerProvider).turns, [10, 12, 11]);
    expect(container.read(chatControllerProvider).queuedTurnIds, [12, 11]);

    // Realtime chat.queue_reordered updates queued order while keeping turns[0] active.
    chat.applyRealtimeEvent({
      'type': 'chat.queue_reordered',
      'payload': {'turn_ids': [11, 12]},
    });
    expect(container.read(chatControllerProvider).turns, [10, 11, 12]);

    // Failed reorder optimistically updates then rolls back with an error.
    api.failReorder = true;
    final okFail = await chat.reorderQueuedTurns([12, 11]);
    expect(okFail, isFalse);
    expect(api.reorderCalls.last, [12, 11]);
    expect(container.read(chatControllerProvider).turns, [10, 11, 12]);
    expect(container.read(chatControllerProvider).error, contains('调整排队顺序失败'));

    // Successful reorder persists new queue order.
    api.failReorder = false;
    final okSuccess = await chat.reorderQueuedTurns([12, 11]);
    expect(okSuccess, isTrue);
    expect(container.read(chatControllerProvider).turns, [10, 12, 11]);

    // sendQueuedTurnNow(11) calls API and transitions active turn from 10 -> 11.
    api.turnSnapshots[10] = {
      'turn_id': 10,
      'status': 'cancelled',
      'result': {
        'id': 13,
        'segment_id': 1,
        'role': 'assistant',
        'content_md': '已停止生成。',
        'source_type': 'stopped',
        'reply_to_turn_id': 10,
      },
    };
    api.sendNowResponder = (id) => {'turn_id': id, 'status': 'queued', 'turn_ids': [11, 12]};
    final sentNow = await chat.sendQueuedTurnNow(11);
    expect(sentNow, isTrue);
    expect(api.sendNowCalls, [11]);
    expect(container.read(chatControllerProvider).turns, [11, 12]);
    expect(container.read(chatControllerProvider).messages.any((m) => m.id == 11), isTrue);
  });

  test('ChatController orders reordered/sent-now Q&A turns by actual execution completion order', () async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _QueueAndFeedTestApi();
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

    final chat = container.read(chatControllerProvider.notifier);
    // Active Q1(10), queued Q2(11), queued Q3(12).
    chat.accept({
      'turn_id': 10,
      'status': 'running',
      'message': {'id': 10, 'segment_id': 1, 'role': 'user', 'content_md': 'Q1'},
    });
    chat.accept({
      'turn_id': 11,
      'status': 'queued',
      'message': {'id': 11, 'segment_id': 1, 'role': 'user', 'content_md': 'Q2'},
    });
    chat.accept({
      'turn_id': 12,
      'status': 'queued',
      'message': {'id': 12, 'segment_id': 1, 'role': 'user', 'content_md': 'Q3'},
    });

    // Reorder queue so Q3(12) runs BEFORE Q2(11).
    await chat.reorderQueuedTurns([12, 11]);
    expect(container.read(chatControllerProvider).turns, [10, 12, 11]);

    // Q1 completes -> A1(13); Q3(12) becomes active.
    chat.accept({
      'turn_id': 10,
      'status': 'completed',
      'result': {'id': 13, 'segment_id': 1, 'role': 'assistant', 'content_md': 'A1', 'reply_to_turn_id': 10},
    });
    expect(container.read(chatControllerProvider).turns, [12, 11]);

    // Q3 completes -> A3(14); Q2(11) becomes active.
    chat.accept({
      'turn_id': 12,
      'status': 'completed',
      'result': {'id': 14, 'segment_id': 1, 'role': 'assistant', 'content_md': 'A3', 'reply_to_turn_id': 12},
    });
    expect(container.read(chatControllerProvider).turns, [11]);
    // While Q2(11) is actively running, it must stay at the bottom AFTER Q3(12)+A3(14).
    expect(
      container.read(chatControllerProvider).messages.map((m) => m.id).toList(),
      [10, 13, 12, 14, 11],
    );

    // Q2 completes -> A2(15).
    chat.accept({
      'turn_id': 11,
      'status': 'completed',
      'result': {'id': 15, 'segment_id': 1, 'role': 'assistant', 'content_md': 'A2', 'reply_to_turn_id': 11},
    });
    expect(
      container.read(chatControllerProvider).messages.map((m) => m.id).toList(),
      [10, 13, 12, 14, 11, 15],
    );

    // Refreshing from server (messages returned in DB id order 10..15) keeps execution order!
    api.messagesToReturn = const [
      Message(id: 10, segmentId: 1, role: 'user', contentMd: 'Q1'),
      Message(id: 11, segmentId: 1, role: 'user', contentMd: 'Q2'),
      Message(id: 12, segmentId: 1, role: 'user', contentMd: 'Q3'),
      Message(id: 13, segmentId: 1, role: 'assistant', contentMd: 'A1', replyToTurnId: 10),
      Message(id: 14, segmentId: 1, role: 'assistant', contentMd: 'A3', replyToTurnId: 12),
      Message(id: 15, segmentId: 1, role: 'assistant', contentMd: 'A2', replyToTurnId: 11),
    ];
    api.pendingToReturn = const [];
    await chat.refresh();
    expect(
      container.read(chatControllerProvider).messages.map((m) => m.id).toList(),
      [10, 13, 12, 14, 11, 15],
    );
  });

  test('Issue #96: proactive messages arriving during an active turn never sort before the user message', () async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _QueueAndFeedTestApi();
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

    final chat = container.read(chatControllerProvider.notifier);

    // Prior completed turn 671 -> 672.
    chat.accept({
      'turn_id': 671,
      'status': 'completed',
      'message': {'id': 671, 'segment_id': 1, 'role': 'user', 'content_md': 'prev Q'},
      'result': {'id': 672, 'segment_id': 1, 'role': 'assistant', 'content_md': 'prev A', 'reply_to_turn_id': 671},
    });

    // User sends 673; turn is still running.
    chat.accept({
      'turn_id': 673,
      'status': 'running',
      'message': {'id': 673, 'segment_id': 1, 'role': 'user', 'content_md': 'current Q'},
    });

    // Proactive push 674 arrives while 673 is still running -> must stay AFTER 673.
    chat.applyRealtimeEvent({
      'type': 'chat.proactive',
      'payload': {
        'message': {
          'id': 674,
          'segment_id': 1,
          'role': 'assistant',
          'source_type': 'proactive',
          'content_md': 'proactive push',
        },
      },
    });
    expect(
      container.read(chatControllerProvider).messages.map((m) => m.id).toList(),
      [671, 672, 673, 674],
    );

    // Turn 673 completes with reply 675 -> 674 stays AFTER (673, 675), with no jump before 673.
    chat.accept({
      'turn_id': 673,
      'status': 'completed',
      'result': {
        'id': 675,
        'segment_id': 1,
        'role': 'assistant',
        'source_type': 'agent',
        'content_md': 'current A',
        'reply_to_turn_id': 673,
      },
    });
    expect(
      container.read(chatControllerProvider).messages.map((m) => m.id).toList(),
      [671, 672, 673, 675, 674],
    );

    // Refreshing from server produces the same order.
    api.messagesToReturn = const [
      Message(id: 671, segmentId: 1, role: 'user', contentMd: 'prev Q'),
      Message(id: 672, segmentId: 1, role: 'assistant', contentMd: 'prev A', replyToTurnId: 671),
      Message(id: 673, segmentId: 1, role: 'user', contentMd: 'current Q'),
      Message(id: 674, segmentId: 1, role: 'assistant', sourceType: 'proactive', contentMd: 'proactive push'),
      Message(id: 675, segmentId: 1, role: 'assistant', sourceType: 'agent', contentMd: 'current A', replyToTurnId: 673),
    ];
    api.pendingToReturn = const [];
    await chat.refresh();
    expect(
      container.read(chatControllerProvider).messages.map((m) => m.id).toList(),
      [671, 672, 673, 675, 674],
    );
  });

  test('Issue #96: proactive messages interleaved with queued and reordered turns preserve execution timeline', () async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _QueueAndFeedTestApi();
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

    final chat = container.read(chatControllerProvider.notifier);

    // Q1(10) running, Q2(11) & Q3(12) queued, reordered to run Q3(12) before Q2(11).
    chat.accept({'turn_id': 10, 'status': 'running', 'message': {'id': 10, 'segment_id': 1, 'role': 'user', 'content_md': 'Q1'}});
    chat.accept({'turn_id': 11, 'status': 'queued', 'message': {'id': 11, 'segment_id': 1, 'role': 'user', 'content_md': 'Q2'}});
    chat.accept({'turn_id': 12, 'status': 'queued', 'message': {'id': 12, 'segment_id': 1, 'role': 'user', 'content_md': 'Q3'}});
    await chat.reorderQueuedTurns([12, 11]);

    // Proactive P1(13) arrives during Q1(10).
    chat.applyRealtimeEvent({
      'type': 'chat.proactive',
      'payload': {'message': {'id': 13, 'segment_id': 1, 'role': 'assistant', 'source_type': 'proactive', 'content_md': 'P1'}},
    });
    expect(container.read(chatControllerProvider).messages.map((m) => m.id).toList(), [10, 13]);

    // Q1(10) -> A1(14), Q3(12) becomes active AFTER P1(13).
    chat.accept({'turn_id': 10, 'status': 'completed', 'result': {'id': 14, 'segment_id': 1, 'role': 'assistant', 'content_md': 'A1', 'reply_to_turn_id': 10}});
    expect(container.read(chatControllerProvider).messages.map((m) => m.id).toList(), [10, 14, 13, 12]);

    // Q3(12) -> A3(15), Q2(11) becomes active.
    chat.accept({'turn_id': 12, 'status': 'completed', 'result': {'id': 15, 'segment_id': 1, 'role': 'assistant', 'content_md': 'A3', 'reply_to_turn_id': 12}});
    expect(container.read(chatControllerProvider).messages.map((m) => m.id).toList(), [10, 14, 13, 12, 15, 11]);

    // Proactive P2(16) arrives while reordered Q2(11) is running -> stays AFTER Q2(11).
    chat.applyRealtimeEvent({
      'type': 'chat.proactive',
      'payload': {'message': {'id': 16, 'segment_id': 1, 'role': 'assistant', 'source_type': 'proactive', 'content_md': 'P2'}},
    });
    expect(container.read(chatControllerProvider).messages.map((m) => m.id).toList(), [10, 14, 13, 12, 15, 11, 16]);

    // Q2(11) -> A2(17).
    chat.accept({'turn_id': 11, 'status': 'completed', 'result': {'id': 17, 'segment_id': 1, 'role': 'assistant', 'content_md': 'A2', 'reply_to_turn_id': 11}});
    expect(container.read(chatControllerProvider).messages.map((m) => m.id).toList(), [10, 14, 13, 12, 15, 11, 17, 16]);

    // Refresh produces the exact same timeline.
    api.messagesToReturn = const [
      Message(id: 10, segmentId: 1, role: 'user', contentMd: 'Q1'),
      Message(id: 11, segmentId: 1, role: 'user', contentMd: 'Q2'),
      Message(id: 12, segmentId: 1, role: 'user', contentMd: 'Q3'),
      Message(id: 13, segmentId: 1, role: 'assistant', sourceType: 'proactive', contentMd: 'P1'),
      Message(id: 14, segmentId: 1, role: 'assistant', contentMd: 'A1', replyToTurnId: 10),
      Message(id: 15, segmentId: 1, role: 'assistant', contentMd: 'A3', replyToTurnId: 12),
      Message(id: 16, segmentId: 1, role: 'assistant', sourceType: 'proactive', contentMd: 'P2'),
      Message(id: 17, segmentId: 1, role: 'assistant', contentMd: 'A2', replyToTurnId: 11),
    ];
    api.pendingToReturn = const [];
    await chat.refresh();
    expect(container.read(chatControllerProvider).messages.map((m) => m.id).toList(), [10, 14, 13, 12, 15, 11, 17, 16]);
  });

  testWidgets('legacy queue keeps cancellation without unsupported controls', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = _QueueAndFeedTestApi()..queueControls = false;
    addTearDown(api.close);
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      apiProvider.overrideWithValue(api),
      cacheEnabledProvider.overrideWithValue(false),
      databaseProvider.overrideWithValue(null),
    ]);
    addTearDown(container.dispose);
    final chat = container.read(chatControllerProvider.notifier);
    chat.accept({'turn_id': 20, 'status': 'running'});
    chat.accept({'turn_id': 21, 'status': 'queued'});
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: TalariaTheme.light(),
        home: const Scaffold(body: ChatPage()),
      ),
    ));
    await tester.pump();
    expect(find.byTooltip('立即发送'), findsNothing);
    chat.accept({'turn_id': 22, 'status': 'queued'});
    await tester.pump();
    await tester.tap(find.textContaining('已排队 2 条'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('queue-cancel-21')), findsOneWidget);
    expect(find.byTooltip('立即发送'), findsNothing);
    expect(find.text('长按拖动排序'), findsNothing);
    expect(tester.widget<ReorderableListView>(find.byType(ReorderableListView)).buildDefaultDragHandles, isFalse);
    expect(await chat.reorderQueuedTurns([22, 21]), isFalse);
    expect(await chat.sendQueuedTurnNow(21), isFalse);
    expect(api.reorderCalls, isEmpty);
    expect(api.sendNowCalls, isEmpty);
  });

  testWidgets('Composer queue bar shows next item, collapsed single-item send-now icon, expanded drag hint & long-press reorder',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _QueueAndFeedTestApi();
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

    final chat = container.read(chatControllerProvider.notifier);
    chat.accept({
      'turn_id': 20,
      'status': 'running',
      'message': {'id': 20, 'segment_id': 1, 'role': 'user', 'content_md': '正在回复'},
    });
    chat.accept({
      'turn_id': 21,
      'status': 'queued',
      'message': {'id': 21, 'segment_id': 1, 'role': 'user', 'content_md': '排队甲'},
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const Scaffold(body: ChatPage()),
        ),
      ),
    );
    await tester.pump();

    // Collapsed with 1 queued item: previews next item + shows vector return icon button beside 取消.
    expect(find.textContaining('已排队 1 条 · 排队甲'), findsOneWidget);
    final collapsedSendNow = find.byKey(const ValueKey('queue-collapsed-send-now-21'));
    expect(collapsedSendNow, findsOneWidget);
    expect(
      find.descendant(
        of: collapsedSendNow,
        matching: find.byIcon(Icons.keyboard_return_rounded),
      ),
      findsOneWidget,
    );
    await tester.tap(collapsedSendNow);
    await tester.pump();
    expect(api.sendNowCalls, [21]);

    // Add a second queued item -> collapsed bar still previews FIRST queued item (next to send).
    chat.accept({
      'turn_id': 22,
      'status': 'queued',
      'message': {'id': 22, 'segment_id': 1, 'role': 'user', 'content_md': '排队乙'},
    });
    await tester.pump();
    expect(find.textContaining('已排队 2 条 · 排队甲'), findsOneWidget);
    expect(find.byKey(const ValueKey('queue-collapsed-send-now-21')), findsNothing);

    // Expand queue list -> shows drag hint, ReorderableListView without left drag handle icons, and per-row send-now.
    await tester.tap(find.textContaining('已排队 2 条'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('长按拖动排序'), findsOneWidget);
    expect(find.byType(ReorderableListView), findsOneWidget);
    expect(find.byIcon(Icons.drag_handle), findsNothing);
    expect(find.byKey(const ValueKey('queue-send-now-21')), findsOneWidget);
    expect(find.byKey(const ValueKey('queue-send-now-22')), findsOneWidget);

    // Long-press drag row 2 (排队乙) onto row 1 (排队甲) -> calls reorderTurns([22, 21]).
    final item2Center = tester.getCenter(find.text('排队乙'));
    final item1Center = tester.getCenter(find.text('排队甲'));
    final gesture = await tester.startGesture(item2Center);
    await tester.pump(kLongPressTimeout + kPressTimeout);
    await gesture.moveTo(item1Center);
    await tester.pump(kPressTimeout);
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(api.reorderCalls, isNotEmpty);
    expect(api.reorderCalls.last, [22, 21]);
    expect(container.read(chatControllerProvider).queuedTurnIds, [22, 21]);

    // Tapping per-row send-now icon triggers sendQueuedTurnNow for that turn.
    await tester.tap(find.byKey(const ValueKey('queue-send-now-22')));
    await tester.pump();
    expect(api.sendNowCalls, [21, 22]);
  });

  test('resolveFeedSources merges and deduplicates sourceUrls with inline links and prefers markdown link titles', () {
    const item = FeedItem(
      id: 1,
      title: '多来源汇总',
      summary: '附带链接 [论文原文](https://arxiv.org/abs/2501.00001/) 与 ![配图](https://img.example.com/a.png)',
      contentMd: '详见 [论文原文](https://arxiv.org/abs/2501.00001) 以及 [代码仓库](https://github.com/org/repo) 和 [危险](javascript:alert(1))',
      sourceUrls: [
        'https://arxiv.org/abs/2501.00001',
        'https://news.ycombinator.com/item?id=123',
        'javascript:void(0)',
      ],
    );

    final sources = resolveFeedSources(item);
    expect(sources, hasLength(3));
    expect(sources[0].url, 'https://arxiv.org/abs/2501.00001');
    expect(sources[0].title, '论文原文');
    expect(sources[0].domain, 'arxiv.org');

    expect(sources[1].url, 'https://news.ycombinator.com/item?id=123');
    expect(sources[1].title, 'news.ycombinator.com/item');
    expect(sources[1].domain, 'news.ycombinator.com');

    expect(sources[2].url, 'https://github.com/org/repo');
    expect(sources[2].title, '代码仓库');
    expect(sources[2].domain, 'github.com');
  });

  testWidgets('FeedPage routes 1 source directly, >=2 sources via minimal bottom sheet, and 0 sources to mark-read-only',
      (tester) async {
    final originalBrowser = UrlLauncherPlatform.instance;
    final browser = _RecordingFeedBrowser();
    UrlLauncherPlatform.instance = browser;
    addTearDown(() => UrlLauncherPlatform.instance = originalBrowser);

    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _QueueAndFeedTestApi(
      feedItems: const [
        FeedItem(
          id: 101,
          title: '单来源短帖',
          summary: '只有一篇论文来源。',
          sourceUrls: ['https://arxiv.org/abs/2501.00001'],
          topic: 'AI',
          isRead: false,
        ),
        FeedItem(
          id: 102,
          title: '多来源综述',
          summary: '参考 [论文原文](https://arxiv.org/abs/2501.00002) 与 [代码实现](https://github.com/org/demo)。',
          sourceUrls: ['https://arxiv.org/abs/2501.00002'],
          topic: '技术',
          isRead: false,
        ),
        FeedItem(
          id: 103,
          title: '纯原创短帖',
          summary: '没有任何外链的随想记录。',
          topic: '生活',
          isRead: false,
        ),
      ],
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
          home: Scaffold(
            body: feed_ui.FeedPage(onOpenChat: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1 source: shows concise domain badge, tapping card opens URL directly.
    expect(find.text('arxiv.org ↗'), findsOneWidget);
    await tester.tap(find.text('单来源短帖'));
    await tester.pumpAndSettle();
    expect(browser.launchedUrls, ['https://arxiv.org/abs/2501.00001']);

    // >=2 sources: shows "2 个来源 ↗", tapping card opens minimal bottom sheet.
    expect(find.text('2 个来源 ↗'), findsOneWidget);
    await tester.tap(find.text('多来源综述'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('feed-sources-sheet')), findsOneWidget);
    expect(find.text('论文原文'), findsOneWidget);
    expect(find.text('代码实现'), findsOneWidget);
    expect(find.text('https://github.com/org/demo'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('feed-source-item-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('feed-sources-sheet')), findsNothing);
    expect(browser.launchedUrls.last, 'https://github.com/org/demo');

    // 0 sources: no external badge, tapping card marks read without opening browser.
    expect(find.byKey(const ValueKey('feed-source-domain-103')), findsNothing);
    final urlCountBefore = browser.launchedUrls.length;
    await tester.tap(find.text('纯原创短帖'));
    await tester.pumpAndSettle();
    expect(browser.launchedUrls.length, urlCountBefore);
    expect(api.readFeedIds, contains(103));
  });

  testWidgets('MessageBubble and InteractionReceiptCard highlight uses foregroundDecoration with zero inner layout shift',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    const aiMsg = Message(
      id: 1,
      segmentId: 1,
      role: 'assistant',
      contentMd: '这是一段用来验证高亮边框切换时不会产生文字重新换行抖动的长文本内容示例。',
    );
    const userMsg = Message(
      id: 2,
      segmentId: 1,
      role: 'user',
      contentMd: '用户侧的长文本消息在聚焦高亮前后也应保持完全一致的宽度与折行位置。',
    );
    const receiptMsg = Message(
      id: 3,
      segmentId: 1,
      role: 'user',
      contentMd: '',
      sourceType: 'interaction',
      interaction: {
        'card_title': '确认方案',
        'action_label': '采用方案 A 并继续执行完整验证流程',
      },
    );

    Widget buildHarness(bool highlighted) => UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: TalariaTheme.light(),
            home: Scaffold(
              body: SizedBox(
                width: 360,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    MessageBubble(message: aiMsg, highlighted: highlighted),
                    MessageBubble(message: userMsg, highlighted: highlighted),
                    MessageBubble(message: receiptMsg, highlighted: highlighted),
                  ],
                ),
              ),
            ),
          ),
        );

    await tester.pumpWidget(buildHarness(false));
    await tester.pumpAndSettle();

    final aiMarkdownBefore = tester.getRect(find.byType(MarkdownView).at(0));
    final userMarkdownBefore = tester.getRect(find.byType(MarkdownView).at(1));
    final receiptTextBefore = tester.getRect(find.text('采用方案 A 并继续执行完整验证流程'));

    await tester.pumpWidget(buildHarness(true));
    await tester.pumpAndSettle();

    final aiMarkdownAfter = tester.getRect(find.byType(MarkdownView).at(0));
    final userMarkdownAfter = tester.getRect(find.byType(MarkdownView).at(1));
    final receiptTextAfter = tester.getRect(find.text('采用方案 A 并继续执行完整验证流程'));

    expect(aiMarkdownAfter.size, aiMarkdownBefore.size);
    expect(aiMarkdownAfter.topLeft, aiMarkdownBefore.topLeft);
    expect(userMarkdownAfter.size, userMarkdownBefore.size);
    expect(userMarkdownAfter.topLeft, userMarkdownBefore.topLeft);
    expect(receiptTextAfter.size, receiptTextBefore.size);
    expect(receiptTextAfter.topLeft, receiptTextBefore.topLeft);
  });
}
