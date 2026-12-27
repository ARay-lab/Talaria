import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/app.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/core/ui_primitives.dart';
import 'package:talaria/features/chat/chat_page.dart';
import 'package:talaria/features/chat/markdown_view.dart';
import 'package:talaria/features/chat/message_bubble.dart';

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
  final Map<int, StreamController<SseFrame>> controllers = {};
  int _nextTurnId = 100;

  @override
  Future<List<Message>> getMessages({int limit = 300}) async {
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
  Future<ProfileInfo> getProfile() async =>
      const ProfileInfo(assistantName: 'ServerBot', model: 'm', hermesStatus: 'ok');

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
    expect(find.text('空间收件箱'), findsOneWidget);
  });

  testWidgets('#33, #34 & #37: user bubble renders markdown, long press shows action menu with 选择内容, left swipe quotes',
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

    // #33: Long-press shows action menu with 选择内容 / 复制消息内容 / 引用并回复 (no SelectionArea active before choosing).
    expect(find.byType(SelectionArea), findsNothing);
    await tester.longPress(find.textContaining('加粗文本', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(find.text('选择内容'), findsOneWidget);
    expect(find.text('复制消息内容'), findsOneWidget);
    expect(find.text('引用并回复'), findsOneWidget);

    // Tapping 选择内容 enables SelectionArea and shows 完成 banner.
    await tester.tap(find.text('选择内容'));
    await tester.pumpAndSettle();
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);

    // Exit selection mode.
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.byType(SelectionArea), findsNothing);

    // #34: Swiping leftward on the bubble triggers quote.
    await tester.drag(find.byType(MessageBubble), const Offset(-100, 0));
    await tester.pumpAndSettle();
    final quote = container.read(pendingQuoteProvider);
    expect(quote, isNotNull);
    expect(quote!.messageId, 55);
  });

  testWidgets('#28: bubble image is placed above text as 1:1 square; preview has no AppBar and swipes down to close',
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
    // Image is above text and square (1:1).
    expect(imgRect.bottom, lessThanOrEqualTo(textRect.top + 1));
    expect(imgRect.width, closeTo(imgRect.height, 1.0));

    // Open preview: no AppBar, no filename header, not fullscreen, swipe down closes.
    await tester.tap(imageFinder);
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsNothing);
    expect(find.text('photo.png'), findsNothing);
    expect(find.byType(InteractiveViewer), findsOneWidget);

    // Swipe downward to dismiss preview.
    await tester.dragFrom(const Offset(400, 300), const Offset(0, 180));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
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

  testWidgets('#35: AssistantIdentitySettingsPage independently saves custom name', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: const TalariaApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('打开导航'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('助手形象'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '小飞鞋');
    await tester.tap(find.text('保存形象设置'));
    await tester.pumpAndSettle();

    // Pop subpage and settings home back to Chat.
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();

    expect(find.text('小飞鞋'), findsOneWidget);
  });

  testWidgets('Review P1 & P2-1: square thumbnail preserves aspect ratio (single cache axis) and zoomed preview allows vertical pan',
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

    // P1: ResizeImage only specifies width (not both width and height), preserving original aspect ratio before BoxFit.cover.
    final imageWidget = tester.widget<Image>(find.byType(Image));
    expect(imageWidget.fit, BoxFit.cover);
    expect(imageWidget.image, isA<ResizeImage>());
    final resized = imageWidget.image as ResizeImage;
    expect(resized.width, 560);
    expect(resized.height, isNull);

    // P2-1: Zooming preview detaches outer vertical dismiss drag so InteractiveViewer can pan vertically.
    await tester.tap(find.byType(Image));
    await tester.pumpAndSettle();
    final viewer = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    final transform = viewer.transformationController!;
    transform.value = Matrix4.diagonal3Values(2.0, 2.0, 1.0);
    await tester.pump();

    // Outer GestureDetector must have onVerticalDragUpdate == null when zoomed.
    final outerDetector = tester.widget<GestureDetector>(
      find.ancestor(of: find.byType(InteractiveViewer), matching: find.byType(GestureDetector)).last,
    );
    expect(outerDetector.onVerticalDragUpdate, isNull);

    // Dragging vertically while zoomed must NOT dismiss the preview.
    await tester.dragFrom(const Offset(400, 300), const Offset(0, 180));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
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
    container.read(selectingMessageIdProvider.notifier).select(100);
    container.read(focusMessageProvider.notifier).focus(100);
    final prevGen = container.read(chatControllerProvider).generation;
    await chat.resetAndLoad();
    expect(container.read(selectingMessageIdProvider), isNull);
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

    // User filters Feed to starred only (hiding non-starred item).
    container.read(feedFilterProvider.notifier).set(FeedFilter.starred);
    expect(container.read(feedFilterProvider), FeedFilter.starred);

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
