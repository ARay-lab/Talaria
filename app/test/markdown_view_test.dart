import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:talaria/features/chat/markdown_view.dart';

void main() {
  testWidgets('renders headings, lists, code block and horizontally scrollable table', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: MarkdownView('''
# 标题

普通段落，包含 **粗体** 与 `inline`。

- 项目一
- 项目二

| 名称 | 状态 |
| --- | --- |
| Jellyfin | 在线 |
| HomeLab | 正常 |

```dart
void main() {
  print("hello");
}
```
'''),
          ),
        ),
      ),
    );

    expect(find.byType(DataTable), findsOneWidget);
    expect(find.byType(CodeBlockView), findsOneWidget);
    expect(find.text('名称'), findsOneWidget);
    expect(find.text('Jellyfin'), findsOneWidget);
    expect(find.byIcon(Icons.wrap_text_rounded), findsOneWidget);
    expect(find.byTooltip('全屏查看表格'), findsOneWidget);
    expect(find.byTooltip('复制代码'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
