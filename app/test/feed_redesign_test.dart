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
  Future<List<Message>> getMessages({int limit = 300}) async => const [];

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
      expect(icon.size, 17);
    }
    final badge1 = find.byKey(const ValueKey('feed-topic-badge-1'));
    expect(
      tester.widget<Icon>(find.descendant(of: badge1, matching: find.byType(Icon))).icon,
      feedTopicIcon('健康'),
    );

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

  testWidgets('inline markdown links use accent underline and open safe URLs without opening detail',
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
    expect(linkSpan.style?.color, TalariaPalette.light.accent);
    expect(linkSpan.style?.decoration, TextDecoration.underline);

    await tester.tap(find.textContaining('关键词', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(browser.calls, ['https://example.com/guide']);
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
      expect(browser.calls, [url]);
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

  testWidgets('short posts read fully inline while truncated or longer posts expose 全文 ›',
      (tester) async {
    final api = _RedesignFeedApi([
      const FeedItem(
        id: 1,
        title: '短帖',
        summary: '短帖直接读完',
        isRead: true,
      ),
      const FeedItem(
        id: 2,
        title: '长帖',
        summary: '摘要',
        contentMd: '第一行\n第二行\n第三行\n第四行\n第五行\n第六行\n第七行',
        isRead: true,
      ),
      const FeedItem(
        id: 3,
        title: '有长全文',
        summary: '短摘要',
        contentMd: '## 完整正文标题\n\n这里是明显长于摘要的完整长文内容，值得进入详情页继续阅读。',
        isRead: true,
      ),
    ]);
    await _pumpFeed(tester, api);

    expect(find.byKey(const ValueKey('feed-full-link-1')), findsNothing);
    expect(find.byKey(const ValueKey('feed-full-link-2')), findsOneWidget);
    expect(find.byKey(const ValueKey('feed-full-link-3')), findsOneWidget);
    expect(find.text('全文 ›'), findsNWidgets(2));
    expect(find.text('阅读全文'), findsNothing);

    final longText = tester.widget<Text>(
      find.descendant(of: find.byKey(const ValueKey('feed-body-2')), matching: find.byType(Text)).first,
    );
    expect(longText.maxLines, 5);
    expect(longText.overflow, TextOverflow.ellipsis);

    await tester.tap(find.byKey(const ValueKey('feed-body-1')));
    await tester.pumpAndSettle();
    expect(find.text('动态详情'), findsOneWidget);
  });

  testWidgets('feed menu copies body, opens detail, and triggers dislike with a snackbar',
      (tester) async {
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
        isRead: true,
      ),
    ]);
    await _pumpFeed(tester, api);

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('查看全文详情'), findsOneWidget);
    expect(find.text('不感兴趣（减少同类推荐）'), findsOneWidget);
    expect(find.text('复制正文'), findsOneWidget);

    await tester.tap(find.text('复制正文'));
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

  testWidgets('like and discussion actions keep working from the lighter action bar',
      (tester) async {
    final api = _RedesignFeedApi([
      const FeedItem(
        id: 1,
        title: '讨论动态',
        summary: '摘要',
        topic: 'reading',
        isRead: true,
      ),
    ]);
    final container = await _pumpFeed(tester, api);

    expect(find.text('#reading'), findsOneWidget);
    await tester.tap(find.byTooltip('喜欢'));
    await tester.pumpAndSettle();
    expect(api.feedbackCalls.last, (1, 'like'));

    await tester.tap(find.text('讨论'));
    await tester.pumpAndSettle();
    expect(container.read(pendingQuoteProvider)?.feedItemId, 1);
    expect(find.text('动态详情'), findsNothing);
  });

  testWidgets('single image gallery has bounded wide layout and opens fullscreen preview',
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
          summary: '配图',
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
    final tile = find.byKey(const ValueKey('feed-media-tile-1-0'));
    expect(tile, findsOneWidget);
    final size = tester.getSize(tile);
    expect(size.height, lessThanOrEqualTo(200));
    expect(size.width, greaterThan(size.height));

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

  testWidgets('multi image gallery uses a 138px horizontal strip and supports preview switching',
      (tester) async {
    late Uint8List bytes;
    await tester.runAsync(() async {
      bytes = await _makePng(160, 160);
    });
    final api = _RedesignFeedApi(
      [
        const FeedItem(
          id: 2,
          title: '多图动态',
          summary: '多图',
          media: [
            {'id': 'att1', 'kind': 'image', 'filename': '1.png'},
            {'id': 'att2', 'kind': 'image', 'filename': '2.png'},
            {'id': 'att3', 'kind': 'image', 'filename': '3.png'},
          ],
          isRead: true,
        ),
      ],
      mediaBytes: {'att1': bytes, 'att2': bytes, 'att3': bytes},
    );
    await _pumpFeed(tester, api);

    final strip = find.byKey(const ValueKey('feed-media-strip-2'));
    expect(strip, findsOneWidget);
    expect(tester.widget<ListView>(strip).scrollDirection, Axis.horizontal);
    final first = find.byKey(const ValueKey('feed-media-tile-2-0'));
    final second = find.byKey(const ValueKey('feed-media-tile-2-1'));
    expect(tester.getSize(first), const Size(138, 138));
    expect(tester.getSize(second), const Size(138, 138));
    expect(
      tester.getTopLeft(second).dx - tester.getTopLeft(first).dx,
      closeTo(146, 0.01),
    );

    await tester.tap(first);
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);
    final canvas = find.byKey(const ValueKey('image-preview-canvas'));
    // A small initial vertical drift must not swallow a horizontal swipe.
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
    // A small initial horizontal jitter must not block vertical dismissal.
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

  testWidgets('detail page uses topic badge, hides source tags, renders gallery and lighter actions',
      (tester) async {
    late Uint8List bytes;
    await tester.runAsync(() async {
      bytes = await _makePng(200, 120);
    });
    final api = _RedesignFeedApi(
      [
        const FeedItem(
          id: 7,
          title: '详情动态',
          summary: '摘要内容',
          contentMd: '## 正文\n\n详情正文内容',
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

    await tester.tap(find.text('详情动态'));
    await tester.pumpAndSettle();
    expect(find.text('动态详情'), findsOneWidget);
    expect(find.text('cron'), findsNothing);
    expect(find.text('#homelab'), findsOneWidget);
    expect(find.byKey(const ValueKey('feed-topic-badge-7')), findsOneWidget);
    expect(find.byKey(const ValueKey('feed-media-gallery-7')), findsOneWidget);
    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.text('讨论'), findsOneWidget);
    expect(find.byTooltip('喜欢'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('feed-media-tile-7-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('image-preview-canvas')), findsOneWidget);
  });

  test('cacheFeed stores and readCachedFeedSnapshot restores feed topics and media',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.cacheFeed(
      const [
        FeedItem(
          id: 1,
          title: '带主题',
          topic: 'health',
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
  });
}
