import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/error_format.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/core/ui_primitives.dart';
import 'package:talaria/features/chat/composer.dart';
import 'package:talaria/features/chat/markdown_view.dart';
import 'package:talaria/openui/parser.dart';
import 'package:talaria/openui/renderer.dart';

class _Config extends ConfigNotifier {
  @override
  AppConfig build() => const AppConfig(token: 'test');
}

class _StreamingChat extends ChatController {
  @override
  ChatState build() => const ChatState(streaming: true, supportsTurns: true, turns: [1]);

  (String, bool)? sent;
  @override
  Future<bool> sendMessage({
    required String text,
    Map<String, dynamic>? quoteRef,
    List<String> attachmentIds = const [],
    bool interrupt = false,
    String? requestId,
  }) async {
    sent = (text, interrupt);
    return true;
  }
}

void main() {
  test('connection labels omit healthy details and localize unknown codes', () {
    const health = ServerHealthStatus(hermesStatus: 'acp_error');
    expect(serverConnectionTitle(ServerConnectionStatus.online), '正常');
    expect(serverConnectionAnomalyDetail(ServerConnectionStatus.online, health), isNull);
    expect(serverConnectionTitle(ServerConnectionStatus.offline, configured: false), '未配置');
    expect(
      serverConnectionAnomalyDetail(ServerConnectionStatus.offline, health, configured: false),
      isNull,
    );
    expect(serverConnectionAnomalyDetail(ServerConnectionStatus.degraded, health), 'Hermes 异常');
    expect(
      serverConnectionAnomalyDetail(ServerConnectionStatus.offline, health),
      'Talaria Server 未连接',
    );
  });

  test('specific causes win over transport wrappers and raw details survive', () {
    for (final (cause, expected) in <(Object, String)>[
      ('ClientException: SocketException: Connection refused', '服务器暂时不可达，请稍后重试'),
      ('Failed host lookup', '无法连接到服务器，请检查网络'),
      ('HandshakeException', '安全连接握手失败，请检查证书配置'),
      (TimeoutException('read'), '请求超时，请稍后重试'),
      (TalariaApiException('bad', statusCode: 403), '访问令牌无效，请检查设置'),
      (TalariaApiException('bad', statusCode: 502), '服务器响应异常，请稍后重试'),
      (TalariaApiException('内容为空', statusCode: 422), '内容为空'),
      (Exception('操作失败'), '操作失败'),
    ]) {
      expect(formatUserError(cause, prefix: '测试'), '测试：$expected');
      final state = const FeedState().copyWith(error: cause);
      expect(state.error, expected);
      expect(state.errorDetail, cause.toString());
      expect(state.copyWith(clearError: true).errorDetail, isNull);
    }
  });

  for (final theme in [TalariaTheme.light(), TalariaTheme.dark()]) {
    testWidgets('opaque banner actions and details ${theme.brightness}', (tester) async {
      var retries = 0;
      var closed = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: TalariaFloatingBanner(
              message: '请求失败',
              detail: 'raw detail',
              onRetry: () => retries++,
              onClose: () => closed = true,
            ),
          ),
        ),
      );
      final box = tester.widget<Container>(
        find
            .descendant(of: find.byType(TalariaFloatingBanner), matching: find.byType(Container))
            .first,
      );
      expect((box.decoration! as BoxDecoration).color!.a, 1);
      await tester.tap(find.text('重试'));
      await tester.tap(find.byTooltip('关闭提示'));
      expect(retries, 1);
      expect(closed, isTrue);
      await tester.tap(find.text('请求失败'));
      await tester.pumpAndSettle();
      expect(find.text('raw detail'), findsOneWidget);
      expect(find.text('复制'), findsOneWidget);
    });
  }

  for (final markdown in [false, true]) {
    testWidgets('compact full-width table with wrapping markdown=$markdown', (tester) async {
      final long = '很长的内容' * 40;
      final child = markdown
          ? MarkdownView('| 名称 | 值 |\n|---|---|\n| 短 | 1 |\n| 长 | $long |')
          : OpenUIRenderer(
              document: parseOpenUI('root = Table(["名称","值"],[["短","1"],["长","$long"]])'),
              cardId: 'table',
              onSubmit: (_, _) async {},
            );
      await tester.pumpWidget(
        MaterialApp(
          theme: TalariaTheme.light(),
          home: Scaffold(
            body: SizedBox(width: 360, child: SingleChildScrollView(child: child)),
          ),
        ),
      );
      final table = find.byType(Table);
      expect(tester.getSize(table).width, tester.getSize(find.byType(CompactTable)).width);
      final rows = tester.widget<Table>(table).children;
      expect(
        tester.getSize(find.byWidget(rows.first.children.first)).height,
        inInclusiveRange(32, 37),
      );
      expect(
        tester.getSize(find.byWidget(rows[1].children.first)).height,
        inInclusiveRange(37, 42),
      );
      expect(tester.getSize(find.byWidget(rows.last.children.last)).height, greaterThan(72));
    });
  }

  testWidgets('wide tables scroll across every column', (tester) async {
    final cells = List.generate(6, (index) => Text('column $index'));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            child: CompactTable(headers: cells, rows: const []),
          ),
        ),
      ),
    );
    final last = find.text('column 5');
    expect(tester.getTopLeft(last).dx, greaterThan(300));
    await tester.drag(find.byType(CompactTable), const Offset(-520, 0));
    await tester.pumpAndSettle();
    expect(tester.getTopRight(last).dx, lessThanOrEqualTo(300));
  });

  testWidgets('streaming composer can queue multiline text while stop stays available', (
    tester,
  ) async {
    final controller = _StreamingChat();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          configProvider.overrideWith(_Config.new),
          apiProvider.overrideWithValue(null),
          chatControllerProvider.overrideWith(() => controller),
        ],
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const Scaffold(body: SizedBox(width: 340, child: Composer())),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), '第一行\n第二行');
    await tester.pumpAndSettle();
    expect(find.byTooltip('停止生成'), findsOneWidget);
    await tester.tap(find.byTooltip('发送（加入队列）'));
    await tester.pumpAndSettle();
    expect(controller.sent, ('第一行\n第二行', false));
    expect(find.byTooltip('发送（加入队列）'), findsNothing);
    expect(find.byTooltip('停止生成'), findsOneWidget);
  });
}
