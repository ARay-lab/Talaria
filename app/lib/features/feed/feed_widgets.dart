import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/media_cache.dart';
import '../../core/brand.dart';
import '../../core/links.dart';
import '../../core/models.dart';
import '../../core/theme.dart';
import '../chat/image_preview.dart';
import '../chat/markdown_view.dart';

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

enum _TopicCategory {
  health,
  ai,
  tech,
  homelab,
  finance,
  life,
  reading,
  news,
  sport,
  food,
  travel,
  work,
  learn,
  other,
}

_TopicCategory _classifyFeedTopic(String? topic) {
  final value = topic?.trim().toLowerCase() ?? '';
  if (value.isEmpty) return _TopicCategory.other;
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
    return _TopicCategory.health;
  }
  if (hasAny(const ['ai', '人工智能', '大模型', 'llm', '智能'])) {
    return _TopicCategory.ai;
  }
  if (hasAny(const ['tech', '技术', '科技', '编程', 'code', '开发', '工程'])) {
    return _TopicCategory.tech;
  }
  if (hasAny(const ['homelab', 'server', '服务器', '运维', 'infra', 'docker', 'nas', '网络'])) {
    return _TopicCategory.homelab;
  }
  if (hasAny(const ['finance', '金融', '财经', '理财', '投资', '股票', 'money'])) {
    return _TopicCategory.finance;
  }
  if (hasAny(const ['life', '生活', '日常', '家庭', 'home'])) {
    return _TopicCategory.life;
  }
  if (hasAny(const ['reading', '阅读', '读书', 'book'])) {
    return _TopicCategory.reading;
  }
  if (hasAny(const ['news', '资讯', '新闻', '时事'])) {
    return _TopicCategory.news;
  }
  if (hasAny(const ['sport', '运动', '健身', '跑步', '锻炼'])) {
    return _TopicCategory.sport;
  }
  if (hasAny(const ['food', '美食', '饮食', '食谱', 'recipe'])) {
    return _TopicCategory.food;
  }
  if (hasAny(const ['travel', '旅行', '旅游'])) {
    return _TopicCategory.travel;
  }
  if (hasAny(const ['work', '工作', '职场', 'career'])) {
    return _TopicCategory.work;
  }
  if (hasAny(const ['learn', '学习', '课程', 'study'])) {
    return _TopicCategory.learn;
  }
  return _TopicCategory.other;
}

IconData feedTopicIcon(String? topic) {
  return switch (_classifyFeedTopic(topic)) {
    _TopicCategory.health => Icons.spa_outlined,
    _TopicCategory.ai => Icons.auto_awesome_outlined,
    _TopicCategory.tech => Icons.memory_rounded,
    _TopicCategory.homelab => Icons.dns_outlined,
    _TopicCategory.finance => Icons.account_balance_wallet_outlined,
    _TopicCategory.life => Icons.wb_sunny_outlined,
    _TopicCategory.reading => Icons.menu_book_outlined,
    _TopicCategory.news => Icons.newspaper_outlined,
    _TopicCategory.sport => Icons.directions_run_outlined,
    _TopicCategory.food => Icons.restaurant_outlined,
    _TopicCategory.travel => Icons.flight_takeoff_rounded,
    _TopicCategory.work => Icons.work_outline_rounded,
    _TopicCategory.learn => Icons.school_outlined,
    _TopicCategory.other => Icons.auto_stories_outlined,
  };
}

/// Low-saturation topic color pair (foreground, soft background) tuned for
/// light and dark surfaces without shouting over the content.
(Color fg, Color bg) feedTopicColors(
  String? topic,
  TalariaPalette p,
  Brightness brightness,
) {
  final dark = brightness == Brightness.dark;
  return switch (_classifyFeedTopic(topic)) {
    _TopicCategory.health || _TopicCategory.sport => dark
        ? (const Color(0xFF6EE7B7), const Color(0x1E34D399))
        : (const Color(0xFF1F6E50), const Color(0x161F6E50)),
    _TopicCategory.ai => dark
        ? (const Color(0xFFB4A3FF), const Color(0x228466FF))
        : (const Color(0xFF5340B8), const Color(0x145340B8)),
    _TopicCategory.tech || _TopicCategory.homelab => dark
        ? (const Color(0xFF7CC4FA), const Color(0x1E38BDF8))
        : (const Color(0xFF235D9F), const Color(0x14235D9F)),
    _TopicCategory.finance => dark
        ? (const Color(0xFFF3C97A), const Color(0x1EEAB308))
        : (const Color(0xFF8A5A12), const Color(0x168A5A12)),
    _TopicCategory.life || _TopicCategory.food || _TopicCategory.travel => dark
        ? (const Color(0xFFF4A896), const Color(0x1EF97316))
        : (const Color(0xFF964B38), const Color(0x15964B38)),
    _TopicCategory.reading || _TopicCategory.learn => dark
        ? (const Color(0xFF67D5C7), const Color(0x1E14B8A6))
        : (const Color(0xFF1D6B68), const Color(0x151D6B68)),
    _TopicCategory.news || _TopicCategory.work => dark
        ? (const Color(0xFFB6C2DA), const Color(0x1E94A3B8))
        : (const Color(0xFF475569), const Color(0x14475569)),
    _TopicCategory.other => (p.textMuted, p.surfaceSoft),
  };
}

/// Low-saturation topic capsule (icon + topic label) with an adjacent unread
/// indicator dot when unread.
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
    final brightness = Theme.of(context).brightness;
    final (fg, bg) = feedTopicColors(topic, p, brightness);
    final label = topic?.trim().isNotEmpty == true ? topic!.trim() : '动态';

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(feedTopicIcon(topic), size: 13.5, color: fg),
                const SizedBox(width: 5),
                Flexible(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 140),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: fg,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        height: 1.15,
                      ),
                ),
              )),
            ],
          ),
        )),
        if (unread) ...[
          const SizedBox(width: 7),
          Container(
            key: itemId == null ? null : ValueKey('feed-unread-dot-$itemId'),
            width: 7.5,
            height: 7.5,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: important ? p.warning : null,
              gradient: important ? null : TalariaBrandColors.wingGradient,
            ),
          ),
        ],
      ],
    );
  }
}

class FeedSourceLink {
  const FeedSourceLink({
    required this.url,
    required this.title,
    required this.domain,
    required this.displayUrl,
  });

  final String url;
  final String title;
  final String domain;
  final String displayUrl;
}

final _bareHttpUrlPattern = RegExp(r'''https?://[^\s<>"'`)\]]+''');
final _markdownImagePattern = RegExp(r'!\[[^\]]*\]\([^)]*\)');

String _trimTrailingUrlPunctuation(String raw) {
  var value = raw.trim();
  const trailing = '.,;:!?。，；：！？、》」』】）';
  while (value.isNotEmpty) {
    final last = value[value.length - 1];
    if (trailing.contains(last)) {
      value = value.substring(0, value.length - 1);
      continue;
    }
    if (last == ')' &&
        '('.allMatches(value).length < ')'.allMatches(value).length) {
      value = value.substring(0, value.length - 1);
      continue;
    }
    break;
  }
  return value;
}

String _normalizeFeedSourceKey(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return trimmed;
  final scheme = uri.scheme.toLowerCase();
  final host = uri.host.toLowerCase();
  var path = uri.path;
  if (path == '/' || (path.length > 1 && path.endsWith('/'))) {
    path = path.substring(0, path.length - 1);
  }
  return uri.replace(scheme: scheme, host: host, path: path).toString();
}

String _formatFeedSourceDisplayUrl(String rawUrl) {
  final trimmed = rawUrl.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host.isEmpty) return trimmed;
  final host = uri.host.toLowerCase().startsWith('www.')
      ? uri.host.substring(4)
      : uri.host;
  var path = uri.path;
  if (path == '/' || (path.length > 1 && path.endsWith('/'))) {
    path = path.substring(0, path.length - 1);
  }
  return path.isEmpty ? host : '$host$path';
}

/// Collects deduplicated, safe external http/https sources for a feed item by
/// merging [FeedItem.sourceUrls] with inline Markdown links and bare URLs in
/// [FeedItem.contentMd] and [FeedItem.summary]. Prefers inline Markdown link
/// titles when available, falling back to concise `domain/path`.
List<FeedSourceLink> resolveFeedSources(FeedItem item) {
  final inlineTitles = <String, String>{};
  final bodyCandidates = <(String url, String? title)>[];

  void scanMarkdown(String raw) {
    if (raw.trim().isEmpty) return;
    final withoutImages = raw.replaceAll(_markdownImagePattern, ' ');
    for (final token in _parseFeedInlineTokens(withoutImages)) {
      final href = token.href?.trim();
      if (href == null || !isSafeHttpUrl(href)) continue;
      final key = _normalizeFeedSourceKey(href);
      final label = token.text.trim();
      final usableLabel = label.isNotEmpty && _normalizeFeedSourceKey(label) != key
          ? label
          : null;
      if (usableLabel != null) {
        inlineTitles.putIfAbsent(key, () => usableLabel);
      }
      bodyCandidates.add((href, usableLabel));
    }
    for (final match in _bareHttpUrlPattern.allMatches(withoutImages)) {
      final candidate = _trimTrailingUrlPunctuation(match.group(0) ?? '');
      if (isSafeHttpUrl(candidate)) {
        bodyCandidates.add((candidate, null));
      }
    }
  }

  scanMarkdown(item.contentMd);
  scanMarkdown(item.summary);

  final results = <FeedSourceLink>[];
  final seen = <String>{};

  void addSource(String rawUrl, {String? preferredTitle}) {
    final cleaned = rawUrl.trim();
    if (!isSafeHttpUrl(cleaned)) return;
    final key = _normalizeFeedSourceKey(cleaned);
    if (!seen.add(key)) return;
    final domain = feedUrlDomain(cleaned) ?? '';
    final displayUrl = _formatFeedSourceDisplayUrl(cleaned);
    final label = preferredTitle?.trim();
    final title = (label != null && label.isNotEmpty)
        ? label
        : (inlineTitles[key] ?? (displayUrl.isNotEmpty ? displayUrl : cleaned));
    results.add(
      FeedSourceLink(
        url: cleaned,
        title: title,
        domain: domain,
        displayUrl: displayUrl,
      ),
    );
  }

  for (final raw in item.sourceUrls) {
    addSource(raw);
  }
  for (final (url, title) in bodyCandidates) {
    addSource(url, preferredTitle: title);
  }
  return results;
}

/// Resolves the primary external URL for a feed post:
/// 1. First safe http/https URL in [FeedItem.sourceUrls]
/// 2. Fallback: first safe http/https URL inside [FeedItem.contentMd] or [FeedItem.summary]
String? resolveFeedPrimaryUrl(FeedItem item) {
  final sources = resolveFeedSources(item);
  return sources.isEmpty ? null : sources.first.url;
}

/// Shows a minimal bottom sheet listing multiple external sources for a feed post.
Future<void> showFeedSourcesSheet(
  BuildContext context, {
  required List<FeedSourceLink> sources,
  required ValueChanged<String> onSelectUrl,
}) {
  if (sources.isEmpty) return Future<void>.value();
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (sheetContext) {
      final p = sheetContext.talaria;
      final textTheme = Theme.of(sheetContext).textTheme;
      final maxHeight = MediaQuery.sizeOf(sheetContext).height * 0.62;
      return ConstrainedBox(
        key: const ValueKey('feed-sources-sheet'),
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
                child: Text(
                  '相关来源 (${sources.length})',
                  style: textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
              ),
              Divider(height: 1, color: p.hairline),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  itemCount: sources.length,
                  separatorBuilder: (_, _) => Divider(
                    height: 1,
                    indent: 20,
                    endIndent: 20,
                    color: p.hairline,
                  ),
                  itemBuilder: (context, index) {
                    final source = sources[index];
                    return InkWell(
                      key: ValueKey('feed-source-item-$index'),
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        onSelectUrl(source.url);
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    source.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: textTheme.bodyMedium?.copyWith(
                                      color: p.textPrimary,
                                      fontWeight: FontWeight.w600,
                                      height: 1.35,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    source.url,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: textTheme.labelSmall?.copyWith(
                                      color: p.textSubtle,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Icon(
                              Icons.north_east_rounded,
                              size: 16,
                              color: p.textSubtle,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Extracts a concise display domain like `arxiv.org` from a URL.
String? feedUrlDomain(String? rawUrl) {
  if (rawUrl == null || rawUrl.trim().isEmpty) return null;
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null || uri.host.isEmpty) return null;
  final host = uri.host.toLowerCase();
  return host.startsWith('www.') ? host.substring(4) : host;
}

String _prepareFeedMarkdown(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return '';
  text = text.replaceAllMapped(RegExp(r'```[^\n`]*\n([\s\S]*?)```'), (match) => match[1]!.trim());
  text = text.replaceAllMapped(RegExp(r'!\[([^\]]*)\]\([^)]*\)'), (m) => m.group(1) ?? '');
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
  bool interactiveLinks = true,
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
    if (interactiveLinks && href != null && isSafeHttpUrl(href)) {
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
    this.fullMarkdown,
    this.expandAsMarkdown = false,
    this.onExpand,
    this.overflow = TextOverflow.clip,
    this.onBodyTap,
    this.onLinkTap,
  });

  final String data;
  final TextStyle style;
  final int? maxLines;
  final String? fullMarkdown;
  final bool expandAsMarkdown;
  final VoidCallback? onExpand;
  final TextOverflow overflow;
  final VoidCallback? onBodyTap;
  final void Function(String href)? onLinkTap;

  @override
  State<FeedInlineText> createState() => _FeedInlineTextState();
}

class _FeedInlineTextState extends State<FeedInlineText> {
  bool _expanded = false;
  final _recognizers = <TapGestureRecognizer>[];
  List<InlineSpan>? _spans;
  String? _data;
  TextStyle? _style;
  ThemeData? _theme;
  VoidCallback? _onBodyTap;
  void Function(String href)? _onLinkTap;

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  void didUpdateWidget(FeedInlineText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fullMarkdown != widget.fullMarkdown ||
        oldWidget.expandAsMarkdown != widget.expandAsMarkdown ||
        oldWidget.data != widget.data) {
      _expanded = false;
    }
    if (oldWidget.data != widget.data ||
        oldWidget.style != widget.style ||
        oldWidget.onBodyTap != widget.onBodyTap ||
        oldWidget.onLinkTap != widget.onLinkTap) {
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
        _onBodyTap != widget.onBodyTap ||
        _onLinkTap != widget.onLinkTap) {
      _disposeRecognizers();
      _spans = buildFeedInlineSpans(
        context,
        widget.data,
        widget.style,
        recognizers: _recognizers,
        interactiveLinks: widget.fullMarkdown == null || widget.onLinkTap != null,
        onBodyTap: widget.fullMarkdown == null ? widget.onBodyTap : null,
        onLinkTap: widget.onLinkTap,
      );
      _data = widget.data;
      _style = widget.style;
      _theme = theme;
      _onBodyTap = widget.onBodyTap;
      _onLinkTap = widget.onLinkTap;
    }
    final span = TextSpan(style: widget.style, children: _spans);
    final preview = Text.rich(
      span,
      style: widget.style,
      maxLines: _expanded ? null : widget.maxLines,
      overflow: _expanded ? TextOverflow.visible : widget.overflow,
      textAlign: TextAlign.start,
    );
    final full = widget.fullMarkdown;
    if (full == null) return preview;
    return LayoutBuilder(
      builder: (context, constraints) {
        String normalize(String value) =>
            _parseFeedInlineTokens(_prepareFeedMarkdown(value))
                .map((token) => token.text)
                .join()
                .replaceAll(RegExp(r'\s+'), '');
        final extra = normalize(full);
        final hasExtra = extra.isNotEmpty && !normalize(widget.data).contains(extra);
        if (!hasExtra && !widget.expandAsMarkdown) {
          final painter = TextPainter(
            text: span,
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            maxLines: widget.maxLines,
            ellipsis: '…',
          )..layout(maxWidth: constraints.maxWidth);
          final clipped = painter.didExceedMaxLines;
          painter.dispose();
          if (!clipped) {
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onBodyTap,
              child: preview,
            );
          }
        }
        final p = context.talaria;
        void toggle() {
          setState(() => _expanded = !_expanded);
          widget.onBodyTap?.call();
          if (_expanded) widget.onExpand?.call();
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_expanded && widget.expandAsMarkdown)
              MarkdownView(full, baseStyle: widget.style, selectable: true)
            else
              GestureDetector(behavior: HitTestBehavior.opaque, onTap: toggle, child: preview),
            if (_expanded && hasExtra && !widget.expandAsMarkdown)
              Container(
                margin: const EdgeInsets.only(top: 8),
                decoration: BoxDecoration(color: p.surfaceSoft, borderRadius: BorderRadius.circular(12)),
                clipBehavior: Clip.antiAlias,
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    border: Border(left: BorderSide(color: p.accent, width: 2)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('背景补充', style: theme.textTheme.labelSmall?.copyWith(color: p.textSubtle)),
                      const SizedBox(height: 4),
                      MarkdownView(
                        full,
                        baseStyle: widget.style.copyWith(fontSize: 13),
                        selectable: true,
                      ),
                    ],
                  ),
                ),
              ),
            Semantics(
              button: true,
              child: InkWell(
                onTap: toggle,
                child: SizedBox(
                  height: 40,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _expanded ? '收起' : '展开全文',
                      style: theme.textTheme.labelMedium?.copyWith(color: p.accent),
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

class FeedBodySection extends StatelessWidget {
  const FeedBodySection({super.key, required this.item, this.onTapBody, this.onExpand, this.onLinkTap});

  final FeedItem item;
  final VoidCallback? onTapBody;
  final VoidCallback? onExpand;
  final void Function(String href)? onLinkTap;

  @override
  Widget build(BuildContext context) {
    final body = feedDisplayBody(item);
    final full = item.contentMd.trim().isEmpty ? item.summary.trim() : item.contentMd.trim();
    if (full.isEmpty) return const SizedBox.shrink();
    final p = context.talaria;
    final style = (Theme.of(context).textTheme.bodyMedium ?? const TextStyle()).copyWith(
      fontSize: 14.5,
      height: 1.58,
      color: p.textMuted,
    );
    return FeedInlineText(
      body,
      key: ValueKey('feed-body-${item.id}'),
      style: style,
      fullMarkdown: full,
      // Inline previews lose the fence, language and code formatting even on short posts.
      expandAsMarkdown:
          item.summary.trim().isEmpty &&
          RegExp(r'^ {0,3}(?:`{3,}|~{3,})', multiLine: true).hasMatch(full),
      onExpand: onExpand,
      maxLines: 6,
      overflow: TextOverflow.ellipsis,
      onBodyTap: onTapBody,
      onLinkTap: onLinkTap,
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

class FeedMediaGallery extends StatefulWidget {
  const FeedMediaGallery({super.key, required this.media, required this.itemId});

  final List<Map<String, dynamic>> media;
  final int itemId;

  @override
  State<FeedMediaGallery> createState() => _FeedMediaGalleryState();
}

class _FeedMediaGalleryState extends State<FeedMediaGallery> {
  final _failed = <String>{};

  void _hide(String url) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_failed.contains(url)) setState(() => _failed.add(url));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    final itemId = widget.itemId;
    final items = extractFeedMediaItems(widget.media)
        .where((item) => item.attachmentId != null || !_failed.contains(item.externalUrl))
        .toList();
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(padding: const EdgeInsets.only(top: 10), child: _gallery(items, itemId));
  }

  Widget _gallery(List<FeedMediaItem> items, int itemId) {
    if (items.length == 1) {
      return AspectRatio(
        aspectRatio: 16 / 9,
        child: _FeedMediaTile(
          onFailure: _hide,
          itemId: itemId,
          index: 0,
          item: items[0],
          allItems: items,
          borderRadius: 14,
        ),
      );
    }
    final columns = items.length == 2 ? 2 : 3;
    return GridView.builder(
      key: ValueKey('feed-media-grid-$itemId'),
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      itemCount: items.length,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: 6,
        crossAxisSpacing: 6,
        childAspectRatio: 1.0,
      ),
      itemBuilder: (context, index) => _FeedMediaTile(
        onFailure: _hide,
        itemId: itemId,
        index: index,
        item: items[index],
        allItems: items,
        borderRadius: 11,
      ),
    );
  }
}

class _FeedMediaTile extends ConsumerWidget {
  final ValueChanged<String> onFailure;
  const _FeedMediaTile({
    required this.onFailure,
    required this.itemId,
    required this.index,
    required this.item,
    required this.allItems,
    required this.borderRadius,
  });

  final int itemId;
  final int index;
  final FeedMediaItem item;
  final List<FeedMediaItem> allItems;
  final double borderRadius;

  Widget _placeholder(BuildContext context, {required bool loading}) {
    final p = context.talaria;
    return Container(
      key: ValueKey('feed-media-placeholder-$itemId-$index'),
      color: p.surfaceSoft,
      alignment: Alignment.center,
      child: loading
          ? SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2, color: p.textSubtle),
            )
          : Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => ref.invalidate(attachmentBytesProvider(item.attachmentId!)),
                child: const Text('点按重试', maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
    );
  }

  Widget _frame(BuildContext context, Widget child, {VoidCallback? onTap}) {
    final p = context.talaria;
    return GestureDetector(
      key: ValueKey('feed-media-tile-$itemId-$index'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(color: p.hairline),
        ),
        clipBehavior: Clip.antiAlias,
        child: SizedBox.expand(child: child),
      ),
    );
  }

  Future<void> _openPreview(BuildContext context) {
    return showImagePreview(context, [
      for (final current in allItems)
        if (current.attachmentId != null)
          ImagePreviewItem.managed(
            attachmentId: current.attachmentId!,
            semanticLabel: current.label,
            filename: current.filename,
            mimeType: current.mimeType,
          )
        else
          ImagePreviewItem(image: DiskNetworkImage(current.externalUrl!), semanticLabel: current.label),
    ], initialIndex: index);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (item.attachmentId != null) {
      final source = attachmentBytesProvider(item.attachmentId!);
      return ref
          .watch(source)
          .when(
            loading: () => _frame(context, _placeholder(context, loading: true)),
            error: (_, _) => _frame(context, _placeholder(context, loading: false)),
            data: (bytes) => _frame(
              context,
              Image.memory(
                bytes,
                fit: BoxFit.cover,
                cacheWidth: allItems.length == 1 ? 720 : 320,
                semanticLabel: item.label,
                errorBuilder: (_, _, _) => _placeholder(context, loading: false),
              ),
              onTap: () => unawaited(_openPreview(context)),
            ),
          );
    }
    final url = item.externalUrl!;
    return _frame(
      context,
      Image(
        image: ResizeImage.resizeIfNeeded(allItems.length == 1 ? 720 : 320, null, DiskNetworkImage(url)),
        fit: BoxFit.cover,
        semanticLabel: item.label,
        loadingBuilder: (context, child, progress) =>
            progress == null ? child : _placeholder(context, loading: true),
        errorBuilder: (_, _, _) {
          onFailure(url);
          return const SizedBox.shrink();
        },
      ),
      onTap: () => unawaited(_openPreview(context)),
    );
  }
}

const double feedDwellMinVisibleFraction = 0.6;
const Duration feedDwellDuration = Duration(milliseconds: 1500);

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
    this.itemId,
    this.sourceLabel,
    this.onOpenSource,
  });

  final bool liked;
  final VoidCallback onLike;
  final VoidCallback onTalk;
  final int? itemId;
  final String? sourceLabel;
  final VoidCallback? onOpenSource;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final label = sourceLabel?.trim() ?? '';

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
                width: 40,
                height: 40,
                child: Center(
                  child: Icon(
                    liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                    size: 18,
                    color: liked ? p.danger : p.textSubtle,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 2),
        Semantics(
          button: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: onTalk,
            child: SizedBox(
              height: 40,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.chat_bubble_outline_rounded, size: 15.5, color: p.textSubtle),
                    const SizedBox(width: 5),
                    Text(
                      '聊聊',
                      style: textTheme.labelMedium?.copyWith(
                        color: p.textMuted,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (label.isNotEmpty)
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: Semantics(
                button: onOpenSource != null,
                child: InkWell(
                  key: itemId == null ? null : ValueKey('feed-source-domain-$itemId'),
                  borderRadius: BorderRadius.circular(999),
                  onTap: onOpenSource,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                    child: Text(
                      '$label ↗',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.labelSmall?.copyWith(
                        fontSize: 11.5,
                        color: p.textSubtle,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
