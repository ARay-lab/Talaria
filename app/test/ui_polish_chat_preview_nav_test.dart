import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/app.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/brand.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/native_bridge.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/features/chat/chat_page.dart';
import 'package:talaria/features/chat/composer.dart';
import 'package:talaria/features/chat/message_bubble.dart';
import 'package:talaria/features/feed/feed_page.dart' as feed_ui;
import 'package:talaria/features/home_shell.dart';
import 'package:talaria/features/settings/settings_page.dart';
import 'package:talaria/features/settings/settings_subpages.dart';
import 'package:talaria/features/share/share_intake_sheet.dart';

class _SavePicker extends FilePickerPlatform {
  final saves = <({String name, String mime, Uint8List bytes})>[];
  Uri? result;

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileSaving,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    saves.add((name: fileName, mime: mimeType, bytes: bytes));
    return result;
  }
}

class _PolishTestApi extends TalariaApi {
  _PolishTestApi({
    this.initialMessages = const [],
    this.initialFeed = const [],
    this.imageBytes,
  }) : super(const AppConfig(serverUrl: 'http://fake.test', token: 'tok'));

  final List<Message> initialMessages;
  final List<FeedItem> initialFeed;
  final Uint8List? imageBytes;
  final List<Map<String, dynamic>> sentTurns = [];
  int _nextId = 100;

  @override
  Future<List<Message>> getMessages({int limit = 40, int? afterId}) async => initialMessages;

  @override
  Future<ProfileInfo> getProfile() async =>
      const ProfileInfo(assistantName: 'Hermes', model: 'gpt-5', hermesStatus: 'ready');

  @override
  Future<List<SlashCommand>> getCommands() async => const [];

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async =>
      FeedPage(items: initialFeed, unreadCount: initialFeed.where((e) => !e.isRead).length);

  @override
  Future<WakeupSettingsData> getWakeupSettings() async => const WakeupSettingsData();

  @override
  Future<Map<String, dynamic>> startTurn(Map<String, dynamic> body) async {
    final id = ++_nextId;
    final text = '${body['text'] ?? ''}';
    sentTurns.add({'id': id, 'text': text});
    return {
      'turn_id': id,
      'user_message': {
        'id': id,
        'segment_id': 1,
        'role': 'user',
        'content_md': text,
        'source_type': 'user',
        'created_at': '2026-12-29T10:00:00.000Z',
      },
      'queued': false,
    };
  }

  @override
  Stream<SseFrame> follow(int id, int seq) async* {}

  @override
  Future<List<int>> downloadAttachment(String id) async => imageBytes ?? const [];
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

  testWidgets('1 & 2: Top circular avatar aligns with floating buttons, pill sits below, and top/bottom edge fades are refactored',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({
      'talaria.assistant_name_override': 'Aria',
    });
    final prefs = await SharedPreferences.getInstance();
    final messages = List<Message>.generate(
      18,
      (i) => Message(
        id: i + 1,
        segmentId: 1,
        role: i.isEven ? 'user' : 'assistant',
        contentMd: '测试消息 #${i + 1}',
        sourceType: i.isEven ? 'user' : 'agent',
        createdAt: '2026-12-29T10:${(i % 60).toString().padLeft(2, '0')}:00.000Z',
      ),
    );
    final api = _PolishTestApi(initialMessages: messages);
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

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            padding: EdgeInsets.only(top: 44, bottom: 20),
          ),
          child: MaterialApp(
            theme: TalariaTheme.light(),
            home: const HomeShell(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    container.read(chatControllerProvider.notifier).state =
        container.read(chatControllerProvider).copyWith(messages: messages);
    await tester.pumpAndSettle();

    // 1) Top avatar is circular (82px), soft elevated, its visible top edge aligns strictly
    // with the side 46px circular buttons (inside 48px hit box -> +1px inset), and the
    // plump borderless name pill bites ~10px upward into the bottom of the avatar.
    final avatarFinder = find.byType(AssistantAvatar).first;
    final avatar = tester.widget<AssistantAvatar>(avatarFinder);
    expect(avatar.circular, isTrue);
    expect(avatar.size, 82.0);
    expect(avatar.elevated, isTrue);

    final avatarRect = tester.getRect(avatarFinder);
    final leftBtnRect = tester.getRect(find.byTooltip('打开导航'));
    final rightBtnRect = tester.getRect(find.byTooltip('会话操作'));
    final pillFinder = find.byKey(const ValueKey('hero-name-pill'));
    final pillRect = tester.getRect(pillFinder);
    final pillDecoration =
        tester.widget<Container>(pillFinder).decoration! as BoxDecoration;

    // Visible 46px circle sits 1px below the 48px hit target top.
    expect((avatarRect.top - (leftBtnRect.top + 1.0)).abs(), lessThan(0.5));
    expect((avatarRect.top - (rightBtnRect.top + 1.0)).abs(), lessThan(0.5));
    // Plump borderless badge pill bites ~10px upward into the bottom of the 82px avatar.
    expect(avatarRect.bottom - pillRect.top, closeTo(10.0, 1.0));
    expect(pillRect.bottom, greaterThan(avatarRect.bottom));
    expect(pillDecoration.border, isNull);
    expect(find.text('Aria'), findsOneWidget);

    // The fade covers the status bar and avatar with a tight, solid-to-eased feather
    // (no oversized curtain extending below chatTopPadding).
    final topFadeFinder = find.byKey(const ValueKey('top-status-bar-fade'));
    final topFadeRect = tester.getRect(topFadeFinder);
    expect(topFadeRect.top, closeTo(0.0, 0.5));
    expect(topFadeRect.bottom, greaterThan(avatarRect.bottom));
    expect(topFadeRect.bottom, lessThanOrEqualTo(44 + 122));
    final topFadeDec =
        tester.widget<DecoratedBox>(topFadeFinder).decoration as BoxDecoration;
    final topFadeGrad = topFadeDec.gradient! as LinearGradient;
    expect(topFadeGrad.colors.length, 6);
    expect(topFadeGrad.colors[0].a, closeTo(1.0, 0.001));
    expect(topFadeGrad.colors[1].a, closeTo(1.0, 0.001));
    expect(topFadeGrad.colors.last.a, closeTo(0.0, 0.001));

    // The unconfigured banner reserves its measured height above the list.
    final composerFinder = find.byType(Composer);
    final composerRect = tester.getRect(composerFinder);
    final listViewFinder = find.byType(ListView);
    final listRect = tester.getRect(listViewFinder);
    expect(listRect.top, greaterThanOrEqualTo(tester.getBottomLeft(find.text('尚未连接服务器')).dy));
    expect(listRect.bottom, closeTo(844.0, 1.0));

    // No LinearGradient wrapper directly inside Composer root (outside send button).
    final composerContainers = find.descendant(
      of: composerFinder,
      matching: find.byType(Container),
    );
    for (final element in composerContainers.evaluate()) {
      final containerWidget = element.widget as Container;
      final dec = containerWidget.decoration;
      if (dec is BoxDecoration && dec.gradient is LinearGradient) {
        // Only the circular action button may use wingActionGradient.
        expect(dec.shape, BoxShape.circle);
      }
    }

    // Scrolling to bottom places the last message completely above the floating composer.
    final listWidget = tester.widget<ListView>(listViewFinder);
    listWidget.controller!.jumpTo(listWidget.controller!.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final lastMsgRect = tester.getRect(find.text('测试消息 #18'));
    expect(lastMsgRect.bottom, lessThanOrEqualTo(composerRect.top + 8.0));
  });

  testWidgets('3: Composer multiline expand/shrink toggles height and newline enter key, auto-collapses on send',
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
    final api = _PolishTestApi()..turns = true;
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
    // Single-line mode: no expand button, send action active.
    expect(find.byIcon(Icons.open_in_full_rounded), findsNothing);
    expect(tester.widget<TextField>(fieldFinder).textInputAction, TextInputAction.send);

    // Enter multiline text -> 2-row mode + external top-right circular expand button.
    const multilineDraft = '第一行内容\n第二行内容\n第三行内容';
    await tester.enterText(fieldFinder, multilineDraft);
    await tester.pumpAndSettle();

    final expandIconFinder = find.byIcon(Icons.open_in_full_rounded);
    expect(expandIconFinder, findsOneWidget);
    final expandRect = tester.getRect(find.byTooltip('放大输入框'));
    final normalFieldRect = tester.getRect(fieldFinder);
    expect(expandRect.bottom, lessThanOrEqualTo(normalFieldRect.top));

    // Tap expand -> expands to ~50% screen height, switches icon to shrink, Enter becomes newline.
    await tester.tap(find.byTooltip('放大输入框'));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.close_fullscreen_rounded), findsOneWidget);
    final expandedField = tester.widget<TextField>(fieldFinder);
    expect(expandedField.textInputAction, TextInputAction.newline);
    expect(expandedField.keyboardType, TextInputType.multiline);
    expect(expandedField.onSubmitted, isNull);

    final expandedFieldRect = tester.getRect(fieldFinder);
    expect(expandedFieldRect.height, greaterThan(normalFieldRect.height + 150));
    expect(expandedFieldRect.height, greaterThan(844 * 0.38));

    // Keyboard newline action in expanded mode must NOT send the message.
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pumpAndSettle();
    expect(api.sentTurns, isEmpty);

    // With keyboard inset open (300px), expanded composer fits comfortably at ~55% above keyboard.
    tester.view.viewInsets = FakeViewPadding(bottom: 300 * tester.view.devicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    final keyboardExpandedRect = tester.getRect(fieldFinder);
    expect(keyboardExpandedRect.height, greaterThan((844 - 300) * 0.35));
    expect(tester.takeException(), isNull);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();

    // Rotate with a landscape keyboard, including the AnimatedSize transition.
    tester.view.physicalSize = const Size(844, 390);
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(fieldFinder).height, greaterThanOrEqualTo(48));
    expect(tester.widget<TextField>(fieldFinder).controller!.text, multilineDraft);
    expect(find.byTooltip('缩小输入框').hitTestable(), findsOneWidget);
    expect(find.byTooltip('发送').hitTestable(), findsOneWidget);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();

    // Tap shrink -> restores normal multiline height and send action.
    await tester.tap(find.byTooltip('缩小输入框'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.open_in_full_rounded), findsOneWidget);
    expect(tester.widget<TextField>(fieldFinder).textInputAction, TextInputAction.send);
    expect(tester.getRect(fieldFinder).height, closeTo(normalFieldRect.height, 8.0));

    // Re-expand and send via send button -> sends once and auto-collapses to compact single-line.
    await tester.tap(find.byTooltip('放大输入框'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();

    expect(api.sentTurns, hasLength(1));
    expect(api.sentTurns.single['text'], multilineDraft);
    expect(find.byIcon(Icons.close_fullscreen_rounded), findsNothing);
    expect(find.byIcon(Icons.open_in_full_rounded), findsNothing);
    expect(tester.widget<TextField>(fieldFinder).textInputAction, TextInputAction.send);
  });

  testWidgets('4: QuoteBlock uses compact adaptive width, straight inner bar, no left border, and unified left alignment',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const userShortQuote = Message(
      id: 1,
      segmentId: 1,
      role: 'user',
      contentMd: '好的',
      sourceType: 'user',
      quoteRef: {
        'title': '引用 · Hermes',
        'content_md': '收到',
      },
    );
    const aiLongQuote = Message(
      id: 2,
      segmentId: 1,
      role: 'assistant',
      contentMd: '我来帮你看下。',
      sourceType: 'agent',
      quoteRef: {
        'title': '你之前的消息',
        'content_md': '这是一段非常长非常长的引用内容，用于验证引用框的最大宽度上限与最多两行的截断效果，同时检查标题与正文的左对齐表现。',
      },
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const Scaffold(
            body: SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  MessageBubble(message: userShortQuote),
                  MessageBubble(message: aiLongQuote),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Redundant "引用 · " prefix is removed.
    expect(find.textContaining('引用 · '), findsNothing);
    expect(find.text('Hermes'), findsOneWidget);
    expect(find.text('收到'), findsOneWidget);

    final quoteBlocks = find.byKey(const ValueKey('quote-block'));
    expect(quoteBlocks, findsNWidgets(2));

    final shortRect = tester.getRect(quoteBlocks.first);
    final longRect = tester.getRect(quoteBlocks.last);

    // Short quote is compact (much narrower than full width) and right-aligned on user side.
    expect(shortRect.width, lessThan(180));
    expect(shortRect.right, greaterThan(340));

    // Long quote caps at <= 82% screen width and is left-aligned on AI side.
    expect(longRect.width, lessThanOrEqualTo(390 * 0.82 + 1.0));
    expect(longRect.left, lessThan(24));

    // Outer container has no Border(left); inner accent bar is straight 2.5px wide.
    final outerContainer = tester.widget<Container>(quoteBlocks.first);
    final outerDec = outerContainer.decoration! as BoxDecoration;
    expect(outerDec.border, isNull);

    final barRect = tester.getRect(find.byKey(const ValueKey('quote-accent-bar')).first);
    expect(barRect.width, closeTo(2.5, 0.2));

    // Title and body inside user quote are both left-aligned together.
    final titleRect = tester.getRect(find.text('Hermes'));
    final bodyRect = tester.getRect(find.text('收到'));
    expect((titleRect.left - bodyRect.left).abs(), lessThan(1.0));
  });

  testWidgets('5: Fullscreen image preview supports double-tap zoom, single-tap control toggle, close/save buttons, and swipe-down dismiss',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late Uint8List bytes;
    await tester.runAsync(() async {
      bytes = await _makePng(320, 200);
    });
    final api = _PolishTestApi(imageBytes: bytes);
    addTearDown(api.close);
    final container = ProviderContainer(overrides: [apiProvider.overrideWithValue(api)]);
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const Scaffold(
            body: AttachmentList(
              attachments: [
                AttachmentInfo(id: 'img1', filename: 'photo.png', kind: 'image', mimeType: 'image/png'),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Image));
    await tester.pumpAndSettle();

    // Initial image insets must not shrink the gesture surface.
    final viewerFinder = find.byKey(const ValueKey('image-preview-canvas'));
    expect(tester.getSize(viewerFinder), const Size(390, 844));
    expect(find.ancestor(of: viewerFinder, matching: find.byType(ClipRRect)), findsNothing);

    // Floating close (top-right) and save (bottom-right) buttons visible initially.
    final closeBtn = find.byTooltip('关闭预览');
    final saveBtn = find.byTooltip('保存图片');
    expect(closeBtn, findsOneWidget);
    expect(saveBtn, findsOneWidget);
    expect(tester.getRect(closeBtn).right, greaterThan(300));
    expect(tester.getRect(closeBtn).top, lessThan(100));
    expect(tester.getRect(saveBtn).right, greaterThan(300));
    expect(tester.getRect(saveBtn).bottom, greaterThan(700));

    final previousPicker = FilePickerPlatform.instance;
    final picker = _SavePicker();
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = previousPicker);
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();
    expect(picker.saves.single.name, 'photo.png');
    expect(picker.saves.single.mime, 'image/png');
    expect(picker.saves.single.bytes, orderedEquals(bytes));
    expect(find.text('图片已保存'), findsNothing);
    picker.result = Uri.parse('content://documents/photo.png');
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();
    expect(picker.saves, hasLength(2));
    expect(find.text('图片已保存'), findsWidgets);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    double closeOpacity() => tester
        .widget<AnimatedOpacity>(find.byKey(const ValueKey('image-preview-close-opacity')))
        .opacity;
    double saveOpacity() => tester
        .widget<AnimatedOpacity>(find.byKey(const ValueKey('image-preview-save-opacity')))
        .opacity;

    expect(closeOpacity(), 1.0);
    expect(saveOpacity(), 1.0);

    // Single tap toggles controls visibility without closing preview.
    await tester.tapAt(const Offset(195, 422));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(viewerFinder, findsOneWidget);
    expect(closeOpacity(), 0.0);
    expect(saveOpacity(), 0.0);

    await tester.tapAt(const Offset(195, 422));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(closeOpacity(), 1.0);
    expect(saveOpacity(), 1.0);

    // Double-tap zooms to 2.5x, second double-tap resets to 1.0x.
    final image = find.descendant(of: viewerFinder, matching: find.byType(Image));
    final initial = tester.getRect(image);
    expect(initial.width, lessThan(390));

    await tester.tapAt(const Offset(195, 422));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(const Offset(195, 422));
    await tester.pumpAndSettle();
    expect(tester.getRect(image).width, closeTo(initial.width * 2.5, 0.05));

    // Downward drag while zoomed must NOT close the preview.
    await tester.dragFrom(const Offset(195, 422), const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(viewerFinder, findsOneWidget);

    // Double-tap again resets to 1.0x.
    await tester.tapAt(const Offset(195, 422));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(const Offset(195, 422));
    await tester.pumpAndSettle();
    expect(tester.getRect(image), initial);

    // A rejected upward swipe must release the pointer for the next gesture.
    await tester.dragFrom(const Offset(195, 422), const Offset(0, -150));
    await tester.pumpAndSettle();
    expect(viewerFinder, findsOneWidget);

    // Single-finger downward swipe dismisses when back at 1.0x.
    await tester.dragFrom(const Offset(195, 422), const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(viewerFinder, findsNothing);
  });

  testWidgets('File download uses the system picker and keeps the original bytes', (tester) async {
    final previousPicker = FilePickerPlatform.instance;
    final picker = _SavePicker()..result = Uri.parse('content://documents/data.bin');
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = previousPicker);
    final bytes = Uint8List.fromList([0, 255, 128, 10]);
    final api = _PolishTestApi(imageBytes: bytes);
    addTearDown(api.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiProvider.overrideWithValue(api)],
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const Scaffold(
            body: AttachmentList(
              attachments: [AttachmentInfo(id: 'bin', filename: 'dir/data.bin')],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('下载附件'));
    await tester.pumpAndSettle();
    expect(picker.saves.single.name, 'dir_data.bin');
    expect(picker.saves.single.bytes, orderedEquals(bytes));
    expect(find.text('附件已保存'), findsOneWidget);
  });

  testWidgets('6 & 7: Feed page has no filter/input bar, and settings preserves the Feed tab',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = _PolishTestApi(
      initialFeed: const [
        FeedItem(id: 1, title: '未读动态', summary: '摘要1', isRead: false),
        FeedItem(id: 2, title: '已读动态', summary: '摘要2', isRead: true, feedback: 'like'),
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

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TalariaApp(),
      ),
    );
    await tester.pumpAndSettle();
    await container.read(feedControllerProvider.notifier).refresh();
    await tester.pumpAndSettle();

    // Initially on Chat tab: PopScope allows system exit.
    PopScope<dynamic> rootPopScope() => tester.widget<PopScope<dynamic>>(
          find.byWidgetPredicate((w) => w is PopScope).first,
        );
    expect(rootPopScope().canPop, isTrue);

    // Navigate to Feed via drawer.
    await tester.tap(find.byTooltip('打开导航'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('动态').last);
    await tester.pumpAndSettle();

    // Feed shows all items directly with no filter pills and no direction TextField.
    expect(find.text('未读动态'), findsOneWidget);
    expect(find.text('已读动态'), findsOneWidget);
    expect(find.text('全部'), findsNothing);
    expect(find.text('未读'), findsNothing);
    expect(find.text('喜欢'), findsNothing);
    expect(
      find.descendant(of: find.byType(feed_ui.FeedPage), matching: find.byType(TextField)),
      findsNothing,
    );

    // On Feed tab: PopScope intercepts system back to return to Chat instead of exiting.
    expect(rootPopScope().canPop, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('和 Hermes 聊聊吧'), findsOneWidget);
    expect(rootPopScope().canPop, isTrue);

    // Go back to Feed, then use top-left back button to return to Chat.
    await tester.tap(find.byTooltip('打开导航'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('动态').last);
    await tester.pumpAndSettle();
    expect(find.text('未读动态'), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('和 Hermes 聊聊吧'), findsOneWidget);

    // Go to Feed -> swipe open Drawer -> open Settings -> enter subpage -> back -> Settings home -> back -> Feed
    await tester.tap(find.byTooltip('打开导航'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('动态').last);
    await tester.pumpAndSettle();
    expect(find.text('未读动态'), findsOneWidget);

    // Open drawer from Feed via right swipe and enter Settings.
    await tester.dragFrom(const Offset(10, 400), const Offset(220, 0));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('设置'));
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);

    // Enter Connection subpage, then press system back -> returns to Settings home.
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();
    expect(find.byType(ConnectionSettingsPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);

    // Returning from settings preserves Feed.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('未读动态'), findsOneWidget);
    expect(rootPopScope().canPop, isFalse);

    // Same when tapping top-left back on Settings home after coming from Feed.

    await tester.dragFrom(const Offset(10, 400), const Offset(220, 0));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('设置'));
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('未读动态'), findsOneWidget);
  });

  testWidgets('8: Copy across settings subpages and share sheet stays concise without verbose manuals',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _PolishTestApi();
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
    expect(find.text('Phase 1'), findsNothing);

    // Merged General & Appearance subpage: no verbose subtitles.
    await tester.tap(find.text('通用与外观'));
    await tester.pumpAndSettle();
    expect(find.text('显示与阅读'), findsOneWidget);
    expect(find.text('对话交互'), findsOneWidget);
    expect(find.textContaining('调整此设备上'), findsNothing);
    expect(find.textContaining('等待中的消息仅显示'), findsNothing);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();

    // About subpage: no buzzword stack or Phase 1 tag.
    await tester.tap(find.text('关于 Talaria'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Phase 1'), findsNothing);
    expect(find.textContaining('单一连续时间线'), findsNothing);

    // Share intake sheet: no verbose subtitle.
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          key: const ValueKey('share-sheet-app'),
          theme: TalariaTheme.light(),
          home: const Scaffold(
            body: ShareIntakeSheet(content: SharedContent(text: 'hello')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('归档到空间收件箱'), findsNothing);
    expect(find.text('发给助手'), findsOneWidget);
    expect(find.text('存入空间'), findsOneWidget);
  });
}
