import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import '../../core/links.dart';
import '../../core/theme.dart';

class MarkdownView extends StatelessWidget {
  const MarkdownView(
    this.data, {
    super.key,
    this.baseStyle,
    this.compact = false,
    this.onQuote,
    this.onCopyAll,
  });

  final String data;
  final TextStyle? baseStyle;
  final bool compact;
  final VoidCallback? onQuote;
  final VoidCallback? onCopyAll;

  @override
  Widget build(BuildContext context) {
    if (data.trim().isEmpty) return const SizedBox.shrink();
    final document = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored);
    final nodes = document.parse(data);
    final style = baseStyle ?? Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: _buildBlocks(
        context,
        nodes,
        style,
        compact: compact,
        onQuote: onQuote,
        onCopyAll: onCopyAll,
      ),
    );
  }
}

List<Widget> _buildBlocks(
  BuildContext context,
  List<md.Node> nodes,
  TextStyle style, {
  bool compact = false,
  VoidCallback? onQuote,
  VoidCallback? onCopyAll,
}) {
  final widgets = <Widget>[];
  final p = context.talaria;
  for (final node in nodes) {
    if (node is md.Text) {
      final text = node.text.trim();
      if (text.isNotEmpty) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _SelectableParagraph(
              spans: [TextSpan(text: node.text, style: style)],
              onQuote: onQuote,
              onCopyAll: onCopyAll,
            ),
          ),
        );
      }
      continue;
    }
    if (node is! md.Element) continue;
    final tag = node.tag;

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
          child: _SelectableParagraph(
            spans: _inlineSpans(
              context,
              _childrenOf(node),
              style.copyWith(
                fontSize: size,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.25,
                height: 1.28,
              ),
            ),
            onQuote: onQuote,
            onCopyAll: onCopyAll,
          ),
        ),
      );
    } else if (tag == 'p') {
      widgets.add(
        Padding(
          padding: EdgeInsets.only(bottom: compact ? 4 : 8),
          child: _SelectableParagraph(
            spans: _inlineSpans(context, _childrenOf(node), style),
            onQuote: onQuote,
            onCopyAll: onCopyAll,
          ),
        ),
      );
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
            onQuote: onQuote,
            onCopyAll: onCopyAll,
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
              color: p.surfaceSoft.withValues(alpha: 0.6),
              borderRadius: const BorderRadius.horizontal(right: Radius.circular(10)),
              border: Border(left: BorderSide(color: p.accent, width: 3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: _buildBlocks(
                context,
                _childrenOf(node),
                style.copyWith(color: p.textMuted),
                compact: compact,
                onQuote: onQuote,
                onCopyAll: onCopyAll,
              ),
            ),
          ),
        ),
      );
    } else if (tag == 'ul' || tag == 'ol') {
      final items = _childrenOf(node).whereType<md.Element>().where((e) => e.tag == 'li').toList();
      final children = <Widget>[];
      for (var i = 0; i < items.length; i++) {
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
                    child: Text(
                      tag == 'ol' ? '${i + 1}.' : '•',
                      style: style.copyWith(
                        color: p.accent,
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
                      _childrenOf(items[i]),
                      style,
                      compact: true,
                      onQuote: onQuote,
                      onCopyAll: onCopyAll,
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
            baseStyle: style,
            onQuote: onQuote,
            onCopyAll: onCopyAll,
          ),
        ),
      );
    } else if (tag == 'hr') {
      widgets.add(Divider(height: 20, color: p.hairline));
    } else if (tag == 'input') {
      continue;
    } else {
      final nested = _buildBlocks(
        context,
        _childrenOf(node),
        style,
        compact: compact,
        onQuote: onQuote,
        onCopyAll: onCopyAll,
      );
      if (nested.isNotEmpty) {
        widgets.addAll(nested);
      } else if (node.textContent.trim().isNotEmpty) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: _SelectableParagraph(
              spans: _inlineSpans(context, _childrenOf(node), style),
              onQuote: onQuote,
              onCopyAll: onCopyAll,
            ),
          ),
        );
      }
    }
  }
  return widgets;
}

class _SelectableParagraph extends StatefulWidget {
  const _SelectableParagraph({
    required this.spans,
    this.onQuote,
    this.onCopyAll,
  });

  final List<InlineSpan> spans;
  final VoidCallback? onQuote;
  final VoidCallback? onCopyAll;

  @override
  State<_SelectableParagraph> createState() => _SelectableParagraphState();
}

class _SelectableParagraphState extends State<_SelectableParagraph> {
  void _release(List<InlineSpan> spans) {
    for (final span in spans.whereType<TextSpan>()) {
      span.recognizer?.dispose();
    }
  }

  @override
  void didUpdateWidget(_SelectableParagraph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.spans, widget.spans)) _release(oldWidget.spans);
  }

  @override
  void dispose() {
    _release(widget.spans);
    super.dispose();
  }

  List<ContextMenuButtonItem> _withMessageActions(List<ContextMenuButtonItem> base) {
    final items = List<ContextMenuButtonItem>.of(base);
    if (widget.onQuote != null) {
      items.add(
        ContextMenuButtonItem(
          label: '引用并回复',
          onPressed: () {
            ContextMenuController.removeAny();
            widget.onQuote!();
          },
        ),
      );
    }
    if (widget.onCopyAll != null) {
      items.add(
        ContextMenuButtonItem(
          label: '复制全文',
          onPressed: () {
            ContextMenuController.removeAny();
            widget.onCopyAll!();
          },
        ),
      );
    }
    return items;
  }

  @override
  Widget build(BuildContext context) {
    final span = TextSpan(children: widget.spans);
    final hasCustomActions = widget.onQuote != null || widget.onCopyAll != null;
    if (widget.spans.whereType<TextSpan>().any((s) => s.recognizer != null)) {
      return SelectionArea(
        contextMenuBuilder: hasCustomActions
            ? (context, state) => AdaptiveTextSelectionToolbar.buttonItems(
                  anchors: state.contextMenuAnchors,
                  buttonItems: _withMessageActions(state.contextMenuButtonItems),
                )
            : null,
        child: Text.rich(span),
      );
    }
    return SelectableText.rich(
      span,
      contextMenuBuilder: hasCustomActions
          ? (context, state) => AdaptiveTextSelectionToolbar.buttonItems(
                anchors: state.contextMenuAnchors,
                buttonItems: _withMessageActions(state.contextMenuButtonItems),
              )
          : null,
    );
  }
}

List<InlineSpan> _inlineSpans(BuildContext context, List<md.Node> nodes, TextStyle style) {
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
        spans.addAll(_inlineSpans(context, _childrenOf(node), style.copyWith(fontWeight: FontWeight.w700)));
      case 'em':
        spans.addAll(_inlineSpans(context, _childrenOf(node), style.copyWith(fontStyle: FontStyle.italic)));
      case 'del':
        spans.addAll(_inlineSpans(context, _childrenOf(node), style.copyWith(decoration: TextDecoration.lineThrough)));
      case 'code':
        spans.add(
          TextSpan(
            text: ' ${node.textContent} ',
            style: style.copyWith(
              fontFamily: 'monospace',
              fontSize: (style.fontSize ?? 14) * 0.88,
              color: p.accent,
              backgroundColor: p.accentSoft,
            ),
          ),
        );
      case 'a':
        final href = node.attributes['href'] ?? '';
        final linkStyle = style.copyWith(
          color: p.accent,
          decoration: TextDecoration.underline,
          decorationColor: p.accent.withValues(alpha: 0.55),
        );
        final recognizer = TapGestureRecognizer()..onTap = () => openWebLink(context, href);
        spans.add(TextSpan(text: node.textContent, style: linkStyle, recognizer: recognizer));
      case 'br':
        spans.add(const TextSpan(text: '\n'));
      case 'img':
        final alt = node.attributes['alt'] ?? '图片';
        spans.add(TextSpan(text: '[$alt]', style: style.copyWith(color: p.accent)));
      default:
        spans.addAll(_inlineSpans(context, _childrenOf(node), style));
    }
  }
  return spans;
}

class _MarkdownTable extends StatelessWidget {
  const _MarkdownTable({
    required this.element,
    required this.baseStyle,
    this.onQuote,
    this.onCopyAll,
  });

  final md.Element element;
  final TextStyle baseStyle;
  final VoidCallback? onQuote;
  final VoidCallback? onCopyAll;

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
          Padding(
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
                    );
                  },
                ),
              ],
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
                ? _SelectableParagraph(
                    spans: _inlineSpans(
                      context,
                      _childrenOf(headers[i]),
                      cellStyle.copyWith(fontWeight: FontWeight.w700),
                    ),
                    onQuote: onQuote,
                    onCopyAll: onCopyAll,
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
                      ? _SelectableParagraph(
                          spans: _inlineSpans(context, _childrenOf(row.cells[i]), cellStyle),
                          onQuote: onQuote,
                          onCopyAll: onCopyAll,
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

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final code = widget.code;
    final hasCustomActions = widget.onQuote != null || widget.onCopyAll != null;
    final codeWidget = SelectableText.rich(
      TextSpan(
        style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5, height: 1.52),
        children: _highlight(code, p, dark),
      ),
      contextMenuBuilder: hasCustomActions
          ? (context, state) => AdaptiveTextSelectionToolbar.buttonItems(
                anchors: state.contextMenuAnchors,
                buttonItems: [
                  ...state.contextMenuButtonItems,
                  if (widget.onQuote != null)
                    ContextMenuButtonItem(
                      label: '引用并回复',
                      onPressed: () {
                        ContextMenuController.removeAny();
                        widget.onQuote!();
                      },
                    ),
                  if (widget.onCopyAll != null)
                    ContextMenuButtonItem(
                      label: '复制全文',
                      onPressed: () {
                        ContextMenuController.removeAny();
                        widget.onCopyAll!();
                      },
                    ),
                ],
              )
          : null,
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
          Padding(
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
                    Future<void>.delayed(const Duration(seconds: 2), () {
                      if (mounted) setState(() => _copied = false);
                    });
                  },
                ),
              ],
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

  List<InlineSpan> _highlight(String source, TalariaPalette p, bool dark) {
    final spans = <InlineSpan>[];
    final pattern = RegExp(
      r'''(//[^\n]*|#[^\n]*)|("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')|\b(def|class|return|if|else|for|while|import|from|async|await|final|const|var|function|let|true|false|null|None|True|False|fn|pub|struct|enum|match|try|catch|throw)\b|\b\d+(?:\.\d+)?\b''',
      multiLine: true,
    );
    final strColor = dark ? const Color(0xFF5EEAD4) : const Color(0xFF0E7A5F);
    final kwColor = dark ? const Color(0xFFA78BFA) : const Color(0xFF6B3EE8);
    final numColor = dark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);
    var index = 0;
    for (final match in pattern.allMatches(source)) {
      if (match.start > index) {
        spans.add(TextSpan(text: source.substring(index, match.start), style: TextStyle(color: p.textPrimary)));
      }
      final text = match.group(0)!;
      Color color;
      if (match.group(1) != null) {
        color = p.textSubtle;
      } else if (match.group(2) != null) {
        color = strColor;
      } else if (match.group(3) != null) {
        color = kwColor;
      } else {
        color = numColor;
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
      spans.add(TextSpan(text: source.substring(index), style: TextStyle(color: p.textPrimary)));
    }
    return spans;
  }
}

List<md.Node> _childrenOf(md.Node node) =>
    node is md.Element ? (node.children ?? const <md.Node>[]) : const <md.Node>[];
