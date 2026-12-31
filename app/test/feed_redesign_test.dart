import 'dart:async';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/db/app_database.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/features/chat/markdown_view.dart';
import 'package:talaria/features/feed/feed_page.dart' as feed_ui;
import 'package:talaria/features/feed/feed_widgets.dart';

// The launcher has no platform implementation in a widget test.
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _RecordingBrowser extends UrlLauncherPlatform {
  final calls = <String>[];
  bool result = true;

  @override
  Null get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    calls.add(url);
    return result;
  }
}

class _RedesignFeedApi extends TalariaApi {
  _RedesignFeedApi(this.items, {this.mediaBytes = const {}})
      : super(const AppConfig(serverUrl: 'http://fake.test', token: 'tok'));

  final List<FeedItem> items;
  final Map<String, Uint8List> mediaBytes;
  final pendingDownloads = <String, Completer<Uint8List>>{};
  final List<(int, String?)> feedbackCalls = [];

  @override
  Future<List<Message>> getMessages({int limit = 40, int? afterId}) async => const [];

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async {
    final visible = items.where((i) => !i.isArchived && !i.isDisliked).toList();
    return FeedPage(
      items: visible,
      unreadCount: visible.where((i) => !i.isRead).length,
    );
  }

  @override
  Future<FeedItem> markFeedRead(int id) async {
    final idx = items.indexWhere((i) => i.id == id);
    final updated = items[idx].copyWith(isRead: true);
    items[idx] = updated;
    return updated;
  }

  @override
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) async {
    feedbackCalls.add((id, feedback));
    final idx = items.indexWhere((i) => i.id == id);
    final updated = items[idx].copyWith(
      feedback: feedback,
      feedbackRev: items[idx].feedbackRev + 1,
      isRead: feedback == 'dislike' ? true : items[idx].isRead,
    );
    items[idx] = updated;
    return updated;
  }

  @override
  Future<List<int>> downloadAttachment(String id) async {
    final pending = pendingDownloads[id];
    if (pending != null) return pending.future;
    final bytes = mediaBytes[id];
    if (bytes == null) {
      throw TalariaApiException('附件不存在', statusCode: 404);
    }
    return bytes;
  }
}

Future<Uint8List> _makePng(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const Color(0xFF4F5FD5),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

Future<ProviderContainer> _pumpFeed(
  WidgetTester tester,
  _RedesignFeedApi api, {
  Size size = const Size(390, 844),
  bool settle = true,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  SharedPreferences.setMockInitialValues({
    'talaria.server_url': 'http://fake.test',
    'talaria.token': 'tok',
  });
  final prefs = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      apiProvider.overrideWithValue(api),
      cacheEnabledProvider.overrideWithValue(false),
      databaseProvider.overrideWithValue(null),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(api.close);
  await container.read(feedControllerProvider.notifier).refresh();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: TalariaTheme.light(),
        home: Scaffold(
          body: feed_ui.FeedPage(onOpenChat: () {}),
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
  return container;
}

List<TextSpan> _leafSpans(InlineSpan span) {
  final result = <TextSpan>[];
  void walk(InlineSpan current) {
    if (current is TextSpan) {
      if (current.text != null) result.add(current);
      for (final child in current.children ?? const <InlineSpan>[]) {
        walk(child);
      }
    }
  }

  walk(span);
  return result;
}

void main() {
  testWidgets('supplement links and horizontal scrolling do not collapse the post', (tester) async {
    final original = UrlLauncherPlatform.instance;
    addTearDown(() => UrlLauncherPlatform.instance = original);
    final browser = _RecordingBrowser();
    UrlLauncherPlatform.instance = browser;
    await _pumpFeed(
      tester,
      _RedesignFeedApi([
        const FeedItem(
          id: 1,
          title: '参考',
          summary: '主文',
          isRead: true,
          contentMd:
              '[查看说明](https://example.com/info)\n\n'
              '|甲|乙|丙|丁|戊|\n|---|---|---|---|---|\n|1|2|3|4|5|',
        ),
      ]),
    );
    await tester.tap(find.text('主文', findRichText: true));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(MarkdownView), matching: find.byType(SelectionArea)),
      findsOneWidget,
    );
    await tester.tap(find.text('背景补充'));
    await tester.pumpAndSettle();
    final link = find.text('查看说明', findRichText: true).first;
    await tester.tapAt(tester.getTopLeft(link) + const Offset(10, 8));
    await tester.pumpAndSettle();
    expect(browser.calls, ['https://example.com/info']);
    final table = find.byType(Table);
    final start = tester.getTopLeft(table);
    await tester.dragFrom(start + const Offset(220, 18), const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(table).dx, lessThan(start.dx));
    expect(find.text('收起'), findsOneWidget);
    await tester.tap(find.text('主文', findRichText: true));
    await tester.pumpAndSettle();
    expect(find.text('背景补充'), findsNothing);
  });

  testWidgets('short fenced post without summary expands to original markdown exactly once', (
    tester,
  ) async {
    const content = '示例\n\n```dart\nprint(42);\n```';
    await _pumpFeed(
      tester,
      _RedesignFeedApi([
        const FeedItem(id: 1, title: '代码', contentMd: content, isRead: true),
        const FeedItem(id: 2, title: '短帖', contentMd: '## 普通 `inline`', isRead: true),
      ]),
    );
    expect(find.text('展开全文'), findsOneWidget);
    await tester.tap(find.text('展开全文'));
    await tester.pumpAndSettle();
    expect(tester.widget<MarkdownView>(find.byType(MarkdownView)).data, content);
    final block = tester.widget<CodeBlockView>(find.byType(CodeBlockView));
    expect(block.language, 'dart');
    expect(block.code.trim(), 'print(42);');
    expect(find.text('背景补充'), findsNothing);
    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();
    expect(find.byType(CodeBlockView), findsNothing);
  });

  testWidgets('expand a summary inline, mark read and collapse without navigation', (tester) async {
    final api = _RedesignFeedApi([
      const FeedItem(id: 1, title: '观察', summary: '摘要', contentMd: '完整正文'),
    ]);
    await _pumpFeed(tester, api);
    expect(find.text('完整正文', findRichText: true), findsNothing);
    await tester.tap(find.text('展开全文'));
    await tester.pumpAndSettle();
    expect(find.text('完整正文', findRichText: true), findsOneWidget);
    expect(find.text('摘要', findRichText: true), findsOneWidget);
    expect(find.text('背景补充'), findsOneWidget);
    expect(api.items.single.isRead, isTrue);
    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();
    expect(find.text('展开全文'), findsOneWidget);
  });

  testWidgets('only overflowing plain posts need an expand button', (tester) async {
    final api = _RedesignFeedApi([
      const FeedItem(id: 1, title: '短帖', contentMd: '## 简短正文', isRead: true),
      const FeedItem(id: 2, title: '长帖', contentMd: '1\n2\n3\n4\n5\n6\n7', isRead: true),
    ]);
    await _pumpFeed(tester, api);
    expect(find.text('展开全文'), findsOneWidget);
    await tester.tap(find.text('展开全文'));
    await tester.pumpAndSettle();
    expect(find.text('收起'), findsOneWidget);
    expect(find.textContaining('7', findRichText: true), findsWidgets);
  });

  test('relative time uses compact Chinese labels with tabular-friendly dates', () {
    final now = DateTime(2026, 12, 30, 12);
    String at(Duration ago) =>
        formatFeedRelativeTime(now.subtract(ago).toIso8601String(), now: now);

    expect(at(const Duration(seconds: 10)), '刚刚');
    expect(at(const Duration(minutes: 5)), '5分钟前');
    expect(at(const Duration(hours: 3)), '3小时前');
    expect(formatFeedRelativeTime(DateTime(2026, 12, 29, 8).toIso8601String(), now: now), '昨天');
    expect(formatFeedRelativeTime(DateTime(2026, 11, 5, 9).toIso8601String(), now: now), '11-05');
  });

  test('topic icon mapping covers common Chinese and English topics with a gentle fallback', () {
    expect(feedTopicIcon('健康'), feedTopicIcon('health'));
    expect(feedTopicIcon('技术'), feedTopicIcon('tech'));
    expect(feedTopicIcon('AI'), feedTopicIcon('ai'));
    expect(feedTopicIcon('health'), isNot(feedTopicIcon('ai')));
    expect(feedTopicIcon('金融'), feedTopicIcon('finance'));
    expect(feedTopicIcon('服务器'), feedTopicIcon('homelab'));
    expect(feedTopicIcon('阅读'), feedTopicIcon('reading'));
    expect(feedTopicIcon('资讯'), feedTopicIcon('news'));
    expect(feedTopicIcon('运动'), feedTopicIcon('sport'));
    expect(feedTopicIcon('生活'), feedTopicIcon('life'));
    expect(feedTopicIcon('technology'), feedTopicIcon('tech'));
    expect(feedTopicIcon('daily'), feedTopicIcon(null));
    expect(feedTopicIcon('email'), feedTopicIcon(null));
    expect(feedTopicIcon('training'), feedTopicIcon(null));
    expect(feedTopicIcon('main'), feedTopicIcon(null));
    expect(feedTopicIcon('something-else'), feedTopicIcon(null));
  });

  test('media extraction supports managed attachments, safe external URLs, and rejects unsafe schemes', () {
    final items = extractFeedMediaItems([
      {
        'id': 'att-1',
        'url': '/api/v1/attachments/att-1',
        'filename': 'a.png',
        'kind': 'image',
        'mime_type': 'image/png',
      },
      {'url': '/api/v1/attachments/att-2', 'kind': 'image'},
      {'kind': 'image', 'url': 'https://cdn.example.com/b.jpg', 'alt': '外链图'},
      {'kind': 'image', 'url': 'http://example.com/c.png'},
      {
        'kind': 'image',
        'url': 'https://cdn.example.com/api/v1/attachments/photo.png',
      },
      {'kind': 'image', 'url': 'javascript:alert(1)'},
      {'kind': 'image', 'url': 'javascript:/api/v1/attachments/evil'},
      {'kind': 'image', 'url': 'file:///tmp/a.png'},
      {'kind': 'image', 'url': 'data:image/png;base64,AAAA'},
      {'kind': 'image', 'url': '//evil.example.com/a.png'},
      {'kind': 'file', 'url': 'https://example.com/doc.pdf', 'mime_type': 'application/pdf'},
    ]);

    expect(
      items.map((e) => e.attachmentId).toList(),
      ['att-1', 'att-2', null, null, null],
    );
    expect(items.map((e) => e.externalUrl).toList(), [
      null,
      null,
      'https://cdn.example.com/b.jpg',
      'http://example.com/c.png',
      'https://cdn.example.com/api/v1/attachments/photo.png',
    ]);
    expect(items[2].label, '外链图');
    expect(isSafeFeedLinkUrl('https://example.com/x'), isTrue);
    expect(isSafeFeedLinkUrl('http://example.com/x'), isTrue);
    expect(isSafeFeedLinkUrl('javascript:alert(1)'), isFalse);
    expect(isSafeFeedLinkUrl('file:///etc/passwd'), isFalse);
    expect(isSafeFeedLinkUrl('/relative'), isFalse);
  });

  test('explicit URLs take precedence over unrelated media IDs', () {
    final items = extractFeedMediaItems([
      {'id': 'cover', 'url': 'https://example.com/photo.jpg'},
      {'id': 'other', 'url': '/api/v1/attachments/real'},
      {'id': 'legacy'},
      {'id': 'ignored', 'url': 'file:///invalid'},
    ]);
    expect(items, hasLength(3));
    expect(items.first.externalUrl, 'https://example.com/photo.jpg');
    expect(items.first.attachmentId, isNull);
    expect(items[1].attachmentId, 'real');
    expect(items.last.attachmentId, 'legacy');
  });

  test('file downloads use hosted paths or legacy IDs, never external IDs', () {
    final files = extractFeedFileAttachments([
      {'id': 'external', 'kind': 'file', 'url': 'https://example.com/report.pdf'},
      {'id': 'alias', 'mime_type': 'application/pdf', 'url': '/api/v1/attachments/real'},
      {'id': 'legacy', 'kind': 'file'},
      {'id': 'image', 'kind': 'file', 'mime_type': 'image/png'},
    ]);
    expect(files.map((file) => file.id), ['real', 'legacy']);
  });

  testWidgets('feed cards hide source tags and render topic badges with unread dots',
      (tester) async {
    final api = _RedesignFeedApi([
      const FeedItem(
        id: 1,
        title: '健康动态',
        summary: '短帖内容',
        sourceTag: 'agent',
        topic: '健康',
      ),
      const FeedItem(
        id: 2,
        title: '重要动态',
        summary: '重要内容',
        sourceTag: 'cron',
        topic: 'ai',
        priority: 'important',
      ),
      const FeedItem(
        id: 3,
        title: '已读动态',
        summary: '已读内容',
        sourceTag: 'test',
        topic: 'finance',
        isRead: true,
      ),
    ]);
    await _pumpFeed(tester, api);

    expect(find.text('agent'), findsNothing);
    expect(find.text('cron'), findsNothing);
    expect(find.text('test'), findsNothing);

    for (final id in [1, 2, 3]) {
      final badge = find.byKey(ValueKey('feed-topic-badge-$id'));
      expect(badge, findsOneWidget);
      final icon = tester.widget<Icon>(find.descendant(of: badge, matching: find.byType(Icon)));
      expect(icon.size, 13.5);
    }
    final badge1 = find.byKey(const ValueKey('feed-topic-badge-1'));
    expect(
      tester.widget<Icon>(find.descendant(of: badge1, matching: find.byType(Icon))).icon,
      feedTopicIcon('健康'),
    );
    expect(find.descendant(of: badge1, matching: find.text('健康')), findsOneWidget);

    expect(find.byKey(const ValueKey('feed-unread-dot-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('feed-unread-dot-2')), findsOneWidget);
    expect(find.byKey(const ValueKey('feed-unread-dot-3')), findsNothing);

    final normalDot = tester.widget<Container>(find.byKey(const ValueKey('feed-unread-dot-1')));
    final normalDeco = normalDot.decoration as BoxDecoration;
    expect(normalDeco.shape, BoxShape.circle);
    expect(normalDeco.gradient, isNotNull);
    expect(normalDeco.color, isNull);

    final importantDot = tester.widget<Container>(find.byKey(const ValueKey('feed-unread-dot-2')));
    final importantDeco = importantDot.decoration as BoxDecoration;
    expect(importantDeco.color, TalariaPalette.light.warning);
    expect(importantDeco.gradient, isNull);
  });

  testWidgets('body taps stay in the feed even on markdown links',
      (tester) async {
    final original = UrlLauncherPlatform.instance;
    addTearDown(() => UrlLauncherPlatform.instance = original);
    final browser = _RecordingBrowser();
    UrlLauncherPlatform.instance = browser;

    final api = _RedesignFeedApi([
      const FeedItem(
        id: 1,
        title: '内联链接',
        summary: '[关键词](https://example.com/guide)',
        contentMd: '[关键词](https://example.com/guide)',
        isRead: true,
      ),
    ]);
    await _pumpFeed(tester, api);

    final body = find.byKey(const ValueKey('feed-body-1'));
    expect(body, findsOneWidget);
    final richText = tester.widget<RichText>(
      find.descendant(of: body, matching: find.byType(RichText)).first,
    );
    final linkSpan = _leafSpans(richText.text).firstWhere((s) => s.text == '关键词');
    expect(linkSpan.recognizer, isNull);

    await tester.tap(find.textContaining('关键词', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(browser.calls, isEmpty);
    expect(find.text('动态详情'), findsNothing);
  });

  for (final title in ['', ' "版本 ("', " '版本 )'", r' "引用 \" ( "']) {
    testWidgets('inline links preserve URL and trailing text with title [$title]', (tester) async {
      final original = UrlLauncherPlatform.instance;
      addTearDown(() => UrlLauncherPlatform.instance = original);
      final browser = _RecordingBrowser();
      UrlLauncherPlatform.instance = browser;
      const url = 'https://example.com/guide_(2026)';
      await _pumpFeed(tester, _RedesignFeedApi([
        FeedItem(id: 1, title: '链接', summary: '[完整链接]($url$title)。', isRead: true),
      ]));
      final richText = tester.widget<RichText>(find.descendant(
        of: find.byKey(const ValueKey('feed-body-1')),
        matching: find.byType(RichText),
      ).first);
      expect(richText.text.toPlainText(), '完整链接。');
      await tester.tap(find.textContaining('完整链接', findRichText: true).first);
      await tester.pumpAndSettle();
      expect(browser.calls, isEmpty);
    });
  }

  testWidgets('unsafe inline links are not clickable and do not launch', (tester) async {
    final original = UrlLauncherPlatform.instance;
    addTearDown(() => UrlLauncherPlatform.instance = original);
    final browser = _RecordingBrowser();
    UrlLauncherPlatform.instance = browser;

    final api = _RedesignFeedApi([
      const FeedItem(
        id: 1,
        title: '危险链接',
        summary: '[危险](javascript:alert(1))',
        isRead: true,
      ),
    ]);
    final container = await _pumpFeed(tester, api);
    expect(container.read(feedControllerProvider).items, hasLength(1));
    expect(browser.calls, isEmpty);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('feed-body-1')),
        matching: find.textContaining('危险', findRichText: true),
      ),
      findsOneWidget,
    );
  });

  testWidgets('frameless short posts remove 全文 › and open source URL directly on tap with fallback extraction',
      (tester) async {
    final original = UrlLauncherPlatform.instance;
    addTearDown(() => UrlLauncherPlatform.instance = original);
    final browser = _RecordingBrowser();
    UrlLauncherPlatform.instance = browser;

    final api = _RedesignFeedApi([
      const FeedItem(
        id: 1,
        title: '带原文链接短帖',
        summary: '直接展示短帖摘要，不显示全文入口。',
        sourceUrls: ['https://arxiv.org/abs/2501.01234'],
        isRead: true,
      ),
      const FeedItem(
        id: 2,
        title: '回退正文链接短帖',
        summary: '摘要',
        contentMd: '参考 [论文页](https://github.com/ARay-lab/Talaria) 获取详情',
        isRead: true,
      ),
      const FeedItem(
        id: 3,
        title: '无链接短帖',
        summary: '纯文字观察，点击不硬跳',
        isRead: true,
      ),
    ]);
    await _pumpFeed(tester, api);

    expect(find.text('全文 ›'), findsNothing);
    expect(find.text('阅读全文'), findsNothing);
    expect(find.text('arxiv.org ↗'), findsOneWidget);
    expect(find.text('github.com ↗'), findsOneWidget);

    await tester.tap(find.text('带原文链接短帖'));
    await tester.pumpAndSettle();
    expect(browser.calls, ['https://arxiv.org/abs/2501.01234']);
    expect(find.text('动态详情'), findsNothing);

    await tester.tap(find.text('回退正文链接短帖'));
    await tester.pumpAndSettle();
    expect(browser.calls.last, 'https://github.com/ARay-lab/Talaria');

    await tester.tap(find.text('无链接短帖'));
    await tester.pumpAndSettle();
    expect(browser.calls, hasLength(2));
  });

  testWidgets('feed menu opens source URL, copies content, and triggers dislike with a snackbar',
      (tester) async {
    final original = UrlLauncherPlatform.instance;
    addTearDown(() => UrlLauncherPlatform.instance = original);
    final browser = _RecordingBrowser();
    UrlLauncherPlatform.instance = browser;

    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String?;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    final api = _RedesignFeedApi([
      const FeedItem(
        id: 1,
        title: '将被隐藏',
        summary: '正文内容',
        contentMd: '完整正文内容',
        sourceUrls: ['https://example.com/article'],
        isRead: true,
      ),
    ]);
    await _pumpFeed(tester, api);

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('查看全文详情'), findsNothing);
    expect(find.text('打开原文'), findsOneWidget);
    expect(find.text('不感兴趣（减少同类推荐）'), findsOneWidget);
    expect(find.text('复制内容'), findsOneWidget);

    await tester.tap(find.text('打开原文'));
    await tester.pumpAndSettle();
    expect(browser.calls, ['https://example.com/article']);

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制内容'));
    await tester.pumpAndSettle();
    expect(copied, '完整正文内容');

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('不感兴趣（减少同类推荐）'));
    await tester.pumpAndSettle();
    expect(api.feedbackCalls.last, (1, 'dislike'));
    expect(find.text('将被隐藏'), findsNothing);
    expect(find.text('已标记不感兴趣'), findsOneWidget);
  });

  testWidgets('unliked heart uses neutral subtle color, turns red when liked, and 聊聊 quotes to chat',
      (tester) async {
    final api = _RedesignFeedApi([
      const FeedItem(
        id: 1,
        title: '讨论动态',
        summary: '摘要',
        topic: 'reading',
        sourceUrls: ['https://www.arxiv.org/abs/1234'],
        isRead: true,
      ),
    ]);
    final container = await _pumpFeed(tester, api);

    expect(find.text('reading'), findsOneWidget);
    expect(find.text('arxiv.org ↗'), findsOneWidget);

    final unlikedIcon = tester.widget<Icon>(find.byIcon(Icons.favorite_border_rounded));
    expect(unlikedIcon.color, TalariaPalette.light.textSubtle);

    await tester.tap(find.byTooltip('喜欢'));
    await tester.pumpAndSettle();
    expect(api.feedbackCalls.last, (1, 'like'));
    final likedIcon = tester.widget<Icon>(find.byIcon(Icons.favorite_rounded));
    expect(likedIcon.color, TalariaPalette.light.danger);

    await tester.tap(find.text('聊聊'));
    await tester.pumpAndSettle();
    expect(container.read(pendingQuoteProvider)?.feedItemId, 1);
  });

  testWidgets('single image gallery uses full-width 16:9 ratio below body and opens fullscreen preview',
      (tester) async {
    late Uint8List bytes;
    await tester.runAsync(() async {
      bytes = await _makePng(320, 180);
    });
    final api = _RedesignFeedApi(
      [
        const FeedItem(
          id: 1,
          title: '单图动态',
          summary: '配图说明文字',
          media: [
            {
              'id': 'att1',
              'url': '/api/v1/attachments/att1',
              'filename': 'cover.png',
              'kind': 'image',
              'mime_type': 'image/png',
            },
          ],
          isRead: true,
        ),
      ],
      mediaBytes: {'att1': bytes},
    );
    await _pumpFeed(tester, api);

    final gallery = find.byKey(const ValueKey('feed-media-gallery-1'));
    expect(gallery, findsOneWidget);
    final bodyRect = tester.getRect(find.byKey(const ValueKey('feed-body-1')));
    final tile = find.byKey(const ValueKey('feed-media-tile-1-0'));
    expect(tile, findsOneWidget);
    final tileRect = tester.getRect(tile);
    expect(tileRect.top, greaterThanOrEqualTo(bodyRect.bottom));
    expect(tileRect.width / tileRect.height, closeTo(16 / 9, 0.05));

    final image = tester.widget<Image>(find.descendant(of: tile, matching: find.byType(Image)));
    expect(image.fit, BoxFit.cover);

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('image-preview-canvas')), findsOneWidget);

    await tester.drag(
      find.byKey(const ValueKey('image-preview-canvas')),
      const Offset(0, 200),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('image-preview-canvas')), findsNothing);
  });

  testWidgets('multi image gallery uses 2-col and 3-col square grids and supports preview switching',
      (tester) async {
    late Uint8List bytes;
    await tester.runAsync(() async {
      bytes = await _makePng(160, 160);
    });
    final api = _RedesignFeedApi(
      [
        const FeedItem(
          id: 2,
          title: '三图动态',
          summary: '三张图',
          media: [
            {'id': 'att1', 'kind': 'image', 'filename': '1.png'},
            {'id': 'att2', 'kind': 'image', 'filename': '2.png'},
            {'id': 'att3', 'kind': 'image', 'filename': '3.png'},
          ],
          isRead: true,
        ),
        const FeedItem(
          id: 3,
          title: '两图动态',
          summary: '两张图',
          media: [
            {'id': 'att1', 'kind': 'image', 'filename': '1.png'},
            {'id': 'att2', 'kind': 'image', 'filename': '2.png'},
          ],
          isRead: true,
        ),
      ],
      mediaBytes: {'att1': bytes, 'att2': bytes, 'att3': bytes},
    );
    await _pumpFeed(tester, api);

    final grid3 = find.byKey(const ValueKey('feed-media-grid-2'));
    expect(grid3, findsOneWidget);
    final first = find.byKey(const ValueKey('feed-media-tile-2-0'));
    final second = find.byKey(const ValueKey('feed-media-tile-2-1'));
    final third = find.byKey(const ValueKey('feed-media-tile-2-2'));
    final firstSize = tester.getSize(first);
    expect(firstSize.width, closeTo(firstSize.height, 1.0));
    expect(tester.getTopLeft(second).dy, closeTo(tester.getTopLeft(first).dy, 1.0));
    expect(tester.getTopLeft(third).dy, closeTo(tester.getTopLeft(first).dy, 1.0));

    final twoImgFirst = find.byKey(const ValueKey('feed-media-tile-3-0'));
    final twoImgSize = tester.getSize(twoImgFirst);
    expect(twoImgSize.width, closeTo(twoImgSize.height, 1.0));
    expect(twoImgSize.width, greaterThan(firstSize.width + 20));

    await tester.tap(first);
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);
    final canvas = find.byKey(const ValueKey('image-preview-canvas'));
    final driftSwipe = await tester.startGesture(tester.getCenter(canvas));
    await driftSwipe.moveBy(const Offset(0, 20));
    await tester.pump();
    await driftSwipe.moveBy(const Offset(-220, 10));
    await tester.pump();
    await driftSwipe.up();
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    await tester.drag(canvas, const Offset(-220, 0));
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    await tester.drag(canvas, const Offset(220, 0));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    final jitter = await tester.startGesture(tester.getCenter(canvas));
    await jitter.moveBy(const Offset(20, 0));
    await tester.pump();
    await jitter.moveBy(const Offset(0, 180));
    await tester.pump();
    await jitter.up();
    await tester.pumpAndSettle();
    expect(canvas, findsNothing);
  });

  testWidgets('a pending sibling does not block opening or switching back', (tester) async {
    late Uint8List bytes;
    await tester.runAsync(() async {
      bytes = await _makePng(160, 160);
    });
    final api = _RedesignFeedApi([
      const FeedItem(id: 2, title: '慢图', isRead: true, media: [
        {'id': 'ready', 'kind': 'image'},
        {'id': 'slow', 'kind': 'image'},
      ]),
    ], mediaBytes: {'ready': bytes});
    final slow = Completer<Uint8List>();
    api.pendingDownloads['slow'] = slow;
    await _pumpFeed(tester, api, settle: false);
    await tester.tap(find.byKey(const ValueKey('feed-media-tile-2-0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final canvas = find.byKey(const ValueKey('image-preview-canvas'));
    expect(canvas, findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.drag(canvas, const Offset(-220, 0));
    await tester.pump();
    expect(find.text('2 / 2'), findsOneWidget);
    expect(find.byTooltip('保存图片'), findsNothing);
    await tester.dragFrom(const Offset(60, 400), const Offset(220, 0));
    await tester.pump();
    expect(find.text('1 / 2'), findsOneWidget);
    expect(canvas, findsOneWidget);
    slow.complete(bytes);
    await tester.pumpAndSettle();
    expect(find.text('1 / 2'), findsOneWidget);
  });

  testWidgets('external image media renders a network image with a graceful fallback builder',
      (tester) async {
    final api = _RedesignFeedApi([
      const FeedItem(
        id: 3,
        title: '外链配图',
        summary: '外部图片',
        media: [
          {'kind': 'image', 'url': 'https://cdn.example.com/photo.jpg', 'alt': '山景'},
        ],
        isRead: true,
      ),
    ]);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(api.close);
    await container.read(feedControllerProvider.notifier).refresh();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: Scaffold(body: feed_ui.FeedPage(onOpenChat: () {})),
        ),
      ),
    );
    await tester.pump();

    final tile = find.byKey(const ValueKey('feed-media-tile-3-0'));
    expect(tile, findsOneWidget);
    final image = tester.widget<Image>(find.descendant(of: tile, matching: find.byType(Image)));
    final provider = image.image;
    final network = provider is ResizeImage ? provider.imageProvider : provider;
    expect(network, isA<NetworkImage>());
    expect((network as NetworkImage).url, 'https://cdn.example.com/photo.jpg');
    expect(image.errorBuilder, isNotNull);
    image.errorBuilder!(tester.element(tile), Exception('broken'), null);
    await tester.pumpAndSettle();
    expect(tile, findsNothing);
    expect(tester.getSize(find.byKey(const ValueKey('feed-media-gallery-3'))).height, 0);
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('external image IDs do not create local download buttons', (tester) async {
    final api = _RedesignFeedApi([
      const FeedItem(
        id: 7,
        title: '外链详情',
        isRead: true,
        media: [
          {'id': 'cover', 'url': 'https://example.com/photo.jpg'},
        ],
      ),
    ]);
    await _pumpFeed(tester, api, settle: false);
    await tester.tap(find.text('外链详情'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('feed-media-gallery-7')), findsOneWidget);
    expect(find.byTooltip('下载附件'), findsNothing);
  });

  testWidgets('untyped hosted image and legacy PDF have distinct detail actions', (tester) async {
    late Uint8List bytes;
    await tester.runAsync(() async {
      bytes = await _makePng(100, 100);
    });
    final api = _RedesignFeedApi([
      const FeedItem(
        id: 7,
        title: '托管详情',
        isRead: true,
        media: [
          {'id': 'other', 'url': '/api/v1/attachments/real'},
          {'id': 'pdf', 'kind': 'file', 'filename': 'doc.pdf'},
        ],
      ),
    ], mediaBytes: {'real': bytes});
    await _pumpFeed(tester, api);
    await tester.tap(find.text('托管详情'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('feed-media-tile-7-0')), findsOneWidget);
    expect(find.text('doc.pdf'), findsOneWidget);
    expect(find.byTooltip('下载附件'), findsOneWidget);
  });

  testWidgets('frameless post renders hosted images, PDF file attachments, topic capsule, and preview',
      (tester) async {
    late Uint8List bytes;
    await tester.runAsync(() async {
      bytes = await _makePng(200, 120);
    });
    final api = _RedesignFeedApi(
      [
        const FeedItem(
          id: 7,
          title: '图文与文件动态',
          summary: '摘要内容',
          contentMd: '短帖正文内容',
          sourceTag: 'cron',
          topic: 'homelab',
          media: [
            {
              'id': 'att7',
              'url': '/api/v1/attachments/att7',
              'filename': 'detail.png',
              'kind': 'image',
              'mime_type': 'image/png',
            },
            {
              'id': 'attfile',
              'url': '/api/v1/attachments/attfile',
              'filename': 'report.pdf',
              'kind': 'file',
              'mime_type': 'application/pdf',
            },
          ],
        ),
      ],
      mediaBytes: {'att7': bytes},
    );
    await _pumpFeed(tester, api);

    expect(find.text('cron'), findsNothing);
    expect(find.text('homelab'), findsOneWidget);
    expect(find.byKey(const ValueKey('feed-topic-badge-7')), findsOneWidget);
    expect(find.byKey(const ValueKey('feed-media-gallery-7')), findsOneWidget);
    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.byTooltip('下载附件'), findsOneWidget);
    expect(find.text('聊聊'), findsOneWidget);
    expect(find.byTooltip('喜欢'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('feed-media-tile-7-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('image-preview-canvas')), findsOneWidget);
  });

  test('cacheFeed stores and readCachedFeedSnapshot restores feed topics, media, and sourceUrls',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.cacheFeed(
      const [
        FeedItem(
          id: 1,
          title: '带主题',
          topic: 'health',
          sourceUrls: ['https://arxiv.org/abs/1234'],
          media: [
            {'kind': 'image', 'url': 'https://example.com/a.png'},
          ],
        ),
        FeedItem(id: 2, title: '无主题'),
      ],
      unreadCount: 2,
      serverKey: 'server-a',
    );
    final snapshot = await db.readCachedFeedSnapshot(serverKey: 'server-a');
    expect(snapshot.items.map((e) => e.topic).toList(), [null, 'health']);
    expect(snapshot.items.last.media.single['url'], 'https://example.com/a.png');
    expect(snapshot.items.last.sourceUrls, ['https://arxiv.org/abs/1234']);
  });
}
