import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import '../../core/links.dart';
import '../../core/theme.dart';
import 'image_preview.dart';

class MarkdownView extends StatelessWidget {
  const MarkdownView(
    this.data, {
    super.key,
    this.baseStyle,
    this.compact = false,
    this.selectable = false,
    this.onUserBubble = false,
    this.onQuote,
    this.onCopyAll,
    this.onSelectionChanged,
  });

  final String data;
  final TextStyle? baseStyle;
  final bool compact;
  final bool selectable;
  final bool onUserBubble;
  final VoidCallback? onQuote;
  final VoidCallback? onCopyAll;
  final ValueChanged<bool>? onSelectionChanged;

  @override
  Widget build(BuildContext context) {
    if (data.trim().isEmpty) return const SizedBox.shrink();
    final document = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    );
    final nodes = document.parse(data);
    final style = baseStyle ?? Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: _buildBlocks(
        context,
        nodes,
        style,
        compact: compact,
        onUserBubble: onUserBubble,
      ),
    );
    if (!selectable) return content;
    if (SelectionContainer.maybeOf(context) != null) return content;
    final hasCustomActions = onQuote != null || onCopyAll != null;
    return SelectionArea(
      onSelectionChanged: onSelectionChanged == null
          ? null
          : (selected) => onSelectionChanged!(
                selected != null && selected.plainText.isNotEmpty,
              ),
      contextMenuBuilder: (context, state) {
        if (!hasCustomActions) {
          return AdaptiveTextSelectionToolbar.selectableRegion(
            selectableRegionState: state,
          );
        }
        return AdaptiveTextSelectionToolbar.buttonItems(
          anchors: state.contextMenuAnchors,
          buttonItems: [
            ...state.contextMenuButtonItems,
            if (onQuote != null)
              ContextMenuButtonItem(
                label: '引用并回复',
                onPressed: () {
                  ContextMenuController.removeAny();
                  onQuote!();
                },
              ),
            if (onCopyAll != null)
              ContextMenuButtonItem(
                label: '复制全文',
                onPressed: () {
                  ContextMenuController.removeAny();
                  onCopyAll!();
                },
              ),
          ],
        );
      },
      child: content,
    );
  }
}

const _inlineTags = <String>{
  'a',
  'strong',
  'b',
  'em',
  'i',
  'del',
  's',
  'code',
  'br',
  'img',
  'span',
};

bool _isInlineNode(md.Node node) {
  if (node is md.Text) return true;
  if (node is md.Element) return _inlineTags.contains(node.tag);
  return false;
}

List<Widget> _buildBlocks(
  BuildContext context,
  List<md.Node> nodes,
  TextStyle style, {
  bool compact = false,
  bool onUserBubble = false,
}) {
  final widgets = <Widget>[];
  final inlineBuffer = <md.Node>[];
  final p = context.talaria;

  void flushInline() {
    if (inlineBuffer.isEmpty) return;
    final hasContent = inlineBuffer.any(
      (n) => n is! md.Text || n.text.trim().isNotEmpty,
    );
    if (hasContent) {
      final spans = _inlineSpans(
        context,
        List<md.Node>.of(inlineBuffer),
        style,
        onUserBubble: onUserBubble,
      );
      if (spans.isNotEmpty) {
        widgets.add(
          Padding(
            padding: EdgeInsets.only(bottom: compact ? 4 : 8),
            child: _RichParagraph(spans: spans),
          ),
        );
      }
    }
    inlineBuffer.clear();
  }

  for (final node in nodes) {
    if (_isInlineNode(node)) {
      inlineBuffer.add(node);
      continue;
    }
    if (node is! md.Element) continue;
    final tag = node.tag;
    if (tag == 'input') {
      continue;
    }
    flushInline();

    if (RegExp(r'^h[1-6]$').hasMatch(tag)) {
      final level = int.tryParse(tag.substring(1)) ?? 2;
      final size = switch (level) {
        1 => 20.5,
        2 => 18.0,
        3 => 16.5,
        _ => 15.5,
      };
      widgets.add(
        Padding(
          padding: EdgeInsets.only(top: compact ? 4 : 8, bottom: 6),
          child: _RichParagraph(
            spans: _inlineSpans(
              context,
              _childrenOf(node),
              style.copyWith(
                fontSize: size,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.25,
                height: 1.28,
              ),
              onUserBubble: onUserBubble,
            ),
          ),
        ),
      );
    } else if (tag == 'p') {
      final children = _childrenOf(node);
      final standaloneImages = _extractStandaloneImages(children);
      if (standaloneImages != null) {
        widgets.add(
          SelectionContainer.disabled(
            child: Padding(
              padding: EdgeInsets.only(bottom: compact ? 6 : 10),
              child: _MarkdownImageGroup(
                images: standaloneImages,
                onUserBubble: onUserBubble,
              ),
            ),
          ),
        );
      } else {
        widgets.add(
          Padding(
            padding: EdgeInsets.only(bottom: compact ? 4 : 8),
            child: _RichParagraph(
              spans: _inlineSpans(
                context,
                children,
                style,
                onUserBubble: onUserBubble,
              ),
            ),
          ),
        );
      }
    } else if (tag == 'pre') {
      final codeElement =
          _childrenOf(node).whereType<md.Element>().where((e) => e.tag == 'code').firstOrNull;
      final code = (codeElement ?? node).textContent.replaceFirst(RegExp(r'\n$'), '');
      var language = '';
      if (codeElement != null) {
        final cls = codeElement.attributes['class'] ?? '';
        if (cls.startsWith('language-')) language = cls.substring(9);
      }
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: CodeBlockView(
            code: code,
            language: language,
          ),
        ),
      );
    } else if (tag == 'blockquote') {
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
            decoration: BoxDecoration(
              color: onUserBubble
                  ? p.elevated.withValues(alpha: 0.34)
                  : p.surfaceSoft.withValues(alpha: 0.6),
              borderRadius: const BorderRadius.horizontal(right: Radius.circular(10)),
              border: Border(
                left: BorderSide(
                  color: onUserBubble ? p.userBubbleText.withValues(alpha: 0.55) : p.accent,
                  width: 3,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: _buildBlocks(
                context,
                _childrenOf(node),
                style.copyWith(
                  color: onUserBubble ? p.userBubbleText.withValues(alpha: 0.85) : p.textMuted,
                ),
                compact: compact,
                onUserBubble: onUserBubble,
              ),
            ),
          ),
        ),
      );
    } else if (tag == 'ul' || tag == 'ol') {
      final items = _childrenOf(node).whereType<md.Element>().where((e) => e.tag == 'li').toList();
      final children = <Widget>[];
      final bulletColor = onUserBubble ? p.userBubbleText.withValues(alpha: 0.85) : p.accent;
      for (var i = 0; i < items.length; i++) {
        final itemChildren = _childrenOf(items[i]);
        final checkbox = _findLeadingCheckbox(itemChildren);
        children.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 22,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: checkbox != null
                        ? Icon(
                            checkbox
                                ? Icons.check_box_rounded
                                : Icons.check_box_outline_blank_rounded,
                            size: 16,
                            color: bulletColor,
                          )
                        : Text(
                            tag == 'ol' ? '${i + 1}.' : '•',
                            style: style.copyWith(
                              color: bulletColor,
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: _buildBlocks(
                      context,
                      itemChildren,
                      style,
                      compact: true,
                      onUserBubble: onUserBubble,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      }
      widgets.add(
        Padding(
          padding: EdgeInsets.only(bottom: compact ? 4 : 6),
          child: Column(mainAxisSize: MainAxisSize.min, children: children),
        ),
      );
    } else if (tag == 'table') {
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _MarkdownTable(
            element: node,
            baseStyle: style.copyWith(color: p.textPrimary),
          ),
        ),
      );
    } else if (tag == 'hr') {
      widgets.add(
        Divider(
          height: 20,
          color: onUserBubble ? p.userBubbleText.withValues(alpha: 0.25) : p.hairline,
        ),
      );
    } else {
      final nested = _buildBlocks(
        context,
        _childrenOf(node),
        style,
        compact: compact,
        onUserBubble: onUserBubble,
      );
      if (nested.isNotEmpty) {
        widgets.addAll(nested);
      } else if (node.textContent.trim().isNotEmpty) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: _RichParagraph(
              spans: _inlineSpans(
                context,
                _childrenOf(node),
                style,
                onUserBubble: onUserBubble,
              ),
            ),
          ),
        );
      }
    }
  }
  flushInline();
  return widgets;
}

bool? _findLeadingCheckbox(List<md.Node> nodes) {
  for (final n in nodes) {
    if (n is md.Element) {
      if (n.tag == 'input' && n.attributes['type'] == 'checkbox') {
        return n.attributes.containsKey('checked') && n.attributes['checked'] != 'false';
      }
      if (n.tag == 'p') {
        final inner = _findLeadingCheckbox(_childrenOf(n));
        if (inner != null) return inner;
      }
      break;
    }
  }
  return null;
}

class _RichParagraph extends StatefulWidget {
  const _RichParagraph({required this.spans});

  final List<InlineSpan> spans;

  @override
  State<_RichParagraph> createState() => _RichParagraphState();
}

class _RichParagraphState extends State<_RichParagraph> {
  void _release(List<InlineSpan> spans) {
    for (final span in spans.whereType<TextSpan>()) {
      span.recognizer?.dispose();
    }
  }

  @override
  void didUpdateWidget(_RichParagraph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.spans, widget.spans)) _release(oldWidget.spans);
  }

  @override
  void dispose() {
    _release(widget.spans);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Text.rich(TextSpan(children: widget.spans));
  }
}

List<InlineSpan> _inlineSpans(
  BuildContext context,
  List<md.Node> nodes,
  TextStyle style, {
  bool onUserBubble = false,
}) {
  final p = context.talaria;
  final spans = <InlineSpan>[];
  for (final node in nodes) {
    if (node is md.Text) {
      if (node.text.isNotEmpty) spans.add(TextSpan(text: node.text, style: style));
      continue;
    }
    if (node is! md.Element) continue;
    switch (node.tag) {
      case 'strong':
        spans.addAll(
          _inlineSpans(
            context,
            _childrenOf(node),
            style.copyWith(fontWeight: FontWeight.w700),
            onUserBubble: onUserBubble,
          ),
        );
      case 'em':
        spans.addAll(
          _inlineSpans(
            context,
            _childrenOf(node),
            style.copyWith(fontStyle: FontStyle.italic),
            onUserBubble: onUserBubble,
          ),
        );
      case 'del':
        spans.addAll(
          _inlineSpans(
            context,
            _childrenOf(node),
            style.copyWith(decoration: TextDecoration.lineThrough),
            onUserBubble: onUserBubble,
          ),
        );
      case 'code':
        spans.add(
          TextSpan(
            text: ' ${node.textContent} ',
            style: style.copyWith(
              fontFamily: 'monospace',
              fontSize: (style.fontSize ?? 14) * 0.88,
              color: onUserBubble ? p.userBubbleText : p.accent,
              backgroundColor:
                  onUserBubble ? p.elevated.withValues(alpha: 0.45) : p.accentSoft,
            ),
          ),
        );
      case 'a':
        final href = node.attributes['href'] ?? '';
        final linkColor = onUserBubble ? p.userBubbleText : p.accent;
        final linkStyle = style.copyWith(
          color: linkColor,
          decoration: TextDecoration.underline,
          decorationColor: linkColor.withValues(alpha: 0.6),
        );
        final recognizer = TapGestureRecognizer()..onTap = () => openWebLink(context, href);
        spans.add(TextSpan(text: node.textContent, style: linkStyle, recognizer: recognizer));
      case 'br':
        spans.add(const TextSpan(text: '\n'));
      case 'img':
        final src = (node.attributes['src'] ?? '').trim();
        final alt = (node.attributes['alt'] ?? '').trim();
        final attachmentId = _extractManagedAttachmentId(src);
        if (attachmentId != null || isSafeHttpUrl(src)) {
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: SelectionContainer.disabled(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: _MarkdownImage(
                    src: src,
                    alt: alt.isEmpty ? '图片' : alt,
                    onUserBubble: onUserBubble,
                  ),
                ),
              ),
            ),
          );
        } else {
          final fallback = alt.isEmpty ? '图片' : alt;
          spans.add(
            TextSpan(
              text: '[$fallback]',
              style: style.copyWith(color: onUserBubble ? p.userBubbleText : p.accent),
            ),
          );
        }
      case 'input':
        break;
      default:
        spans.addAll(
          _inlineSpans(
            context,
            _childrenOf(node),
            style,
            onUserBubble: onUserBubble,
          ),
        );
    }
  }
  return spans;
}

class _MarkdownTable extends StatelessWidget {
  const _MarkdownTable({
    required this.element,
    required this.baseStyle,
  });

  final md.Element element;
  final TextStyle baseStyle;

  @override
  Widget build(BuildContext context) {
    final rows = <({bool header, List<md.Element> cells})>[];
    void walk(md.Node node) {
      if (node is! md.Element) return;
      if (node.tag == 'tr') {
        final cells = _childrenOf(node)
            .whereType<md.Element>()
            .where((e) => e.tag == 'th' || e.tag == 'td')
            .toList();
        if (cells.isNotEmpty) {
          rows.add((header: cells.any((c) => c.tag == 'th'), cells: cells));
        }
        return;
      }
      for (final child in _childrenOf(node)) {
        walk(child);
      }
    }

    walk(element);
    if (rows.isEmpty) return const SizedBox.shrink();
    final headerRow = rows.first;
    final body = rows.length > 1 ? rows.sublist(1) : <({bool header, List<md.Element> cells})>[];
    final columns = rows.map((r) => r.cells.length).fold<int>(0, (a, b) => a > b ? a : b);
    final table = _buildTable(context, headerRow.cells, body, columns);
    final p = context.talaria;

    return Container(
      decoration: BoxDecoration(
        color: p.elevated,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectionContainer.disabled(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 4, 0),
              child: Row(
                children: [
                  Text(
                    '表格',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: p.textSubtle,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '全屏查看表格',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.fullscreen_rounded, size: 19, color: p.textMuted),
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => Scaffold(
                            appBar: AppBar(title: const Text('表格')),
                            body: SafeArea(
                              child: SelectionArea(
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.all(16),
                                  child: SingleChildScrollView(
                                    scrollDirection: Axis.horizontal,
                                    child: _buildTable(context, headerRow.cells, body, columns),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            child: table,
          ),
        ],
      ),
    );
  }

  Widget _buildTable(
    BuildContext context,
    List<md.Element> headers,
    List<({bool header, List<md.Element> cells})> body,
    int columns,
  ) {
    final p = context.talaria;
    final cellStyle = baseStyle.copyWith(fontSize: (baseStyle.fontSize ?? 14) * 0.9);
    return DataTable(
      headingRowHeight: 38,
      dataRowMinHeight: 36,
      dataRowMaxHeight: 72,
      horizontalMargin: 10,
      columnSpacing: 20,
      dividerThickness: 0.7,
      headingRowColor: WidgetStatePropertyAll(p.surfaceSoft),
      columns: [
        for (var i = 0; i < columns; i++)
          DataColumn(
            label: i < headers.length
                ? _RichParagraph(
                    spans: _inlineSpans(
                      context,
                      _childrenOf(headers[i]),
                      cellStyle.copyWith(fontWeight: FontWeight.w700),
                    ),
                  )
                : const Text(''),
          ),
      ],
      rows: [
        for (final row in body)
          DataRow(
            cells: [
              for (var i = 0; i < columns; i++)
                DataCell(
                  i < row.cells.length
                      ? _RichParagraph(
                          spans: _inlineSpans(context, _childrenOf(row.cells[i]), cellStyle),
                        )
                      : const Text(''),
                ),
            ],
          ),
      ],
    );
  }
}

class CodeBlockView extends StatefulWidget {
  const CodeBlockView({
    super.key,
    required this.code,
    this.language = '',
    this.onQuote,
    this.onCopyAll,
  });

  final String code;
  final String language;
  final VoidCallback? onQuote;
  final VoidCallback? onCopyAll;

  @override
  State<CodeBlockView> createState() => _CodeBlockViewState();
}

class _CodeBlockViewState extends State<CodeBlockView> {
  bool _wrap = false;
  bool _copied = false;
  Timer? _copiedTimer;

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final code = widget.code;
    final codeWidget = Text.rich(
      TextSpan(
        style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5, height: 1.52),
        children: _highlight(code, p),
      ),
    );
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: p.codeSurface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectionContainer.disabled(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 4, 0),
              child: Row(
                children: [
                  Text(
                    widget.language.isEmpty ? 'code' : widget.language,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: p.textSubtle,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: _wrap ? '取消自动换行' : '自动换行',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.wrap_text_rounded,
                      size: 18,
                      color: _wrap ? p.accent : p.textSubtle,
                    ),
                    onPressed: () => setState(() => _wrap = !_wrap),
                  ),
                  IconButton(
                    tooltip: '复制代码',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      _copied ? Icons.check_rounded : Icons.copy_rounded,
                      size: 17,
                      color: _copied ? p.success : p.textSubtle,
                    ),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: code));
                      if (!mounted) return;
                      setState(() => _copied = true);
                      _copiedTimer?.cancel();
                      _copiedTimer = Timer(const Duration(seconds: 2), () {
                        if (mounted) setState(() => _copied = false);
                      });
                    },
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
            child: _wrap
                ? codeWidget
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: codeWidget,
                  ),
          ),
        ],
      ),
    );
  }

  List<InlineSpan> _highlight(String source, TalariaPalette p) {
    final spans = <InlineSpan>[];
    final pattern = RegExp(
      r'''(//[^\n]*|#[^\n]*)|("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')|\b(def|class|return|if|else|for|while|import|from|async|await|final|const|var|function|let|true|false|null|None|True|False|fn|pub|struct|enum|match|try|catch|throw)\b|\b\d+(?:\.\d+)?\b''',
      multiLine: true,
    );
    var index = 0;
    for (final match in pattern.allMatches(source)) {
      if (match.start > index) {
        spans.add(
          TextSpan(
            text: source.substring(index, match.start),
            style: TextStyle(color: p.textPrimary),
          ),
        );
      }
      final text = match.group(0)!;
      Color color;
      if (match.group(1) != null) {
        color = p.textSubtle;
      } else if (match.group(2) != null) {
        color = p.codeString;
      } else if (match.group(3) != null) {
        color = p.codeKeyword;
      } else {
        color = p.codeNumber;
      }
      spans.add(
        TextSpan(
          text: text,
          style: TextStyle(
            color: color,
            fontWeight: match.group(3) != null ? FontWeight.w600 : null,
          ),
        ),
      );
      index = match.end;
    }
    if (index < source.length) {
      spans.add(
        TextSpan(
          text: source.substring(index),
          style: TextStyle(color: p.textPrimary),
        ),
      );
    }
    return spans;
  }
}

List<md.Node> _childrenOf(md.Node node) =>
    node is md.Element ? (node.children ?? const <md.Node>[]) : const <md.Node>[];

final _managedAttachmentIdRegex = RegExp(r'^[a-zA-Z0-9_-]+$');

String? _extractManagedAttachmentId(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.scheme.isNotEmpty || uri.host.isNotEmpty) return null;
  if (!uri.path.startsWith('/api/v1/attachments/')) return null;
  final id = uri.path.substring('/api/v1/attachments/'.length).split('/').first;
  return _managedAttachmentIdRegex.hasMatch(id) ? id : null;
}

class _MarkdownImageSpec {
  const _MarkdownImageSpec({required this.src, required this.alt});
  final String src;
  final String alt;

  String? get attachmentId => _extractManagedAttachmentId(src);
  bool get isSupported => attachmentId != null || isSafeHttpUrl(src);
}

List<_MarkdownImageSpec>? _extractStandaloneImages(List<md.Node> children) {
  final images = <_MarkdownImageSpec>[];
  for (final child in children) {
    if (child is md.Text) {
      if (child.text.trim().isNotEmpty) return null;
    } else if (child is md.Element && child.tag == 'img') {
      final src = (child.attributes['src'] ?? '').trim();
      final alt = (child.attributes['alt'] ?? '').trim();
      final spec = _MarkdownImageSpec(src: src, alt: alt.isEmpty ? '图片' : alt);
      if (!spec.isSupported) return null;
      images.add(spec);
    } else if (child is md.Element && child.tag == 'br') {
      continue;
    } else {
      return null;
    }
  }
  return images.isEmpty ? null : images;
}

class _MarkdownImageGroup extends StatelessWidget {
  const _MarkdownImageGroup({
    required this.images,
    required this.onUserBubble,
  });

  final List<_MarkdownImageSpec> images;
  final bool onUserBubble;

  @override
  Widget build(BuildContext context) {
    if (images.length == 1) {
      return _MarkdownImage(
        src: images.first.src,
        alt: images.first.alt,
        onUserBubble: onUserBubble,
        allImages: images,
        index: 0,
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (var i = 0; i < images.length; i++)
          _MarkdownImage(
            src: images[i].src,
            alt: images[i].alt,
            onUserBubble: onUserBubble,
            allImages: images,
            index: i,
            maxWidth: 148,
            maxHeight: 148,
          ),
      ],
    );
  }
}

class _MarkdownImage extends StatelessWidget {
  const _MarkdownImage({
    required this.src,
    required this.alt,
    required this.onUserBubble,
    this.allImages,
    this.index = 0,
    this.maxWidth = 280,
    this.maxHeight = 240,
  });

  final String src;
  final String alt;
  final bool onUserBubble;
  final List<_MarkdownImageSpec>? allImages;
  final int index;
  final double maxWidth;
  final double maxHeight;

  bool _hasProviderScope(BuildContext context) {
    try {
      ProviderScope.containerOf(context, listen: false);
      return true;
    } catch (_) {
      return false;
    }
  }

  List<ImagePreviewItem> _previewItems({Uint8List? loadedBytes}) {
    final specs = allImages ?? [_MarkdownImageSpec(src: src, alt: alt)];
    return [
      for (var i = 0; i < specs.length; i++)
        if (specs[i].attachmentId != null)
          if (i == index && loadedBytes != null)
            ImagePreviewItem(
              image: MemoryImage(loadedBytes),
              semanticLabel: specs[i].alt,
              bytes: loadedBytes,
              filename: specs[i].alt,
              mimeType: 'image/png',
              fallbackName: 'attachment_${specs[i].attachmentId}',
            )
          else
            ImagePreviewItem.managed(
              attachmentId: specs[i].attachmentId!,
              semanticLabel: specs[i].alt,
              filename: specs[i].alt,
              mimeType: 'image/png',
            )
        else
          ImagePreviewItem(
            image: NetworkImage(specs[i].src),
            semanticLabel: specs[i].alt,
          ),
    ];
  }

  Widget _placeholder(BuildContext context, {required bool loading}) {
    final p = context.talaria;
    return Container(
      constraints: BoxConstraints(
        minWidth: 120,
        maxWidth: maxWidth,
        minHeight: loading ? 110 : 52,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: onUserBubble ? p.elevated.withValues(alpha: 0.42) : p.surfaceSoft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.hairline),
      ),
      child: loading
          ? const Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.broken_image_outlined,
                  size: 18,
                  color: onUserBubble ? p.userBubbleText : p.textSubtle,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    alt.isEmpty ? '图片无法加载' : alt,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: onUserBubble ? p.userBubbleText : p.textMuted,
                        ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _frame(BuildContext context, Widget child, {VoidCallback? onTap}) {
    final p = context.talaria;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: p.hairline),
            ),
            clipBehavior: Clip.antiAlias,
            child: child,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final attachmentId = _extractManagedAttachmentId(src);
    if (attachmentId != null) {
      if (!_hasProviderScope(context)) {
        return _placeholder(context, loading: false);
      }
      return Consumer(
        builder: (context, ref, _) {
          final asyncBytes = ref.watch(attachmentBytesProvider(attachmentId));
          return asyncBytes.when(
            loading: () => _placeholder(context, loading: true),
            error: (_, _) => _placeholder(context, loading: false),
            data: (bytes) => _frame(
              context,
              Image.memory(
                bytes,
                fit: BoxFit.cover,
                semanticLabel: alt,
                errorBuilder: (_, _, _) => _placeholder(context, loading: false),
              ),
              onTap: () => unawaited(
                showImagePreview(
                  context,
                  _previewItems(loadedBytes: bytes),
                  initialIndex: index,
                ),
              ),
            ),
          );
        },
      );
    }

    if (!isSafeHttpUrl(src)) {
      return _placeholder(context, loading: false);
    }

    return _frame(
      context,
      Image.network(
        src,
        fit: BoxFit.cover,
        semanticLabel: alt,
        loadingBuilder: (context, child, progress) =>
            progress == null ? child : _placeholder(context, loading: true),
        errorBuilder: (_, _, _) => _placeholder(context, loading: false),
      ),
      onTap: _hasProviderScope(context)
          ? () => unawaited(
                showImagePreview(
                  context,
                  _previewItems(),
                  initialIndex: index,
                ),
              )
          : null,
    );
  }
}
