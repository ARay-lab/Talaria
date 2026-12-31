import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/features/chat/chat_page.dart';

class _TestConfigNotifier extends ConfigNotifier {
  _TestConfigNotifier(this._initial);
  final AppConfig _initial;

  @override
  AppConfig build() => _initial;
}

class _SeededChatController extends ChatController {
  _SeededChatController(this._initialState);
  final ChatState _initialState;

  @override
  ChatState build() {
    super.build();
    return _initialState;
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<void> refresh() async {}
}

Widget _wrapApp(
  Widget child, {
  List<Override> overrides = const [],
  ThemeMode mode = ThemeMode.light,
}) {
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

Map<String, dynamic> _approvalJson({
  String id = 'req_1',
  int turnId = 42,
  String toolName = 'execute_code',
  String approvalKind = '',
  String command = 'import os\nprint(os.listdir("/tmp"))',
  String description = 'Arbitrary Python code execution',
  String why = 'execute_code requires explicit approval before running',
  bool allowSession = true,
  List<String>? allowedDecisions,
  String status = 'pending',
  String? decision,
  String? reason,
  String? expiresAt,
}) {
  return {
    'approval_id': id,
    'request_id': id,
    'turn_id': turnId,
    'run_id': 'run_$turnId',
    'tool_name': toolName,
    if (approvalKind.isNotEmpty) 'approval_kind': approvalKind,
    'command': command,
    'description': description,
    'why': why,
    'pattern_key': toolName,
    'allow_session': allowSession,
    'allowed_decisions':
        allowedDecisions ?? ['deny', 'allow_once', if (allowSession) 'allow_session'],
    'status': status,
    'decision': decision,
    'reason': reason,
    'timeout_seconds': 180,
    'expires_at': expiresAt ??
        DateTime.now().toUtc().add(const Duration(minutes: 2)).toIso8601String(),
    'created_at': DateTime.now().toUtc().toIso8601String(),
  };
}

void main() {
  group('ToolApprovalRequest model', () {
    test('parses choices, allow_session, and expiry state accurately', () {
      final past =
          DateTime.now().toUtc().subtract(const Duration(seconds: 5)).toIso8601String();
      final onceOnly = ToolApprovalRequest.fromJson(
        _approvalJson(
          id: 'req_once',
          allowSession: false,
          allowedDecisions: ['deny', 'allow_once'],
          expiresAt: past,
        ),
      );
      expect(onceOnly.approvalId, 'req_once');
      expect(onceOnly.canDeny, isTrue);
      expect(onceOnly.canAllowOnce, isTrue);
      expect(onceOnly.canAllowSession, isFalse);
      expect(onceOnly.isExpired, isTrue);
      expect(onceOnly.remainingDuration(), Duration.zero);

      final resolved = onceOnly.copyWith(status: 'resolved', decision: 'allow_once');
      expect(resolved.decisionLabel, '已允许本次');
      expect(onceOnly.copyWith(status: 'resolved', decision: 'allow_session').decisionLabel,
          '本会话已允许');
      expect(onceOnly.copyWith(status: 'resolved', decision: 'deny').decisionLabel, '已拒绝');
    });
  });

  group('Tool approval Composer Action Dock', () {
    testWidgets(
      'renders security dock with tool name, scrollable command preview, risk note, and dynamic buttons',
      (tester) async {
        const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
        final longScript = List.generate(30, (i) => 'echo "line $i -- checking /var/log"').join('\n');
        final approval = ToolApprovalRequest.fromJson(
          _approvalJson(
            toolName: 'execute_code',
            command: longScript,
            description: '执行 Python 代码',
            why: '该工具可在宿主机执行任意代码',
            allowSession: true,
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            const ChatPage(),
            overrides: [
              configProvider.overrideWith(() => _TestConfigNotifier(cfg)),
              commandsProvider.overrideWith((_) async => const []),
              chatControllerProvider.overrideWith(
                () => _SeededChatController(
                  ChatState(
                    turns: const [42],
                    streaming: true,
                    supportsTurns: true,
                    pendingApproval: approval,
                  ),
                ),
              ),
            ],
          ),
        );
        await tester.pump();

        expect(find.byKey(const Key('composer-action-dock')), findsOneWidget);
        expect(find.byIcon(Icons.shield_outlined), findsOneWidget);
        expect(find.text('高危工具审批 · execute_code'), findsOneWidget);
        expect(find.text('执行 Python 代码'), findsOneWidget);
        expect(find.text('该工具可在宿主机执行任意代码'), findsOneWidget);
        expect(find.byKey(const Key('approval-command-preview')), findsOneWidget);
        expect(find.byKey(const Key('approval-deny-button')), findsOneWidget);
        expect(find.byKey(const Key('approval-allow-once-button')), findsOneWidget);
        expect(find.byKey(const Key('approval-allow-session-button')), findsOneWidget);
        // Active pending approval cannot be dismissed with "跳过"/"关闭".
        expect(find.byKey(const Key('dock-dismiss-button')), findsNothing);
      },
    );

    testWidgets(
      'keeps approval action buttons fully visible and unclipped on phone viewport with long edit preview',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
        final longScript = List.generate(
          40,
          (i) => 'print("line $i: scanning /home/ruixuan/.hermes/cache/scratch/mail_hits.json")',
        ).join('\n');
        final approval = ToolApprovalRequest.fromJson(
          _approvalJson(
            id: 'req_edit_long',
            toolName: 'write_file',
            approvalKind: 'edit',
            command: longScript,
            description: '新建文件：/home/ruixuan/.hermes/cache/scratch/scan_all2.py',
            why: '新建文件：/home/ruixuan/.hermes/cache/scratch/scan_all2.py',
            allowSession: false,
            allowedDecisions: const ['deny', 'allow_once'],
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            const ChatPage(),
            overrides: [
              configProvider.overrideWith(() => _TestConfigNotifier(cfg)),
              commandsProvider.overrideWith((_) async => const []),
              chatControllerProvider.overrideWith(
                () => _SeededChatController(
                  ChatState(
                    turns: const [42],
                    streaming: true,
                    supportsTurns: true,
                    pendingApproval: approval,
                  ),
                ),
              ),
            ],
          ),
        );
        await tester.pump();

        expect(find.text('高危工具审批 · write_file'), findsOneWidget);
        expect(find.text('文件编辑'), findsOneWidget);
        expect(find.text('编辑预览'), findsOneWidget);
        // Tool name should not be duplicated as a separate body chip.
        expect(find.text('write_file'), findsNothing);

        final dockRect = tester.getRect(find.byKey(const Key('composer-action-dock')));
        final denyRect = tester.getRect(find.byKey(const Key('approval-deny-button')));
        final allowRect = tester.getRect(find.byKey(const Key('approval-allow-once-button')));
        expect(denyRect.top, greaterThanOrEqualTo(dockRect.top));
        expect(denyRect.bottom, lessThanOrEqualTo(dockRect.bottom));
        expect(allowRect.top, greaterThanOrEqualTo(dockRect.top));
        expect(allowRect.bottom, lessThanOrEqualTo(dockRect.bottom));

        // Preview box should not introduce a nested SingleChildScrollView.
        expect(
          find.descendant(
            of: find.byKey(const Key('approval-command-preview')),
            matching: find.byType(SingleChildScrollView),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'hides allow_session button when server restricts choices to once and deny',
      (tester) async {
        const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
        final approval = ToolApprovalRequest.fromJson(
          _approvalJson(
            toolName: 'terminal',
            command: 'rm -rf /tmp/demo',
            allowSession: false,
            allowedDecisions: const ['deny', 'allow_once'],
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            const ChatPage(),
            overrides: [
              configProvider.overrideWith(() => _TestConfigNotifier(cfg)),
              commandsProvider.overrideWith((_) async => const []),
              chatControllerProvider.overrideWith(
                () => _SeededChatController(
                  ChatState(
                    turns: const [42],
                    streaming: true,
                    supportsTurns: true,
                    pendingApproval: approval,
                  ),
                ),
              ),
            ],
          ),
        );
        await tester.pump();

        expect(find.byKey(const Key('approval-deny-button')), findsOneWidget);
        expect(find.byKey(const Key('approval-allow-once-button')), findsOneWidget);
        expect(find.byKey(const Key('approval-allow-session-button')), findsNothing);
      },
    );

    testWidgets(
      'locks buttons while submitting, prevents duplicate posts, shows locked result, and collapses',
      (tester) async {
        final posted = <Map<String, dynamic>>[];
        final completer = Completer<http.Response>();

        final mockClient = MockClient((req) async {
          if (req.url.path == '/api/v1/turns/42/approval' && req.method == 'POST') {
            posted.add(jsonDecode(req.body) as Map<String, dynamic>);
            return completer.future;
          }
          return http.Response('{"commands": []}', 200);
        });

        const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
        final api = TalariaApi(cfg, client: mockClient)..turns = true;
        final approval = ToolApprovalRequest.fromJson(
          _approvalJson(id: 'req_lock', turnId: 42, allowSession: true),
        );

        await tester.pumpWidget(
          _wrapApp(
            const ChatPage(),
            overrides: [
              configProvider.overrideWith(() => _TestConfigNotifier(cfg)),
              apiProvider.overrideWithValue(api),
              commandsProvider.overrideWith((_) async => const []),
              chatControllerProvider.overrideWith(
                () => _SeededChatController(
                  ChatState(
                    turns: const [42],
                    streaming: true,
                    supportsTurns: true,
                    pendingApproval: approval,
                  ),
                ),
              ),
            ],
          ),
        );
        await tester.pump();

        await tester.tap(find.byKey(const Key('approval-allow-once-button')));
        await tester.pump();

        expect(posted.length, 1);
        expect(posted.single, {'decision': 'allow_once', 'approval_id': 'req_lock'});

        // A replay through the second transport cannot unlock the same request.
        ProviderScope.containerOf(tester.element(find.byType(ChatPage)))
            .read(chatControllerProvider.notifier)
            .applyRealtimeEvent({
          'type': 'turn.approval_required',
          'payload': {'turn_id': 42, 'approval': approval.toJson()},
        });
        await tester.pump();

        // All buttons must be locked while submission is in flight.
        final denyBtn = tester.widget<OutlinedButton>(
          find.byKey(const Key('approval-deny-button')),
        );
        final onceBtn = tester.widget<FilledButton>(
          find.byKey(const Key('approval-allow-once-button')),
        );
        final sessionBtn = tester.widget<FilledButton>(
          find.byKey(const Key('approval-allow-session-button')),
        );
        expect(denyBtn.onPressed, isNull);
        expect(onceBtn.onPressed, isNull);
        expect(sessionBtn.onPressed, isNull);

        // Second tap while in-flight must not trigger a duplicate HTTP request.
        await tester.tap(find.byKey(const Key('approval-deny-button')));
        await tester.pump();
        expect(posted.length, 1);

        // Complete server response -> shows locked resolved state, then collapses.
        completer.complete(
          http.Response(
            jsonEncode({
              'turn_id': 42,
              'approval': _approvalJson(
                id: 'req_lock',
                turnId: 42,
                status: 'resolved',
                decision: 'allow_once',
              ),
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(const Key('approval-locked-banner')), findsOneWidget);
        expect(find.text('已允许本次'), findsWidgets);

        // After collapse timer elapses, dock closes cleanly.
        await tester.pump(const Duration(milliseconds: 950));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const Key('composer-action-dock')), findsNothing);
      },
    );

    testWidgets(
      'high-risk approval dock takes precedence over pending OpenUI interactive dock',
      (tester) async {
        const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
        const openUiMsg = Message(
          id: 20,
          segmentId: 1,
          role: 'assistant',
          contentMd: '请选择部署方式：',
          openuiDsl:
              'root = Card([Title("部署选项"), ChoiceList("mode", [Choice("fast", "快速部署"), Choice("safe", "灰度部署")], multi: false)])',
          sourceType: 'agent',
        );
        final approval = ToolApprovalRequest.fromJson(
          _approvalJson(
            id: 'req_priority',
            turnId: 20,
            toolName: 'terminal',
            command: 'systemctl restart nginx',
          ),
        );

        final container = ProviderContainer(
          overrides: [
            cacheEnabledProvider.overrideWithValue(false),
            databaseProvider.overrideWithValue(null),
            configProvider.overrideWith(() => _TestConfigNotifier(cfg)),
            commandsProvider.overrideWith((_) async => const []),
            chatControllerProvider.overrideWith(
              () => _SeededChatController(
                ChatState(
                  messages: const [openUiMsg],
                  pendingApproval: approval,
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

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

        // Security approval dock must win over OpenUI ChoiceList.
        expect(find.text('高危工具审批 · terminal'), findsOneWidget);
        expect(find.text('快速部署'), findsNothing);

        // Once approval settles and collapses, OpenUI dock resumes visibility.
        container.read(chatControllerProvider.notifier).applyRealtimeEvent({
          'type': 'turn.approval_resolved',
          'payload': {
            'turn_id': 20,
            'approval': _approvalJson(
              id: 'req_priority',
              turnId: 20,
              toolName: 'terminal',
              status: 'resolved',
              decision: 'allow_once',
            ),
          },
        });
        await tester.pump(const Duration(milliseconds: 950));
        await tester.pumpAndSettle();

        expect(find.text('高危工具审批 · terminal'), findsNothing);
        expect(find.text('快速部署'), findsOneWidget);
      },
    );

    testWidgets(
      'auto-greys out and disables actions when approval times out',
      (tester) async {
        var postCalls = 0;
        final mockClient = MockClient((req) async {
          if (req.url.path.endsWith('/approval')) postCalls++;
          return http.Response('{"commands": []}', 200);
        });
        const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
        final api = TalariaApi(cfg, client: mockClient)..turns = true;

        final container = ProviderContainer(
          overrides: [
            cacheEnabledProvider.overrideWithValue(false),
            databaseProvider.overrideWithValue(null),
            configProvider.overrideWith(() => _TestConfigNotifier(cfg)),
            apiProvider.overrideWithValue(api),
            commandsProvider.overrideWith((_) async => const []),
            chatControllerProvider.overrideWith(
              () => _SeededChatController(
                const ChatState(turns: [42], streaming: true, supportsTurns: true),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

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

        // Deliver a live approval that expires in 400 ms.
        final soon = DateTime.now().toUtc().add(const Duration(milliseconds: 400)).toIso8601String();
        container.read(chatControllerProvider.notifier).applyRealtimeEvent({
          'type': 'turn.approval_required',
          'payload': {
            'turn_id': 42,
            'approval': _approvalJson(
              id: 'req_timeout',
              turnId: 42,
              toolName: 'terminal',
              command: 'rm -rf /tmp/old',
              expiresAt: soon,
            ),
          },
        });
        await tester.pump();
        expect(find.text('高危工具审批 · terminal'), findsOneWidget);

        // Wait past expiry; local timer transitions approval to expired greyed-out state.
        await tester.pump(const Duration(milliseconds: 650));
        await tester.pump();

        expect(find.byKey(const Key('approval-expired-banner')), findsOneWidget);
        expect(find.text('该审批请求已超时，请核对执行结果'), findsOneWidget);
        final allowBtn = tester.widget<FilledButton>(
          find.byKey(const Key('approval-allow-once-button')),
        );
        expect(allowBtn.onPressed, isNull);
        final opacity = tester.widget<Opacity>(
          find.descendant(
            of: find.byKey(const Key('composer-action-dock')),
            matching: find.byType(Opacity),
          ),
        );
        expect(opacity.opacity, lessThan(1.0));

        // Scroll through the risk details before tapping the disabled button.
        final expiredButton = find.byKey(const Key('approval-allow-once-button'));
        await tester.ensureVisible(expiredButton);
        await tester.pump();
        await tester.tap(expiredButton);
        await tester.pump();
        expect(postCalls, 0);

        // Expired card exposes "关闭" dismiss button to clear manually.
        expect(find.byKey(const Key('dock-dismiss-button')), findsOneWidget);
        await tester.tap(find.byKey(const Key('dock-dismiss-button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const Key('composer-action-dock')), findsNothing);
      },
    );
  });

  group('Approval recovery across reconnect and background resume', () {
    test('stale resume response cannot clear a newer realtime approval', () async {
      final response = Completer<http.Response>();
      const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
      final api = TalariaApi(cfg, client: MockClient((_) => response.future));
      final container = ProviderContainer(overrides: [
        apiProvider.overrideWithValue(api),
        chatControllerProvider.overrideWith(() => _SeededChatController(
          const ChatState(turns: [42]),
        )),
      ]);
      addTearDown(container.dispose);
      final chat = container.read(chatControllerProvider.notifier);
      final loading = chat.refreshOnResume();
      chat.applyRealtimeEvent({
        'type': 'turn.approval_required',
        'payload': {'turn_id': 42, 'approval': _approvalJson(id: 'new')},
      });
      response.complete(http.Response(
        '{"turn_id":42,"status":"running","pending_approval":null}', 200,
      ));
      await loading;
      expect(container.read(chatControllerProvider).pendingApproval?.approvalId, 'new');
    });

    test('card submission remains single and accepts its receipt under an approval', () async {
      final response = Completer<http.Response>();
      var posts = 0;
      const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
      final api = TalariaApi(cfg, client: MockClient((_) {
        posts++;
        return response.future;
      }))..turns = true;
      final container = ProviderContainer(overrides: [
        apiProvider.overrideWithValue(api),
        chatControllerProvider.overrideWith(() => _SeededChatController(
          const ChatState(turns: [42]),
        )),
      ]);
      addTearDown(container.dispose);
      final chat = container.read(chatControllerProvider.notifier);
      Future<void> submit() => chat.submitDockCard(
        cardId: 'message-20', messageId: 20, actionId: 'go', payload: {},
      );
      final first = submit();
      await submit();
      chat.dismissDockCard('message-20');
      chat.applyRealtimeEvent({
        'type': 'turn.approval_required',
        'payload': {'turn_id': 42, 'approval': _approvalJson()},
      });
      response.complete(http.Response('{"card_id":"message-20"}', 201));
      await first;
      final state = container.read(chatControllerProvider);
      expect(posts, 1);
      expect(state.cards, contains('message-20'));
      expect(state.dismissedDockCards, isEmpty);
      expect(state.pendingApproval?.approvalId, 'req_1');
    });

    test('late decisions and taps stay bound to the displayed request', () async {
      final previous = ToolApprovalRequest.fromJson(_approvalJson(id: 'old'));
      final next = _approvalJson(id: 'new');
      final posted = <String>[];
      const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
      final api = TalariaApi(cfg, client: MockClient((request) async {
        posted.add(request.body);
        return http.Response('{}', 500);
      }));
      final container = ProviderContainer(overrides: [
        apiProvider.overrideWithValue(api),
        chatControllerProvider.overrideWith(() => _SeededChatController(
          ChatState(turns: const [42], pendingApproval: previous),
        )),
      ]);
      addTearDown(container.dispose);
      final chat = container.read(chatControllerProvider.notifier);
      chat.applyRealtimeEvent({
        'type': 'turn.approval_required',
        'payload': {'turn_id': 42, 'approval': next},
      });
      expect(await chat.submitApproval('allow_once', displayed: previous), isFalse);
      expect(posted, isEmpty);
      chat.applyRealtimeEvent({
        'type': 'turn.approval_resolved',
        'payload': {'turn_id': 42, 'approval': _approvalJson(id: 'old', status: 'resolved')},
      });
      expect(container.read(chatControllerProvider).pendingApproval?.approvalId, 'new');
      chat.applyRealtimeEvent({
        'type': 'turn.approval_resolved',
        'payload': {
          'turn_id': 42,
          'approval': _approvalJson(id: 'new', status: 'resolved'),
          'pending_approval': _approvalJson(id: 'remaining'),
        },
      });
      expect(container.read(chatControllerProvider).pendingApproval?.approvalId, 'remaining');
      chat.accept({'turn_id': 42, 'status': 'cancelled'});
      expect(container.read(chatControllerProvider).pendingApproval, isNull);
    });

    testWidgets('expired requests release the dock automatically', (tester) async {
      final container = ProviderContainer(overrides: [
        chatControllerProvider.overrideWith(() => _SeededChatController(
          const ChatState(turns: [42]),
        )),
      ]);
      addTearDown(container.dispose);
      final chat = container.read(chatControllerProvider.notifier);
      chat.applyRealtimeEvent({
        'type': 'turn.approval_required',
        'payload': {'turn_id': 42, 'approval': _approvalJson(expiresAt: '2020-01-01T00:00:00Z')},
      });
      expect(container.read(chatControllerProvider).pendingApproval?.isExpired, isTrue);
      await tester.pump(const Duration(seconds: 1));
      expect(container.read(chatControllerProvider).pendingApproval, isNull);
    });

    test('recovers pending approval from GET /api/v1/messages and GET /api/v1/turns/{id}', () async {
      var turnEndpointCalls = 0;
      var resolvedOnTurn = false;
      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/v1/messages') {
          return http.Response(
            jsonEncode({
              'latest_event_id': 10,
              'turn_protocol': 1,
              'pending': [
                {
                  'turn_id': 77,
                  'status': 'running',
                  'request_id': 'r77',
                  'pending_approval': _approvalJson(
                    id: 'req_cold_77',
                    turnId: 77,
                    toolName: 'execute_code',
                    command: 'print("recovered")',
                  ),
                },
              ],
              'messages': [
                {
                  'id': 77,
                  'segment_id': 1,
                  'role': 'user',
                  'content_md': '帮我执行脚本',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.url.path == '/api/v1/turns/77') {
          turnEndpointCalls++;
          return http.Response(
            jsonEncode({
              'turn_id': 77,
              'status': 'running',
              'pending_approval': resolvedOnTurn
                  ? null
                  : _approvalJson(
                      id: 'req_cold_77',
                      turnId: 77,
                      toolName: 'execute_code',
                      command: 'print("recovered")',
                    ),
              if (resolvedOnTurn)
                'approvals': [
                  _approvalJson(
                    id: 'req_cold_77',
                    turnId: 77,
                    status: 'expired',
                    reason: 'timeout',
                  ),
                ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.url.path == '/api/v1/turns/77/stream') {
          return http.Response('', 503);
        }
        return http.Response('{}', 200);
      });

      const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
      final api = TalariaApi(cfg, client: mockClient);
      final container = ProviderContainer(
        overrides: [
          cacheEnabledProvider.overrideWithValue(false),
          databaseProvider.overrideWithValue(null),
          configProvider.overrideWith(() => _TestConfigNotifier(cfg)),
          apiProvider.overrideWithValue(api),
        ],
      );
      addTearDown(container.dispose);

      // 1. Initial refresh restores pending approval from /api/v1/messages pending list.
      await container.read(chatControllerProvider.notifier).refresh();
      final afterLoad = container.read(chatControllerProvider);
      expect(afterLoad.pendingApproval, isNotNull);
      expect(afterLoad.pendingApproval!.approvalId, 'req_cold_77');
      expect(afterLoad.pendingApproval!.command, 'print("recovered")');

      // 2. Simulate returning from background after approval expired on server.
      resolvedOnTurn = true;
      await container.read(chatControllerProvider.notifier).refreshOnResume();
      expect(turnEndpointCalls, greaterThanOrEqualTo(1));
      final afterResume = container.read(chatControllerProvider);
      expect(afterResume.pendingApproval?.status, 'expired');
    });

    test('recovers pending approval from SSE message.snapshot and turn.approval_resolved frames', () async {
      final sseController = StreamController<List<int>>();
      final mockClient = MockClient.streaming((req, bodyStream) async {
        if (req.url.path == '/api/v1/turns/88/stream') {
          return http.StreamedResponse(
            sseController.stream,
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }
        return http.StreamedResponse(Stream.value(utf8.encode('{}')), 200);
      });

      const cfg = AppConfig(serverUrl: 'http://example.local', token: 'tok');
      final api = TalariaApi(cfg, client: mockClient)..turns = true;
      final container = ProviderContainer(
        overrides: [
          cacheEnabledProvider.overrideWithValue(false),
          databaseProvider.overrideWithValue(null),
          configProvider.overrideWith(() => _TestConfigNotifier(cfg)),
          apiProvider.overrideWithValue(api),
        ],
      );
      addTearDown(() async {
        await sseController.close();
        container.dispose();
      });

      container.read(chatControllerProvider.notifier).accept({
        'turn_id': 88,
        'status': 'running',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final snapshotFrame = jsonEncode({
        'type': 'message.snapshot',
        'seq': 3,
        'text': '正在执行',
        'commentary': '',
        'tools': const [],
        'approval': _approvalJson(
          id: 'req_snap_88',
          turnId: 88,
          toolName: 'execute_code',
          command: 'python3 check.py',
        ),
      });
      sseController.add(utf8.encode('event: message.snapshot\ndata: $snapshotFrame\n\n'));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final withSnap = container.read(chatControllerProvider);
      expect(withSnap.pendingApproval?.approvalId, 'req_snap_88');
      expect(withSnap.pendingApproval?.command, 'python3 check.py');

      final resolvedFrame = jsonEncode({
        'type': 'turn.approval_resolved',
        'seq': 4,
        'approval': _approvalJson(
          id: 'req_snap_88',
          turnId: 88,
          status: 'resolved',
          decision: 'allow_session',
        ),
      });
      sseController.add(utf8.encode('event: turn.approval_resolved\ndata: $resolvedFrame\n\n'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(container.read(chatControllerProvider).pendingApproval?.decision, 'allow_session');
    });
  });
}
