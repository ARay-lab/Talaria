import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/features/chat/interaction_receipt.dart';
import 'package:talaria/features/chat/message_bubble.dart';
import 'package:talaria/features/chat/tool_capsule.dart';

Widget _bubbleHarness(Message message, {ThemeData? theme}) {
  return ProviderScope(
    child: MaterialApp(
      theme: theme ?? TalariaTheme.light(),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: MessageBubble(message: message),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('ToolCapsule expands on tap and auto-collapses when tool completes', (tester) async {
    final running = ToolTraceEntry(
      id: 't1',
      name: 'terminal',
      status: 'running',
      arguments: '{"command":"ls -la"}',
      startedAt: '2026-12-26T10:00:00.000Z',
    );

    Widget build(ToolTraceEntry entry) => MaterialApp(
          home: Scaffold(body: ToolCapsule(entry: entry)),
        );

    await tester.pumpWidget(build(running));
    expect(find.textContaining('terminal'), findsOneWidget);
    expect(find.textContaining('ls -la'), findsOneWidget);
    expect(find.textContaining('结果'), findsNothing);

    await tester.tap(find.textContaining('terminal'));
    await tester.pump();
    expect(find.text('参数'), findsOneWidget);
    expect(find.text('结果'), findsNothing);

    await tester.pumpWidget(build(ToolTraceEntry(
      id: 't1',
      name: 'terminal',
      status: 'completed',
      arguments: '{"command":"ls -la"}',
      output: 'README.md',
      startedAt: '2026-12-26T10:00:00.000Z',
      finishedAt: '2026-12-26T10:00:02.000Z',
    )));
    await tester.pump();
    expect(find.text('参数'), findsNothing);
    expect(find.text('结果'), findsNothing);

    await tester.tap(find.textContaining('terminal'));
    await tester.pump();
    expect(find.text('结果'), findsOneWidget);
    expect(find.textContaining('README.md'), findsOneWidget);
  });

  testWidgets('ToolCapsule renders error state', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ToolCapsule(
          entry: const ToolTraceEntry(
            id: 't2',
            name: 'web_search',
            status: 'error',
            arguments: '{"q":"talaria"}',
            error: 'timeout',
            output: '',
          ),
        ),
      ),
    ));
    await tester.tap(find.textContaining('web_search'));
    await tester.pump();
    expect(find.textContaining('timeout'), findsOneWidget);
  });

  testWidgets('MessageBubble renders structured ActionButtons interaction receipt with collapsed raw JSON', (
    tester,
  ) async {
    final msg = Message.fromJson({
      'id': 11,
      'segment_id': 1,
      'role': 'user',
      'source_type': 'interaction',
      'content_md': '重启服务',
      'interaction': {
        'card_id': 'message-10',
        'message_id': 10,
        'action_id': 'restart',
        'action_label': '重启服务',
        'card_title': '确认重启？',
        'context_summary': '确认重启？',
        'summary': '重启服务',
        'choices': [],
        'fields': [],
        'payload': {
          'card_id': 'message-10',
          'action_id': 'restart',
          'action_label': '重启服务',
        },
      },
      'created_at': '2026-12-29T10:00:00.000Z',
    });

    await tester.pumpWidget(_bubbleHarness(msg));
    expect(find.byType(InteractionReceiptCard), findsOneWidget);
    expect(find.text('卡片回复 · 确认重启？'), findsOneWidget);
    expect(find.text('重启服务'), findsOneWidget);
    // Raw JSON must be collapsed by default.
    expect(find.byKey(const Key('interaction-raw-json')), findsNothing);
    expect(find.textContaining('"card_id"'), findsNothing);

    // Expanding shows raw JSON, collapsing hides it again.
    await tester.tap(find.byKey(const Key('interaction-raw-toggle')));
    await tester.pump();
    expect(find.byKey(const Key('interaction-raw-json')), findsOneWidget);
    expect(find.textContaining('"action_id": "restart"'), findsOneWidget);

    await tester.tap(find.byKey(const Key('interaction-raw-toggle')));
    await tester.pump();
    expect(find.byKey(const Key('interaction-raw-json')), findsNothing);
  });

  testWidgets('MessageBubble renders combined multi-choice + action button receipt cleanly', (
    tester,
  ) async {
    final msg = Message.fromJson({
      'id': 12,
      'segment_id': 1,
      'role': 'user',
      'source_type': 'interaction',
      'content_md': '清理范围：访问日志、调试日志\n操作：确认删除',
      'interaction': {
        'card_id': 'message-10',
        'message_id': 10,
        'action_id': 'del_c',
        'action_label': '确认删除',
        'card_title': '清理日志',
        'context_summary': '清理日志',
        'summary': '清理范围：访问日志、调试日志\n操作：确认删除',
        'choices': [
          {
            'id': 'scope',
            'title': '清理范围',
            'multi': true,
            'values': ['m1', 'm3'],
            'labels': ['访问日志', '调试日志'],
          },
        ],
        'fields': [],
        'payload': {
          'choices': {'scope': ['m1', 'm3']},
          'action_id': 'del_c',
        },
      },
    });

    await tester.pumpWidget(_bubbleHarness(msg, theme: TalariaTheme.dark()));
    expect(find.text('卡片回复 · 清理日志'), findsOneWidget);
    expect(find.text('清理范围'), findsOneWidget);
    expect(find.text('访问日志'), findsOneWidget);
    expect(find.text('调试日志'), findsOneWidget);
    expect(find.text('确认删除'), findsOneWidget);
    expect(find.textContaining('"del_c"'), findsNothing);
    expect(find.byKey(const Key('interaction-raw-json')), findsNothing);
  });

  testWidgets('MessageBubble renders QuickForm interaction receipt with field labels', (
    tester,
  ) async {
    final msg = Message.fromJson({
      'id': 13,
      'segment_id': 1,
      'role': 'user',
      'source_type': 'interaction',
      'content_md': '服务名：Jellyfin\n备注：重启一下',
      'interaction': {
        'card_id': 'feed-5',
        'feed_item_id': 5,
        'action_id': 'submit',
        'action_label': '发送',
        'card_title': '服务反馈',
        'context_summary': '服务反馈',
        'summary': '服务名：Jellyfin\n备注：重启一下',
        'choices': [],
        'fields': [
          {'name': 'service', 'label': '服务名', 'value': 'Jellyfin'},
          {'name': 'note', 'label': '备注', 'value': '重启一下'},
        ],
        'payload': {
          'values': {'service': 'Jellyfin', 'note': '重启一下'},
        },
      },
    });

    await tester.pumpWidget(_bubbleHarness(msg));
    expect(find.text('卡片回复 · 服务反馈'), findsOneWidget);
    expect(find.text('服务名：'), findsOneWidget);
    expect(find.text('Jellyfin'), findsOneWidget);
    expect(find.text('备注：'), findsOneWidget);
    expect(find.text('重启一下'), findsOneWidget);
    expect(find.text('发送'), findsOneWidget);
    expect(find.byKey(const Key('interaction-raw-json')), findsNothing);
  });

  testWidgets('Receipt uses submitted values and retains a custom submit action', (tester) async {
    final msg = Message.fromJson({
      'id': 31,
      'role': 'user',
      'source_type': 'interaction',
      'content_md': '旧摘要',
      'interaction': {
        'action_id': 'submit',
        'action_label': '确认下单',
        'summary': '旧摘要',
        'choices': [
          {'id': 'main', 'values': ['rice'], 'labels': ['米饭']},
        ],
        'payload': {
          'choices': {'main': ['rice'], 'side': ['egg']},
          'choice_details': [
            {'id': 'side', 'values': ['egg', 'soup'], 'labels': ['鸡蛋', '例汤']},
            {'id': 'extra', 'values': ['ghost']},
          ],
          'values': {'note': '少盐'},
          'form_fields': [
            {'name': 'note', 'label': '备注', 'value': '多盐'},
            {'name': 'extra', 'value': 'ghost'},
          ],
        },
      },
    });
    await tester.pumpWidget(_bubbleHarness(msg));
    for (final text in ['米饭', '鸡蛋', '少盐', '确认下单']) {
      expect(find.text(text), findsOneWidget);
    }
    for (final text in ['ghost', '例汤', '多盐', '旧摘要']) {
      expect(find.text(text), findsNothing);
    }
    expect(InteractionReceiptData.fromMessage(msg).copyText, '米饭\n鸡蛋\n备注：少盐\n操作：确认下单');
  });

  testWidgets('Receipt preserves exact group IDs, spaced values and selected empty strings', (tester) async {
    final msg = Message.fromJson({
      'id': 32,
      'role': 'user',
      'source_type': 'interaction',
      'interaction': {
        'action_id': 'submit',
        'payload': {
          'choices': {
            'taste': ['a', ' a ', 'a'],
            ' taste ': [''],
            'none': [],
          },
          'choice_details': [
            {'id': 'taste', 'values': ['a', ' a '], 'labels': ['清淡', '浓郁']},
            {'id': ' taste ', 'selected': [{'value': '', 'label': '不指定'}]},
            {'id': 'none', 'selected': [{'value': '', 'label': '未选择'}]},
          ],
        },
      },
    });
    final receipt = InteractionReceiptData.fromMessage(msg);
    expect(receipt.choices.map((group) => group.id), ['taste', ' taste ']);
    expect(receipt.choices.first.values, ['a', ' a ']);
    expect(receipt.choices.last.values, ['']);
    await tester.pumpWidget(_bubbleHarness(msg));
    for (final label in ['清淡', '浓郁', '不指定']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('未选择'), findsNothing);
  });

  testWidgets('MessageBubble gracefully renders legacy raw-JSON interaction messages without flat JSON', (
    tester,
  ) async {
    const legacyMsg = Message(
      id: 14,
      segmentId: 1,
      role: 'user',
      sourceType: 'interaction',
      contentMd:
          '卡片回复 · 请选择要清理的条目\n\n{"card_id": "message-4", "message_id": 4, "feed_item_id": null, "action_id": "del_c", "payload": {"choices": {"items": ["m1", "m3"]}}}',
    );

    final parsed = InteractionReceiptData.fromMessage(legacyMsg);
    expect(parsed.contextSummary, '请选择要清理的条目');
    expect(parsed.copyText, '卡片回复 · 请选择要清理的条目\nm1、m3\n操作：del_c');
    expect(parsed.copyText.contains('{'), isFalse);

    await tester.pumpWidget(_bubbleHarness(legacyMsg));
    expect(find.byType(InteractionReceiptCard), findsOneWidget);
    expect(find.text('卡片回复 · 请选择要清理的条目'), findsOneWidget);
    expect(find.text('m1'), findsOneWidget);
    expect(find.text('m3'), findsOneWidget);
    expect(find.text('del_c'), findsOneWidget);
    // Raw JSON is hidden behind collapsible toggle, never shown flat.
    expect(find.byKey(const Key('interaction-raw-json')), findsNothing);
    expect(find.textContaining('"card_id"'), findsNothing);

    await tester.tap(find.byKey(const Key('interaction-raw-toggle')));
    await tester.pump();
    expect(find.byKey(const Key('interaction-raw-json')), findsOneWidget);
    expect(find.textContaining('"card_id": "message-4"'), findsOneWidget);
  });

  testWidgets('MessageBubble handles empty-context legacy interaction on narrow viewport', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const emptyCtxLegacy = Message(
      id: 15,
      segmentId: 1,
      role: 'user',
      sourceType: 'interaction',
      contentMd:
          '卡片回复 · \n\n{"card_id": "message-8", "message_id": 8, "action_id": "confirm_restart", "payload": {"values": {"extremely_long_field_label_name": "重启 Jellyfin 容器并清理转码缓存"}}}',
    );

    final parsed = InteractionReceiptData.fromMessage(emptyCtxLegacy);
    expect(parsed.contextSummary, isNull);
    expect(parsed.fields.single.value, '重启 Jellyfin 容器并清理转码缓存');
    expect(parsed.copyText.contains('{'), isFalse);

    await tester.pumpWidget(_bubbleHarness(emptyCtxLegacy));
    expect(find.text('卡片回复'), findsOneWidget);
    expect(find.text('重启 Jellyfin 容器并清理转码缓存'), findsOneWidget);
    expect(find.byKey(const Key('interaction-raw-json')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
