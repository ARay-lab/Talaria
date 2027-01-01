import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/design_system/design_system.dart';
import 'package:talaria/features/chat/chat_page.dart';
import 'package:talaria/features/chat/composer.dart';
import 'package:talaria/features/home_shell.dart';
import 'package:talaria/features/settings/settings_page.dart';
import 'package:talaria/openui/splitter.dart';
import 'package:talaria/shell/app_drawer.dart';
import 'package:talaria/shell/floating_top_bar.dart';

class _ControlledChatNotifier extends ChatController {
  _ControlledChatNotifier(this._initial);

  final ChatState _initial;

  @override
  ChatState build() => _initial;

  void pushStreamingText(String text) {
    state = state.copyWith(streaming: true, streamingText: text);
  }
}

void main() {
  test('splitMessageOpenUI memoizes parsed results per Message instance', () {
    final msg = Message(
      id: 42,
      segmentId: 1,
      role: 'assistant',
      contentMd: '状态如下：\n```openui\nroot = Card([Metric(label="CPU", value="12%")])\n```',
      createdAt: '2027-01-01T10:00:00Z',
    );
    final first = splitMessageOpenUI(msg);
    final second = splitMessageOpenUI(msg);
    expect(identical(first, second), isTrue);
  });

  testWidgets(
    'streamingText token updates rebuild LiveStreamingBubble without rebuilding top bar or message list',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final controller = _ControlledChatNotifier(
        ChatState(
          messages: [
            Message(
              id: 1,
              segmentId: 1,
              role: 'user',
              contentMd: '你好',
              createdAt: '2027-01-01T10:00:00Z',
            ),
          ],
          streaming: true,
          streamingText: '思考中',
          turns: const [1],
        ),
      );
      var headerBuilds = 0;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            cacheEnabledProvider.overrideWithValue(false),
            chatControllerProvider.overrideWith(() => controller),
          ],
          child: MaterialApp(
            theme: TalariaTheme.light(),
            home: Scaffold(
              body: Column(
                children: [
                  Consumer(
                    builder: (context, ref, _) {
                      final header = ref.watch(
                        chatControllerProvider.select(
                          (s) => (
                            streaming: s.streaming,
                            activity: s.activity,
                            command: s.command,
                          ),
                        ),
                      );
                      headerBuilds++;
                      return ShellFloatingTopBar(
                        index: 0,
                        config: const AppConfig(),
                        streaming: header.streaming,
                        activity: header.activity,
                        command: header.command,
                        profile: null,
                        unreadCount: 0,
                        archivedGoalCount: 0,
                        hasCompact: false,
                        showDrawerButton: true,
                        onOpenDrawer: () {},
                        onBackToChat: () {},
                        onTapAssistant: () {},
                        onChatMenu: (_) {},
                        onRefreshFeed: () {},
                        onOpenArchivedGoals: () {},
                        onChatNewGoal: () {},
                      );
                    },
                  ),
                  const Expanded(child: ChatPage()),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(headerBuilds, 1);

      controller.pushStreamingText('第 1 段');
      await tester.pump();
      controller.pushStreamingText('第 1 段，第 2 段');
      await tester.pump();
      controller.pushStreamingText('第 1 段，第 2 段，第 3 段');
      await tester.pump();

      expect(headerBuilds, 1);
      expect(find.textContaining('第 3 段'), findsOneWidget);
    },
  );

  testWidgets(
    'SettingsPage and TalariaMenuCard adapt cleanly under extra-large font on narrow phone in light and dark themes',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'talaria.server_url': 'https://talaria.example.com:8443',
        'talaria.token': 'tok',
      });
      final prefs = await SharedPreferences.getInstance();
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      for (final theme in [TalariaTheme.light(), TalariaTheme.dark()]) {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
            child: MaterialApp(
              theme: theme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(1.35),
                ),
                child: child!,
              ),
              home: const SettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('连接'), findsOneWidget);
        // Entry rows intentionally hide current-value summaries.
        expect(find.text('talaria.example.com:8443'), findsNothing);
        expect(tester.takeException(), isNull);

        // TalariaMenuCard wraps long values below title when value is provided.
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(1.35),
              ),
              child: child!,
            ),
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: TalariaMenuCard(
                  items: [
                    TalariaMenuEntry(
                      icon: Icons.hub_outlined,
                      iconColor: theme.colorScheme.primary,
                      iconBackground: theme.colorScheme.primaryContainer,
                      title: '连接',
                      value: 'talaria.example.com:8443',
                      onTap: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final titleRect = tester.getRect(find.text('连接'));
        final valueRect = tester.getRect(find.text('talaria.example.com:8443'));
        expect(valueRect.top, greaterThanOrEqualTo(titleRect.bottom - 1));
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'HomeShell renders persistent navigation rail on wide screens while keeping hero avatar intact',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            cacheEnabledProvider.overrideWithValue(false),
          ],
          child: MaterialApp(
            theme: TalariaTheme.light(),
            home: const HomeShell(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(AppNavigationContent), findsOneWidget);
      expect(find.byTooltip('打开导航'), findsNothing);
      expect(find.byKey(const ValueKey('hero-name-pill')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Composer gives security approval dock exclusive space over quote overlays',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'talaria.server_url': 'https://talaria.example.com',
        'talaria.token': 'tok',
      });
      final prefs = await SharedPreferences.getInstance();
      final controller = _ControlledChatNotifier(
        ChatState(
          pendingApproval: ToolApprovalRequest(
            turnId: 7,
            requestId: 'req-1',
            approvalId: 'apr-1',
            toolName: 'terminal',
            command: 'rm -rf /tmp/demo',
            description: '危险删除操作',
            why: '测试高危审批',
            status: 'pending',
          ),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            cacheEnabledProvider.overrideWithValue(false),
            chatControllerProvider.overrideWith(() => controller),
          ],
          child: MaterialApp(
            theme: TalariaTheme.light(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: Consumer(
                  builder: (context, ref, _) {
                    return const Composer();
                  },
                ),
              ),
            ),
          ),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(Composer)),
      );
      container.read(pendingQuoteProvider.notifier).set(
            const PendingQuote(title: '被隐藏的引用', content: '测试引用正文'),
          );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('composer-action-dock')), findsOneWidget);
      expect(find.textContaining('高危工具审批'), findsOneWidget);
      expect(find.text('被隐藏的引用'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
