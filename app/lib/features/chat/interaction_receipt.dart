import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../core/theme.dart';

class InteractionChoiceGroup {
  const InteractionChoiceGroup({
    required this.id,
    this.title,
    required this.labels,
    this.values = const [],
  });

  final String id;
  final String? title;
  final List<String> labels;
  final List<String> values;
}

class InteractionFormField {
  const InteractionFormField({
    required this.name,
    required this.label,
    required this.value,
  });

  final String name;
  final String label;
  final String value;
}

class InteractionReceiptData {
  const InteractionReceiptData({
    this.contextSummary,
    this.actionId,
    this.actionLabel,
    this.choices = const [],
    this.fields = const [],
    this.fallbackText = '',
    this.rawJson,
    required this.copyText,
  });

  final String? contextSummary;
  final String? actionId;
  final String? actionLabel;
  final List<InteractionChoiceGroup> choices;
  final List<InteractionFormField> fields;
  final String fallbackText;
  final String? rawJson;
  final String copyText;

  bool get hasStructuredDetails => choices.isNotEmpty || fields.isNotEmpty;

  String? get displayAction {
    final label = actionLabel?.trim();
    final id = actionId?.trim();
    final normId = (id ?? '').toLowerCase();
    final normLabel = (label ?? '').toLowerCase();
    if (!hasStructuredDetails) {
      if (label != null && label.isNotEmpty) return label;
      if (id != null && id.isNotEmpty) return id;
      return null;
    }
    if (normLabel == '提交' || normLabel == 'submit') return null;
    if (label != null && label.isNotEmpty) return label;
    if (id != null && id.isNotEmpty && normId != 'submit' && normId != 'submit_all') {
      return id;
    }
    return null;
  }

  static String _trimText(dynamic v) => v == null ? '' : '$v'.trim();

  static String? _cleanOneLineContext(String? raw) {
    if (raw == null) return null;
    for (final line in raw.split('\n')) {
      final cleaned = line.replaceFirst(RegExp(r'^[#>*\-\s]+'), '').trim();
      if (cleaned.isNotEmpty) {
        return cleaned.length > 80 ? '${cleaned.substring(0, 80)}…' : cleaned;
      }
    }
    return null;
  }

  static ({String? contextSummary, Map<String, dynamic> actionMap})? _parseLegacyContent(
    String contentMd,
  ) {
    final trimmed = contentMd.trim();
    if (!trimmed.startsWith('卡片回复')) return null;
    final prefixMatch = RegExp(r'^卡片回复[ \t]*·[ \t]*').firstMatch(trimmed);
    if (prefixMatch == null) return null;
    final afterPrefix = trimmed.substring(prefixMatch.end);
    if (!afterPrefix.endsWith('}')) return null;

    ({String? contextSummary, Map<String, dynamic> actionMap})? tryDecodeAt(
      int jsonStart,
      String rawContext,
    ) {
      final candidate = afterPrefix.substring(jsonStart).trim();
      try {
        final decoded = jsonDecode(candidate);
        if (decoded is Map) {
          final map = decoded.cast<String, dynamic>();
          if (map.containsKey('card_id') ||
              map.containsKey('action_id') ||
              map.containsKey('payload')) {
            return (
              contextSummary: _cleanOneLineContext(rawContext),
              actionMap: map,
            );
          }
        }
      } catch (_) {}
      return null;
    }

    var searchFrom = afterPrefix.length;
    while (searchFrom > 0) {
      final idx = afterPrefix.lastIndexOf('\n{', searchFrom - 1);
      if (idx < 0) break;
      final parsed = tryDecodeAt(idx + 1, afterPrefix.substring(0, idx).trim());
      if (parsed != null) return parsed;
      searchFrom = idx;
    }
    if (afterPrefix.startsWith('{')) {
      return tryDecodeAt(0, '');
    }
    return null;
  }

  static List<InteractionChoiceGroup> _extractChoices(
    Map<String, dynamic>? meta,
    Map<String, dynamic> payload,
  ) {
    final groups = <InteractionChoiceGroup>[];
    final seenIds = <String>{};
    final rawChoicesMap = payload['choices'];

    // Never trim identifiers. An empty string can be a selected option.
    List<String> submittedValues(dynamic raw) =>
        (raw is List ? raw : [raw]).whereType<Object>().map((v) => v.toString()).toSet().toList();

    String fallbackLabel(String value) => value.trim().isEmpty ? '（空值）' : value.trim();

    void parseList(dynamic rawList) {
      if (rawList is! List) return;
      for (final raw in rawList) {
        if (raw is! Map) continue;
        final item = raw.cast<String, dynamic>();
        final id = item['id'];
        if (id is! String || seenIds.contains(id)) continue;
        final hints = <String, String>{};

        void addOption(dynamic value, dynamic label) {
          final text = _trimText(label);
          if (value == null && text.isEmpty) return;
          final key = value?.toString() ?? text;
          hints[key] = text.isEmpty ? fallbackLabel(key) : text;
        }

        if (item['selected'] is List) {
          for (final sel in item['selected'] as List) {
            if (sel is Map) {
              addOption(sel['value'], sel['label']);
            } else {
              addOption(sel, null);
            }
          }
        } else {
          final rawLabels = item['labels'] is List ? item['labels'] as List : const [];
          final rawValues = item['values'] is List ? item['values'] as List : const [];
          for (var i = 0; i < rawLabels.length || i < rawValues.length; i++) {
            addOption(i < rawValues.length ? rawValues[i] : null,
                i < rawLabels.length ? rawLabels[i] : null);
          }
        }
        var values = hints.keys.toList();
        if (rawChoicesMap is Map) {
          final submitted = submittedValues(rawChoicesMap[id]);
          if (submitted.isEmpty) continue;
          values = {...hints.keys.where(submitted.contains), ...submitted}.toList();
        }
        if (values.isEmpty) continue;
        final labels = [for (final value in values) hints[value] ?? fallbackLabel(value)];
        final title = _trimText(item['title']);
        groups.add(
          InteractionChoiceGroup(
            id: id,
            title: title.isEmpty ? null : title,
            labels: labels,
            values: values,
          ),
        );
        seenIds.add(id);
      }
    }

    parseList(meta?['choices']);
    parseList(payload['choice_details']);

    if (rawChoicesMap is Map) {
      for (final entry in rawChoicesMap.entries) {
        final id = entry.key;
        if (id is! String || seenIds.contains(id)) continue;
        final vals = submittedValues(entry.value);
        if (vals.isEmpty) continue;
        groups.add(InteractionChoiceGroup(id: id, labels: vals.map(fallbackLabel).toList(), values: vals));
        seenIds.add(id);
      }
    }
    return groups;
  }

  static List<InteractionFormField> _extractFields(
    Map<String, dynamic>? meta,
    Map<String, dynamic> payload,
  ) {
    final fields = <InteractionFormField>[];
    final seenNames = <String>{};
    final rawValues = payload['values'];

    void parseList(dynamic rawList) {
      if (rawList is! List) return;
      for (final raw in rawList) {
        if (raw is! Map) continue;
        final item = raw.cast<String, dynamic>();
        final name = _trimText(item['name']);
        final value = _trimText(rawValues is Map ? rawValues[name] : item['value']);
        if (name.isEmpty || value.isEmpty || seenNames.contains(name)) continue;
        final label = _trimText(item['label']);
        fields.add(
          InteractionFormField(
            name: name,
            label: label.isEmpty ? name : label,
            value: value,
          ),
        );
        seenNames.add(name);
      }
    }

    parseList(meta?['fields']);
    parseList(payload['form_fields']);

    if (rawValues is Map) {
      for (final entry in rawValues.entries) {
        final name = _trimText(entry.key);
        final value = _trimText(entry.value);
        if (name.isEmpty || value.isEmpty || seenNames.contains(name)) continue;
        fields.add(InteractionFormField(name: name, label: name, value: value));
        seenNames.add(name);
      }
    }
    return fields;
  }

  factory InteractionReceiptData.fromMessage(Message message) {
    final meta = message.interaction;
    final legacy = _parseLegacyContent(message.contentMd);
    final rawPayloadObj = meta?['payload'] ?? legacy?.actionMap['payload'];
    final payload = rawPayloadObj is Map
        ? rawPayloadObj.cast<String, dynamic>()
        : <String, dynamic>{};

    final cardTitle = _trimText(meta?['card_title']).isNotEmpty
        ? _trimText(meta?['card_title'])
        : _trimText(payload['card_title']);
    final metaContext = _trimText(meta?['context_summary']);
    final contextSummary = metaContext.isNotEmpty
        ? metaContext
        : (cardTitle.isNotEmpty ? cardTitle : legacy?.contextSummary);

    final actionId = _trimText(meta?['action_id']).isNotEmpty
        ? _trimText(meta?['action_id'])
        : (_trimText(legacy?.actionMap['action_id']).isNotEmpty
            ? _trimText(legacy?.actionMap['action_id'])
            : _trimText(payload['action_id']));
    final actionLabel = _trimText(meta?['action_label']).isNotEmpty
        ? _trimText(meta?['action_label'])
        : _trimText(payload['action_label']);

    final choices = _extractChoices(meta, payload);
    final fields = _extractFields(meta, payload);

    String? rawJson;
    if (legacy != null) {
      rawJson = const JsonEncoder.withIndent('  ').convert(legacy.actionMap);
    } else if (meta != null) {
      final rawView = <String, dynamic>{
        if (meta['card_id'] != null) 'card_id': meta['card_id'],
        if (meta['message_id'] != null) 'message_id': meta['message_id'],
        if (meta['feed_item_id'] != null) 'feed_item_id': meta['feed_item_id'],
        if (meta['action_id'] != null) 'action_id': meta['action_id'],
        if (payload.isNotEmpty) 'payload': payload,
      };
      if (rawView.isNotEmpty) {
        rawJson = const JsonEncoder.withIndent('  ').convert(rawView);
      }
    }

    final metaSummary = _trimText(meta?['summary']);
    final plainFallback = legacy == null ? message.contentMd.trim() : '';

    final summaryLines = <String>[];
    for (final group in choices) {
      final joined = group.labels.join('、');
      if (group.title != null && group.title!.isNotEmpty) {
        summaryLines.add('${group.title}：$joined');
      } else {
        summaryLines.add(joined);
      }
    }
    for (final field in fields) {
      summaryLines.add('${field.label}：${field.value}');
    }
    final builtReceipt = InteractionReceiptData(
      contextSummary: contextSummary,
      actionId: actionId.isEmpty ? null : actionId,
      actionLabel: actionLabel.isEmpty ? null : actionLabel,
      choices: choices,
      fields: fields,
      fallbackText: metaSummary.isNotEmpty ? metaSummary : plainFallback,
      rawJson: rawJson,
      copyText: '',
    );

    final actionText = builtReceipt.displayAction;
    if (summaryLines.isEmpty) {
      if (actionText != null && actionText.isNotEmpty) {
        summaryLines.add(actionText);
      } else if (builtReceipt.fallbackText.isNotEmpty) {
        summaryLines.add(builtReceipt.fallbackText);
      }
    } else if (actionText != null && actionText.isNotEmpty) {
      summaryLines.add('操作：$actionText');
    }

    if (contextSummary != null && contextSummary.isNotEmpty) {
      summaryLines.insert(0, '卡片回复 · $contextSummary');
    }
    final copyText = summaryLines.join('\n');

    return InteractionReceiptData(
      contextSummary: builtReceipt.contextSummary,
      actionId: builtReceipt.actionId,
      actionLabel: builtReceipt.actionLabel,
      choices: builtReceipt.choices,
      fields: builtReceipt.fields,
      fallbackText: builtReceipt.fallbackText,
      rawJson: builtReceipt.rawJson,
      copyText: copyText,
    );
  }
}

class InteractionReceiptCard extends StatefulWidget {
  const InteractionReceiptCard({
    super.key,
    required this.receipt,
    required this.borderRadius,
    this.highlighted = false,
  });

  final InteractionReceiptData receipt;
  final BorderRadius borderRadius;
  final bool highlighted;

  @override
  State<InteractionReceiptCard> createState() => _InteractionReceiptCardState();
}

class _InteractionReceiptCardState extends State<InteractionReceiptCard> {
  bool _showRaw = false;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final receipt = widget.receipt;
    final displayAction = receipt.displayAction;
    final headerText = receipt.contextSummary != null && receipt.contextSummary!.isNotEmpty
        ? '卡片回复 · ${receipt.contextSummary}'
        : '卡片回复';

    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.84),
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
      decoration: BoxDecoration(
        color: p.elevated,
        borderRadius: widget.borderRadius,
        border: Border.all(
          color: p.accent.withValues(alpha: 0.24),
          width: 1.0,
        ),
        boxShadow: p.cardShadow,
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: widget.borderRadius,
        border: Border.all(
          color: widget.highlighted ? p.accent : p.accent.withValues(alpha: 0),
          width: 1.6,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SelectionContainer.disabled(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: p.accentSoft,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Icon(Icons.touch_app_rounded, size: 13, color: p.accent),
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    headerText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelSmall?.copyWith(
                      color: p.textMuted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          if (receipt.choices.isNotEmpty) ...[
            for (var i = 0; i < receipt.choices.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              _ChoiceReceiptSection(group: receipt.choices[i]),
            ],
          ],
          if (receipt.fields.isNotEmpty) ...[
            if (receipt.choices.isNotEmpty) const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(
                color: p.surfaceSoft,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < receipt.fields.length; i++) ...[
                    if (i > 0) Divider(height: 12, color: p.hairline),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 112),
                          child: Text(
                            '${receipt.fields[i].label}：',
                            style: textTheme.bodySmall?.copyWith(
                              color: p.textMuted,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            receipt.fields[i].value,
                            style: textTheme.bodySmall?.copyWith(
                              color: p.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (displayAction != null && displayAction.isNotEmpty) ...[
            if (receipt.hasStructuredDetails) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.arrow_forward_rounded, size: 13, color: p.accent),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      displayAction,
                      style: textTheme.labelMedium?.copyWith(
                        color: p.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ] else
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                decoration: BoxDecoration(
                  color: p.accentSoft,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.check_rounded, size: 15, color: p.accent),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        displayAction,
                        style: textTheme.bodyMedium?.copyWith(
                          color: p.textPrimary,
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ] else if (!receipt.hasStructuredDetails && receipt.fallbackText.isNotEmpty)
            Text(
              receipt.fallbackText,
              style: textTheme.bodyMedium?.copyWith(
                color: p.textPrimary,
                fontWeight: FontWeight.w500,
                height: 1.44,
              ),
            ),
          if (receipt.rawJson != null) ...[
            const SizedBox(height: 8),
            SelectionContainer.disabled(
              child: InkWell(
                key: const Key('interaction-raw-toggle'),
                borderRadius: BorderRadius.circular(8),
                onTap: () => setState(() => _showRaw = !_showRaw),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _showRaw ? Icons.expand_less_rounded : Icons.code_rounded,
                        size: 13,
                        color: p.textSubtle,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _showRaw ? '收起原始数据' : '查看原始数据',
                        style: textTheme.labelSmall?.copyWith(
                          color: p.textSubtle,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (_showRaw) ...[
              const SizedBox(height: 6),
              Container(
                key: const Key('interaction-raw-json'),
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: p.codeSurface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: p.hairline),
                ),
                child: Text(
                  receipt.rawJson!,
                  style: textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    fontSize: 11.5,
                    color: p.textMuted,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _ChoiceReceiptSection extends StatelessWidget {
  const _ChoiceReceiptSection({required this.group});

  final InteractionChoiceGroup group;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (group.title != null && group.title!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 5),
            child: Text(
              group.title!,
              style: textTheme.labelSmall?.copyWith(
                color: p.textMuted,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final label in group.labels)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: p.accentSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.check_rounded, size: 13, color: p.accent),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        label,
                        style: textTheme.bodySmall?.copyWith(
                          color: p.textPrimary,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }
}
