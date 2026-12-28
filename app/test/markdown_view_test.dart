import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:talaria/features/chat/markdown_view.dart';

// The launcher has no platform implementation in a widget test.
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _UnavailableBrowser extends UrlLauncherPlatform {
  final calls = <String>[];
  @override
  Null get linkDelegate => null;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    calls.add(url);
    return false;
  }
}

void main() {
  testWidgets('link offers a copy fallback when no browser is available', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final original = UrlLauncherPlatform.instance;
    addTearDown(() => UrlLauncherPlatform.instance = original);
    final browser = _UnavailableBrowser();
    UrlLauncherPlatform.instance = browser;
    const link = 'https://github.com/ARay-lab/Talaria';
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: MarkdownView(link))));
    final target = find.text(link, findRichText: true).first;
    await tester.tapAt(tester.getTopLeft(target) + const Offset(18, 9));
    await tester.pumpAndSettle();
    expect(browser.calls, [link]);
    await tester.tap(find.text('复制链接'));
    await tester.pumpAndSettle();
    expect(copied, link);
  });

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
// The launcher has no platform implementation in a widget test.
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _UnavailableBrowser extends UrlLauncherPlatform {
  final calls = <String>[];
  @override Null get linkDelegate => null;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    calls.add(url);
    return false;
  }
}

void main() {
  testWidgets('link offers a copy fallback when no browser is available', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final original = UrlLauncherPlatform.instance;
    addTearDown(() => UrlLauncherPlatform.instance = original);
    final browser = _UnavailableBrowser();
    UrlLauncherPlatform.instance = browser;
    const link = 'https://github.com/ARay-lab/Talaria';
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: MarkdownView(link))));
    final target = find.text(link, findRichText: true).first;
    await tester.tapAt(tester.getTopLeft(target) + const Offset(18, 9));
    await tester.pumpAndSettle();
    expect(browser.calls, [link]);
    await tester.tap(find.text('复制链接'));
    await tester.pumpAndSettle();
    expect(copied, link);
  });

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

  testWidgets('code block preserves raw > character without HTML entity escaping (#37)', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: MarkdownView('```md\n> 引用内容测试。\na < b && c > d\n```'),
        ),
      ),
    );

    expect(find.textContaining('&gt;', findRichText: true), findsNothing);
    expect(find.textContaining('> 引用内容测试。', findRichText: true), findsOneWidget);

    await tester.tap(find.byTooltip('复制代码'));
    await tester.pump();
    expect(copied, '> 引用内容测试。\na < b && c > d');
  });

  testWidgets('tight list preserves clickable links and inline formatting (#44)', (tester) async {
    final original = UrlLauncherPlatform.instance;
    addTearDown(() => UrlLauncherPlatform.instance = original);
    final browser = _UnavailableBrowser();
    UrlLauncherPlatform.instance = browser;

    const url = 'https://github.com/Thysrael/Horizon';
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MarkdownView('''
1. [Thysrael/Horizon](https://github.com/Thysrael/Horizon)（+1,579）
说明文字，包含 **粗体** 和 `code`
2. [ARay-lab/Talaria](https://github.com/ARay-lab/Talaria)（+42）
'''),
          ),
        ),
      ),
    );

    final linkText = find.textContaining('Thysrael/Horizon', findRichText: true);
    expect(linkText, findsOneWidget);
    expect(find.textContaining('粗体', findRichText: true), findsOneWidget);
    expect(find.textContaining('code', findRichText: true), findsOneWidget);

    // Verify link span is styled with underline and has a tap recognizer.
    final richTexts = tester.widgetList<RichText>(find.byType(RichText));
    TextSpan? linkSpan;
    TextSpan? boldSpan;
    void visit(InlineSpan span) {
      if (span is TextSpan) {
        if (span.text == 'Thysrael/Horizon') linkSpan = span;
        if (span.text == '粗体') boldSpan = span;
        span.children?.forEach(visit);
      }
    }
    for (final rt in richTexts) {
      visit(rt.text);
    }
    expect(linkSpan, isNotNull);
    expect(linkSpan!.style?.decoration, TextDecoration.underline);
    expect(linkSpan!.recognizer, isNotNull);
    expect(boldSpan?.style?.fontWeight, FontWeight.w700);

    // Tap the link and confirm URL launcher is invoked.
    await tester.tapAt(tester.getTopLeft(linkText) + const Offset(16, 8));
    await tester.pumpAndSettle();
    expect(browser.calls, [url]);
  });
}
