import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/features/resources/library.dart';

void main() {
  late TalariaApi api;
  late List<Uri> calls;
  setUp(() {
    calls = [];
    api = TalariaApi(
      const AppConfig(serverUrl: 'http://example.test', token: 'test'),
      client: MockClient((request) async {
        final url = request.url;
        calls.add(url);
        expect(request.headers['Authorization'], 'Bearer test');
        final trash = url.queryParameters['trash'] == 'true';
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'items': [
                if (!trash)
                  for (final n in [1, 2])
                    {
                      'id': 'digest$n',
                      'message_id': n,
                      'sender': 'user',
                      'sent_at': '2027-01-01T01:01:01Z',
                      'attachment': {
                        'id': 'a$n',
                        'filename': '资料$n.txt',
                        'size': 123,
                      },
                    },
              ],
            }),
          ),
          200,
        );
      }),
    );
  });
  tearDown(() => api.close());
  testWidgets('selects multiple existing files without upload', (tester) async {
    List<AttachmentInfo>? selected;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiProvider.overrideWithValue(api)],
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () async {
                  selected = await openLibrary(ctx, picking: true);
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('资料1.txt'));
    await tester.tap(find.text('资料2.txt'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加到对话（2）'));
    await tester.pumpAndSettle();
    expect(selected!.map((e) => e.id), ['a1', 'a2']);
    expect(calls.every((u) => u.path == '/api/v1/resources'), isTrue);
  });
  testWidgets('search encodes text, filters and opens trash', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiProvider.overrideWithValue(api)],
        child: MaterialApp(
          theme: TalariaTheme.dark(),
          home: const LibraryPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '报价 & 明细');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(calls.last.queryParameters['q'], '报价 & 明细');
    await tester.tap(find.text('文件'));
    await tester.pumpAndSettle();
    expect(calls.last.queryParameters['kind'], 'file');
    await tester.tap(find.byTooltip('资源库选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('回收站'));
    await tester.pumpAndSettle();
    expect(calls.last.queryParameters['trash'], 'true');
    expect(find.text('回收站为空'), findsOneWidget);
  });

  testWidgets(
    'narrow screen distinguishes unavailable server from empty library',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var old = true;
      final service = TalariaApi(
        const AppConfig(serverUrl: 'http://example.test', token: 'test'),
        client: MockClient(
          (_) async => old
              ? http.Response('{"detail":"Not Found"}', 404)
              : http.Response('{"items":[]}', 200),
        ),
      );
      addTearDown(service.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiProvider.overrideWithValue(service)],
          child: MaterialApp(
            theme: TalariaTheme.light(),
            home: const LibraryPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('当前服务端不支持资源库'), findsOneWidget);
      expect(find.text('暂无资源'), findsNothing);
      old = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('暂无资源'), findsOneWidget);
      expect(find.byTooltip('网格').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('筛选'));
      await tester.pumpAndSettle();
      expect(find.text('不限时间'), findsOneWidget);
      await tester.tap(find.text('助手'));
      await tester.tap(find.text('应用筛选'));
      await tester.pumpAndSettle();
      expect(find.text('暂无匹配的资源'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('persists grid view mode across reopening and category switches', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiProvider.overrideWithValue(api)],
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => openLibrary(ctx),
                child: const Text('打开资源库'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开资源库'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('网格'), findsOneWidget);

    await tester.tap(find.byTooltip('网格'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('列表'), findsOneWidget);

    // Switching category keeps the chosen grid mode.
    await tester.tap(find.text('文件'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('列表'), findsOneWidget);

    // Leaving and reopening restores grid mode instead of resetting to list.
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开资源库'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('列表'), findsOneWidget);
  });
}
