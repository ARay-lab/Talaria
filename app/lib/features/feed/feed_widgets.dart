import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/brand.dart';
import '../../core/links.dart';
import '../../core/models.dart';
import '../../core/theme.dart';
import '../chat/image_preview.dart';

String formatFeedRelativeTime(String createdAt, {DateTime? now}) {
  final parsed = DateTime.tryParse(createdAt);
  if (parsed == null) return '';
  final local = parsed.toLocal();
  final current = (now ?? DateTime.now()).toLocal();
  final diff = current.difference(local);
  if (diff.isNegative || diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes}分钟前';
  if (diff.inHours < 24) return '${diff.inHours}小时前';
  final today = DateTime(current.year, current.month, current.day);
  final thatDay = DateTime(local.year, local.month, local.day);
  if (today.difference(thatDay).inDays == 1) return '昨天';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(local.month)}-${two(local.day)}';
}

IconData feedTopicIcon(String? topic) {
  final value = topic?.trim().toLowerCase() ?? '';
  if (value.isEmpty) return Icons.auto_stories_outlined;
  final latinTokens = RegExp(r'[a-z0-9]+')
      .allMatches(value)
      .map((m) => m.group(0)!)
      .toList(growable: false);
  bool hasAny(List<String> keys) => keys.any((key) {
        if (RegExp(r'^[a-z0-9]+$').hasMatch(key)) {
          if (key.length <= 2) return latinTokens.contains(key);
          return latinTokens.any((token) => token == key || token.startsWith(key));
        }
        return value.contains(key);
      });
  if (hasAny(const ['health', '健康', '养生', '医疗', '睡眠', 'wellness', 'sleep'])) {
    return Icons.spa_outlined;
  }
  if (hasAny(const ['ai', '人工智能', '大模型', 'llm', '智能'])) {
    return Icons.auto_awesome_outlined;
  }
  if (hasAny(const ['tech', '技术', '科技', '编程', 'code', '开发', '工程'])) {
    return Icons.memory_rounded;
  }
  if (hasAny(const ['homelab', 'server', '服务器', '运维', 'infra', 'docker', 'nas', '网络'])) {
    return Icons.dns_outlined;
  }
  if (hasAny(const ['finance', '金融', '财经', '理财', '投资', '股票', 'money'])) {
    return Icons.account_balance_wallet_outlined;
  }
  if (hasAny(const ['life', '生活', '日常', '家庭', 'home'])) {
    return Icons.wb_sunny_outlined;
  }
  if (hasAny(const ['reading', '阅读', '读书', 'book'])) {
    return Icons.menu_book_outlined;
  }
  if (hasAny(const ['news', '资讯', '新闻', '时事'])) {
    return Icons.newspaper_outlined;
  }
  if (hasAny(const ['sport', '运动', '健身', '跑步', '锻炼'])) {
    return Icons.directions_run_outlined;
  }
  if (hasAny(const ['food', '美食', '饮食', '食谱', 'recipe'])) {
    return Icons.restaurant_outlined;
  }
  if (hasAny(const ['travel', '旅行', '旅游'])) {
    return Icons.flight_takeoff_rounded;
  }
  if (hasAny(const ['work', '工作', '职场', 'career'])) {
    return Icons.work_outline_rounded;
  }
  if (hasAny(const ['learn', '学习', '课程', 'study'])) {
    return Icons.school_outlined;
  }
  return Icons.auto_stories_outlined;
}

class FeedTopicBadge extends StatelessWidget {
  const FeedTopicBadge({
    super.key,
    this.topic,
    this.unread = false,
    this.important = false,
    this.itemId,
  });

  final String? topic;
  final bool unread;
  final bool important;
  final int? itemId;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return SizedBox(
      width: 34,
      height: 34,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: p.surfaceSoft,
              borderRadius: BorderRadius.circular(12),
            ),
            alignment: Alignment.center,
            child: Icon(
              feedTopicIcon(topic),
              size: 17,
              color: p.accent.withValues(alpha: 0.88),
            ),
          ),
          if (unread)
            Positioned(
              top: -2,
              right: -2,
              child: Container(
                key: itemId == null ? null : ValueKey('feed-unread-dot-$itemId'),
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: important ? p.warning : null,
                  gradient: important ? null : TalariaBrandColors.wingGradient,
                  border: Border.all(color: p.canvas, width: 1.2),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

String _prepareFeedMarkdown(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return '';
  text = text.replaceAll(RegExp(r'```[\s\S]*?```'), ' ');
  text = text.replaceAllMapped(
    RegExp(r'!\[([^\]]*)\]\([^)]*\)'),
    (m) => m.group(1) ?? '',
  );
  text = text
      .replaceAll(RegExp(r'^\s{0,3}#{1,6}\s*', multiLine: true), '')
      .replaceAll(RegExp(r'^\s{0,3}>\s?', multiLine: true), '')
      .replaceAll(RegExp(r'^\s*[-*+]\s+', multiLine: true), '· ')
      .replaceAll(RegExp(r'^\s*---+\s*$', multiLine: true), '');
  text = text.replaceAll(RegExp(r'\n{3,}'), '\n\n');
  return text.trim();
}

String feedDisplayBody(FeedItem item) {
  final summary = item.summary.trim();
  if (summary.isNotEmpty) return _prepareFeedMarkdown(summary);
  return _prepareFeedMarkdown(item.contentMd);
}

String _plainFeedText(String markdown) {
  return markdown
      .replaceAllMapped(
        RegExp(r'!\[([^\]]*)\]\([^)]*\)'),
        (m) => m.group(1) ?? '',
      )
      .replaceAllMapped(
        RegExp(r'\[([^\]]+)\]\([^)]*\)'),
        (m) => m.group(1) ?? '',
      )
      .replaceAll(RegExp(r'[*_`~#>]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

bool feedHasLongerContent(FeedItem item) {
  final summary = _plainFeedText(_prepareFeedMarkdown(item.summary));
  final content = _plainFeedText(_prepareFeedMarkdown(item.contentMd));
  if (summary.isEmpty || content.isEmpty || content == summary) return false;
  if (content.length < summary.length) return false;
  final diff = content.length - summary.length;
  return diff >= 12 || (diff >= 6 && content.length >= summary.length * 1.5);
}

bool isSafeFeedLinkUrl(String raw) => isSafeHttpUrl(raw);

class _FeedInlineToken {
  const _FeedInlineToken(
    this.text, {
    this.href,
    this.bold = false,
    this.italic = false,
    this.code = false,
    this.strike = false,
  });

  final String text;
  final String? href;
  final bool bold;
  final bool italic;
  final bool code;
  final bool strike;
}

final _feedInlinePattern = RegExp(
  r'\[([^\]]+)\]\(([^)]+)\)'
  r'|\*\*([^*]+)\*\*'
  r'|__([^_]+)__'
  r'|`([^`]+)`'
  r'|~~([^~]+)~~'
  r'|\*([^*\n]+)\*',
  multiLine: true,
);

String _cleanFeedHref(String raw) {
  var value = raw.trim();
  if (value.startsWith('<') && value.contains('>')) {
    return value.substring(1, value.indexOf('>')).trim();
  }
  final whitespace = RegExp(r'\s+').firstMatch(value);
  if (whitespace != null) value = value.substring(0, whitespace.start);
  return value.trim();
}

List<_FeedInlineToken> _parseFeedInlineTokens(
  String source, {
  bool bold = false,
  bool italic = false,
  bool code = false,
  bool strike = false,
}) {
  final tokens = <_FeedInlineToken>[];
  if (source.isEmpty) return tokens;
  if (code) {
    return [_FeedInlineToken(source, bold: bold, italic: italic, code: true, strike: strike)];
  }

  var cursor = 0;
  void addPlain(String text) {
    if (text.isEmpty) return;
    tokens.add(
      _FeedInlineToken(text, bold: bold, italic: italic, strike: strike),
    );
  }

  for (final match in _feedInlinePattern.allMatches(source)) {
    if (match.start < cursor) continue;
    if (match.start > cursor) {
      addPlain(source.substring(cursor, match.start));
    }
    final linkLabel = match.group(1);
    if (linkLabel != null) {
      // The first ')' may close a parenthesis inside the destination.
      final start = match.start + linkLabel.length + 3;
      var depth = 1;
      String? titleQuote;
      var end = start;
      for (; end < source.length; end++) {
        final char = source[end];
        if (char == r'\') {
          end++;
        } else if (titleQuote != null) {
          if (char == titleQuote) titleQuote = null;
        } else if (depth == 1 &&
            (char == '"' || char == "'") &&
            end > start &&
            source[end - 1].trim().isEmpty) {
          // Parentheses in a quoted Markdown title are literal text.
          titleQuote = char;
        } else if (char == '(') {
          depth++;
        } else if (char == ')' && --depth == 0) {
          break;
        }
      }
      if (depth != 0) {
        addPlain(match.group(0)!);
        cursor = match.end;
        continue;
      }
      final href = _cleanFeedHref(source.substring(start, end));
      tokens.add(
        _FeedInlineToken(
          linkLabel,
          href: href,
          bold: bold,
          italic: italic,
          strike: strike,
        ),
      );
      cursor = end + 1;
      continue;
    } else if (match.group(3) != null || match.group(4) != null) {
      final inner = match.group(3) ?? match.group(4)!;
      tokens.addAll(
        _parseFeedInlineTokens(
          inner,
          bold: true,
          italic: italic,
          strike: strike,
        ),
      );
    } else if (match.group(5) != null) {
      tokens.add(
        _FeedInlineToken(
          match.group(5)!,
          bold: bold,
          italic: italic,
          code: true,
          strike: strike,
        ),
      );
    } else if (match.group(6) != null) {
      tokens.addAll(
        _parseFeedInlineTokens(
          match.group(6)!,
          bold: bold,
          italic: italic,
          strike: true,
        ),
      );
    } else if (match.group(7) != null) {
      tokens.addAll(
        _parseFeedInlineTokens(
          match.group(7)!,
          bold: bold,
          italic: true,
          strike: strike,
        ),
      );
    }
    cursor = match.end;
  }
  if (cursor < source.length) addPlain(source.substring(cursor));
  return tokens;
}

List<InlineSpan> buildFeedInlineSpans(
  BuildContext context,
  String source,
  TextStyle style, {
  required List<TapGestureRecognizer> recognizers,
  VoidCallback? onBodyTap,
  void Function(String href)? onLinkTap,
}) {
  final p = context.talaria;
  final spans = <InlineSpan>[];
  for (final token in _parseFeedInlineTokens(source)) {
    var tokenStyle = style;
    if (token.bold) tokenStyle = tokenStyle.copyWith(fontWeight: FontWeight.w700);
    if (token.italic) tokenStyle = tokenStyle.copyWith(fontStyle: FontStyle.italic);
    if (token.strike) {
      tokenStyle = tokenStyle.copyWith(
        decoration: TextDecoration.lineThrough,
        decorationColor: style.color,
      );
    }
    if (token.code) {
      tokenStyle = tokenStyle.copyWith(
        fontFamily: 'monospace',
        fontFamilyFallback: const ['Menlo', 'Courier'],
        fontSize: (style.fontSize ?? 14.5) - 0.5,
        color: p.codeKeyword,
        backgroundColor: p.codeSurface,
      );
    }
    final href = token.href;
    if (href != null && isSafeHttpUrl(href)) {
      tokenStyle = tokenStyle.copyWith(
        color: p.accent,
        decoration: TextDecoration.underline,
        decorationColor: p.accent.withValues(alpha: 0.55),
        decorationThickness: 1.2,
      );
      final recognizer = TapGestureRecognizer()
        ..onTap = () {
          if (onLinkTap != null) {
            onLinkTap(href);
          } else {
            unawaited(openWebLink(context, href));
          }
        };
      recognizers.add(recognizer);
      spans.add(TextSpan(text: token.text, style: tokenStyle, recognizer: recognizer));
    } else if (onBodyTap != null) {
      final recognizer = TapGestureRecognizer()..onTap = onBodyTap;
      recognizers.add(recognizer);
      spans.add(TextSpan(text: token.text, style: tokenStyle, recognizer: recognizer));
    } else {
      spans.add(TextSpan(text: token.text, style: tokenStyle));
    }
  }
  return spans;
}

class FeedInlineText extends StatefulWidget {
  const FeedInlineText(
    this.data, {
    super.key,
    required this.style,
    this.maxLines,
    this.overflow = TextOverflow.clip,
    this.onBodyTap,
  });

  final String data;
  final TextStyle style;
  final int? maxLines;
  final TextOverflow overflow;
  final VoidCallback? onBodyTap;

  @override
  State<FeedInlineText> createState() => _FeedInlineTextState();
}

class _FeedInlineTextState extends State<FeedInlineText> {
  final _recognizers = <TapGestureRecognizer>[];
  List<InlineSpan>? _spans;
  String? _data;
  TextStyle? _style;
  ThemeData? _theme;
  VoidCallback? _onBodyTap;

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  void didUpdateWidget(FeedInlineText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data != widget.data ||
        oldWidget.style != widget.style ||
        oldWidget.onBodyTap != widget.onBodyTap) {
      _disposeRecognizers();
      _spans = null;
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_spans == null ||
        _data != widget.data ||
        _style != widget.style ||
        _theme != theme ||
        _onBodyTap != widget.onBodyTap) {
      _disposeRecognizers();
      _spans = buildFeedInlineSpans(
        context,
        widget.data,
        widget.style,
        recognizers: _recognizers,
        onBodyTap: widget.onBodyTap,
      );
      _data = widget.data;
      _style = widget.style;
      _theme = theme;
      _onBodyTap = widget.onBodyTap;
    }
    return Text.rich(
      TextSpan(children: _spans),
      style: widget.style,
      maxLines: widget.maxLines,
      overflow: widget.overflow,
      textAlign: TextAlign.start,
    );
  }
}

bool _measureFeedBodyExceedsFiveLines(
  BuildContext context,
  String data,
  TextStyle style,
  double maxWidth,
) {
  final recognizers = <TapGestureRecognizer>[];
  final span = TextSpan(
    style: style,
    children: buildFeedInlineSpans(
      context,
      data,
      style,
      recognizers: recognizers,
    ),
  );
  final painter = TextPainter(
    text: span,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 5,
  );
  painter.layout(maxWidth: maxWidth);
  final exceeded = painter.didExceedMaxLines;
  painter.dispose();
  for (final recognizer in recognizers) {
    recognizer.dispose();
  }
  return exceeded;
}

class FeedBodySection extends StatelessWidget {
  const FeedBodySection({
    super.key,
    required this.item,
    required this.onOpenDetail,
  });

  final FeedItem item;
  final VoidCallback onOpenDetail;

  @override
  Widget build(BuildContext context) {
    final body = feedDisplayBody(item);
    if (body.isEmpty) return const SizedBox.shrink();
    final p = context.talaria;
    final style = (Theme.of(context).textTheme.bodyMedium ?? const TextStyle()).copyWith(
      fontSize: 14.5,
      height: 1.56,
      color: p.textMuted,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final exceeded = _measureFeedBodyExceedsFiveLines(
          context,
          body,
          style,
          constraints.maxWidth,
        );
        final showFull = exceeded || feedHasLongerContent(item);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            FeedInlineText(
              body,
              key: ValueKey('feed-body-${item.id}'),
              style: style,
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
              onBodyTap: onOpenDetail,
            ),
            if (showFull)
              Semantics(
                button: true,
                child: GestureDetector(
                  key: ValueKey('feed-full-link-${item.id}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: onOpenDetail,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 2),
                    child: Text(
                      '全文 ›',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: p.accent,
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class FeedMediaItem {
  const FeedMediaItem({
    this.attachmentId,
    this.externalUrl,
    this.label = '图片',
    this.filename = '',
    this.mimeType = '',
  });

  final String? attachmentId;
  final String? externalUrl;
  final String label;
  final String filename;
  final String mimeType;

  bool get isAttachment => attachmentId != null;
}

final _attachmentIdPattern = RegExp(r'^[a-zA-Z0-9_-]+$');

String? _extractAttachmentId(Map<String, dynamic> raw) {
  final url = raw['url']?.toString().trim() ?? '';
  if (url.isEmpty) {
    // Older cached attachments may only have an ID.
    final direct = raw['id']?.toString().trim() ?? '';
    return _attachmentIdPattern.hasMatch(direct) ? direct : null;
  }
  final uri = Uri.tryParse(url);
  if (uri == null) return null;
  if (uri.scheme.isNotEmpty || uri.host.isNotEmpty) return null;
  if (!uri.path.startsWith('/api/v1/attachments/')) return null;
  final rest = uri.path.substring('/api/v1/attachments/'.length).split('/').first;
  return _attachmentIdPattern.hasMatch(rest) ? rest : null;
}

bool _isFeedImage(Map<String, dynamic> raw) {
  final mime = '${raw['mime_type'] ?? ''}'.trim().toLowerCase();
  if (mime.isNotEmpty) return mime.startsWith('image/');
  final kind = '${raw['kind'] ?? ''}'.trim().toLowerCase();
  // Untyped media have historically been shown in the gallery.
  return kind.isEmpty || const {'image', 'photo', 'picture'}.contains(kind);
}

List<AttachmentInfo> extractFeedFileAttachments(List<Map<String, dynamic>> media) {
  final files = <AttachmentInfo>[];
  for (final raw in media) {
    if (_isFeedImage(raw)) continue;
    final id = _extractAttachmentId(raw);
    if (id == null) continue;
    files.add(AttachmentInfo.fromJson({...raw, 'id': id, 'kind': 'file'}));
  }
  return files;
}

List<FeedMediaItem> extractFeedMediaItems(List<Map<String, dynamic>> media) {
  final result = <FeedMediaItem>[];
  for (final raw in media) {
    if (!_isFeedImage(raw)) continue;
    final mime = '${raw['mime_type'] ?? ''}'.trim().toLowerCase();
    final alt = '${raw['alt'] ?? ''}'.trim();
    final filename = '${raw['filename'] ?? ''}'.trim();
    final label = alt.isNotEmpty ? alt : (filename.isNotEmpty ? filename : '图片');
    final attachmentId = _extractAttachmentId(raw);
    if (attachmentId != null) {
      result.add(
        FeedMediaItem(
          attachmentId: attachmentId,
          label: label,
          filename: filename.isNotEmpty ? filename : label,
          mimeType: mime.isNotEmpty ? mime : 'image/png',
        ),
      );
      continue;
    }

    final url = raw['url']?.toString().trim() ?? '';
    if (!isSafeHttpUrl(url)) continue;
    result.add(
      FeedMediaItem(
        externalUrl: url,
        label: label,
        filename: filename.isNotEmpty ? filename : label,
        mimeType: mime,
      ),
    );
  }
  return result;
}

class FeedMediaGallery extends ConsumerWidget {
  const FeedMediaGallery({
    super.key,
    required this.media,
    required this.itemId,
  });

  final List<Map<String, dynamic>> media;
  final int itemId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = extractFeedMediaItems(media);
    if (items.isEmpty) return const SizedBox.shrink();
    if (items.length == 1) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final height = (constraints.maxWidth * 9 / 16).clamp(140.0, 200.0);
          return SizedBox(
            width: double.infinity,
            height: height,
            child: _FeedMediaTile(
              itemId: itemId,
              index: 0,
              item: items[0],
              allItems: items,
            ),
          );
        },
      );
    }
    return SizedBox(
      height: 138,
      child: ListView.separated(
        key: ValueKey('feed-media-strip-$itemId'),
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.zero,
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) => SizedBox(
          width: 138,
          height: 138,
          child: _FeedMediaTile(
            itemId: itemId,
            index: index,
            item: items[index],
            allItems: items,
          ),
        ),
      ),
    );
  }
}

class _FeedMediaTile extends ConsumerWidget {
  const _FeedMediaTile({
    required this.itemId,
    required this.index,
    required this.item,
    required this.allItems,
  });

  final int itemId;
  final int index;
  final FeedMediaItem item;
  final List<FeedMediaItem> allItems;

  Widget _placeholder(BuildContext context, {required bool loading}) {
    final p = context.talaria;
    return Container(
      key: ValueKey('feed-media-placeholder-$itemId-$index'),
      color: p.surfaceSoft,
      alignment: Alignment.center,
      child: loading
          ? SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2, color: p.textSubtle),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.image_not_supported_outlined, size: 24, color: p.textSubtle),
                const SizedBox(height: 4),
                Text(
                  '图片无法加载',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(color: p.textSubtle),
                ),
              ],
            ),
    );
  }

  Widget _frame(Widget child, {VoidCallback? onTap}) {
    return GestureDetector(
      key: ValueKey('feed-media-tile-$itemId-$index'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: SizedBox.expand(child: child),
      ),
    );
  }

  Future<void> _openPreview(BuildContext context) {
    return showImagePreview(
      context,
      [
        for (final current in allItems)
          if (current.attachmentId != null)
            ImagePreviewItem.managed(
              attachmentId: current.attachmentId!,
              semanticLabel: current.label,
              filename: current.filename,
              mimeType: current.mimeType,
            )
          else
            ImagePreviewItem(
              image: NetworkImage(current.externalUrl!),
              semanticLabel: current.label,
            ),
      ],
      initialIndex: index,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (item.attachmentId != null) {
      final source = attachmentBytesProvider(item.attachmentId!);
      return ref.watch(source).when(
            loading: () => _frame(_placeholder(context, loading: true)),
            error: (_, _) => _frame(_placeholder(context, loading: false)),
            data: (bytes) => _frame(
              Image.memory(
                bytes,
                fit: BoxFit.cover,
                cacheWidth: allItems.length == 1 ? 720 : 276,
                semanticLabel: item.label,
                errorBuilder: (_, _, _) => _placeholder(context, loading: false),
              ),
              onTap: () => unawaited(_openPreview(context)),
            ),
          );
    }
    final url = item.externalUrl!;
    return _frame(
      Image.network(
        url,
        fit: BoxFit.cover,
        cacheWidth: allItems.length == 1 ? 720 : 276,
        semanticLabel: item.label,
        loadingBuilder: (context, child, progress) =>
            progress == null ? child : _placeholder(context, loading: true),
        errorBuilder: (_, _, _) => _placeholder(context, loading: false),
      ),
      onTap: () => unawaited(_openPreview(context)),
    );
  }
}

const double feedDwellMinVisibleFraction = 0.6;
const Duration feedDwellDuration = Duration(milliseconds: 1500);

/// Tracks how long an unread feed card stays sufficiently visible in the
/// scroll viewport. Calls [onDwell] once after [feedDwellDuration] of
/// continuous visibility; scrolling away before then cancels the timer.
class FeedDwellTracker extends StatefulWidget {
  const FeedDwellTracker({
    super.key,
    required this.itemId,
    required this.tracking,
    required this.onDwell,
    required this.child,
  });

  final int itemId;
  final bool tracking;
  final ValueChanged<int> onDwell;
  final Widget child;

  @override
  State<FeedDwellTracker> createState() => _FeedDwellTrackerState();
}

class _FeedDwellTrackerState extends State<FeedDwellTracker>
    with WidgetsBindingObserver {
  bool get _canTrack =>
      widget.tracking && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Paused apps may not render another frame before the timer expires.
    _timer?.cancel();
    _timer = null;
    if (state == AppLifecycleState.resumed) {
      _scheduleCheck();
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  final GlobalKey _boxKey = GlobalKey();
  ScrollPosition? _position;
  Timer? _timer;
  bool _checkScheduled = false;
  bool _fired = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (!identical(position, _position)) {
      _position?.removeListener(_scheduleCheck);
      _position = position;
      _position?.addListener(_scheduleCheck);
    }
    _scheduleCheck();
  }

  @override
  void didUpdateWidget(FeedDwellTracker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.itemId != widget.itemId) {
      _timer?.cancel();
      _timer = null;
      _fired = false;
    }
    if (!widget.tracking) {
      _fired = false;
      _timer?.cancel();
      _timer = null;
    } else {
      _scheduleCheck();
    }
  }

  void _scheduleCheck() {
    if (!mounted || !_canTrack || _fired || _checkScheduled) return;
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      if (mounted) _checkVisibility();
    });
  }

  void _checkVisibility() {
    if (!mounted || !_canTrack) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    final box = _boxKey.currentContext?.findRenderObject() as RenderBox?;
    final scrollable = Scrollable.maybeOf(context);
    final viewportBox = scrollable?.context.findRenderObject() as RenderBox?;
    if (box == null ||
        viewportBox == null ||
        !box.hasSize ||
        !viewportBox.hasSize ||
        box.size.height <= 0) {
      return;
    }
    final itemTopLeft = box.localToGlobal(Offset.zero);
    final viewportTopLeft = viewportBox.localToGlobal(Offset.zero);
    final itemRect = itemTopLeft & box.size;
    final viewportRect = viewportTopLeft & viewportBox.size;
    final overlap = itemRect.intersect(viewportRect);
    final visibleHeight = overlap.height > 0 ? overlap.height : 0.0;
    final ratio = visibleHeight / box.size.height;
    if (ratio >= feedDwellMinVisibleFraction) {
      _timer ??= Timer(feedDwellDuration, () {
        _timer = null;
        if (!mounted || !_canTrack || _fired) return;
        _fired = true;
        widget.onDwell(widget.itemId);
      });
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _position?.removeListener(_scheduleCheck);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: _boxKey,
      padding: EdgeInsets.zero,
      child: widget.child,
    );
  }
}

class FeedActionBar extends StatelessWidget {
  const FeedActionBar({
    super.key,
    required this.liked,
    required this.onLike,
    required this.onTalk,
    this.topic,
    this.trailing,
  });

  final bool liked;
  final VoidCallback onLike;
  final VoidCallback onTalk;
  final String? topic;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final cleanTopic = topic?.trim() ?? '';
    return Row(
      children: [
        Tooltip(
          message: liked ? '取消喜欢' : '喜欢',
          child: Semantics(
            button: true,
            child: InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: onLike,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Icon(
                    liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                    size: 19,
                    color: p.danger,
                  ),
                ),
              ),
            ),
          ),
        ),
        Semantics(
          button: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: onTalk,
            child: SizedBox(
              height: 44,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.chat_bubble_outline_rounded,
                      size: 16,
                      color: p.textMuted,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '讨论',
                      style: textTheme.labelMedium?.copyWith(
                        color: p.textMuted,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const Spacer(),
        if (cleanTopic.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Text(
              '#$cleanTopic',
              style: textTheme.labelSmall?.copyWith(
                fontSize: 11,
                color: p.textSubtle,
              ),
            ),
          ),
        if (trailing != null) trailing!,
      ],
    );
  }
}
