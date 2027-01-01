import 'dart:async';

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
import 'package:talaria/core/ui_primitives.dart';
import 'package:talaria/features/chat/chat_page.dart';
import 'package:talaria/features/chat/message_bubble.dart';
import 'package:talaria/features/share/share_intake_sheet.dart';

double _contrastRatio(Color foreground, Color background) {
  final effectiveFg = foreground.a < 1.0 ? Color.alphaBlend(foreground, background) : foreground;
  final l1 = effectiveFg.computeLuminance();
  final l2 = background.computeLuminance();
  final lighter = l1 > l2 ? l1 : l2;
  final darker = l1 > l2 ? l2 : l1;
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Nebula Air light and dark palettes satisfy WCAG AA (>= 4.5:1) contrast', () {
    for (final (name, p) in [('light', TalariaPalette.light), ('dark', TalariaPalette.dark)]) {
      expect(_contrastRatio(p.textPrimary, p.canvas), greaterThanOrEqualTo(4.5), reason: '$name textPrimary/canvas');
      expect(_contrastRatio(p.textPrimary, p.aiBubble), greaterThanOrEqualTo(4.5), reason: '$name textPrimary/aiBubble');
      expect(_contrastRatio(p.userBubbleText, p.userBubble), greaterThanOrEqualTo(4.5), reason: '$name userBubble');
      expect(_contrastRatio(p.textMuted, p.elevated), greaterThanOrEqualTo(4.5), reason: '$name textMuted/elevated');
      expect(_contrastRatio(p.textSubtle, p.elevated), greaterThanOrEqualTo(4.5), reason: '$name textSubtle/elevated');
      expect(_contrastRatio(p.textSubtle, p.canvas), greaterThanOrEqualTo(4.5), reason: '$name textSubtle/canvas');
      expect(_contrastRatio(p.textSubtle, p.aiBubble), greaterThanOrEqualTo(4.5), reason: '$name textSubtle/aiBubble');
      for (final (surfName, surface) in [('elevated', p.elevated), ('canvas', p.canvas), ('aiBubble', p.aiBubble)]) {
        expect(_contrastRatio(p.accent, Color.alphaBlend(p.accentSoft, surface)), greaterThanOrEqualTo(4.5),
            reason: '$name accent/accentSoft on $surfName');
        expect(_contrastRatio(p.success, Color.alphaBlend(p.successSoft, surface)), greaterThanOrEqualTo(4.5),
            reason: '$name success/successSoft on $surfName');
        expect(_contrastRatio(p.warning, Color.alphaBlend(p.warningSoft, surface)), greaterThanOrEqualTo(4.5),
            reason: '$name warning/warningSoft on $surfName');
        expect(_contrastRatio(p.danger, Color.alphaBlend(p.dangerSoft, surface)), greaterThanOrEqualTo(4.5),
            reason: '$name danger/dangerSoft on $surfName');
      }
      expect(_contrastRatio(p.textPrimary, p.codeSurface), greaterThanOrEqualTo(4.5),
          reason: '$name code textPrimary/codeSurface');
      expect(_contrastRatio(p.textSubtle, p.codeSurface), greaterThanOrEqualTo(4.5),
          reason: '$name code comment/codeSurface');
      expect(_contrastRatio(p.codeKeyword, p.codeSurface), greaterThanOrEqualTo(4.5),
          reason: '$name codeKeyword/codeSurface');
      expect(_contrastRatio(p.codeString, p.codeSurface), greaterThanOrEqualTo(4.5),
          reason: '$name codeString/codeSurface');
      expect(_contrastRatio(p.codeNumber, p.codeSurface), greaterThanOrEqualTo(4.5),
          reason: '$name codeNumber/codeSurface');
      expect(_contrastRatio(p.onDanger, p.danger), greaterThanOrEqualTo(4.5), reason: '$name onDanger/danger');
    }
    for (final stop in TalariaBrandColors.wingActionStops) {
      expect(_contrastRatio(Colors.white, stop), greaterThanOrEqualTo(4.5),
          reason: 'white on wingActionGradient stop $stop');
    }
  });

  testWidgets('reduce motion stops all repeating tickers cleanly', (tester) async {
    await tester.pumpWidget(
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                TalariaWingMark(size: 32, animated: true),
                StatusDot(color: Color(0xFF4353DC), pulse: true),
                StreamingBubble(text: '', commentary: '', tools: []),
              ],
            ),
          ),
        ),
      ),
    );
    // pumpAndSettle throws if any repeating AnimationController is still active.
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('scrolling up pauses streaming auto-scroll until scroll-to-bottom FAB is tapped', (tester) async {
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
        contentMd: '第 ${i + 1} 条测试消息，用于生成足够高度的聊天记录以便向上滚动浏览历史内容。',
        sourceType: i.isEven ? 'user' : 'agent',
        createdAt: '2026-12-27T10:${(i % 60).toString().padLeft(2, '0')}:00.000Z',
      ),
    );
    final chat = container.read(chatControllerProvider.notifier);
    chat.state = chat.state.copyWith(
      messages: messages,
      streaming: true,
      streamingText: '初始流式回复内容',
    );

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

    final listView = find.byType(ListView);
    final scrollController = tester.widget<ListView>(listView).controller!;
    scrollController.jumpTo(scrollController.position.maxScrollExtent);
    await tester.pumpAndSettle();

    // User scrolls up to read history.
    scrollController.jumpTo(0);
    await tester.pumpAndSettle();
    expect(scrollController.offset, 0);

    // Incoming streaming text delta must NOT force-scroll the user back to bottom.
    chat.state = chat.state.copyWith(streamingText: '初始流式回复内容，追加更多流式文本输出……');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(scrollController.offset, 0);

    // Tapping the floating scroll-to-bottom button scrolls back to bottom even when a delta arrives mid-animation.
    await tester.tap(find.byTooltip('回到底部'));
    await tester.pump(const Duration(milliseconds: 60));
    chat.state = chat.state.copyWith(
      streamingText: '初始流式回复内容，追加更多流式文本输出……\n\n动画期间又到达了一段很长的增量流式文本，用于确保恢复自动跟随不会被动画过程中的滚动事件反置。',
    );
    await tester.pumpAndSettle();
    expect(scrollController.offset, closeTo(scrollController.position.maxScrollExtent, 2.0));
  });

  testWidgets('scroll-to-bottom FAB appears when streaming grows past threshold after slight upward scroll',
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
      24,
      (i) => Message(
        id: i + 1,
        segmentId: 1,
        role: i.isEven ? 'user' : 'assistant',
        contentMd: '第 ${i + 1} 条测试消息，用于构造超出单屏的历史对话列表。',
        sourceType: i.isEven ? 'user' : 'agent',
        createdAt: '2026-12-27T10:${(i % 60).toString().padLeft(2, '0')}:00.000Z',
      ),
    );
    final chat = container.read(chatControllerProvider.notifier);
    chat.state = chat.state.copyWith(
      messages: messages,
      streaming: true,
      streamingText: '简短流式开头',
    );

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

    final scrollController = tester.widget<ListView>(find.byType(ListView)).controller!;
    scrollController.jumpTo(scrollController.position.maxScrollExtent);
    await tester.pumpAndSettle();

    // Scroll up ~100px: pauses auto-follow (>80px) while FAB is still hidden (<=180px).
    final pausedOffset = (scrollController.position.maxScrollExtent - 100).clamp(0.0, double.infinity);
    scrollController.jumpTo(pausedOffset);
    await tester.pumpAndSettle();

    AnimatedOpacity fabOpacity() => tester.widget<AnimatedOpacity>(
          find.ancestor(of: find.byTooltip('回到底部'), matching: find.byType(AnimatedOpacity)),
        );
    expect(fabOpacity().opacity, 0.0);

    // Streaming grows significantly so distance exceeds 180px without further user scroll.
    chat.state = chat.state.copyWith(
      streamingText: List.filled(14, '这是一段持续流式增长的长回复段落，用于撑开列表底部距离并验证回底按钮能够自动浮现。').join('\n\n'),
    );
    await tester.pumpAndSettle();

    expect(scrollController.position.maxScrollExtent - scrollController.offset, greaterThan(180));
    expect(fabOpacity().opacity, 1.0);

    await tester.tap(find.byTooltip('回到底部'));
    await tester.pumpAndSettle();
    expect(scrollController.offset, closeTo(scrollController.position.maxScrollExtent, 2.0));
  });

  testWidgets('assistant message bubble exposes footer quote button and native long-press selection', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    const msg = Message(
      id: 42,
      segmentId: 1,
      role: 'assistant',
      contentMd: '这是助手的一条可引用回复内容',
      sourceType: 'agent',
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

    await tester.tap(find.byTooltip('引用并回复'));
    await tester.pumpAndSettle();
    final quote = container.read(pendingQuoteProvider);
    expect(quote, isNotNull);
    expect(quote!.content, '这是助手的一条可引用回复内容');

    await tester.longPress(find.textContaining('可引用回复内容', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(find.text('选择内容'), findsNothing);
    expect(container.read(activeTextSelectionProvider), isTrue);
  });

  testWidgets('tapping right edge of wide top-bar assistant name pill opens assistant management', (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.assistant_name_override': 'Hermes Long Name',
    });
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: const TalariaApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '未发送的草稿');
    await tester.pumpAndSettle();
    final pillText = find.text('Hermes Long Name');
    expect(pillText, findsOneWidget);
    final rect = tester.getRect(pillText);
    // Tap near the far right end of the pill label (previously outside 46dp avatar bounds).
    await tester.tapAt(Offset(rect.right - 2, rect.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('助手配置'), findsOneWidget);
    expect(find.text('前往设置'), findsNothing);
    await tester.tap(find.text('模型与推理'));
    await tester.pumpAndSettle();
    expect(find.text('重新检测'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.drag(find.text('模型与推理'), const Offset(0, -460));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('运行状态'));
    await tester.tap(find.text('运行状态'));
    await tester.pumpAndSettle();
    expect(find.text('前往设置'), findsOneWidget);
    for (var i = 0; i < 2; i++) {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
    expect(find.text('未发送的草稿'), findsOneWidget);
  });

  testWidgets('legacy server keeps management and connection settings accessible', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = _ModelApi()..legacy = true;
    await tester.pumpWidget(ProviderScope(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      apiProvider.overrideWithValue(api),
      serverConnectionStatusProvider.overrideWithValue(ServerConnectionStatus.degraded),
    ], child: const TalariaApp()));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Hermes').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('模型与推理'));
    await tester.pumpAndSettle();
    expect(find.textContaining('请升级 Talaria 服务端'), findsOneWidget);
    expect(api.change, isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.drag(find.text('模型与推理'), const Offset(0, -460));
    await tester.pumpAndSettle();
    expect(find.text('服务连接'), findsNothing);
    expect(find.text('运行状态'), findsOneWidget);
  });

  for (final label in ['定时任务', '技能', '连接器']) {
    testWidgets('assistant management opens $label', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final api = _ModelApi();
      await tester.pumpWidget(ProviderScope(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        serverConnectionStatusProvider.overrideWithValue(ServerConnectionStatus.degraded),
      ], child: const TalariaApp()));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Hermes').first);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      if (label == '定时任务') {
        await tester.tap(find.text('新建定时任务'));
        await tester.pumpAndSettle();
        for (final (index, value) in ['测试', '测试内容', '0 9 * * *'].indexed) {
          await tester.enterText(find.byType(TextFormField).at(index), value);
        }
        await tester.pumpAndSettle();
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(find.text('确认执行时间'), findsOneWidget);
        await tester.tap(find.text('确认'));
        await tester.pumpAndSettle();
        expect(api.change?['action'], 'create');
        expect(api.change?['request_id'], isNotEmpty);
      } else {
        await tester.tap(find.text('Demo'));
        await tester.pumpAndSettle();
        expect(find.text(label == '技能' ? '启用技能' : '测试连接'), findsOneWidget);
      }
    });
  }

  testWidgets('module lists load independently of slow models without eager entry fetches', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = _ModelApi()..slowModel = Completer<void>();
    await tester.pumpWidget(ProviderScope(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      apiProvider.overrideWithValue(api),
      serverConnectionStatusProvider.overrideWithValue(ServerConnectionStatus.degraded),
    ], child: const TalariaApp()));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Hermes').first);
    await tester.pumpAndSettle();
    // Assistant settings entry rows omit live current-option values and open cleanly.
    expect(find.text('1 个外部服务'), findsNothing);
    expect(find.text('已启用 1'), findsNothing);
    await tester.tap(find.text('技能'));
    await tester.pumpAndSettle();
    expect(find.text('Demo'), findsOneWidget);
    api.slowModel!.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('HTTP draft test stays in editor and save sends no job fields', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = _ModelApi();
    await tester.pumpWidget(ProviderScope(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      apiProvider.overrideWithValue(api),
      serverConnectionStatusProvider.overrideWithValue(ServerConnectionStatus.degraded),
    ], child: const TalariaApp()));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Hermes').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('连接器'));
    await tester.pumpAndSettle();
    expect(find.text('内置工具'), findsNothing);
    await tester.tap(find.text('新增 HTTP 服务'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'sample');
    await tester.enterText(find.byType(TextField).at(1), 'https://example.org/mcp');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('添加请求头'));
    await tester.tap(find.text('添加请求头'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(3), 'X-Client');
    await tester.enterText(find.byType(TextField).at(4), 'demo-value');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('测试连接'));
    await tester.tap(find.text('测试连接'));
    await tester.pumpAndSettle();
    expect(find.text('测试通过'), findsOneWidget);
    expect(api.change?['action'], 'test');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(api.change, {'action':'create','name':'sample','url':'https://example.org/mcp','instance':'demo','headers':{'X-Client':'demo-value'}});
    expect(find.text('Demo'), findsOneWidget);
  });

  testWidgets('model selection confirms session scope and refreshes current value', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = _ModelApi();
    await tester.pumpWidget(ProviderScope(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      apiProvider.overrideWithValue(api),
      serverConnectionStatusProvider.overrideWithValue(ServerConnectionStatus.degraded),
    ], child: const TalariaApp()));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Hermes').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('模型与推理'));
    await tester.pumpAndSettle();
    expect(find.text('demo:a'), findsOneWidget);
    await tester.tap(find.text('模型'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('demo:b'));
    await tester.pumpAndSettle();
    expect(find.text('仅当前对话'), findsOneWidget);
    expect(api.change, isNull);
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(api.change, {'key':'model','value':'demo:b','previous':'demo:a',
      'session':'sid','version':'v1'});
    expect(find.text('demo:b'), findsOneWidget);
  });

  testWidgets('ShareIntakeSheet displays spinner only on the target button being submitted', (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final completer = Completer<Map<String, dynamic>>();
    final api = _HangingShareApi(completer);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          apiProvider.overrideWithValue(api),
        ],
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const Scaffold(
            body: ShareIntakeSheet(
              content: SharedContent(text: 'demo share'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('存为动态'), findsNothing);
    expect(find.text('发给助手'), findsOneWidget);
    expect(find.text('存入空间'), findsNothing);

    await tester.tap(find.text('发给助手'));
    await tester.pump();

    final popScope = find.descendant(of: find.byType(ShareIntakeSheet), matching: find.byWidgetPredicate((w) => w is PopScope));
    expect(tester.widget<PopScope>(popScope.first).canPop, isFalse);
    final chatBtn = find.ancestor(of: find.text('发给助手'), matching: find.byType(FilledButton));
    expect(find.descendant(of: chatBtn, matching: find.byType(CircularProgressIndicator)), findsOneWidget);

    completer.complete({'target': 'chat'});
    await tester.pumpAndSettle();
  });
}

class _HangingShareApi extends TalariaApi {
  _HangingShareApi(this.completer) : super(const AppConfig(serverUrl: 'http://fake.test', token: 'tok'));
  final Completer<Map<String, dynamic>> completer;

  @override
  Future<Map<String, dynamic>> share({
    required String target,
    String text = '',
    String? url,
    String? note,
    List<String> attachmentIds = const [],
    String? requestId,
  }) =>
      completer.future;
}

class _ModelApi extends TalariaApi {
  _ModelApi() : super(const AppConfig(serverUrl:'http://fake.test', token:'tok'));
  bool legacy = false;
  Completer<void>? slowModel;
  Map<String,dynamic>? change;

  @override
  Future<Map<String,dynamic>> assistant(String path, {Map<String,dynamic>? change}) async {
    if (['jobs', 'skills', 'connectors'].contains(path)) {
      if (change?['action'] == 'preview') return {'next_run_at': '2030-01-01T09:00:00+08:00'};
      if (change?['action'] == 'detail') return {'content': '# Demo'};
      if (change != null) this.change = change;
      if(change?['action']=='test') return {'ok':true};
      return {'instance':'demo', 'readonly':false, 'scheduler':true, 'items':[
        if(path!='jobs') {'id':'id','name':'Demo','version':'v','kind':'external','enabled':true,'exclude':[]},
      ]};
    }
    await slowModel?.future;
    if (legacy) throw TalariaApiException('missing', statusCode: 404);
    if(change != null) {
      expect(path, 'models/session');
      this.change = change;
      return {'current':change['value']};
    }
    return {
      'session':'sid', 'version':'v1',
      'actions':{
        'model':{'choices':['demo:a','demo:b'],'current':this.change?['value'] ?? 'demo:a','writable':true},
        'default':{'choices':[],'reason':'未绑定'},
        'reasoning_effort':{'choices':[],'reason':'未提供'},
      }
    };
  }
}
