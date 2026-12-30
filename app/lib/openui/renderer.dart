import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/links.dart';
import '../core/theme.dart';
import '../core/ui_primitives.dart';
import 'parser.dart';

typedef OpenUIActionCallback = Future<void> Function(
  String actionId,
  Map<String, dynamic> payload,
);

/// Muse-inspired full-width interactive choice row rendered inside OpenUI cards.
class OpenUIChoiceRow extends StatelessWidget {
  const OpenUIChoiceRow({
    super.key,
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      child: DashedRRectBox(
        dashed: !selected,
        radius: 15,
        strokeWidth: selected ? 1.5 : 1.3,
        borderColor: selected ? p.accent : p.dashedStroke,
        backgroundColor: selected ? p.accentSoft : Colors.transparent,
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontSize: 15,
                        color: selected ? p.accent : p.textPrimary,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                        height: 1.35,
                      ),
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 8),
                Icon(Icons.check_rounded, size: 18, color: p.accent),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

enum OpenUISurfaceMode {
  /// Default standalone/legacy inline rendering (white Card -> surfaceSoft atoms).
  inlineCard,

  /// Rule 1: fused directly into the grey AI bubble (top-level Card stripped,
  /// atoms rendered as crisp pure-white rounded blocks on the grey bubble).
  bubbleFused,

  /// Rule 2: pure OpenUI card with no surrounding text (skips grey bubble,
  /// renders a single first-level white Card -> surfaceSoft atoms).
  standaloneCard,
}

class OpenUIRenderer extends StatefulWidget {
  const OpenUIRenderer({
    super.key,
    required this.document,
    this.submitted = false,
    required this.cardId,
    required this.onSubmit,
    this.messageId,
    this.feedItemId,
    this.inBubble = false,
    this.surfaceMode,
    this.displayOnly = false,
    this.highlighted = false,
    this.borderRadius,
  });

  final OpenUIDocument document;
  final bool submitted;
  final String cardId;
  final OpenUIActionCallback onSubmit;
  final int? messageId;
  final int? feedItemId;
  final bool inBubble;
  final OpenUISurfaceMode? surfaceMode;
  final bool displayOnly;
  final bool highlighted;
  final BorderRadius? borderRadius;

  OpenUISurfaceMode get effectiveSurfaceMode =>
      surfaceMode ?? (inBubble ? OpenUISurfaceMode.bubbleFused : OpenUISurfaceMode.inlineCard);

  @override
  State<OpenUIRenderer> createState() => _OpenUIRendererState();
}

class _ChoiceListMeta {
  const _ChoiceListMeta({
    required this.id,
    this.title,
    this.explicitTitle = false,
    required this.multi,
    required this.options,
  });

  final String id;
  final String? title;
  final bool explicitTitle;
  final bool multi;
  final List<({String value, String label})> options;
}

class _FormFieldMeta {
  const _FormFieldMeta({
    required this.name,
    required this.label,
  });

  final String name;
  final String label;
}

class _OpenUIRendererState extends State<OpenUIRenderer> {
  String? _selectedAction;
  final Map<String, Set<String>> _choiceSelections = {};
  final Map<String, String> _formValues = {};
  bool _submitting = false;
  bool _done = false;
  bool get _busy => _submitting || _done || widget.submitted;
  bool _choice = false;
  bool _hasAction = false;
  String? _cardTitle;
  final List<_ChoiceListMeta> _choiceMetaOrder = [];
  final Map<String, _ChoiceListMeta> _choiceMetaById = {};
  final List<_FormFieldMeta> _fieldMetaOrder = [];
  final Map<String, _FormFieldMeta> _fieldMetaByName = {};

  List<Map<String, dynamic>> _buildChoiceDetails() {
    final details = <Map<String, dynamic>>[];
    final visited = <String>{};
    final totalGroups = _choiceMetaOrder.length;

    void addGroup(String id, Set<String> selectedValues, _ChoiceListMeta? meta) {
      if (selectedValues.isEmpty) return;
      final selected = <Map<String, String>>[];
      if (meta != null) {
        for (final option in meta.options) {
          if (selectedValues.contains(option.value)) {
            selected.add({'value': option.value, 'label': option.label});
          }
        }
        for (final value in selectedValues.toList()..sort()) {
          if (!selected.any((item) => item['value'] == value)) {
            selected.add({'value': value, 'label': value});
          }
        }
      } else {
        for (final value in selectedValues.toList()..sort()) {
          selected.add({'value': value, 'label': value});
        }
      }
      if (selected.isEmpty) return;
      var title = meta?.title?.trim();
      if (title != null &&
          title.isNotEmpty &&
          !(meta?.explicitTitle ?? false) &&
          totalGroups <= 1 &&
          title == _cardTitle) {
        title = null;
      }
      details.add({
        'id': id,
        if (title != null && title.isNotEmpty) 'title': title,
        'multi': meta?.multi ?? selected.length > 1,
        'selected': selected,
        'values': [for (final item in selected) item['value']!],
        'labels': [for (final item in selected) item['label']!],
      });
    }

    for (final meta in _choiceMetaOrder) {
      visited.add(meta.id);
      addGroup(meta.id, _choiceSelections[meta.id] ?? const <String>{}, meta);
    }
    for (final entry in _choiceSelections.entries) {
      if (visited.contains(entry.key)) continue;
      addGroup(entry.key, entry.value, _choiceMetaById[entry.key]);
    }
    return details;
  }

  List<Map<String, dynamic>> _buildFormFields() {
    final fields = <Map<String, dynamic>>[];
    final visited = <String>{};
    for (final meta in _fieldMetaOrder) {
      visited.add(meta.name);
      final value = (_formValues[meta.name] ?? '').trim();
      if (value.isEmpty) continue;
      fields.add({
        'name': meta.name,
        'label': meta.label,
        'value': value,
      });
    }
    for (final entry in _formValues.entries) {
      if (visited.contains(entry.key)) continue;
      final value = entry.value.trim();
      if (value.isEmpty) continue;
      fields.add({
        'name': entry.key,
        'label': _fieldMetaByName[entry.key]?.label ?? entry.key,
        'value': value,
      });
    }
    return fields;
  }

  Map<String, dynamic> _payload([Map<String, dynamic> extra = const {}]) {
    final choiceDetails = _buildChoiceDetails();
    final formFields = _buildFormFields();
    final cardTitle = _cardTitle?.trim();
    return {
      'card_id': widget.cardId,
      if (widget.messageId != null) 'message_id': widget.messageId,
      if (widget.feedItemId != null) 'feed_item_id': widget.feedItemId,
      if (cardTitle != null && cardTitle.isNotEmpty) 'card_title': cardTitle,
      if (_choiceSelections.isNotEmpty)
        'choices': {
          for (final item in _choiceSelections.entries) item.key: item.value.toList()..sort(),
        },
      if (choiceDetails.isNotEmpty) 'choice_details': choiceDetails,
      if (_formValues.isNotEmpty) 'values': Map.of(_formValues),
      if (formFields.isNotEmpty) 'form_fields': formFields,
      ...extra,
    };
  }

  Future<void> _emit(String actionId, Map<String, dynamic> payload) async {
    if (_busy) return;
    setState(() => _submitting = true);
    try {
      await widget.onSubmit(actionId, _payload(payload)).timeout(const Duration(seconds: 20));
      _done = true;
      _selectedAction = actionId;
    } catch (error) {
      if (mounted) {
        final message = switch (error) {
          TimeoutException() => '未确认提交结果，请刷新后查看。已保留选择。',
          StateError() => error.message,
          _ => '未确认提交结果，已保留选择。请刷新或重试。',
        };
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _tapAction(String id, String label) async {
    await _emit(id, {
      'action_id': id,
      if (label.trim().isNotEmpty) 'action_label': label.trim(),
    });
  }

  OpenUISurfaceMode get _surfaceMode => widget.effectiveSurfaceMode;

  bool get _isBubbleFused => _surfaceMode == OpenUISurfaceMode.bubbleFused;

  bool get _isStandaloneCard => _surfaceMode == OpenUISurfaceMode.standaloneCard;

  /// Layer-2 surface fill for atomic display blocks (Metric, KeyValue, Table,
  /// Progress, List, LinkCard) so visual depth never exceeds 2 layers.
  Color _atomFillColor(BuildContext context, TalariaPalette p) {
    if (_isBubbleFused) {
      return Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFF232A47)
          : p.elevated;
    }
    return p.surfaceSoft;
  }

  Border? _atomBorder(BuildContext context, TalariaPalette p) {
    if (_isBubbleFused && Theme.of(context).brightness == Brightness.dark) {
      return Border.all(color: p.hairline);
    }
    return null;
  }

  Widget _wrapStandaloneShell(BuildContext context, TalariaPalette p, Widget child) {
    final radius = widget.borderRadius ?? BorderRadius.circular(20);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: p.elevated,
        borderRadius: radius,
        border: isDark ? Border.all(color: p.hairline) : null,
        boxShadow: p.cardShadow,
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(
          color: widget.highlighted ? p.accent : p.accent.withValues(alpha: 0),
          width: 1.6,
        ),
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final root = widget.document.resolveRoot();
    if (root == null) {
      return const _CalloutBox(
        tone: 'warn',
        text: 'OpenUI 卡片暂时没有可渲染内容',
      );
    }
    _choice = false;
    _hasAction = false;
    _cardTitle = null;
    _choiceMetaOrder.clear();
    _choiceMetaById.clear();
    _fieldMetaOrder.clear();
    _fieldMetaByName.clear();
    final rootIsCard = root is OpenUICall && root.name == 'Card';
    final wrapRoot = _isStandaloneCard && !rootIsCard;
    Widget view = _buildValue(context, root, 0, <String>{}, cardDepth: wrapRoot ? 1 : 0);
    if (wrapRoot) {
      view = _wrapStandaloneShell(context, p, view);
    }
    if (widget.displayOnly) {
      return view;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AbsorbPointer(absorbing: _busy, child: view),
        if (_choice && !_hasAction) ...[
          const SizedBox(height: 10),
          FilledButton(onPressed: _busy ? null : () => _submitForm('提交'), child: const Text('提交')),
        ],
        if (_submitting)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: const LinearProgressIndicator(minHeight: 3, semanticsLabel: '正在提交'),
            ),
          )
        else if (_done || widget.submitted)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                Icon(Icons.check_circle_rounded, size: 15, color: p.success),
                const SizedBox(width: 5),
                Text(
                  '已提交',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: p.success,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  OpenUIValue? _resolve(OpenUIValue? value, Set<String> visiting) {
    if (value is OpenUIReference) {
      if (visiting.contains(value.name)) return null;
      final target = widget.document.definitions[value.name];
      if (target == null) return null;
      return _resolve(target, {...visiting, value.name});
    }
    return value;
  }

  String _string(OpenUIValue? value, Set<String> visiting, [String fallback = '']) {
    final resolved = _resolve(value, visiting);
    return switch (resolved) {
      OpenUIString(:final value) => value,
      OpenUINumber(:final value) =>
        value == value.roundToDouble() ? value.toInt().toString() : value.toString(),
      OpenUIBool(:final value) => value ? 'true' : 'false',
      OpenUINull() => '',
      OpenUIList(:final items) => items.map((e) => _string(e, visiting)).join(', '),
      OpenUIMap(:final entries) =>
        entries.entries.map((e) => '${e.key}: ${_string(e.value, visiting)}').join(', '),
      OpenUIReference(:final name) => name,
      OpenUICall(:final name) => name,
      null => fallback,
    };
  }

  List<OpenUIValue> _list(OpenUIValue? value, Set<String> visiting) {
    final resolved = _resolve(value, visiting);
    if (resolved is OpenUIList) return resolved.items;
    if (resolved == null) return const [];
    return [resolved];
  }

  OpenUIValue? _arg(OpenUICall call, int index, String name) {
    if (call.named.containsKey(name)) return call.named[name];
    if (index >= 0 && index < call.positional.length) return call.positional[index];
    return null;
  }

  String _argString(OpenUICall call, int index, String name, Set<String> visiting, [String fallback = '']) =>
      _string(_arg(call, index, name), visiting, fallback);

  bool _argBool(OpenUICall call, int index, String name, Set<String> visiting, [bool fallback = false]) {
    final resolved = _resolve(_arg(call, index, name), visiting);
    return switch (resolved) {
      OpenUIBool(:final value) => value,
      OpenUIString(:final value) => value.toLowerCase() == 'true',
      OpenUINumber(:final value) => value != 0,
      _ => fallback,
    };
  }

  double _argNum(OpenUICall call, int index, String name, Set<String> visiting, [double fallback = 0]) {
    final resolved = _resolve(_arg(call, index, name), visiting);
    return switch (resolved) {
      OpenUINumber(:final value) => value,
      OpenUIString(:final value) => double.tryParse(value) ?? fallback,
      _ => fallback,
    };
  }

  Widget _buildValue(
    BuildContext context,
    OpenUIValue value,
    int depth,
    Set<String> visiting, {
    int cardDepth = 0,
  }) {
    if (depth > 24) {
      return const _CalloutBox(tone: 'warn', text: 'OpenUI 卡片嵌套过深');
    }
    final resolved = _resolve(value, visiting);
    if (resolved == null) return const SizedBox.shrink();
    if (resolved is OpenUICall) {
      return _buildCall(context, resolved, depth + 1, visiting, cardDepth: cardDepth);
    }
    if (resolved is OpenUIList) {
      return _buildChildren(context, resolved.items, depth + 1, visiting, cardDepth: cardDepth);
    }
    final text = _string(resolved, visiting);
    if (text.isEmpty) return const SizedBox.shrink();
    return Text(text, style: Theme.of(context).textTheme.bodyMedium);
  }

  String? _asHeadingText(String raw) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty || cleaned.contains('\n') || cleaned.length > 32) {
      return null;
    }
    const sentenceEnd = {'。', '.', '!', '！', '?', '？'};
    if (sentenceEnd.contains(cleaned[cleaned.length - 1])) {
      return null;
    }
    final stripped = cleaned.replaceFirst(RegExp(r'[:：]+$'), '').trim();
    return stripped.isEmpty ? null : stripped;
  }

  Widget _buildMetricPairGroup(
    BuildContext context,
    List<OpenUICall> metrics,
    int depth,
    Set<String> visiting, {
    required int cardDepth,
  }) {
    final rows = <Widget>[];
    for (var i = 0; i < metrics.length; i += 2) {
      final first = _buildCall(context, metrics[i], depth + 1, visiting, cardDepth: cardDepth);
      if (i + 1 < metrics.length) {
        final second = _buildCall(context, metrics[i + 1], depth + 1, visiting, cardDepth: cardDepth);
        rows.add(
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: first),
                const SizedBox(width: 8),
                Expanded(child: second),
              ],
            ),
          ),
        );
      } else {
        rows.add(first);
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          rows[i],
        ],
      ],
    );
  }

  Widget _buildChildren(
    BuildContext context,
    List<OpenUIValue> values,
    int depth,
    Set<String> visiting, {
    int cardDepth = 0,
  }) {
    final children = <Widget>[];
    String? pendingTitle;
    String? pendingTextHeading;
    var index = 0;
    while (index < values.length) {
      final value = values[index];
      final resolved = _resolve(value, visiting);
      if (resolved is OpenUICall && resolved.name == 'Metric') {
        final run = <OpenUICall>[resolved];
        var next = index + 1;
        while (next < values.length) {
          final candidate = _resolve(values[next], visiting);
          if (candidate is OpenUICall && candidate.name == 'Metric') {
            run.add(candidate);
            next++;
          } else {
            break;
          }
        }
        pendingTitle = null;
        pendingTextHeading = null;
        if (run.length >= 2) {
          children.add(
            _buildMetricPairGroup(context, run, depth, visiting, cardDepth: cardDepth),
          );
        } else {
          children.add(
            _buildCall(context, resolved, depth + 1, visiting, cardDepth: cardDepth),
          );
        }
        index = next;
        continue;
      }

      Widget child;
      if (resolved is OpenUICall && resolved.name == 'ChoiceList') {
        final chosenHeading = (pendingTitle != null && pendingTitle != _cardTitle)
            ? pendingTitle
            : (pendingTextHeading ?? pendingTitle);
        child = _buildCall(
          context,
          resolved,
          depth + 1,
          visiting,
          precedingTitle: chosenHeading,
          cardDepth: cardDepth,
        );
        pendingTitle = null;
        pendingTextHeading = null;
      } else {
        if (resolved is OpenUICall && resolved.name == 'Title') {
          final heading = _argString(resolved, 0, 'text', visiting).trim();
          if (heading.isNotEmpty) {
            _cardTitle ??= heading;
            pendingTitle = heading;
            pendingTextHeading = null;
          }
        } else if (resolved is OpenUICall && resolved.name == 'Text') {
          pendingTextHeading = _asHeadingText(_argString(resolved, 0, 'text', visiting));
        } else {
          pendingTitle = null;
          pendingTextHeading = null;
        }
        child = _buildValue(context, value, depth + 1, visiting, cardDepth: cardDepth);
      }
      index++;
      if (child is SizedBox && child.height == 0) continue;
      children.add(child);
    }
    if (children.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          children[i],
        ],
      ],
    );
  }

  Widget _buildCall(
    BuildContext context,
    OpenUICall call,
    int depth,
    Set<String> visiting, {
    String? precedingTitle,
    int cardDepth = 0,
  }) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final atomFill = _atomFillColor(context, p);
    final atomBorder = _atomBorder(context, p);

    switch (call.name) {
      case 'Card':
        final values = call.positional.isNotEmpty
            ? _list(call.positional.first, visiting)
            : _list(call.named['children'], visiting);
        final title = call.named['title'] == null ? null : _string(call.named['title'], visiting);
        if (title != null && title.trim().isNotEmpty) {
          _cardTitle ??= title.trim();
        }
        final inner = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title != null && title.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(bottom: values.isEmpty ? 0 : 10),
                child: Text(
                  title,
                  style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
            _buildChildren(context, values, depth, visiting, cardDepth: cardDepth + 1),
          ],
        );
        // Rule 1 (bubbleFused) & nested Cards: strip the white Card shell completely
        // so visual hierarchy never exceeds 2 layers (grey bubble -> white atoms).
        if (_isBubbleFused || cardDepth > 0) {
          return inner;
        }
        // Rule 2 (standaloneCard): first-level white Card directly on canvas.
        if (_isStandaloneCard) {
          return _wrapStandaloneShell(context, p, inner);
        }
        // Default inlineCard (Feed / standalone renderer).
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: p.elevated,
            borderRadius: BorderRadius.circular(18),
            boxShadow: p.cardShadow,
          ),
          child: inner,
        );

      case 'Stack':
        return _buildChildren(
          context,
          _list(call.positional.isNotEmpty ? call.positional.first : call.named['children'], visiting),
          depth,
          visiting,
          cardDepth: cardDepth,
        );

      case 'Row':
        final values =
            _list(call.positional.isNotEmpty ? call.positional.first : call.named['children'], visiting);
        return LayoutBuilder(builder: (context, constraints) {
          final width = constraints.hasBoundedWidth
              ? constraints.maxWidth : MediaQuery.sizeOf(context).width;
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < values.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: width),
                    child: _buildValue(context, values[i], depth + 1, visiting, cardDepth: cardDepth),
                  ),
                ],
              ],
            ),
          );
        });

      case 'Grid':
        final values =
            _list(call.positional.isNotEmpty ? call.positional.first : call.named['children'], visiting);
        return LayoutBuilder(builder: (context, constraints) {
          final columns = constraints.maxWidth >= 560 ? 3 : (constraints.maxWidth >= 280 ? 2 : 1);
          const spacing = 8.0;
          final itemWidth = (constraints.maxWidth - spacing * (columns - 1)) / columns;
          return Wrap(
            spacing: spacing,
            runSpacing: spacing,
            children: [
              for (final value in values)
                SizedBox(
                  width: itemWidth,
                  child: _buildValue(context, value, depth + 1, visiting, cardDepth: cardDepth),
                ),
            ],
          );
        });

      case 'Divider':
        return Divider(height: 18, color: p.hairline);

      case 'Title':
        final text = _argString(call, 0, 'text', visiting);
        if (text.trim().isNotEmpty) {
          _cardTitle ??= text.trim();
        }
        return Text(
          text,
          style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        );

      case 'Text':
        return Text(
          _argString(call, 0, 'text', visiting),
          style: textTheme.bodyMedium?.copyWith(height: 1.48),
        );

      case 'Badge':
        final label = _argString(call, 0, 'label', visiting);
        final tone = _argString(call, 1, 'tone', visiting, 'neutral');
        return Align(alignment: Alignment.centerLeft, child: _BadgePill(label: label, tone: tone));

      case 'Metric':
        final label = _argString(call, 0, 'label', visiting);
        final value = _argString(call, 1, 'value', visiting, '—');
        final delta = call.named['delta'] != null
            ? _string(call.named['delta'], visiting)
            : (call.positional.length > 2 ? _string(call.positional[2], visiting) : null);
        final hint = call.named['hint'] != null
            ? _string(call.named['hint'], visiting)
            : (call.positional.length > 3 ? _string(call.positional[3], visiting) : null);
        final good = delta != null &&
            (delta.startsWith('-') || delta.contains('正常') || (hint != null && hint.contains('正常')));
        return Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: atomFill,
            borderRadius: BorderRadius.circular(14),
            border: atomBorder,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label, style: textTheme.labelSmall?.copyWith(color: p.textMuted)),
              const SizedBox(height: 5),
              Text(
                value,
                style: textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (delta != null && delta.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  delta,
                  style: textTheme.labelSmall?.copyWith(
                    color: good ? p.success : p.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (hint != null && hint.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(hint, style: textTheme.labelSmall?.copyWith(color: p.textSubtle)),
              ],
            ],
          ),
        );

      case 'Progress':
        final raw = _argNum(call, 0, 'value', visiting);
        final value = (raw > 1 ? raw / 100 : raw).clamp(0.0, 1.0).toDouble();
        final labelValue = call.named['label'] ?? (call.positional.length > 1 ? call.positional[1] : null);
        final label = labelValue == null ? null : _string(labelValue, visiting);
        final progressContent = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (label != null && label.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Expanded(child: Text(label, style: textTheme.labelMedium)),
                    Text(
                      '${(value * 100).round()}%',
                      style: textTheme.labelMedium?.copyWith(
                        color: p.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: value,
                minHeight: 7,
                backgroundColor: _isBubbleFused ? p.surfaceSoft : p.aiBubble,
                color: p.accent,
              ),
            ),
          ],
        );
        if (_isBubbleFused) {
          return Container(
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: atomFill,
              borderRadius: BorderRadius.circular(14),
              border: atomBorder,
            ),
            child: progressContent,
          );
        }
        return progressContent;

      case 'KeyValue':
        final listArg = call.positional.isNotEmpty && _resolve(call.positional.first, visiting) is OpenUIList
            ? _list(call.positional.first, visiting)
            : null;
        final rows = <(String, String)>[];
        if (listArg != null) {
          for (final entry in listArg) {
            final resolved = _resolve(entry, visiting);
            if (resolved is OpenUICall) {
              rows.add((
                _string(_arg(resolved, 0, 'key'), visiting),
                _string(_arg(resolved, 1, 'value'), visiting),
              ));
            }
          }
        } else {
          for (var i = 0; i + 1 < call.positional.length; i += 2) {
            rows.add((_string(call.positional[i], visiting), _string(call.positional[i + 1], visiting)));
          }
        }
        final kvColumn = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0 && _isBubbleFused) Divider(height: 1, color: p.hairline),
              Padding(
                padding: EdgeInsets.symmetric(vertical: _isBubbleFused ? 8 : 5),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 2,
                      child: Text(rows[i].$1, style: textTheme.bodySmall?.copyWith(color: p.textMuted)),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 3,
                      child: Text(
                        rows[i].$2,
                        style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        );
        if (_isBubbleFused) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 4),
            decoration: BoxDecoration(
              color: atomFill,
              borderRadius: BorderRadius.circular(14),
              border: atomBorder,
            ),
            child: kvColumn,
          );
        }
        return kvColumn;

      case 'Table':
        final headers = _list(_arg(call, 0, 'headers'), visiting).map((e) => _string(e, visiting)).toList();
        final rows = _list(_arg(call, 1, 'rows'), visiting)
            .map((row) => _list(row, visiting).map((c) => _string(c, visiting)).toList())
            .toList();
        if (headers.isEmpty && rows.isEmpty) return const SizedBox.shrink();
        final columns = headers.isNotEmpty ? headers.length : (rows.isNotEmpty ? rows.first.length : 0);
        if (columns == 0) return const SizedBox.shrink();
        final tableView = SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            headingRowHeight: 38,
            dataRowMinHeight: 36,
            dataRowMaxHeight: 72,
            horizontalMargin: 12,
            columnSpacing: 20,
            headingRowColor: WidgetStatePropertyAll(
              _isBubbleFused ? p.surfaceSoft.withValues(alpha: 0.72) : p.surfaceSoft,
            ),
            columns: [
              for (var i = 0; i < columns; i++)
                DataColumn(
                  label: Text(
                    i < headers.length ? headers[i] : '',
                    style: textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
            ],
            rows: [
              for (final row in rows)
                DataRow(
                  cells: [
                    for (var i = 0; i < columns; i++)
                      DataCell(Text(i < row.length ? row[i] : '', style: textTheme.bodySmall)),
                  ],
                ),
            ],
          ),
        );
        if (_isBubbleFused || _isStandaloneCard) {
          return Container(
            decoration: BoxDecoration(
              color: atomFill,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: p.hairline),
            ),
            clipBehavior: Clip.antiAlias,
            child: tableView,
          );
        }
        return tableView;

      case 'List':
        final values = _list(_arg(call, 0, 'items'), visiting);
        final listColumn = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final entry in values)
              Builder(
                builder: (context) {
                  final resolved = _resolve(entry, visiting);
                  if (resolved is OpenUICall && resolved.name == 'ListItem') {
                    final title = _string(_arg(resolved, 0, 'title'), visiting);
                    final subtitle = _arg(resolved, 1, 'subtitle');
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.circle, size: 7, color: p.accent),
                      minLeadingWidth: 14,
                      title: Text(title, style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                      subtitle: subtitle == null
                          ? null
                          : Text(_string(subtitle, visiting), style: textTheme.bodySmall),
                    );
                  }
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 7),
                          child: Icon(Icons.circle, size: 6, color: p.accent),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _buildValue(context, entry, depth + 1, visiting, cardDepth: cardDepth),
                        ),
                      ],
                    ),
                  );
                },
              ),
          ],
        );
        if (_isBubbleFused) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
            decoration: BoxDecoration(
              color: atomFill,
              borderRadius: BorderRadius.circular(14),
              border: atomBorder,
            ),
            child: listColumn,
          );
        }
        return listColumn;

      case 'Callout':
        final hasTone = call.positional.length > 1;
        final tone = _argString(call, 0, 'tone', visiting, 'info');
        final text = hasTone ? _argString(call, 1, 'text', visiting) : _argString(call, 0, 'text', visiting);
        return _CalloutBox(tone: tone, text: text);

      case 'LinkCard':
        final title = _argString(call, 0, 'title', visiting, '打开链接');
        final url = _argString(call, 1, 'url', visiting);
        final subtitle = _arg(call, 2, 'subtitle');
        return Container(
          decoration: BoxDecoration(
            color: atomFill,
            borderRadius: BorderRadius.circular(14),
            border: atomBorder,
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: url.isEmpty ? null : () => openWebLink(context, url),
              child: Padding(
                padding: const EdgeInsets.all(13),
                child: Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: p.accentSoft,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(Icons.link_rounded, color: p.accent, size: 18),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title, style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                          if (subtitle != null)
                            Text(
                              _string(subtitle, visiting),
                              style: textTheme.bodySmall?.copyWith(color: p.textMuted),
                            ),
                          if (url.isNotEmpty)
                            Text(
                              url,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.labelSmall?.copyWith(color: p.accent),
                            ),
                        ],
                      ),
                    ),
                    Icon(Icons.arrow_outward_rounded, size: 17, color: p.textSubtle),
                  ],
                ),
              ),
            ),
          ),
        );

      case 'Image':
        final url = _argString(call, 0, 'url', visiting);
        final caption = _arg(call, 1, 'caption');
        final height = _argNum(call, 2, 'height', visiting, 160).clamp(60.0, 360.0).toDouble();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Image.network(
                url,
                height: height,
                width: double.infinity,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Container(
                  height: height,
                  color: p.surfaceSoft,
                  alignment: Alignment.center,
                  child: Icon(Icons.broken_image_outlined, color: p.textSubtle),
                ),
              ),
            ),
            if (caption != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(_string(caption, visiting), style: textTheme.labelSmall?.copyWith(color: p.textSubtle)),
              ),
          ],
        );

      case 'ActionButtons':
        if (widget.displayOnly) return const SizedBox.shrink();
        _hasAction = true;
        final actions = _list(_arg(call, 0, 'actions'), visiting);
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final rawAction in actions)
              Builder(
                builder: (context) {
                  final resolved = _resolve(rawAction, visiting);
                  String id;
                  String label;
                  String style;
                  if (resolved is OpenUICall && resolved.name == 'Action') {
                    id = _string(_arg(resolved, 0, 'id'), visiting, 'action');
                    label = _string(_arg(resolved, 1, 'label'), visiting, id);
                    style = _string(resolved.named['style'], visiting, 'secondary');
                  } else {
                    id = _string(rawAction, visiting);
                    label = id;
                    style = 'secondary';
                  }
                  final selected = _selectedAction == id;
                  return _RenderActionButton(
                    label: label,
                    style: style,
                    selected: selected,
                    busy: _busy,
                    onTap: () => _tapAction(id, label),
                  );
                },
              ),
          ],
        );

      case 'ChoiceList':
        if (widget.displayOnly) return const SizedBox.shrink();
        _choice = true;
        final id = _argString(call, 0, 'id', visiting, 'decision');
        final choices = _list(_arg(call, 1, 'choices'), visiting);
        final multi = _argBool(call, 2, 'multi', visiting);
        final explicitTitle =
            _string(call.named['title'] ?? call.named['label'], visiting).trim();
        final resolvedTitle =
            explicitTitle.isNotEmpty ? explicitTitle : precedingTitle?.trim();
        final selected = _choiceSelections.putIfAbsent(id, () => <String>{});
        final options = <({String value, String label})>[];
        for (final rawChoice in choices) {
          final resolved = _resolve(rawChoice, visiting);
          String value;
          String label;
          if (resolved is OpenUICall && resolved.name == 'Choice') {
            value = _string(_arg(resolved, 0, 'value'), visiting);
            label = _string(_arg(resolved, 1, 'label'), visiting, value);
          } else {
            value = _string(rawChoice, visiting);
            label = value;
          }
          options.add((value: value, label: label));
        }
        final choiceMeta = _ChoiceListMeta(
          id: id,
          title: resolvedTitle != null && resolvedTitle.isNotEmpty ? resolvedTitle : null,
          explicitTitle: explicitTitle.isNotEmpty,
          multi: multi,
          options: options,
        );
        if (!_choiceMetaById.containsKey(id)) {
          _choiceMetaOrder.add(choiceMeta);
        } else {
          final idx = _choiceMetaOrder.indexWhere((m) => m.id == id);
          if (idx >= 0) _choiceMetaOrder[idx] = choiceMeta;
        }
        _choiceMetaById[id] = choiceMeta;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (explicitTitle.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  explicitTitle,
                  style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            for (var i = 0; i < options.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              OpenUIChoiceRow(
                label: options[i].label,
                selected: selected.contains(options[i].value),
                enabled: !_busy,
                onTap: () => _toggleChoice(id, options[i].value, multi),
              ),
            ],
          ],
        );

      case 'QuickForm':
        if (widget.displayOnly) return const SizedBox.shrink();
        _hasAction = true;
        final fields = _list(_arg(call, 0, 'fields'), visiting);
        final submitLabel = _argString(call, 1, 'submit_label', visiting, '提交');
        final widgets = <Widget>[];
        for (final raw in fields) {
          final resolved = _resolve(raw, visiting);
          if (resolved is! OpenUICall) continue;
          final name = _string(_arg(resolved, 0, 'name'), visiting, 'field');
          final label = _string(_arg(resolved, 1, 'label'), visiting, name);
          final fieldMeta = _FormFieldMeta(name: name, label: label);
          if (!_fieldMetaByName.containsKey(name)) {
            _fieldMetaOrder.add(fieldMeta);
          } else {
            final idx = _fieldMetaOrder.indexWhere((f) => f.name == name);
            if (idx >= 0) _fieldMetaOrder[idx] = fieldMeta;
          }
          _fieldMetaByName[name] = fieldMeta;
          final placeholder = resolved.named['placeholder'] == null
              ? null
              : _string(resolved.named['placeholder'], visiting);
          widgets.add(
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: TextFormField(
                key: Key('openui-field-$name'),
                initialValue: _formValues[name] ?? '',
                onChanged: (value) => _formValues[name] = value,
                decoration: InputDecoration(labelText: label, hintText: placeholder),
              ),
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ...widgets,
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed: _busy ? null : () => _submitForm(submitLabel),
                child: Text(submitLabel),
              ),
            ),
          ],
        );

      case 'Tabs':
        final tabs = _list(_arg(call, 0, 'tabs'), visiting);
        return _buildChildren(context, tabs, depth, visiting, cardDepth: cardDepth);

      case 'Action':
      case 'Choice':
      case 'Field':
      case 'ListItem':
      case 'Tab':
        return const SizedBox.shrink();

      default:
        return _CalloutBox(tone: 'warn', text: '不支持的 OpenUI 组件：${call.name}');
    }
  }

  Future<void> _toggleChoice(String id, String value, bool multi) async {
    final selected = _choiceSelections.putIfAbsent(id, () => <String>{});
    setState(() {
      if (multi) {
        if (!selected.add(value)) selected.remove(value);
      } else {
        selected
          ..clear()
          ..add(value);
      }
    });
  }

  Future<void> _submitForm([String submitLabel = '提交']) async {
    await _emit('submit', {
      'values': Map<String, String>.from(_formValues),
      if (submitLabel.trim().isNotEmpty) 'action_label': submitLabel.trim(),
    });
  }
}

class _RenderActionButton extends StatelessWidget {
  const _RenderActionButton({
    required this.label,
    required this.style,
    required this.selected,
    required this.busy,
    required this.onTap,
  });

  final String label;
  final String style;
  final bool selected;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final child = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (selected) ...[const Icon(Icons.check_rounded, size: 16), const SizedBox(width: 5)],
        Text(label),
      ],
    );
    if (style == 'primary') {
      return FilledButton(onPressed: busy || selected ? null : onTap, child: child);
    }
    if (style == 'danger') {
      return FilledButton(
        style: FilledButton.styleFrom(backgroundColor: p.danger, foregroundColor: p.onDanger),
        onPressed: busy || selected ? null : onTap,
        child: child,
      );
    }
    return FilledButton.tonal(
      style: FilledButton.styleFrom(
        backgroundColor: selected ? p.accentSoft : p.surfaceSoft,
        foregroundColor: selected ? p.accent : p.textPrimary,
      ),
      onPressed: busy || selected ? null : onTap,
      child: child,
    );
  }
}

class _BadgePill extends StatelessWidget {
  const _BadgePill({required this.label, required this.tone});

  final String label;
  final String tone;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final (bg, fg) = switch (tone) {
      'success' || 'good' => (p.successSoft, p.success),
      'warn' || 'warning' => (p.warningSoft, p.warning),
      'danger' || 'error' => (p.dangerSoft, p.danger),
      'info' => (p.accentSoft, p.accent),
      _ => (p.surfaceSoft, p.textMuted),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.w700,
            ),
      ),
    );
  }
}

class _CalloutBox extends StatelessWidget {
  const _CalloutBox({required this.tone, required this.text});

  final String tone;
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final (icon, color, bg) = switch (tone) {
      'warn' || 'warning' => (Icons.info_outline_rounded, p.warning, p.warningSoft),
      'danger' || 'error' => (Icons.error_outline_rounded, p.danger, p.dangerSoft),
      'success' || 'good' => (Icons.check_circle_outline_rounded, p.success, p.successSoft),
      _ => (Icons.lightbulb_outline_rounded, p.accent, p.accentSoft),
    };
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              text.isEmpty ? '提示' : text,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w600,
                    height: 1.45,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}
