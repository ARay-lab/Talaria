import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/app.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/native_bridge.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/features/chat/chat_page.dart';
import 'package:talaria/features/share/share_intake_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('extra large reading size fits a narrow phone', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({'talaria.font': '特大'});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)], child: const TalariaApp()),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('打开导航'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('设置'));
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('通用与外观'));
    await tester.pumpAndSettle();
    expect(find.text('特大'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unconfigured app opens Chat with drawer navigation and independent Muse settings', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var keepalivePosted = false;
    var openedKeepaliveSettings = false;
    const nativeChannel = MethodChannel('talaria.native');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(nativeChannel, (call) async {
      if (call.method == 'canOpenConnectionSettings') return keepalivePosted;
      if (call.method == 'openConnectionNotificationSettings') {
        openedKeepaliveSettings = true;
        return true;
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(nativeChannel, null),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: const TalariaApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('和 Hermes 聊聊吧'), findsOneWidget);
    expect(find.textContaining('尚未连接服务器'), findsOneWidget);
    expect(find.text('发消息给 Hermes…'), findsNothing);
    expect(find.text('先配置服务器'), findsOneWidget);

    await tester.tap(find.byTooltip('打开导航'));
    await tester.pumpAndSettle();
    expect(find.text('对话'), findsOneWidget);
    expect(find.text('动态'), findsOneWidget);
    expect(find.text('点子'), findsNothing);
    expect(find.text('即将推出'), findsNothing);
    expect(find.text('目标'), findsOneWidget);
    expect(find.text('空间收件箱'), findsOneWidget);
    expect(find.byTooltip('设置'), findsOneWidget);
    expect(find.textContaining('飞鞋'), findsNothing);
    expect(find.textContaining('实时连接'), findsNothing);

    // Open independent Settings route and inspect grouped entries.
    await tester.ensureVisible(find.byTooltip('设置'));
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-assistant-card')), findsOneWidget);
    expect(find.text('连接'), findsOneWidget);
    expect(find.text('助手形象'), findsNothing);
    expect(find.text('通用与外观'), findsOneWidget);
    expect(find.text('外观'), findsNothing);
    expect(find.text('通知与后台'), findsOneWidget);
    expect(find.text('关于 Talaria'), findsOneWidget);
    expect(find.text('开启保活'), findsNothing);
    expect(find.text('停止服务'), findsNothing);
    expect(find.text('后台保活与原生通知'), findsNothing);

    // Enter Connection subpage.
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();
    expect(find.text('测试连接'), findsOneWidget);
    expect(find.text('保存并连接'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();

    // Enter Notification & Background subpage (permissions moved here, no manual keep-alive buttons).
    await tester.tap(find.text('通知与后台'));
    await tester.pumpAndSettle();
    expect(find.text('后台与系统权限'), findsOneWidget);
    expect(find.text('通知权限'), findsOneWidget);
    expect(find.text('后台运行权限'), findsOneWidget);
    expect(find.text('允许后台不受限运行，避免漏收消息'), findsOneWidget);
    expect(find.text('「后台运行」状态通知'), findsNothing);
    expect(find.textContaining('首次显示保活通知后'), findsNothing);
    keepalivePosted = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('「后台运行」状态通知'), findsOneWidget);
    expect(find.text('可在系统设置中隐藏状态栏常驻提示'), findsOneWidget);
    expect(find.text('开启保活'), findsNothing);
    expect(find.text('停止服务'), findsNothing);
    await tester.ensureVisible(find.text('「后台运行」状态通知'));
    await tester.tap(find.text('「后台运行」状态通知'));
    await tester.pumpAndSettle();
    expect(openedKeepaliveSettings, isTrue);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();

    // Return from Settings route back to Chat (does not exit app).
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('和 Hermes 聊聊吧'), findsOneWidget);

    await tester.tap(find.byTooltip('打开导航'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('动态').last);
    await tester.pumpAndSettle();
    expect(find.text('去设置'), findsOneWidget);
    expect(find.text('新动态会出现在这里'), findsNothing);
    expect(find.textContaining('调整动态方向'), findsNothing);
  });

  testWidgets('ShareIntakeSheet rotates client_request_id when note is edited after failure', (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final seen = <(String?, String?)>[];
    final api = _ShareRetryApi(seen);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          apiProvider.overrideWithValue(api),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ShareIntakeSheet(
              content: const SharedContent(subject: 'shared title', text: 'shared body'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('存为动态'), findsNothing);
    expect(find.text('发给助手'), findsOneWidget);
    expect(find.text('存入空间'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'note-1');
    await tester.tap(find.text('存入空间'));
    await tester.pumpAndSettle();
    expect(seen.length, 1);

    // Retry with same note keeps the same idempotency key.
    await tester.tap(find.text('存入空间'));
    await tester.pumpAndSettle();
    expect(seen.length, 2);
    expect(seen[1].$1, seen[0].$1);

    // Editing note rotates the idempotency key so the new note is not dropped.
    await tester.enterText(find.byType(TextField), 'note-2');
    await tester.tap(find.text('存入空间'));
    await tester.pumpAndSettle();
    expect(seen.length, 3);
    expect(seen[2].$1, isNot(seen[0].$1));
    expect(seen[2].$2, 'note-2');
  });

  testWidgets('ChatPage keeps queued user message out of timeline and shows it in composer queue panel', (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final stream = StreamController<SseFrame>();
    addTearDown(stream.close);
    final api = _StreamingTestApi(stream);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
      ],
    );
    addTearDown(container.dispose);

    final chat = container.read(chatControllerProvider.notifier);
    chat.accept({
      'turn_id': 15,
      'status': 'running',
      'message': {'id': 15, 'segment_id': 1, 'role': 'user', 'content_md': 'first-question', 'source_type': 'user'},
    });
    chat.accept({
      'turn_id': 16,
      'status': 'queued',
      'message': {'id': 16, 'segment_id': 1, 'role': 'user', 'content_md': 'queued-interrupt', 'source_type': 'user'},
    });
    chat.state = chat.state.copyWith(streaming: true, streamingText: 'streaming-reply-15');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: ChatPage())),
      ),
    );
    await tester.pump();

    final yFirst = tester.getTopLeft(find.text('first-question')).dy;
    final yStream = tester.getTopLeft(find.text('streaming-reply-15')).dy;
    expect(yFirst, lessThan(yStream));
    // Queued message stays out of timeline messages and appears in Composer's top queue card.
    expect(container.read(chatControllerProvider).messages.any((m) => m.id == 16), isFalse);
    expect(find.textContaining('已排队 1 条 · queued-interrupt'), findsOneWidget);

    // Expanding the queue panel lists individual queued items.
    await tester.tap(find.textContaining('已排队 1 条'));
    await tester.pumpAndSettle();
    expect(find.text('queued-interrupt'), findsOneWidget);
    expect(find.byTooltip('取消此条排队消息'), findsOneWidget);
  });
}

class _ShareRetryApi extends TalariaApi {
  _ShareRetryApi(this.seen) : super(const AppConfig(serverUrl: 'http://fake.test', token: 'tok'));
  final List<(String?, String?)> seen;

  @override
  Future<Map<String, dynamic>> share({
    required String target,
    String text = '',
    String? url,
    String? note,
    List<String> attachmentIds = const [],
    int? spaceId,
    String? requestId,
  }) async {
    expect(text, 'shared title\nshared body');
    seen.add((requestId, note));
    if (seen.length < 3) throw TalariaApiException('timeout');
    return {'target': target, 'space_entry': {'id': 'e1'}};
  }
}

class _StreamingTestApi extends TalariaApi {
  _StreamingTestApi(this.controller) : super(const AppConfig(serverUrl: 'http://fake.test', token: 'tok'));
  final StreamController<SseFrame> controller;

  @override
  Stream<SseFrame> follow(int id, int seq) => controller.stream;
}
