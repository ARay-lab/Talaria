import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/app.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/brand.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/db/app_database.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/core/ui_primitives.dart';
import 'package:talaria/features/chat/chat_page.dart';
import 'package:talaria/features/chat/markdown_view.dart';
import 'package:talaria/features/chat/message_bubble.dart';
import 'package:talaria/features/home_shell.dart';
import 'package:talaria/features/settings/settings_page.dart';

// 1x1 transparent PNG
final _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

class _IssueTestApi extends TalariaApi {
  _IssueTestApi({this.initialMessages = const []})
      : super(const AppConfig(serverUrl: 'http://fake.test', token: 'tok'));

  final List<Message> initialMessages;
  final List<Map<String, dynamic>> sentTurns = [];
  final List<int?> stoppedTurns = [];
  final List<Map<String, dynamic>> profilePatches = [];
  ProfileInfo profileInfo = const ProfileInfo(
    assistantName: 'ServerBot',
    model: 'm',
    hermesStatus: 'ok',
    hermesReachable: true,
  );
  final Map<int, StreamController<SseFrame>> controllers = {};
  int _nextTurnId = 100;

  @override
  Future<List<Message>> getMessages({int limit = 40, int? afterId}) async {
    turns = true;
    atomicInterrupt = true;
    return initialMessages;
  }

  @override
  Future<Map<String, dynamic>> startTurn(Map<String, dynamic> body) async {
    sentTurns.add(body);
    final id = _nextTurnId++;
    return {
      'turn_id': id,
      'status': 'queued',
      'message': {
        'id': id,
        'segment_id': 1,
        'role': 'user',
        'content_md': body['text'],
        'source_type': 'user',
      },
    };
  }

  @override
  Future<void> stopTurn(int id) async {
    stoppedTurns.add(id);
  }

  @override
  Future<Map<String, dynamic>> turn(int id) async {
    return {'turn_id': id, 'status': 'cancelled'};
  }

  @override
  Stream<SseFrame> follow(int id, int seq) =>
      controllers.putIfAbsent(id, () => StreamController<SseFrame>()).stream;

  @override
  Future<List<int>> downloadAttachment(String id) async => _pngBytes;

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async => const FeedPage(items: [], unreadCount: 0);

  @override
  Future<ProfileInfo> getProfile() async => profileInfo;

  @override
  Future<ProfileInfo> patchProfile({
    String? name,
    String? avatarUrl,
    bool updateAvatar = false,
    String? themeMode,
  }) async {
    profilePatches.add({
      'name': name,
      'avatar_url': avatarUrl,
      'update_avatar': updateAvatar,
    });
    profileInfo = ProfileInfo(
      assistantName:
          name == null ? profileInfo.assistantName : (name.trim().isEmpty ? 'Hermes' : name.trim()),
      avatarUrl: updateAvatar ? avatarUrl : profileInfo.avatarUrl,
      themeMode: themeMode ?? profileInfo.themeMode,
      unreadFeedCount: profileInfo.unreadFeedCount,
      hermesStatus: profileInfo.hermesStatus,
      hermesReachable: profileInfo.hermesReachable,
      model: profileInfo.model,
    );
    return profileInfo;
  }

  @override
  Future<List<SlashCommand>> getCommands() async => const [];

  @override
  void close() {
    for (final c in controllers.values) {
      c.close();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final title in ['项目 A', '项目 B']) {
    testWidgets('#67: copy and send a quoted confirmation for $title', (tester) async {
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'] as String;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      SharedPreferences.setMockInitialValues({
        'talaria.server_url': 'http://fake.test',
        'talaria.token': 'tok',
      });
      final prefs = await SharedPreferences.getInstance();
      final api = _IssueTestApi(initialMessages: [
        Message(
          id: 53,
          segmentId: 1,
          role: 'user',
          sourceType: 'interaction',
          contentMd: '确认',
          interaction: {'context_summary': title, 'action_label': '确认'},
        ),
      ]);
      addTearDown(api.close);
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ]);
      addTearDown(container.dispose);
      await container.read(chatControllerProvider.notifier).initialize();
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(theme: TalariaTheme.light(), home: const Scaffold(body: ChatPage())),
      ));
      await tester.pumpAndSettle();
      final expected = '卡片回复 · $title\n确认';
      // User bubble hides redundant bottom bar; left-swipe quotes the interaction receipt cleanly.
      await tester.drag(find.byType(MessageBubble), const Offset(-120, 0));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '继续');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
      expect(api.sentTurns.single['quote_ref']['content_md'], expected);
      expect(copied, isNull);
    });
  }

  testWidgets('#23 & #25: short dynamic hint, single send/stop button, enter sends while streaming',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
      'talaria.assistant_name_override': '哈维',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _IssueTestApi()..turns = true;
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

    // #23: Short single-line placeholder with user's configured assistant name, no slash instruction suffix.
    expect(find.text('发消息给 哈维…'), findsOneWidget);
    expect(find.textContaining('输入 / 调用指令'), findsNothing);

    // #25: Send button visible when idle, no stop button.
    expect(find.byTooltip('发送'), findsOneWidget);
    expect(find.byTooltip('停止生成'), findsNothing);

    // Enter text and submit via keyboard action -> sends turn 100.
    await tester.enterText(find.byType(TextField), '第一条');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(api.sentTurns.length, 1);
    expect(api.sentTurns.first['text'], '第一条');

    // Now streaming: button morphs into Stop (single button, no separate Send button).
    expect(container.read(chatControllerProvider).streaming, isTrue);
    expect(find.byTooltip('停止生成'), findsOneWidget);
    expect(find.byTooltip('发送'), findsNothing);

    // #25: Pressing Enter while streaming still submits (queued turn 101).
    await tester.enterText(find.byType(TextField), '第二条排队');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(api.sentTurns.length, 2);
    expect(api.sentTurns.last['text'], '第二条排队');
    expect(find.textContaining('已排队 1 条'), findsOneWidget);

    // Tapping the merged Stop button stops the active turn.
    await tester.tap(find.byTooltip('停止生成'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(api.stoppedTurns, [100]);
  });

  testWidgets('#65: composer switches to a two-row layout for multiline drafts without gaps or overflow',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _IssueTestApi()..turns = true;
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

    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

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
    final addFinder = find.byTooltip('添加图片或文件');
    final sendFinder = find.byTooltip('发送');

    // Single-line draft keeps the compact inline capsule row.
    final singleField = tester.getRect(fieldFinder);
    final singleAdd = tester.getRect(addFinder);
    final singleSend = tester.getRect(sendFinder);
    expect((singleAdd.top - singleSend.top).abs(), lessThan(1.5));
    expect(singleAdd.top, lessThan(singleField.bottom));

    // The compact field must allow for the capsule border and the caret.
    for (final width in [386.0, 385.0, 381.0, 390.0]) {
      await tester.binding.setSurfaceSize(Size(width, 800));
      await tester.enterText(fieldFinder, '中' * 15);
      await tester.pumpAndSettle();
      final field = tester.getRect(fieldFinder);
      expect(tester.getRect(addFinder).top >= field.bottom, width <= 385,
          reason: 'Natural wrap at width $width');
      expect(tester.testTextInput.isVisible, isTrue);
    }

    // Multiline draft (up to maxLines=5) uses full-width field + dedicated action row.
    const multiline = '第一行\n第二行\n第三行\n第四行\n第五行';
    await tester.enterText(fieldFinder, multiline);
    await tester.pump();

    final multiField = tester.getRect(fieldFinder);
    final multiAdd = tester.getRect(addFinder);
    final multiSend = tester.getRect(sendFinder);
    expect(multiField.width, greaterThan(singleField.width + 40));
    expect(multiField.height, greaterThan(singleField.height + 40));
    expect(multiAdd.top, greaterThanOrEqualTo(multiField.bottom - 0.5));
    expect(multiSend.top, greaterThanOrEqualTo(multiField.bottom - 0.5));
    expect((multiAdd.top - multiSend.top).abs(), lessThan(1.5));
    expect(multiAdd.left, lessThan(multiSend.left));
    expect(tester.takeException(), isNull);

    // Landscape with the keyboard covering all but 190 logical pixels.
    await tester.binding.setSurfaceSize(const Size(800, 390));
    tester.view.viewInsets = FakeViewPadding(bottom: 200 * tester.view.devicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(fieldFinder).height, lessThan(multiField.height));
    for (final button in [addFinder, sendFinder]) {
      expect(button.hitTestable(), findsOneWidget);
      expect(tester.getRect(button).bottom, lessThanOrEqualTo(190));
    }
    await tester.tap(sendFinder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(api.sentTurns.single['text'], multiline);

    await tester.enterText(fieldFinder, multiline);
    await tester.pump();
    // Keyboard Enter still sends multiline content unchanged.
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(api.sentTurns.map((turn) => turn['text']), [multiline, multiline]);
  });

  testWidgets('#29, #30 & #35: left-edge swipe opens drawer, no 开启新段落 menu, no status dot on hero name pill',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.assistant_name_override': '哈维',
    });
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: const TalariaApp(),
      ),
    );
    await tester.pumpAndSettle();

    // #35: Hero name pill displays user's custom name without a StatusDot next to it.
    final nameFinder = find.text('哈维');
    expect(nameFinder, findsOneWidget);
    final pillContainer = find.ancestor(of: nameFinder, matching: find.byType(Container)).first;
    expect(find.descendant(of: pillContainer, matching: find.byType(StatusDot)), findsNothing);

    // #30: Top-right overflow menu does not contain 开启新段落.
    await tester.tap(find.byTooltip('会话操作'));
    await tester.pumpAndSettle();
    expect(find.text('开启新段落'), findsNothing);
    expect(find.text('搜索历史消息'), findsOneWidget);
    // Dismiss popup menu.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // #29: Dragging rightward from x=40 (inside 64px edge zone, outside system 20px back zone) opens drawer.
    await tester.dragFrom(const Offset(40, 300), const Offset(220, 0));
    await tester.pumpAndSettle();
    expect(find.text('资源库'), findsOneWidget);
  });

  testWidgets('#54, #34 & #37: user bubble renders markdown, native SelectionArea enabled by default, footer copy/quote buttons & left swipe work without popup',
      (tester) async {
    SharedPreferences.setMockInitialValues({'talaria.assistant_name_override': '哈维'});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    const userMsg = Message(
      id: 55,
      segmentId: 1,
      role: 'user',
      contentMd: '**加粗文本** 与 `inline_code`',
      sourceType: 'user',
      createdAt: '2026-12-28T07:20:00Z',
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(16),
              child: MessageBubble(message: userMsg),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // #37: User bubble uses MarkdownView, stripping raw ** markers.
    expect(find.byType(MarkdownView), findsOneWidget);
    expect(find.textContaining('**加粗文本**', findRichText: true), findsNothing);
    expect(find.textContaining('加粗文本', findRichText: true), findsOneWidget);

    // #54: Native SelectionArea is enabled by default; user bubble hides redundant footer bar.
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.byTooltip('复制消息内容'), findsNothing);
    expect(find.byTooltip('引用并回复'), findsNothing);

    // Long-press directly enters native text selection (no custom bottom sheet).
    await tester.longPress(find.textContaining('加粗文本', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(find.text('选择内容'), findsNothing);
    expect(container.read(activeTextSelectionProvider), isTrue);

    // Dismiss selection cleanly by tapping the text, then left-swipe still quotes (#34).
    await tester.tap(find.textContaining('加粗文本', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(container.read(activeTextSelectionProvider), isFalse);

    await tester.drag(find.byType(MessageBubble), const Offset(-100, 0));
    await tester.pumpAndSettle();
    final quote = container.read(pendingQuoteProvider);
    expect(quote, isNotNull);
    expect(quote!.messageId, 55);
  });

  testWidgets('#28: bubble image is placed above text at natural aspect ratio; preview has no AppBar and swipes down to close',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = _IssueTestApi();
    addTearDown(api.close);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
      ],
    );
    addTearDown(container.dispose);

    const msg = Message(
      id: 77,
      segmentId: 1,
      role: 'user',
      contentMd: '图片在文字上方',
      sourceType: 'user',
      attachments: [
        AttachmentInfo(id: 'img1', filename: 'photo.png', kind: 'image'),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(16),
              child: MessageBubble(message: msg),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final imageFinder = find.byType(Image);
    final textFinder = find.textContaining('图片在文字上方', findRichText: true).first;
    expect(imageFinder, findsOneWidget);

    final imgRect = tester.getRect(imageFinder);
    final textRect = tester.getRect(textFinder);
    // The square PNG fixture stays above the message text.
    expect(imgRect.bottom, lessThanOrEqualTo(textRect.top + 1));
    expect(imgRect.height, closeTo(imgRect.width, 0.1));

    // Open preview: no AppBar, no filename header, fullscreen canvas, swipe down closes.
    await tester.tap(imageFinder);
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsNothing);
    expect(find.text('photo.png'), findsNothing);
    expect(find.byKey(const ValueKey('image-preview-canvas')), findsOneWidget);

    // Swipe downward to dismiss preview.
    await tester.dragFrom(const Offset(400, 300), const Offset(0, 180));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('image-preview-canvas')), findsNothing);
  });

  testWidgets('#36: notification opens chat message without modal sheet and feed notification switches to Feed',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _IssueTestApi(
      initialMessages: const [
        Message(id: 1, segmentId: 1, role: 'assistant', contentMd: '第一条消息', sourceType: 'agent'),
        Message(id: 2, segmentId: 1, role: 'assistant', contentMd: '目标通知消息', sourceType: 'agent'),
      ],
    );
    addTearDown(api.close);

    Map<String, dynamic>? pendingTarget = {'id': 2, 'feed': false};
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('talaria.native');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'takeNotification') {
        final value = pendingTarget;
        pendingTarget = null;
        return value;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          apiProvider.overrideWithValue(api),
          cacheEnabledProvider.overrideWithValue(false),
          databaseProvider.overrideWithValue(null),
        ],
        child: const TalariaApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Chat notification locates message without popping a ModalBottomSheet.
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.textContaining('目标通知消息', findRichText: true), findsOneWidget);

    // Now simulate a Feed notification opening while running.
    pendingTarget = {'id': 9, 'feed': true};
    await messenger.handlePlatformMessage(
      'talaria.native',
      const StandardMethodCodec().encodeMethodCall(const MethodCall('notificationOpened')),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('动态'), findsOneWidget);
    expect(find.text('暂无动态'), findsOneWidget);

    // Unmount widget tree and flush any background realtime connect timer cleanly.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('#24: keyboard inset increase keeps chat pinned to latest message', (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    final messages = List<Message>.generate(
      24,
      (i) => Message(
        id: i + 1,
        segmentId: 1,
        role: i.isEven ? 'user' : 'assistant',
        contentMd: '第 ${i + 1} 条测试消息，用于验证键盘弹出时最新消息保持贴底可见。',
        sourceType: i.isEven ? 'user' : 'agent',
      ),
    );
    final chat = container.read(chatControllerProvider.notifier);
    chat.state = chat.state.copyWith(messages: messages);

    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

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

    final controller = tester.widget<ListView>(find.byType(ListView)).controller!;
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 2.0));

    // Simulate keyboard shrinking the viewport height (800 -> 460).
    await tester.binding.setSurfaceSize(const Size(390, 460));
    await tester.pumpAndSettle();

    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 2.0));
  });

  testWidgets('#35: AssistantIdentitySettingsPage persists custom name to server profile', (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _IssueTestApi();
    addTearDown(api.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          apiProvider.overrideWithValue(api),
        ],
        child: const TalariaApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('打开导航'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-assistant-card')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('settings-assistant-card')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '小飞鞋');
    await tester.ensureVisible(find.text('保存形象设置'));
    await tester.tap(find.text('保存形象设置'));
    await tester.pumpAndSettle();
    expect(api.profilePatches.last['name'], '小飞鞋');
    expect(api.profileInfo.assistantName, '小飞鞋');

    // Pop subpage and settings home back to Chat.
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();

    expect(find.text('小飞鞋'), findsOneWidget);
  });

  testWidgets('Review P1 & P2-1: single thumbnail preserves aspect ratio (single cache axis) and zoomed preview allows vertical pan',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = _IssueTestApi();
    addTearDown(api.close);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
      ],
    );
    addTearDown(container.dispose);

    const msg = Message(
      id: 88,
      segmentId: 1,
      role: 'assistant',
      contentMd: '比例测试',
      sourceType: 'agent',
      attachments: [
        AttachmentInfo(id: 'wide1', filename: 'wide.png', kind: 'image'),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(16),
              child: MessageBubble(message: msg),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // P1: ResizeImage only specifies width (not both width and height), preserving original aspect ratio before BoxFit.contain.
    final imageWidget = tester.widget<Image>(find.byType(Image));
    expect(imageWidget.fit, BoxFit.contain);
    expect(imageWidget.image, isA<ResizeImage>());
    final resized = imageWidget.image as ResizeImage;
    expect(resized.width, 560);
    expect(resized.height, isNull);

    // Zoom using the same double tap as on device, then pan the enlarged image.
    await tester.tap(find.byType(Image));
    await tester.pumpAndSettle();
    final canvas = find.byKey(const ValueKey('image-preview-canvas'));
    final image = find.descendant(of: canvas, matching: find.byType(Image));
    await tester.tap(canvas);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(canvas);
    await tester.pumpAndSettle();
    final zoomed = tester.getRect(image);
    expect(zoomed.height, greaterThan(tester.getSize(canvas).height));

    // Dragging vertically while zoomed must NOT dismiss the preview.
    await tester.dragFrom(const Offset(400, 300), const Offset(0, 180));
    await tester.pumpAndSettle();
    expect(canvas, findsOneWidget);
    expect(tester.getRect(image).top, greaterThan(zoomed.top));
  });

  test('Review P2-2, P3-6 & P3-7: queued cancel race, offline refresh reconciliation, and reset cleanup', () async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _IssueTestApi(
      initialMessages: const [
        Message(id: 100, segmentId: 1, role: 'user', contentMd: 'active', sourceType: 'user'),
        Message(id: 102, segmentId: 1, role: 'assistant', contentMd: 'done', sourceType: 'agent'),
      ],
    )..turns = true;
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
      'turn_id': 100,
      'status': 'running',
      'message': {'id': 100, 'segment_id': 1, 'role': 'user', 'content_md': 'active', 'source_type': 'user'},
    });
    chat.accept({
      'turn_id': 101,
      'status': 'queued',
      'message': {'id': 101, 'segment_id': 1, 'role': 'user', 'content_md': 'queued-cancel', 'source_type': 'user'},
    });

    // P2-2: WS chat.stopped arrives first, then late HTTP turn() response arrives with result.
    chat.applyRealtimeEvent({
      'type': 'chat.stopped',
      'payload': {'turn_id': 101, 'status': 'cancelled'},
    });
    chat.accept({
      'turn_id': 101,
      'status': 'cancelled',
      'message': {'id': 101, 'segment_id': 1, 'role': 'user', 'content_md': 'queued-cancel', 'source_type': 'user'},
      'result': {'id': 103, 'segment_id': 1, 'role': 'assistant', 'content_md': '已停止生成。', 'source_type': 'stopped'},
    });
    expect(container.read(chatControllerProvider).messages.any((m) => m.id == 101 || m.id == 103), isFalse);
    expect(container.read(chatControllerProvider).queuedMessages.containsKey(101), isFalse);

    // P3-6: Offline queue item cleared on refresh when server reports pending=[].
    chat.accept({
      'turn_id': 104,
      'status': 'queued',
      'message': {'id': 104, 'segment_id': 1, 'role': 'user', 'content_md': 'stale-queued', 'source_type': 'user'},
    });
    expect(container.read(chatControllerProvider).queuedTurnIds, [104]);
    await chat.refresh();
    expect(container.read(chatControllerProvider).turns, isEmpty);
    expect(container.read(chatControllerProvider).queuedMessages, isEmpty);

    // P3-7: resetAndLoad clears selection and focus state and bumps generation.
    container.read(activeTextSelectionProvider.notifier).setActive(true);
    container.read(focusMessageProvider.notifier).focus(100);
    final prevGen = container.read(chatControllerProvider).generation;
    await chat.resetAndLoad();
    expect(container.read(activeTextSelectionProvider), isFalse);
    expect(container.read(focusMessageProvider), isNull);
    expect(container.read(chatControllerProvider).generation, greaterThan(prevGen));
  });

  testWidgets('Review P2-5: focusing offscreen message in long variable-height history converges reliably',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    // First 25 messages are tall multi-line blocks; next 25 are single-line messages.
    final messages = List<Message>.generate(50, (i) {
      final id = i + 1;
      final body = i < 25
          ? List.filled(8, '第 $id 条超长消息段落内容用于制造显著高度差异。').join('\n\n')
          : '短消息 #$id';
      return Message(
        id: id,
        segmentId: 1,
        role: i.isEven ? 'user' : 'assistant',
        contentMd: body,
        sourceType: i.isEven ? 'user' : 'agent',
      );
    });
    final chat = container.read(chatControllerProvider.notifier);
    chat.state = chat.state.copyWith(messages: messages);

    await tester.binding.setSurfaceSize(const Size(390, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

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

    // Start at bottom, then focus message #4 far up in the tall section.
    final controller = tester.widget<ListView>(find.byType(ListView)).controller!;
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();

    container.read(focusMessageProvider.notifier).focus(4);
    await tester.pumpAndSettle();

    expect(find.textContaining('第 4 条超长消息段落内容', findRichText: true), findsWidgets);

    // Flush 2s highlight timer cleanly.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('Review P3-9: feed notification resets starred filter so target feed item is visible',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _FeedFilterTestApi();
    addTearDown(api.close);

    Map<String, dynamic>? pendingTarget;
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('talaria.native');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'takeNotification') {
        final v = pendingTarget;
        pendingTarget = null;
        return v;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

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
        child: const TalariaApp(),
      ),
    );
    await tester.pumpAndSettle();

    // User filters Feed to liked only (hiding non-liked item).
    container.read(feedFilterProvider.notifier).set(FeedFilter.liked);
    expect(container.read(feedFilterProvider), FeedFilter.liked);

    // Trigger Feed notification -> filter resets to all and non-starred item is visible.
    pendingTarget = {'id': 9, 'feed': true};
    await messenger.handlePlatformMessage(
      'talaria.native',
      const StandardMethodCodec().encodeMethodCall(const MethodCall('notificationOpened')),
      (_) {},
    );
    await tester.pumpAndSettle();

    expect(container.read(feedFilterProvider), FeedFilter.all);
    expect(find.text('非收藏新动态'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 12));
  });

  test('PR Review P2-1: in-flight refresh preserves newly accepted active and queued turns', () async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _ControlledRefreshApi()..turns = true;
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

    // Case A: New active turn arrives while refresh() is in flight with stale pending=[].
    final gateA = Completer<List<Message>>();
    api.nextRefreshGate = gateA;
    api.nextPending = const [];
    final refreshA = chat.refresh();

    // Send a new turn before the earlier refresh snapshot returns.
    final sentOk = await chat.sendMessage(text: 'in-flight active');
    expect(sentOk, isTrue);
    final activeId = container.read(chatControllerProvider).turns.single;
    expect(container.read(chatControllerProvider).streaming, isTrue);

    // Now the stale refresh snapshot completes without activeId.
    gateA.complete(const [
      Message(id: 1, segmentId: 1, role: 'assistant', contentMd: 'older', sourceType: 'agent'),
    ]);
    await refreshA;

    // Active turn must NOT be ended or unsubscribed.
    expect(container.read(chatControllerProvider).turns, [activeId]);
    expect(container.read(chatControllerProvider).streaming, isTrue);
    api.controllers[activeId]!.add(const SseFrame('message.delta', {'delta': 'live-chunk', 'seq': 1}));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(chatControllerProvider).streamingText, 'live-chunk');

    // Case B: New queued turn arrives while another refresh() is in flight with stale pending=[activeId].
    final gateB = Completer<List<Message>>();
    api.nextRefreshGate = gateB;
    api.nextPending = [
      {'turn_id': activeId, 'status': 'running'},
    ];
    final refreshB = chat.refresh();

    final queuedOk = await chat.sendMessage(text: 'in-flight queued');
    expect(queuedOk, isTrue);
    final turnsBeforeB = container.read(chatControllerProvider).turns;
    expect(turnsBeforeB.length, 2);
    final queuedId = turnsBeforeB.last;
    expect(container.read(chatControllerProvider).queuedMessages[queuedId]?.contentMd, 'in-flight queued');

    gateB.complete(const [
      Message(id: 1, segmentId: 1, role: 'assistant', contentMd: 'older', sourceType: 'agent'),
    ]);
    await refreshB;

    // Queued turn must survive refresh and promote cleanly once activeId completes.
    expect(container.read(chatControllerProvider).turns, [activeId, queuedId]);
    expect(container.read(chatControllerProvider).queuedMessages[queuedId]?.contentMd, 'in-flight queued');
    expect(container.read(chatControllerProvider).messages.any((m) => m.id == queuedId), isFalse);

    chat.applyRealtimeEvent({
      'type': 'chat.message',
      'payload': {
        'turn_id': activeId,
        'status': 'completed',
        'message': {
          'id': activeId + 50,
          'segment_id': 1,
          'role': 'assistant',
          'content_md': 'active-done',
          'source_type': 'agent',
        },
      },
    });
    expect(container.read(chatControllerProvider).turns, [queuedId]);
    expect(container.read(chatControllerProvider).messages.any((m) => m.id == queuedId), isTrue);
  });

  test('PR Review P2-2: cancelled queued turns stay hidden across refresh and cold start while stopped running turns stay visible',
      () async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final db = _FakeMemoryDatabase();

    const normalUser = Message(id: 10, segmentId: 1, role: 'user', contentMd: 'normal', sourceType: 'user');
    const normalReply = Message(
      id: 11,
      segmentId: 1,
      role: 'assistant',
      contentMd: 'normal reply',
      sourceType: 'agent',
      replyToTurnId: 10,
    );
    const stoppedRunningUser = Message(
      id: 20,
      segmentId: 1,
      role: 'user',
      contentMd: 'running then stopped',
      sourceType: 'user',
    );
    const stoppedRunningReply = Message(
      id: 21,
      segmentId: 1,
      role: 'assistant',
      contentMd: 'partial\n\n已停止生成。',
      sourceType: 'stopped',
      replyToTurnId: 20,
    );
    const cancelledQueuedUser = Message(
      id: 30,
      segmentId: 1,
      role: 'user',
      contentMd: 'cancelled before start',
      sourceType: 'user',
    );
    const cancelledQueuedReply = Message(
      id: 31,
      segmentId: 1,
      role: 'assistant',
      contentMd: '已停止生成。',
      sourceType: 'cancelled_queued',
      replyToTurnId: 30,
    );

    final api = _ControlledRefreshApi()
      ..turns = true
      ..nextMessages = const [
        normalUser,
        normalReply,
        stoppedRunningUser,
        stoppedRunningReply,
        cancelledQueuedUser,
        cancelledQueuedReply,
      ]
      ..nextCancelledQueued = {30};
    addTearDown(api.close);

    // 1. Refresh hides cancelled-queued pair (30, 31) and keeps stopped-running pair (20, 21).
    final c1 = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(true),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(c1.dispose);
    await c1.read(chatControllerProvider.notifier).refresh();
    await Future<void>.delayed(Duration.zero);

    final idsAfterRefresh = c1.read(chatControllerProvider).messages.map((m) => m.id).toList();
    expect(idsAfterRefresh, [10, 11, 20, 21]);
    expect(db.storedMessages.keys, isNot(contains(30)));
    expect(db.storedMessages.keys, isNot(contains(31)));
    expect(db.storedCancelledByServer[const AppConfig(serverUrl: 'http://fake.test', token: 'tok').cacheKey], contains(30));

    // 2. Cold start from cache (even if stale cache still had 30/31) hides them before network finishes.
    db.storedMessages[30] = cancelledQueuedUser;
    db.storedMessages[31] = cancelledQueuedReply;
    final coldGate = Completer<List<Message>>();
    api.nextRefreshGate = coldGate;
    final c2 = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(true),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(c2.dispose);
    final initFuture = c2.read(chatControllerProvider.notifier).initialize();
    await Future<void>.delayed(Duration.zero);

    // Before HTTP returns, cached cold-start view already hides 30 & 31 and shows 20 & 21.
    expect(c2.read(chatControllerProvider).messages.map((m) => m.id).toList(), [10, 11, 20, 21]);

    coldGate.complete(api.nextMessages);
    await initFuture;
    expect(c2.read(chatControllerProvider).messages.map((m) => m.id).toList(), [10, 11, 20, 21]);
  });

  testWidgets('PR Review P2-3: focusing target message in 300-message skewed-height history brings it into viewport',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    // 300 messages with extreme skew: first 150 are very tall, last 150 are 1-line short.
    final messages = List<Message>.generate(300, (i) {
      final id = i + 1;
      final body = i < 150
          ? List.filled(10, '第 $id 条超长历史回复段落，用于拉大与短消息之间的像素高度差。').join('\n\n')
          : '短消息条目 #$id';
      return Message(
        id: id,
        segmentId: 1,
        role: i.isEven ? 'user' : 'assistant',
        contentMd: body,
        sourceType: i.isEven ? 'user' : 'agent',
      );
    });
    final chat = container.read(chatControllerProvider.notifier);
    chat.state = chat.state.copyWith(messages: messages);

    await tester.binding.setSurfaceSize(const Size(390, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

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

    final listFinder = find.byType(ListView);
    final controller = tester.widget<ListView>(listFinder).controller!;
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();

    final viewportRect = tester.getRect(listFinder);

    // Worst-case boundary target #155 (just after 150 huge messages).
    container.read(focusMessageProvider.notifier).focus(155);
    await tester.pumpAndSettle();
    final target155 = find.text('短消息条目 #155', findRichText: true);
    expect(target155, findsOneWidget);
    final rect155 = tester.getRect(target155);
    expect(rect155.bottom, greaterThan(viewportRect.top));
    expect(rect155.top, lessThan(viewportRect.bottom));

    // Also focus message #12 near the very top inside the huge-message region.
    container.read(focusMessageProvider.notifier).focus(12);
    await tester.pumpAndSettle();
    final target12 = find.textContaining('第 12 条超长历史回复段落', findRichText: true).first;
    final rect12 = tester.getRect(target12);
    expect(rect12.bottom, greaterThan(viewportRect.top));
    expect(rect12.top, lessThan(viewportRect.bottom));

    await tester.pump(const Duration(seconds: 3));
  });

  test('PR Review 2 P2-2: SSE queued-cancel removes promoted turn and late WS marker reconciles ended turn; running stop stays visible',
      () async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final db = _FakeMemoryDatabase();
    final api = _ControlledRefreshApi()..turns = true;
    addTearDown(api.close);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(true),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(container.dispose);
    final chat = container.read(chatControllerProvider.notifier);

    // Subcase A: A (100) finishes via SSE, promoting B (101); then B's SSE delivers message.cancelled with cancelled_queued.
    chat.accept({
      'turn_id': 100,
      'status': 'running',
      'message': {'id': 100, 'segment_id': 1, 'role': 'user', 'content_md': 'A', 'source_type': 'user'},
    });
    chat.accept({
      'turn_id': 101,
      'status': 'queued',
      'message': {'id': 101, 'segment_id': 1, 'role': 'user', 'content_md': 'B-queued', 'source_type': 'user'},
    });

    // A completes via SSE -> B (101) is promoted into state.messages and SSE subscribes to 101.
    api.controllers[100]!.add(SseFrame('message.completed', {
      'message': {'id': 105, 'segment_id': 1, 'role': 'assistant', 'content_md': 'reply-A', 'source_type': 'agent'},
    }));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(chatControllerProvider).turns, [101]);
    expect(container.read(chatControllerProvider).messages.any((m) => m.id == 101), isTrue);

    // B's SSE delivers cancelled_queued terminal frame -> removes already-promoted 101 and skips 106.
    api.controllers[101]!.add(SseFrame('message.cancelled', {
      'cancelled_queued': true,
      'message': {
        'id': 106,
        'segment_id': 1,
        'role': 'assistant',
        'content_md': '已停止生成。',
        'source_type': 'cancelled_queued',
      },
    }));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(chatControllerProvider).messages.map((m) => m.id).toList(), [100, 105]);
    expect(db.storedCancelledByServer[const AppConfig(serverUrl: 'http://fake.test', token: 'tok').cacheKey], contains(101));

    // Subcase B: C (110) finishes via SSE without cancelled_queued marker, then late WS delivers cancelled_queued -> cleans up 110 & 111.
    chat.accept({
      'turn_id': 110,
      'status': 'running',
      'message': {'id': 110, 'segment_id': 1, 'role': 'user', 'content_md': 'C-late-ws', 'source_type': 'user'},
    });
    api.controllers[110]!.add(SseFrame('message.cancelled', {
      'message': {'id': 111, 'segment_id': 1, 'role': 'assistant', 'content_md': '已停止生成。', 'source_type': 'stopped'},
    }));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(chatControllerProvider).messages.any((m) => m.id == 110), isTrue);
    expect(container.read(chatControllerProvider).messages.any((m) => m.id == 111), isTrue);

    chat.applyRealtimeEvent({
      'type': 'chat.stopped',
      'payload': {
        'turn_id': 110,
        'status': 'cancelled',
        'cancelled_queued': true,
        'message': {
          'id': 111,
          'segment_id': 1,
          'role': 'assistant',
          'content_md': '已停止生成。',
          'source_type': 'cancelled_queued',
        },
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(container.read(chatControllerProvider).messages.any((m) => m.id == 110 || m.id == 111), isFalse);
    expect(db.storedCancelledByServer[const AppConfig(serverUrl: 'http://fake.test', token: 'tok').cacheKey], contains(110));

    // Subcase C: Running turn D (120) stopped via SSE (source_type='stopped') stays visible.
    chat.accept({
      'turn_id': 120,
      'status': 'running',
      'message': {'id': 120, 'segment_id': 1, 'role': 'user', 'content_md': 'D-running', 'source_type': 'user'},
    });
    api.controllers[120]!.add(SseFrame('message.cancelled', {
      'message': {
        'id': 121,
        'segment_id': 1,
        'role': 'assistant',
        'content_md': 'partial\n\n已停止生成。',
        'source_type': 'stopped',
      },
    }));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(chatControllerProvider).messages.any((m) => m.id == 120), isTrue);
    expect(container.read(chatControllerProvider).messages.any((m) => m.id == 121), isTrue);
  });

  test('PR Review 2 P2-3: switching servers isolates cancelled-queued turn IDs across refresh and cold start',
      () async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://server-a.test',
      'talaria.token': 'tok-a',
    });
    final prefs = await SharedPreferences.getInstance();
    final db = _FakeMemoryDatabase();

    final apiA = _ControlledRefreshApi(
      config: const AppConfig(serverUrl: 'http://server-a.test', token: 'tok-a'),
    )
      ..turns = true
      ..nextMessages = const [
        Message(id: 30, segmentId: 1, role: 'user', contentMd: 'A-cancelled', sourceType: 'user'),
        Message(
          id: 31,
          segmentId: 1,
          role: 'assistant',
          contentMd: '已停止生成。',
          sourceType: 'cancelled_queued',
          replyToTurnId: 30,
        ),
      ]
      ..nextCancelledQueued = {30};
    addTearDown(apiA.close);

    final apiB = _ControlledRefreshApi(
      config: const AppConfig(serverUrl: 'http://server-b.test', token: 'tok-b'),
    )
      ..turns = true
      ..nextMessages = const [
        Message(id: 30, segmentId: 1, role: 'user', contentMd: 'B-normal-30', sourceType: 'user'),
        Message(
          id: 31,
          segmentId: 1,
          role: 'assistant',
          contentMd: 'B-normal-reply-31',
          sourceType: 'agent',
          replyToTurnId: 30,
        ),
      ]
      ..nextCancelledQueued = const {};
    addTearDown(apiB.close);

    TalariaApi activeApi = apiA;
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWith((ref) {
          ref.watch(configProvider.select((c) => (c.baseUrl, c.token)));
          return activeApi;
        }),
        cacheEnabledProvider.overrideWithValue(true),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(container.dispose);

    // 1. Load Server A: turn 30 is hidden and cached under server-a.
    await container.read(chatControllerProvider.notifier).initialize();
    await Future<void>.delayed(Duration.zero);
    expect(container.read(chatControllerProvider).messages, isEmpty);
    expect(db.storedCancelledByServer[const AppConfig(serverUrl: 'http://server-a.test', token: 'tok-a').cacheKey], {30});

    // 2. Switch to Server B where IDs 30 & 31 are legitimate normal messages.
    activeApi = apiB;
    await container.read(configProvider.notifier).saveConfig(
          const AppConfig(serverUrl: 'http://server-b.test', token: 'tok-b'),
        );
    await container.read(chatControllerProvider.notifier).resetAndLoad();
    await Future<void>.delayed(Duration.zero);

    expect(container.read(chatControllerProvider).messages.map((m) => m.id).toList(), [30, 31]);
    expect(db.storedCancelledByServer[const AppConfig(serverUrl: 'http://server-b.test', token: 'tok-b').cacheKey], isEmpty);

    // Subsequent refresh on Server B keeps 30 & 31 visible.
    await container.read(chatControllerProvider.notifier).refresh();
    expect(container.read(chatControllerProvider).messages.map((m) => m.id).toList(), [30, 31]);

    // 3. Cold start on Server B loads 30 & 31 from Server B cache without being filtered by Server A's {30}.
    final coldGate = Completer<List<Message>>();
    apiB.nextRefreshGate = coldGate;
    final coldContainer = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(apiB),
        cacheEnabledProvider.overrideWithValue(true),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(coldContainer.dispose);
    final initB = coldContainer.read(chatControllerProvider.notifier).initialize();
    await Future<void>.delayed(Duration.zero);
    expect(coldContainer.read(chatControllerProvider).messages.map((m) => m.id).toList(), [30, 31]);
    coldGate.complete(apiB.nextMessages);
    await initB;
    expect(coldContainer.read(chatControllerProvider).messages.map((m) => m.id).toList(), [30, 31]);
  });

  test('PR Review 3 P2: real AppDatabase skips unattributed legacy cache and purges it atomically on server B write',
      () async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://server-b.test',
      'talaria.token': 'tok-b',
    });
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    // Pre-populate legacy cache rows WITHOUT cached_messages_server attribution (pre-upgrade A cache).
    await db.cacheMessages(const [
      Message(
        id: 1,
        segmentId: 1,
        role: 'user',
        contentMd: 'legacy-A-only-msg',
        sourceType: 'user',
        createdAt: '2026-12-26T00:00:00Z',
      ),
      Message(
        id: 99,
        segmentId: 1,
        role: 'assistant',
        contentMd: 'legacy-A-unique-99',
        sourceType: 'agent',
        createdAt: '2026-12-26T00:01:00Z',
      ),
    ]);
    expect(await db.getMeta('cached_messages_server'), isNull);
    expect((await db.readCachedMessages()).map((m) => m.id).toList(), [1, 99]);

    // Switch directly to server B before server A ever refreshed.
    final apiB = _ControlledRefreshApi(
      config: const AppConfig(serverUrl: 'http://server-b.test', token: 'tok-b'),
    )
      ..turns = true
      ..nextMessages = const [
        Message(
          id: 1,
          segmentId: 1,
          role: 'user',
          contentMd: 'server-B-msg-1',
          sourceType: 'user',
          createdAt: '2026-12-27T00:00:00Z',
        ),
        Message(
          id: 2,
          segmentId: 1,
          role: 'assistant',
          contentMd: 'server-B-reply-2',
          sourceType: 'agent',
          createdAt: '2026-12-27T00:01:00Z',
        ),
      ];
    addTearDown(apiB.close);

    final refreshGate = Completer<List<Message>>();
    apiB.nextRefreshGate = refreshGate;

    final c1 = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(apiB),
        cacheEnabledProvider.overrideWithValue(true),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(c1.dispose);

    // 1. Before network response: unattributed legacy A cache must NOT leak into B's timeline.
    final initFuture = c1.read(chatControllerProvider.notifier).initialize();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c1.read(chatControllerProvider).messages, isEmpty);

    // 2. After B's refresh completes: only B's messages appear (legacy A-unique #99 is NOT merged or retained in DB).
    refreshGate.complete(apiB.nextMessages);
    await initFuture;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c1.read(chatControllerProvider).messages.map((m) => m.id).toList(), [1, 2]);
    expect(c1.read(chatControllerProvider).messages.first.contentMd, 'server-B-msg-1');
    expect(await db.getMeta('cached_messages_server'), const AppConfig(serverUrl: 'http://server-b.test', token: 'tok-b').cacheKey);
    expect((await db.readCachedMessages(serverKey: const AppConfig(serverUrl: 'http://server-b.test', token: 'tok-b').cacheKey)).map((m) => m.id).toList(), [1, 2]);

    // 3. Cold start on B: reads only B's cached messages (no legacy A rows).
    final coldGate = Completer<List<Message>>();
    apiB.nextRefreshGate = coldGate;
    final c2 = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(apiB),
        cacheEnabledProvider.overrideWithValue(true),
        databaseProvider.overrideWithValue(db),
      ],
    );
    addTearDown(c2.dispose);

    final coldInit = c2.read(chatControllerProvider.notifier).initialize();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c2.read(chatControllerProvider).messages.map((m) => m.id).toList(), [1, 2]);
    expect(c2.read(chatControllerProvider).messages.first.contentMd, 'server-B-msg-1');
    coldGate.complete(apiB.nextMessages);
    await coldInit;
    expect(c2.read(chatControllerProvider).messages.map((m) => m.id).toList(), [1, 2]);
  });

  testWidgets('Regression: user can smoothly scroll up in chat with variable-height messages and code blocks without snapping back',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    final messages = List<Message>.generate(30, (i) {
      final id = i + 1;
      final body = i % 3 == 0
          ? '第 $id 条带代码块的消息：\n```dart\nfinal veryLongLineForHorizontalScrollTest$id = "abcdefghijklmnopqrstuvwxyz0123456789_extra_padding_to_overflow";\n```'
          : List.filled(4, '第 $id 条多行回复内容用于制造真实可变高度列表。').join('\n\n');
      return Message(
        id: id,
        segmentId: 1,
        role: i.isEven ? 'user' : 'assistant',
        contentMd: body,
        sourceType: i.isEven ? 'user' : 'agent',
      );
    });
    final chat = container.read(chatControllerProvider.notifier);
    chat.state = chat.state.copyWith(messages: messages);

    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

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

    final listFinder = find.byType(ListView);
    final controller = tester.widget<ListView>(listFinder).controller!;
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final bottomOffset = controller.offset;
    expect(bottomOffset, greaterThan(400));

    // Small upward scroll (finger moves down by 60px) must NOT snap back to bottom.
    await tester.drag(listFinder, const Offset(0, 60));
    await tester.pumpAndSettle();
    expect(controller.offset, lessThan(bottomOffset - 25));

    // Larger upward scroll (finger moves down by 360px) stays scrolled up and reveals scroll-to-bottom pill.
    await tester.drag(listFinder, const Offset(0, 360));
    await tester.pumpAndSettle();
    expect(controller.offset, lessThan(bottomOffset - 220));
    final pillOpacity = tester.widget<AnimatedOpacity>(
      find.ancestor(
        of: find.byTooltip('回到底部'),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(pillOpacity.opacity, 1.0);

    // Tapping scroll-to-bottom pill resumes auto-follow and returns to bottom.
    await tester.tap(find.byTooltip('回到底部'));
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 2.0));
  });

  testWidgets('Regression: right swipe opens drawer over populated chat bubbles while left swipe still quotes',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
      'talaria.assistant_name_override': 'Hermes',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _IssueTestApi(
      initialMessages: List<Message>.generate(
        8,
        (i) => Message(
          id: i + 1,
          segmentId: 1,
          role: i.isEven ? 'user' : 'assistant',
          contentMd: '第 ${i + 1} 条用于测试侧边栏右滑与左滑引用的聊天消息内容',
          sourceType: i.isEven ? 'user' : 'agent',
        ),
      ),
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

    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TalariaApp(),
      ),
    );
    await tester.pumpAndSettle();

    // 1. Rightward swipe starting from the middle of a visible message bubble opens drawer.
    final visibleBubble = find.byType(MessageBubble).last;
    final bubbleRect = tester.getRect(visibleBubble);
    await tester.dragFrom(
      Offset(bubbleRect.center.dx, bubbleRect.center.dy),
      const Offset(160, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('资源库'), findsOneWidget);

    // Close drawer by tapping scrim on the right.
    await tester.tapAt(const Offset(360, 400));
    await tester.pumpAndSettle();
    expect(find.text('资源库'), findsNothing);

    // 2. Leftward swipe on the same message bubble still triggers quote and does not open drawer.
    await tester.dragFrom(
      Offset(bubbleRect.center.dx, bubbleRect.center.dy),
      const Offset(-120, 0),
    );
    await tester.pumpAndSettle();
    expect(container.read(pendingQuoteProvider), isNotNull);
    expect(find.text('资源库'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('Regression: Settings menu rows pin values and chevrons flush to the right edge',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'https://talaria.thisaray.example.com',
      'talaria.token': 'tok',
      'talaria.assistant_name_override': 'Hermes',
    });
    final prefs = await SharedPreferences.getInstance();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final chevrons = find.byIcon(Icons.chevron_right_rounded);
    expect(chevrons, findsNWidgets(7));

    // All 7 chevrons (header card + 6 menu rows) must align on the exact same right edge near 358.
    final rightEdges = [
      for (var i = 0; i < 7; i++) tester.getRect(chevrons.at(i)).right,
    ];
    for (final right in rightEdges) {
      expect(right, closeTo(358.0, 2.5));
      expect(right, closeTo(rightEdges.first, 1.5));
    }

    // Short value labels (e.g. '仅后台') must sit right-aligned next to the chevron.
    final notifyValueRect = tester.getRect(find.text('仅后台'));
    expect(notifyValueRect.right, greaterThan(320.0));
  });

  testWidgets(
      'PR #42 P2: deferred auto-follow schedules a frame on stationary drag release without snapping back when scrolling up',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    final messages = List<Message>.generate(
      18,
      (i) => Message(
        id: i + 1,
        segmentId: 1,
        role: i.isEven ? 'user' : 'assistant',
        contentMd: '第 ${i + 1} 条历史消息内容，用于把聊天列表撑满一屏以上。',
        sourceType: i.isEven ? 'user' : 'agent',
      ),
    );
    final chat = container.read(chatControllerProvider.notifier);
    chat.state = chat.state.copyWith(messages: messages);

    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // Disable overscroll stretch/glow animations so only ChatPage's own ensureVisualUpdate
    // can schedule a frame on stationary pointer release.
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          scrollBehavior: const MaterialScrollBehavior().copyWith(overscroll: false),
          home: const Scaffold(body: ChatPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final listFinder = find.byType(ListView);
    final controller = tester.widget<ListView>(listFinder).controller!;
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final initialMaxExtent = controller.position.maxScrollExtent;
    expect(controller.offset, closeTo(initialMaxExtent, 2.0));
    expect(tester.binding.hasScheduledFrame, isFalse);

    // Press and drag toward bottom (finger moves up at bottom) and keep holding.
    final listCenter = tester.getCenter(listFinder);
    final gesture = await tester.startGesture(listCenter);
    await gesture.moveBy(const Offset(0, -40));
    await tester.pumpAndSettle();

    // Final tall reply arrives while user is still holding at bottom, growing the list > 200px.
    final tallFinalReply = [
      ...List.generate(12, (i) => '补充的流式段落 #${i + 1}：足够把列表撑高超过 200 像素。'),
      '最终回复末尾标记',
    ].join('\n\n');
    chat.state = chat.state.copyWith(
      messages: [
        ...messages,
        Message(
          id: 19,
          segmentId: 1,
          role: 'assistant',
          contentMd: tallFinalReply,
          sourceType: 'agent',
        ),
      ],
    );
    await tester.pumpAndSettle();

    // Layout has fully settled with no pending frame while the finger is still held down.
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(controller.position.maxScrollExtent, greaterThan(initialMaxExtent + 200));
    expect(controller.offset, lessThan(controller.position.maxScrollExtent - 100));

    // Stationary release with no further state updates must itself schedule a frame to flush scroll.
    await gesture.up();
    expect(tester.binding.hasScheduledFrame, isTrue);

    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 2.0));
    final listRect = tester.getRect(listFinder);
    final tailFinder = find.textContaining('最终回复末尾标记', findRichText: true);
    expect(tailFinder, findsOneWidget);
    final tailRect = tester.getRect(tailFinder);
    expect(tailRect.bottom, lessThanOrEqualTo(listRect.bottom + 2.0));

    // Active upward browsing must still stay scrolled up and never snap back.
    final settledBottom = controller.offset;
    await tester.drag(listFinder, const Offset(0, 320));
    await tester.pumpAndSettle();
    expect(controller.offset, lessThan(settledBottom - 200));
  });

  testWidgets('#43 top header AssistantAvatar uses circular elevated avatar with name pill below',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
      'talaria.assistant_name': '哈维',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _IssueTestApi();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        profileProvider.overrideWith((ref) async => const ProfileInfo(assistantName: '哈维')),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const HomeShell(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final avatarFinder = find.byType(AssistantAvatar).first;
    final avatar = tester.widget<AssistantAvatar>(avatarFinder);
    expect(avatar.circular, isTrue);
    expect(avatar.size, 82.0);
    expect(avatar.elevated, isTrue);
    final avatarRect = tester.getRect(avatarFinder);
    final pillRect = tester.getRect(find.byKey(const ValueKey('hero-name-pill')));
    expect(avatarRect.bottom - pillRect.top, closeTo(10.0, 1.0));
    expect(pillRect.bottom, greaterThan(avatarRect.bottom));
  });

  testWidgets('#54 & #55: AI bubble has footer copy/quote icons, native SelectionArea, and composer unfocuses on tap/keyboard hide',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        profileProvider.overrideWith((ref) async => const ProfileInfo(assistantName: '哈维')),
      ],
    );
    addTearDown(container.dispose);

    final chat = container.read(chatControllerProvider.notifier);
    chat.state = chat.state.copyWith(
      messages: const [
        Message(
          id: 101,
          segmentId: 1,
          role: 'assistant',
          contentMd: '这是一段用于测试气泡底部按钮与键盘失焦的回复内容。',
          sourceType: 'agent',
          createdAt: '2026-12-28T07:20:00Z',
        ),
      ],
    );

    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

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

    // #54: AI bubble has native SelectionArea & footer copy/quote icons, with no floating selection pill.
    expect(find.byKey(const ValueKey('floating-selection-pill')), findsNothing);
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.byTooltip('复制消息内容'), findsOneWidget);
    expect(find.byTooltip('引用并回复'), findsOneWidget);

    // #55: Focus composer, then tapping empty chat area unfocuses it.
    final composerField = find.byType(TextField);
    await tester.tap(composerField);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.hasFocus, isTrue);

    await tester.tapAt(const Offset(195, 420));
    await tester.pumpAndSettle();
    final fieldWidget = tester.widget<TextField>(composerField);
    expect(fieldWidget.focusNode?.hasFocus, isFalse);

    // #55: Keyboard dismissal (viewInsets.bottom > 0 -> 0) automatically unfocuses the composer.
    await tester.tap(composerField);
    await tester.pumpAndSettle();
    expect(fieldWidget.focusNode?.hasFocus, isTrue);

    tester.view.viewInsets = const FakeViewPadding(bottom: 600);
    tester.binding.handleMetricsChanged();
    await tester.pump();
    expect(fieldWidget.focusNode?.hasFocus, isTrue);

    tester.view.viewInsets = FakeViewPadding.zero;
    tester.binding.handleMetricsChanged();
    await tester.pump();
    expect(fieldWidget.focusNode?.hasFocus, isFalse);
    addTearDown(() => tester.view.resetViewInsets());
  });

  testWidgets('#54 regression: long-press selection in full ChatPage persists after pointer up for both user and assistant bubbles and copies fragment',
      (tester) async {
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        profileProvider.overrideWith((ref) async => const ProfileInfo(assistantName: '哈维')),
      ],
    );
    addTearDown(container.dispose);

    final chat = container.read(chatControllerProvider.notifier);
    chat.state = chat.state.copyWith(
      messages: const [
        Message(
          id: 201,
          segmentId: 1,
          role: 'user',
          contentMd: 'prefix middle suffix',
          sourceType: 'user',
          createdAt: '2026-12-28T07:20:00Z',
        ),
        Message(
          id: 202,
          segmentId: 1,
          role: 'assistant',
          contentMd: 'alpha middle omega',
          sourceType: 'agent',
          createdAt: '2026-12-28T07:21:00Z',
        ),
      ],
    );

    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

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

    Future<void> verifyLongPressSelectionPersistsAndCopies(
      Finder textFinder,
      String targetWord,
    ) async {
      copiedText = null;
      final paragraph = tester.renderObject<RenderParagraph>(textFinder);
      final plain = paragraph.text.toPlainText();
      final idx = plain.indexOf(targetWord);
      expect(idx, greaterThanOrEqualTo(0));
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: idx, extentOffset: idx + targetWord.length),
      );
      expect(boxes, isNotEmpty);
      final localCenter = boxes.first.toRect().center;
      final globalCenter = paragraph.localToGlobal(localCenter);

      final gesture = await tester.startGesture(globalCenter);
      await tester.pump(const Duration(milliseconds: 610));
      await gesture.up();
      await tester.pumpAndSettle();

      // Selection must survive pointer-up without getting unmounted by _SwipeToQuoteWrapper.
      expect(container.read(activeTextSelectionProvider), isTrue);

      final copyButton = find.text('Copy').evaluate().isNotEmpty
          ? find.text('Copy')
          : find.text('复制');
      expect(copyButton, findsOneWidget);
      await tester.tap(copyButton);
      await tester.pumpAndSettle();
      expect(copiedText, targetWord);

      // Dismiss selection before next check.
      await tester.tapAt(const Offset(195, 500));
      await tester.pumpAndSettle();
      expect(container.read(activeTextSelectionProvider), isFalse);
    }

    await verifyLongPressSelectionPersistsAndCopies(
      find.textContaining('prefix middle suffix', findRichText: true).first,
      'middle',
    );
    await verifyLongPressSelectionPersistsAndCopies(
      find.textContaining('alpha middle omega', findRichText: true).first,
      'middle',
    );
  });

  testWidgets('#54 & #55 edge cases: pre-opened keyboard inset unfocuses on close and markdown code/table labels stay non-selectable',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        profileProvider.overrideWith((ref) async => const ProfileInfo(assistantName: '哈维')),
      ],
    );
    addTearDown(container.dispose);

    final chat = container.read(chatControllerProvider.notifier);
    chat.state = chat.state.copyWith(
      messages: const [
        Message(
          id: 301,
          segmentId: 1,
          role: 'assistant',
          contentMd: '```\nhello_code\n```\n\n| A | B |\n| - | - |\n| 1 | 2 |',
          sourceType: 'agent',
          createdAt: '2026-12-28T07:20:00Z',
        ),
      ],
    );

    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // Mount Composer while keyboard inset is already open (600).
    tester.view.viewInsets = const FakeViewPadding(bottom: 600);
    addTearDown(() => tester.view.resetViewInsets());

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

    // Verify Markdown code & table chrome labels are excluded from SelectionArea.
    final codeLabel = find.text('code');
    final tableLabel = find.text('表格');
    expect(codeLabel, findsOneWidget);
    expect(tableLabel, findsOneWidget);
    expect(SelectionContainer.maybeOf(tester.element(codeLabel)), isNull);
    expect(SelectionContainer.maybeOf(tester.element(tableLabel)), isNull);

    // Focus composer while inset is already 600, then drop inset directly to 0 -> must unfocus.
    final composerField = find.byType(TextField);
    await tester.tap(composerField);
    await tester.pumpAndSettle();
    final fieldWidget = tester.widget<TextField>(composerField);
    expect(fieldWidget.focusNode?.hasFocus, isTrue);

    tester.view.viewInsets = FakeViewPadding.zero;
    tester.binding.handleMetricsChanged();
    await tester.pump();
    expect(fieldWidget.focusNode?.hasFocus, isFalse);
  });

  test('#53: TalariaApi.uploadAttachment preserves explicit mimeType with charset and omits guessed charset when unset',
      () async {
    final bodies = <String>[];
    final mockClient = MockClient((request) async {
      bodies.add(utf8.decode(request.bodyBytes, allowMalformed: true));
      return http.Response(
        jsonEncode({
          'id': 'att-1',
          'filename': 'bill.csv',
          'mime_type': 'text/csv; charset=gb18030',
          'size': 6,
          'kind': 'file',
          'url': '/api/v1/attachments/att-1',
          'created_at': '2026-12-28T07:20:00Z',
        }),
        201,
        headers: {'content-type': 'application/json'},
      );
    });

    final api = TalariaApi(
      const AppConfig(serverUrl: 'http://fake.test', token: 'tok'),
      client: mockClient,
    );
    await api.uploadAttachment(
      filename: 'bill.csv',
      bytes: const [0xc2, 0xbd, 0x2c, 0x32, 0x30, 0x30],
      mimeType: 'text/csv; charset=gb18030',
    );
    await api.uploadAttachment(
      filename: 'bill.csv',
      bytes: const [0xc2, 0xbd, 0x2c, 0x32, 0x30, 0x30],
    );

    expect(bodies[0].toLowerCase(), contains('content-type: text/csv; charset=gb18030'));
    expect(bodies[1].toLowerCase(), contains('content-type: text/csv\r\n'));
    expect(bodies[1].toLowerCase(), isNot(contains('charset=')));
  });
}

class _FeedFilterTestApi extends _IssueTestApi {
  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async => const FeedPage(
        items: [
          FeedItem(id: 9, title: '非收藏新动态', summary: '摘要内容', isStarred: false),
        ],
        unreadCount: 1,
      );
}

class _ControlledRefreshApi extends _IssueTestApi {
  _ControlledRefreshApi({AppConfig? config})
      : _overrideConfig = config,
        super();

  final AppConfig? _overrideConfig;

  @override
  AppConfig get config => _overrideConfig ?? super.config;

  Completer<List<Message>>? nextRefreshGate;
  List<Map<String, dynamic>> nextPending = const [];
  Set<int> nextCancelledQueued = const {};
  List<Message> nextMessages = const [];

  @override
  Future<List<Message>> getMessages({int limit = 40, int? afterId}) async {
    turns = true;
    atomicInterrupt = true;
    if (nextRefreshGate != null) {
      final result = await nextRefreshGate!.future;
      pending = List<Map<String, dynamic>>.of(nextPending);
      cancelledQueuedTurns = Set<int>.of(nextCancelledQueued);
      return result;
    }
    pending = List<Map<String, dynamic>>.of(nextPending);
    cancelledQueuedTurns = Set<int>.of(nextCancelledQueued);
    return nextMessages;
  }
}

class _FakeMemoryDatabase implements AppDatabase {
  String? currentMessagesServer;
  final Map<int, Message> storedMessages = {};
  final Map<String, Set<int>> storedCancelledByServer = {};

  @override
  Future<void> cacheMessages(List<Message> messages, {String? serverKey, int? syncedThrough, bool replace = false}) async {
    if (serverKey != null && serverKey.isNotEmpty) {
      if (currentMessagesServer != serverKey) {
        storedMessages.clear();
      }
      currentMessagesServer = serverKey;
    }
    for (final m in messages) {
      if (m.id > 0) storedMessages[m.id] = m;
    }
  }

  @override
  Future<void> deleteCachedMessages(Iterable<int> ids, {String? serverKey}) async {
    if (serverKey != null &&
        serverKey.isNotEmpty &&
        currentMessagesServer != serverKey) {
      return;
    }
    for (final id in ids) {
      storedMessages.remove(id);
    }
  }

  @override
  Future<List<Message>> readCachedMessages({int limit = 40, String? serverKey, int? beforeId}) async {
    if (serverKey != null &&
        serverKey.isNotEmpty &&
        currentMessagesServer != serverKey) {
      return const [];
    }
    final list = storedMessages.values.toList()..sort((a, b) => a.id.compareTo(b.id));
    return list;
  }

  @override
  Future<Set<int>> readCancelledQueuedTurns(String serverKey) async =>
      Set<int>.of(storedCancelledByServer[serverKey] ?? const {});

  @override
  Future<void> cacheCancelledQueuedTurns(String serverKey, Set<int> ids) async {
    storedCancelledByServer[serverKey] = Set<int>.of(ids);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
