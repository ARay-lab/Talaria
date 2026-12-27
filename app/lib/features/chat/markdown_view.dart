import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:markdown/markdown.dart' as md;

import '../../core/links.dart';

class MarkdownView extends StatelessWidget {
  const MarkdownView(
    this.data, {
    super.key,
    this.baseStyle,
    this.compact = false,
  });

  final String data;
  final TextStyle? baseStyle;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (data.trim().isEmpty) return const SizedBox.shrink();
    final document = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored);
    final nodes = document.parse(data);
    final style = baseStyle ?? Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: _buildBlocks(context, nodes, style, compact: compact),
    );
  }
}

List<Widget> _buildBlocks(BuildContext context, List<md.Node> nodes, TextStyle style, {bool compact = false}) {
  final widgets = <Widget>[];
  for (final node in nodes) {
    if (node is md.Text) {
      final text = node.text.trim();
      if (text.isNotEmpty) {
        widgets.add(Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: SelectableText.rich(TextSpan(children: [TextSpan(text: node.text, style: style)])),
        ));
      }
      continue;
    }
    if (node is! md.Element) continue;
    final tag = node.tag;
    final scheme = Theme.of(context).colorScheme;

    if (RegExp(r'^h[1-6]$').hasMatch(tag)) {
      final level = int.tryParse(tag.substring(1)) ?? 2;
      final size = switch (level) {
        1 => 22.0,
        2 => 19.0,
        3 => 17.0,
        4 => 15.5,
        _ => 14.5,
      };
      widgets.add(
        Padding(
          padding: EdgeInsets.only(top: compact ? 4 : 8, bottom: 6),
          child: _SelectableParagraph(
            spans: _inlineSpans(
              context,
              _childrenOf(node),
              style.copyWith(fontSize: size, fontWeight: FontWeight.w700, height: 1.25),
            ),
          ),
        ),
      );
    } else if (tag == 'p') {
      widgets.add(
        Padding(
          padding: EdgeInsets.only(bottom: compact ? 4 : 8),
          child: _SelectableParagraph(spans: _inlineSpans(context, _childrenOf(node), style)),
        ),
      );
    } else if (tag == 'pre') {
      final codeElement = _childrenOf(node).whereType<md.Element>().where((e) => e.tag == 'code').firstOrNull;
      final code = (codeElement ?? node).textContent.replaceFirst(RegExp(r'\n$'), '');
      var language = '';
      if (codeElement != null) {
        final cls = codeElement.attributes['class'] ?? '';
        if (cls.startsWith('language-')) language = cls.substring(9);
      }
      widgets.add(Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: CodeBlockView(code: code, language: language),
      ));
    } else if (tag == 'blockquote') {
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Container(
            padding: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: scheme.primary.withValues(alpha: 0.6), width: 3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: _buildBlocks(
                context,
                _childrenOf(node),
                style.copyWith(color: scheme.onSurfaceVariant),
                compact: compact,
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
                  width: 24,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Text(
                      tag == 'ol' ? '${i + 1}.' : '•',
                      style: style.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: _buildBlocks(context, _childrenOf(items[i]), style, compact: true),
                  ),
                ),
              ],
            ),
          ),
        );
      }
      widgets.add(Padding(padding: EdgeInsets.only(bottom: compact ? 4 : 6), child: Column(mainAxisSize: MainAxisSize.min, children: children)));
    } else if (tag == 'table') {
      widgets.add(Padding(padding: const EdgeInsets.only(bottom: 10), child: _MarkdownTable(element: node, baseStyle: style)));
    } else if (tag == 'hr') {
      widgets.add(Divider(height: 20, color: scheme.outlineVariant));
    } else if (tag == 'input') {
      continue;
    } else {
      final nested = _buildBlocks(context, _childrenOf(node), style, compact: compact);
      if (nested.isNotEmpty) {
        widgets.addAll(nested);
      } else if (node.textContent.trim().isNotEmpty) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: _SelectableParagraph(spans: _inlineSpans(context, _childrenOf(node), style)),
          ),
        );
      }
    }
  }
  return widgets;
}

class _SelectableParagraph extends StatefulWidget {
  const _SelectableParagraph({required this.spans});
  final List<InlineSpan> spans;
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

  @override
  Widget build(BuildContext context) {
    final span = TextSpan(children: widget.spans);
    if (widget.spans.whereType<TextSpan>().any((s) => s.recognizer != null)) {
      return SelectionArea(child: Text.rich(span));
    }
    return SelectableText.rich(span);
  }
}

List<InlineSpan> _inlineSpans(BuildContext context, List<md.Node> nodes, TextStyle style) {
  final scheme = Theme.of(context).colorScheme;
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
            text: node.textContent,
            style: style.copyWith(
              fontFamily: 'monospace',
              fontSize: (style.fontSize ?? 14) * 0.9,
              backgroundColor: scheme.surfaceContainerHighest.withValues(alpha: 0.8),
            ),
          ),
        );
      case 'a':
        final href = node.attributes['href'] ?? '';
        final linkStyle = style.copyWith(
          color: scheme.primary,
          decoration: TextDecoration.underline,
          decorationColor: scheme.primary,
        );
        final recognizer = TapGestureRecognizer()..onTap = () => openWebLink(context, href);
        spans.add(TextSpan(text: node.textContent, style: linkStyle, recognizer: recognizer));
      case 'br':
        spans.add(const TextSpan(text: '\n'));
      case 'img':
        final alt = node.attributes['alt'] ?? '图片';
        spans.add(TextSpan(text: '[$alt]', style: style.copyWith(color: scheme.primary)));
      default:
        spans.addAll(_inlineSpans(context, _childrenOf(node), style));
    }
  }
  return spans;
}

class _MarkdownTable extends StatelessWidget {
  const _MarkdownTable({required this.element, required this.baseStyle});

  final md.Element element;
  final TextStyle baseStyle;

  @override
  Widget build(BuildContext context) {
    final rows = <({bool header, List<md.Element> cells})>[];
    void walk(md.Node node) {
      if (node is! md.Element) return;
      if (node.tag == 'tr') {
        final cells = _childrenOf(node).whereType<md.Element>().where((e) => e.tag == 'th' || e.tag == 'td').toList();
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
    final scheme = Theme.of(context).colorScheme;

    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 0),
            child: Row(
              children: [
                Text('表格', style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                const Spacer(),
                IconButton(
                  tooltip: '全屏查看表格',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.fullscreen_rounded, size: 20),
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
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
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
    final cellStyle = baseStyle.copyWith(fontSize: (baseStyle.fontSize ?? 14) * 0.9);
    return DataTable(
      headingRowHeight: 38,
      dataRowMinHeight: 36,
      dataRowMaxHeight: 72,
      horizontalMargin: 8,
      columnSpacing: 20,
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
                      ? _SelectableParagraph(spans: _inlineSpans(context, _childrenOf(row.cells[i]), cellStyle))
                      : const Text(''),
                ),
            ],
          ),
      ],
    );
  }
}

class CodeBlockView extends StatefulWidget {
  const CodeBlockView({super.key, required this.code, this.language = ''});

  final String code;
  final String language;

  @override
  State<CodeBlockView> createState() => _CodeBlockViewState();
}

class _CodeBlockViewState extends State<CodeBlockView> {
  bool _wrap = false;
  bool _copied = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final code = widget.code;
    final codeWidget = SelectableText.rich(
      TextSpan(
        style: const TextStyle(fontFamily: 'monospace', fontSize: 14, height: 1.5),
        children: _highlight(code, scheme),
      ),
    );
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 4, 0),
            child: Row(
              children: [
                Icon(Icons.code_rounded, size: 15, color: scheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Text(
                  widget.language.isEmpty ? 'code' : widget.language,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                IconButton(
                  tooltip: _wrap ? '取消自动换行' : '自动换行',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.wrap_text_rounded, size: 19, color: _wrap ? scheme.primary : scheme.onSurfaceVariant),
                  onPressed: () => setState(() => _wrap = !_wrap),
                ),
                IconButton(
                  tooltip: '复制代码',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded, size: 18, color: _copied ? scheme.primary : scheme.onSurfaceVariant),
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
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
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

  List<InlineSpan> _highlight(String source, ColorScheme scheme) {
    final spans = <InlineSpan>[];
    final pattern = RegExp(
      r'''(//[^\n]*|#[^\n]*)|("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')|\b(def|class|return|if|else|for|while|import|from|async|await|final|const|var|function|let|true|false|null|None|True|False|fn|pub|struct|enum|match|try|catch|throw)\b|\b\d+(?:\.\d+)?\b''',
      multiLine: true,
    );
    var index = 0;
    for (final match in pattern.allMatches(source)) {
      if (match.start > index) {
        spans.add(TextSpan(text: source.substring(index, match.start), style: TextStyle(color: scheme.onSurface)));
      }
      final text = match.group(0)!;
      Color color;
      if (match.group(1) != null) {
        color = scheme.onSurfaceVariant;
      } else if (match.group(2) != null) {
        color = const Color(0xFF2E7D5B);
      } else if (match.group(3) != null) {
        color = scheme.primary;
      } else {
        color = const Color(0xFFB25E2A);
      }
      spans.add(TextSpan(text: text, style: TextStyle(color: color, fontWeight: match.group(3) != null ? FontWeight.w600 : null)));
      index = match.end;
    }
    if (index < source.length) {
      spans.add(TextSpan(text: source.substring(index), style: TextStyle(color: scheme.onSurface)));
    }
    return spans;
  }
}

List<md.Node> _childrenOf(md.Node node) => node is md.Element ? (node.children ?? const <md.Node>[]) : const <md.Node>[];
