import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/features/chat/tool_capsule.dart';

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
}
