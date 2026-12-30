import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/features/chat/chat_page.dart';
import 'package:talaria/features/chat/composer_action_dock.dart';
import 'package:talaria/features/chat/interaction_receipt.dart';
import 'package:talaria/features/chat/message_bubble.dart';
import 'package:talaria/openui/parser.dart';
import 'package:talaria/openui/renderer.dart';
import 'package:talaria/openui/splitter.dart';

class _TestConfigNotifier extends ConfigNotifier {
  _TestConfigNotifier(this._initial);
  final AppConfig _initial;

  @override
  AppConfig build() => _initial;
}

class _FixedChatController extends ChatController {
  _FixedChatController(this._initialState);
  final ChatState _initialState;

  @override
  ChatState build() => _initialState;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> refresh() async {}
}

Widget _wrapApp(Widget child, {List<Override> overrides = const [], ThemeMode mode = ThemeMode.light}) {
  return ProviderScope(
    overrides: [
      cacheEnabledProvider.overrideWithValue(false),
      databaseProvider.overrideWithValue(null),
      ...overrides,
    ],
    child: MaterialApp(
      theme: TalariaTheme.light(),
      darkTheme: TalariaTheme.dark(),
      themeMode: mode,
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  group('OpenUI splitter', () {
    test('partial tags stay hidden, bare calls render, outer examples stay intact', () {
      for (final prefix in ['`', '``', '~~', '```open', '~~~openui-l']) {
        expect(splitStreamingContent('前文\n$prefix').single.markdown, '前文');
      }
      expect(splitStreamingContent('~~~openui\nMetric("CPU", "1")\n~~~').single.isOpenUI, isTrue);
      const example = '````md\n```openui\nroot = Card([])\n```\n````';
      expect(splitStreamingContent(example).single.markdown, example);
    });

    test('legacy fields, inline comments and missing roots degrade safely', () {
      final legacy = Message.fromJson({
        'id': 4, 'segment_id': 1, 'role': 'assistant', 'content_md': '原文',
        'openui_dsl': 'root = Card ([title, actions]) // main\n'
            'title = Title("提示") # header\nactions = ActionButtons ([Action("go", "操作")])',
      });
      expect(splitMessageOpenUI(legacy).interactive?.actions.single.id, 'go');
      expect(resolvePendingOpenUIDockItem(ChatState(messages: [legacy], turns: const [2])), isNull);
      const broken = Message(
        id: 5, segmentId: 1, role: 'assistant', contentMd: '备用文本',
        contentBlocks: [MessageContentBlock(type: 'openui', dsl: 'root = missing')],
      );
      expect(splitMessageOpenUI(broken).segments.single.markdown, '备用文本');
    });

    testWidgets('commentary never exposes an unfinished OpenUI block', (tester) async {
      await tester.pumpWidget(_wrapApp(const StreamingBubble(
        text: '正文', commentary: '正在查询\n```openui\nroot = Card([', tools: [],
      )));
      expect(find.text('正在查询'), findsOneWidget);
      expect(find.textContaining('root ='), findsNothing);
    });

    test('empty blocks fall back to legacy message and interactive groups need options', () {
      const msg = Message(
        id: 28, role: 'assistant', segmentId: 1, contentMd: '历史消息',
        contentBlocks: [MessageContentBlock(type: 'markdown')],
        openuiDsl: 'root = Card([Metric("A", "B"), ChoiceList("x", []), QuickForm([])])',
      );
      final result = splitMessageOpenUI(msg);
      expect(result.segments.first.markdown, '历史消息');
      expect(result.segments.last.isOpenUI, isTrue);
      expect(result.interactive, isNull);
    });

    test('separates display metrics from ChoiceList and ActionButtons', () {
      const dsl = '''
root = Card([
  Title("HomeLab 状态"),
  Metric("CPU", "38%", "正常"),
  Metric("内存", "61%", "8.2 GB"),
  Text("操作选项："),
  ChoiceList("svc", [Choice("jf", "Jellyfin"), Choice("ng", "Nginx")], multi: false),
  ActionButtons([Action("go", "立即执行", style: "primary")])
])
''';
      final result = splitOpenUIDocument(parseOpenUI(dsl), hasSurroundingText: true);
      expect(result.hasDisplay, isTrue);
      expect(result.hasInteractive, isTrue);
      expect(result.interactive!.cardTitle, 'HomeLab 状态');
      expect(result.interactive!.choiceGroups.length, 1);
      expect(result.interactive!.choiceGroups.first.title, '操作选项');
      expect(result.interactive!.choiceGroups.first.options.map((o) => o.label).toList(), [
        'Jellyfin',
        'Nginx',
      ]);
      expect(result.interactive!.actions.single.id, 'go');

      // Orphaned section heading "操作选项：" should have moved into ChoiceList title,
      // leaving only Title + 2 Metrics in the display AST.
      final displayRoot = result.displayDocument!.root!;
      final displayChildren = (displayRoot.positional.first as OpenUIList).items;
      expect(
        displayChildren.map((e) => (e as OpenUICall).name).toList(),
        ['Title', 'Metric', 'Metric'],
      );
    });

    test('suppresses title-only stub when surrounding markdown text exists', () {
      const dsl =
          'root = Card([Title("确认操作"), ChoiceList("c", [Choice("a", "方案 A")])])';
      final withContext = splitOpenUIDocument(parseOpenUI(dsl), hasSurroundingText: true);
      expect(withContext.hasDisplay, isFalse);
      expect(withContext.hasInteractive, isTrue);
      expect(withContext.interactive!.cardTitle, '确认操作');

      final pureCard = splitOpenUIDocument(parseOpenUI(dsl), hasSurroundingText: false);
      expect(pureCard.hasDisplay, isTrue);
      expect(pureCard.hasInteractive, isTrue);
    });

    test('splitStreamingContent hides raw openui source while streaming', () {
      const partial = '检查完成：\n\n```openui\nroot = Card([Metric("CPU", "38%"';
      final segments = splitStreamingContent(partial);
      expect(segments.length, 2);
      expect(segments[0].isMarkdown, isTrue);
      expect(segments[0].markdown, '检查完成：');
      expect(segments[1].isOpenUI, isTrue);
    });
  });

  group('Display layering rules (max 2 layers)', () {
    testWidgets('Stack root with nested cards and rows keeps one standalone shell', (tester) async {
      const msg = Message(
        id: 47, role: 'assistant', segmentId: 1, contentMd: '',
        openuiDsl: 'root = Stack([Card([Title("状态")]), Row([Card([Metric("CPU","50%")])])])',
      );
      await tester.pumpWidget(_wrapApp(
        const SingleChildScrollView(child: MessageBubble(message: msg)),
        mode: ThemeMode.dark,
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('CPU'), findsOneWidget);
      final shells = tester.widgetList<AnimatedContainer>(find.byType(AnimatedContainer)).where((c) {
        final decoration = c.decoration;
        return decoration is BoxDecoration && decoration.color == TalariaPalette.dark.elevated;
      });
      expect(shells, hasLength(1));
    });

    testWidgets(
      'Rule 1: context text + display OpenUI fuses into single grey bubble with 2-col white metrics and interleaved order',
      (tester) async {
        final msg = Message(
          id: 10,
          segmentId: 1,
          role: 'assistant',
          contentMd: '服务器状态已检查：\n\n整体运行平稳。',
          openuiDsl:
              'root = Card([Metric("CPU", "38%", "正常"), Metric("内存", "61%", "8.2 GB")])',
          contentBlocks: const [
            MessageContentBlock(type: 'markdown', content: '服务器状态已检查：'),
            MessageContentBlock(
              type: 'openui',
              dsl: 'root = Card([Metric("CPU", "38%", "正常"), Metric("内存", "61%", "8.2 GB")])',
            ),
            MessageContentBlock(type: 'markdown', content: '整体运行平稳。'),
          ],
          sourceType: 'agent',
        );

        await tester.pumpWidget(
          _wrapApp(
            SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: MessageBubble(message: msg),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('服务器状态已检查：'), findsOneWidget);
        expect(find.text('CPU'), findsOneWidget);
        expect(find.text('38%'), findsOneWidget);
        expect(find.text('内存'), findsOneWidget);
        expect(find.text('61%'), findsOneWidget);
        expect(find.text('整体运行平稳。'), findsOneWidget);

        // Interleaved vertical order inside one single grey bubble.
        final topText = tester.getRect(find.text('服务器状态已检查：'));
        final cpuRect = tester.getRect(find.text('CPU'));
        final memRect = tester.getRect(find.text('内存'));
        final bottomText = tester.getRect(find.text('整体运行平稳。'));

        expect(topText.bottom, lessThan(cpuRect.top));
        expect(cpuRect.bottom, lessThan(bottomText.top));
        // Adjacent Metric widgets sit side-by-side in 2 columns.
        expect((cpuRect.top - memRect.top).abs(), lessThan(2.0));
        expect(memRect.left, greaterThan(cpuRect.right));

        // Exactly one grey AI bubble shell, and white atomic Metric tiles inside (no intermediate Card shell).
        final containers = tester.widgetList<Container>(find.byType(Container)).toList();
        final animated = tester.widgetList<AnimatedContainer>(find.byType(AnimatedContainer)).toList();
        final greyBubbles = animated.where((c) {
          final dec = c.decoration;
          return dec is BoxDecoration && dec.color == TalariaPalette.light.aiBubble;
        }).toList();
        expect(greyBubbles.length, 1);

        final whiteTiles = containers.where((c) {
          final dec = c.decoration;
          return dec is BoxDecoration && dec.color == TalariaPalette.light.elevated;
        }).toList();
        // Exactly the 2 white Metric tiles; top-level Card shell was stripped.
        expect(whiteTiles.length, 2);
      },
    );

    testWidgets(
      'Rule 2: pure OpenUI card without prose text skips grey bubble and renders first-level white card',
      (tester) async {
        const msg = Message(
          id: 11,
          segmentId: 1,
          role: 'assistant',
          contentMd: '',
          openuiDsl:
              'root = Card([Title("今日概览"), Metric("步数", "8,420"), Metric("心率", "68")])',
          sourceType: 'agent',
        );

        await tester.pumpWidget(
          _wrapApp(
            const SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: MessageBubble(message: msg),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('今日概览'), findsOneWidget);
        expect(find.text('步数'), findsOneWidget);
        expect(find.text('心率'), findsOneWidget);

        // No grey AI bubble wrapper.
        final animated = tester.widgetList<AnimatedContainer>(find.byType(AnimatedContainer)).toList();
        final greyBubbles = animated.where((c) {
          final dec = c.decoration;
          return dec is BoxDecoration && dec.color == TalariaPalette.light.aiBubble;
        }).toList();
        expect(greyBubbles, isEmpty);

        // One first-level white card shell with surfaceSoft atomic Metric tiles inside.
        final whiteCards = animated.where((c) {
          final dec = c.decoration;
          return dec is BoxDecoration && dec.color == TalariaPalette.light.elevated;
        }).toList();
        expect(whiteCards.length, 1);

        final softMetrics = tester.widgetList<Container>(find.byType(Container)).where((c) {
          final dec = c.decoration;
          return dec is BoxDecoration && dec.color == TalariaPalette.light.surfaceSoft;
        }).toList();
        expect(softMetrics.length, 2);
      },
    );
  });

  group('Rule 3: Composer Action Dock (Plan A)', () {
    testWidgets(
      'strips ChoiceList & ActionButtons into Composer Action Dock, submits to receipt, and leaves zero dead buttons in timeline',
      (tester) async {
        final posted = <Map<String, dynamic>>[];
        final mockClient = MockClient((req) async {
          if (req.url.path == '/api/v1/interactions' && req.method == 'POST') {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            posted.add(body);
            return http.Response(
              jsonEncode({
                'id': 1,
                'turn_id': 21,
                'card_id': body['card_id'],
                'status': 'completed',
                'message': {
                  'id': 21,
                  'segment_id': 1,
                  'role': 'user',
                  'source_type': 'interaction',
                  'content_md': '立即重启',
                  'interaction': {
                    'card_id': body['card_id'],
                    'action_id': body['action_id'],
                    'action_label': '确认执行',
                    'card_title': '重启确认',
                    'choices': [
                      {
                        'id': 'when',
                        'multi': false,
                        'values': ['now'],
                        'labels': ['立即重启'],
                      }
                    ],
                  },
                },
                'result': {
                  'id': 22,
                  'segment_id': 1,
                  'role': 'assistant',
                  'source_type': 'agent',
                  'content_md': '已为你重启 Jellyfin。',
                },
              }),
              201,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{"commands": []}', 200);
        });

        const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
        final api = TalariaApi(cfg, client: mockClient)..turns = true;
        final initialMsg = Message(
          id: 20,
          segmentId: 1,
          role: 'assistant',
          contentMd: '当前负载较高，需要重启吗？',
          openuiDsl:
              'root = Card([Title("重启确认"), Metric("CPU", "89%"), ChoiceList("when", [Choice("now", "立即重启"), Choice("later", "稍后提醒")], multi: false), ActionButtons([Action("confirm", "确认执行", style: "primary")])])',
          sourceType: 'agent',
        );

        await tester.pumpWidget(
          _wrapApp(
            const ChatPage(),
            overrides: [
              configProvider.overrideWith(() => _TestConfigNotifier(cfg)),
              apiProvider.overrideWithValue(api),
              chatControllerProvider.overrideWith(
                () => _FixedChatController(
                  ChatState(
                    messages: [initialMsg],
                    supportsTurns: true,
                    online: true,
                  ),
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        // Display Metric stays in MessageBubble; ChoiceList/ActionButtons do NOT appear in MessageBubble.
        expect(
          find.descendant(of: find.byType(MessageBubble), matching: find.text('CPU')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: find.byType(MessageBubble), matching: find.byType(OpenUIChoiceRow)),
          findsNothing,
        );
        expect(
          find.descendant(of: find.byType(MessageBubble), matching: find.text('确认执行')),
          findsNothing,
        );

        // Composer Action Dock hosts the ChoiceList and ActionButtons right above the input pill.
        final dockFinder = find.byKey(const Key('composer-action-dock'));
        expect(dockFinder, findsOneWidget);
        expect(
          find.descendant(of: dockFinder, matching: find.text('立即重启')),
          findsOneWidget,
        );

        await tester.tap(find.descendant(of: dockFinder, matching: find.text('立即重启')));
        await tester.pumpAndSettle();
        await tester.tap(find.descendant(of: dockFinder, matching: find.text('确认执行')));
        await tester.pumpAndSettle();

        expect(posted.length, 1);
        expect(posted.single['card_id'], 'message-20');
        expect(posted.single['action_id'], 'confirm');
        expect((posted.single['payload'] as Map)['choices'], {'when': ['now']});

        // Dock collapsed smoothly, receipt bubble rendered, and zero dead buttons remain in timeline.
        expect(find.byKey(const Key('composer-action-dock')), findsNothing);
        expect(find.byType(InteractionReceiptCard), findsOneWidget);
        expect(find.byType(OpenUIChoiceRow), findsNothing);
        expect(find.text('已为你重启 Jellyfin。'), findsOneWidget);
      },
    );

    testWidgets(
      'only latest unhandled interactive item docks; tapping 跳过 collapses it without resurrecting older items',
      (tester) async {
        const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
        const olderMsg = Message(
          id: 30,
          segmentId: 1,
          role: 'assistant',
          contentMd: '第一个问题',
          openuiDsl: 'root = Card([Title("旧选择"), ChoiceList("old", [Choice("a", "旧选项 A")])])',
          sourceType: 'agent',
        );
        const newerMsg = Message(
          id: 31,
          segmentId: 1,
          role: 'assistant',
          contentMd: '第二个问题',
          openuiDsl: 'root = Card([Title("新选择"), ChoiceList("new", [Choice("b", "新选项 B")])])',
          sourceType: 'agent',
        );

        await tester.pumpWidget(
          _wrapApp(
            const ChatPage(),
            overrides: [
              configProvider.overrideWith(() => _TestConfigNotifier(cfg)),
              apiProvider.overrideWithValue(null),
              chatControllerProvider.overrideWith(
                () => _FixedChatController(
                  const ChatState(
                    messages: [olderMsg, newerMsg],
                    supportsTurns: true,
                    online: true,
                  ),
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        final dockFinder = find.byKey(const Key('composer-action-dock'));
        expect(dockFinder, findsOneWidget);
        expect(find.descendant(of: dockFinder, matching: find.text('新选项 B')), findsOneWidget);
        expect(find.descendant(of: dockFinder, matching: find.text('旧选项 A')), findsNothing);

        await tester.tap(find.byKey(const Key('dock-dismiss-button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('composer-action-dock')), findsNothing);
      },
    );

    testWidgets('sending a typed reply collapses the pending interactive dock', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/v1/turns' && req.method == 'POST') {
          return http.Response(
            jsonEncode({
              'turn_id': 41,
              'status': 'completed',
              'message': {
                'id': 41,
                'segment_id': 1,
                'role': 'user',
                'content_md': '不用了，我直接换个方案',
              },
              'result': {
                'id': 42,
                'segment_id': 1,
                'role': 'assistant',
                'content_md': '好的，按新方案来。',
              },
            }),
            202,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('{"commands": []}', 200);
      });
      const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
      final api = TalariaApi(cfg, client: mockClient)..turns = true;
      const askMsg = Message(
        id: 40,
        segmentId: 1,
        role: 'assistant',
        contentMd: '请填写备注',
        openuiDsl:
            'root = Card([Title("快速填写"), QuickForm([Field("note", "备注")], submit_label: "保存")])',
        sourceType: 'agent',
      );

      await tester.pumpWidget(
        _wrapApp(
          const ChatPage(),
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            configProvider.overrideWith(() => _TestConfigNotifier(cfg)),
            apiProvider.overrideWithValue(api),
            chatControllerProvider.overrideWith(
              () => _FixedChatController(
                const ChatState(
                  messages: [askMsg],
                  supportsTurns: true,
                  online: true,
                ),
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('composer-action-dock')), findsOneWidget);
      expect(find.byKey(const Key('openui-field-note')), findsOneWidget);

      // Type directly in the composer input (the TextField outside the dock) and send.
      final composerField = find.byWidgetPredicate(
        (w) => w is TextField && w.key != const Key('openui-field-note'),
      );
      await tester.enterText(composerField.last, '不用了，我直接换个方案');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('composer-action-dock')), findsNothing);
    });

    testWidgets('QuickForm inside Composer Action Dock collects fields and submits', (tester) async {
      final posted = <Map<String, dynamic>>[];
      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/v1/interactions' && req.method == 'POST') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          posted.add(body);
          return http.Response(
            jsonEncode({
              'id': 2,
              'turn_id': 51,
              'card_id': body['card_id'],
              'status': 'completed',
              'message': {
                'id': 51,
                'segment_id': 1,
                'role': 'user',
                'source_type': 'interaction',
                'content_md': '服务名：jellyfin',
                'interaction': {
                  'card_id': body['card_id'],
                  'action_id': 'submit',
                  'action_label': '保存',
                  'card_title': '重启参数',
                  'fields': [
                    {'name': 'svc', 'label': '服务名', 'value': 'jellyfin'},
                  ],
                },
              },
              'result': {
                'id': 52,
                'segment_id': 1,
                'role': 'assistant',
                'source_type': 'agent',
                'content_md': '已保存。',
              },
            }),
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('{"commands": []}', 200);
      });

      const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
      final api = TalariaApi(cfg, client: mockClient)..turns = true;
      const askMsg = Message(
        id: 50,
        segmentId: 1,
        role: 'assistant',
        contentMd: '请填写需要重启的服务名：',
        openuiDsl:
            'root = Card([Title("重启参数"), QuickForm([Field("svc", "服务名", placeholder: "jellyfin")], submit_label: "保存")])',
        sourceType: 'agent',
      );

      await tester.pumpWidget(
        _wrapApp(
          const ChatPage(),
          overrides: [
            configProvider.overrideWith(() => _TestConfigNotifier(cfg)),
            apiProvider.overrideWithValue(api),
            chatControllerProvider.overrideWith(
              () => _FixedChatController(
                const ChatState(
                  messages: [askMsg],
                  supportsTurns: true,
                  online: true,
                ),
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('openui-field-svc')), 'jellyfin');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(posted.length, 1);
      expect(posted.single['action_id'], 'submit');
      expect((posted.single['payload'] as Map)['values'], {'svc': 'jellyfin'});
      expect(find.byKey(const Key('composer-action-dock')), findsNothing);
      expect(find.byType(InteractionReceiptCard), findsOneWidget);
    });
  });
}
