import '../core/models.dart';
import 'parser.dart';

const Set<String> openUIInteractiveComponents = {
  'ChoiceList',
  'ActionButtons',
  'QuickForm',
};

const Set<String> _openUIContainerComponents = {
  'Card',
  'Stack',
  'Row',
  'Grid',
  'Tabs',
};

const Set<String> _openUIHelperComponents = {
  'Action',
  'Choice',
  'Field',
  'ListItem',
  'Tab',
};

class OpenUIChoiceOption {
  const OpenUIChoiceOption({required this.value, required this.label});

  final String value;
  final String label;
}

class OpenUIChoiceGroupSpec {
  const OpenUIChoiceGroupSpec({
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
  final List<OpenUIChoiceOption> options;
}

class OpenUIActionItemSpec {
  const OpenUIActionItemSpec({
    required this.id,
    required this.label,
    required this.style,
  });

  final String id;
  final String label;
  final String style;
}

class OpenUIFormFieldSpec {
  const OpenUIFormFieldSpec({
    required this.name,
    required this.label,
    this.placeholder,
  });

  final String name;
  final String label;
  final String? placeholder;
}

class OpenUIQuickFormSpec {
  const OpenUIQuickFormSpec({
    required this.fields,
    required this.submitLabel,
  });

  final List<OpenUIFormFieldSpec> fields;
  final String submitLabel;
}

class OpenUIInteractiveSpec {
  const OpenUIInteractiveSpec({
    this.cardTitle,
    this.promptText,
    this.choiceGroups = const [],
    this.forms = const [],
    this.actions = const [],
  });

  final String? cardTitle;
  final String? promptText;
  final List<OpenUIChoiceGroupSpec> choiceGroups;
  final List<OpenUIQuickFormSpec> forms;
  final List<OpenUIActionItemSpec> actions;

  bool get isEmpty => choiceGroups.isEmpty && forms.isEmpty && actions.isEmpty;
  bool get isNotEmpty => !isEmpty;

  String get defaultTitle {
    final trimmed = cardTitle?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    if (choiceGroups.isNotEmpty) {
      final firstTitle = choiceGroups.first.title?.trim();
      if (firstTitle != null && firstTitle.isNotEmpty) return firstTitle;
      return choiceGroups.first.multi ? '请选择（可多选）' : '请选择一项';
    }
    if (forms.isNotEmpty) return '请填写信息';
    return '待确认操作';
  }

  String? get modeBadge {
    if (forms.isNotEmpty) return '表单';
    if (choiceGroups.length == 1) {
      return choiceGroups.first.multi ? '多选' : '单选';
    }
    if (choiceGroups.length > 1) return '多项选择';
    return null;
  }

  OpenUIInteractiveSpec mergeWith(OpenUIInteractiveSpec other) {
    if (other.isEmpty) return this;
    if (isEmpty) return other;
    return OpenUIInteractiveSpec(
      cardTitle: (cardTitle?.trim().isNotEmpty == true) ? cardTitle : other.cardTitle,
      promptText: (promptText?.trim().isNotEmpty == true) ? promptText : other.promptText,
      choiceGroups: [...choiceGroups, ...other.choiceGroups],
      forms: [...forms, ...other.forms],
      actions: [...actions, ...other.actions],
    );
  }
}

class OpenUISplitResult {
  const OpenUISplitResult({
    this.displayDocument,
    this.interactive,
    this.hasDisplayData = false,
  });

  final OpenUIDocument? displayDocument;
  final OpenUIInteractiveSpec? interactive;
  final bool hasDisplayData;

  bool get hasDisplay => displayDocument != null;
  bool get hasInteractive => interactive != null && interactive!.isNotEmpty;
}

class ResolvedMessageSegment {
  const ResolvedMessageSegment.markdown(this.markdown)
      : openuiDocument = null,
        isLoadingCard = false;

  const ResolvedMessageSegment.openui(this.openuiDocument)
      : markdown = null,
        isLoadingCard = false;

  const ResolvedMessageSegment.loadingCard()
      : markdown = null,
        openuiDocument = null,
        isLoadingCard = true;

  final String? markdown;
  final OpenUIDocument? openuiDocument;
  final bool isLoadingCard;

  bool get isMarkdown => markdown != null;
  bool get isOpenUI => openuiDocument != null;
}

class ResolvedMessageContent {
  const ResolvedMessageContent({
    required this.segments,
    required this.hasMarkdownText,
    required this.hasDisplayOpenUI,
    this.interactive,
  });

  final List<ResolvedMessageSegment> segments;
  final bool hasMarkdownText;
  final bool hasDisplayOpenUI;
  final OpenUIInteractiveSpec? interactive;

  bool get isPureDisplayCard => !hasMarkdownText && hasDisplayOpenUI;
}

String _valueToString(OpenUIValue? value, [String fallback = '']) {
  return switch (value) {
    OpenUIString(:final value) => value,
    OpenUINumber(:final value) =>
      value == value.roundToDouble() ? value.toInt().toString() : value.toString(),
    OpenUIBool(:final value) => value ? 'true' : 'false',
    OpenUINull() => '',
    OpenUIList(:final items) => items.map(_valueToString).join(', '),
    OpenUIMap(:final entries) =>
      entries.entries.map((e) => '${e.key}: ${_valueToString(e.value)}').join(', '),
    OpenUIReference(:final name) => name,
    OpenUICall(:final name) => name,
    null => fallback,
  };
}

List<OpenUIValue> _valueToList(OpenUIValue? value) {
  if (value is OpenUIList) return value.items;
  if (value == null) return const [];
  return [value];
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

OpenUISplitResult splitOpenUIDocument(
  OpenUIDocument document, {
  bool hasSurroundingText = false,
}) {
  final root = document.resolveRoot();
  if (root == null) {
    return const OpenUISplitResult();
  }

  String? cardTitle;
  String? promptText;
  final choiceGroups = <OpenUIChoiceGroupSpec>[];
  final forms = <OpenUIQuickFormSpec>[];
  final actions = <OpenUIActionItemSpec>[];
  var hasDisplayData = false;
  var hasBodyText = false;

  void recordChoiceList(OpenUICall call, String? precedingTitle) {
    final id = call.str(0, 'id', 'decision') ?? 'decision';
    final rawChoices = _valueToList(call.arg(1, 'choices'));
    final multi = call.boolValue(2, 'multi', false);
    final explicitTitle =
        _valueToString(call.named['title'] ?? call.named['label']).trim();
    final resolvedTitle = explicitTitle.isNotEmpty ? explicitTitle : precedingTitle?.trim();
    final options = <OpenUIChoiceOption>[];
    for (final raw in rawChoices) {
      if (raw is OpenUICall && raw.name == 'Choice') {
        final value = _valueToString(raw.arg(0, 'value'));
        final label = _valueToString(raw.arg(1, 'label'), value);
        options.add(OpenUIChoiceOption(value: value, label: label));
      } else {
        final value = _valueToString(raw);
        if (value.isNotEmpty) {
          options.add(OpenUIChoiceOption(value: value, label: value));
        }
      }
    }
    if (options.isEmpty) return;
    choiceGroups.add(
      OpenUIChoiceGroupSpec(
        id: id,
        title: resolvedTitle != null && resolvedTitle.isNotEmpty ? resolvedTitle : null,
        explicitTitle: explicitTitle.isNotEmpty,
        multi: multi,
        options: options,
      ),
    );
  }

  void recordActionButtons(OpenUICall call) {
    final rawActions = _valueToList(call.arg(0, 'actions'));
    for (final raw in rawActions) {
      if (raw is OpenUICall && raw.name == 'Action') {
        final id = _valueToString(raw.arg(0, 'id'), 'action');
        final label = _valueToString(raw.arg(1, 'label'), id);
        final style = _valueToString(raw.named['style'], 'secondary');
        actions.add(OpenUIActionItemSpec(id: id, label: label, style: style));
      } else {
        final id = _valueToString(raw).trim();
        if (id.isNotEmpty) {
          actions.add(OpenUIActionItemSpec(id: id, label: id, style: 'secondary'));
        }
      }
    }
  }

  void recordQuickForm(OpenUICall call) {
    final rawFields = _valueToList(call.arg(0, 'fields'));
    final submitLabel = _valueToString(call.arg(1, 'submit_label'), '提交');
    final fields = <OpenUIFormFieldSpec>[];
    for (final raw in rawFields) {
      if (raw is! OpenUICall) continue;
      final name = _valueToString(raw.arg(0, 'name'), 'field');
      final label = _valueToString(raw.arg(1, 'label'), name);
      final placeholder = raw.named['placeholder'] == null
          ? null
          : _valueToString(raw.named['placeholder']);
      fields.add(
        OpenUIFormFieldSpec(
          name: name,
          label: label,
          placeholder: placeholder != null && placeholder.isNotEmpty ? placeholder : null,
        ),
      );
    }
    if (fields.isEmpty) return;
    forms.add(
      OpenUIQuickFormSpec(
        fields: fields,
        submitLabel: submitLabel.trim().isEmpty ? '提交' : submitLabel.trim(),
      ),
    );
  }

  List<OpenUIValue> trimDividers(List<OpenUIValue> items) {
    final out = <OpenUIValue>[];
    for (final item in items) {
      final isDiv = item is OpenUICall && item.name == 'Divider';
      if (isDiv) {
        if (out.isEmpty) continue;
        final prevIsDiv = out.last is OpenUICall && (out.last as OpenUICall).name == 'Divider';
        if (prevIsDiv) continue;
      }
      out.add(item);
    }
    while (out.isNotEmpty && out.last is OpenUICall && (out.last as OpenUICall).name == 'Divider') {
      out.removeLast();
    }
    return out;
  }

  late OpenUIValue? Function(OpenUIValue value, int depth) splitValue;

  List<OpenUIValue> splitChildren(List<OpenUIValue> values, int depth) {
    final kept = <OpenUIValue>[];
    String? pendingTitle;
    int? pendingTitleIndex;
    String? pendingTextHeading;
    int? pendingTextHeadingIndex;

    for (final item in values) {
      if (item is OpenUICall && item.name == 'ChoiceList') {
        final useTitle = pendingTitle != null && pendingTitle != cardTitle;
        final chosenHeading = useTitle
            ? pendingTitle
            : (pendingTextHeading ?? pendingTitle);
        // Move the preceding section heading into the Dock with this ChoiceList
        // instead of leaving an orphaned heading label in the chat bubble.
        if (useTitle && pendingTitleIndex != null && pendingTitleIndex == kept.length - 1) {
          kept.removeLast();
        } else if (!useTitle &&
            pendingTextHeading != null &&
            pendingTextHeadingIndex != null &&
            pendingTextHeadingIndex == kept.length - 1) {
          kept.removeLast();
        }
        recordChoiceList(item, chosenHeading);
        pendingTitle = null;
        pendingTitleIndex = null;
        pendingTextHeading = null;
        pendingTextHeadingIndex = null;
        continue;
      }

      if (item is OpenUICall && item.name == 'ActionButtons') {
        recordActionButtons(item);
        pendingTitle = null;
        pendingTitleIndex = null;
        pendingTextHeading = null;
        pendingTextHeadingIndex = null;
        continue;
      }

      if (item is OpenUICall && item.name == 'QuickForm') {
        recordQuickForm(item);
        pendingTitle = null;
        pendingTitleIndex = null;
        pendingTextHeading = null;
        pendingTextHeadingIndex = null;
        continue;
      }

      if (item is OpenUICall && item.name == 'Title') {
        final heading = _valueToString(item.arg(0, 'text')).trim();
        if (heading.isNotEmpty) {
          cardTitle ??= heading;
          kept.add(item);
          pendingTitle = heading;
          pendingTitleIndex = kept.length - 1;
          pendingTextHeading = null;
          pendingTextHeadingIndex = null;
        }
        continue;
      }

      if (item is OpenUICall && item.name == 'Text') {
        final rawText = _valueToString(item.arg(0, 'text')).trim();
        if (rawText.isNotEmpty) {
          final asHeading = _asHeadingText(rawText);
          kept.add(item);
          if (asHeading != null) {
            pendingTextHeading = asHeading;
            pendingTextHeadingIndex = kept.length - 1;
          } else {
            hasBodyText = true;
            promptText ??= rawText;
            pendingTextHeading = null;
            pendingTextHeadingIndex = null;
          }
          pendingTitle = null;
          pendingTitleIndex = null;
        }
        continue;
      }

      pendingTitle = null;
      pendingTitleIndex = null;
      pendingTextHeading = null;
      pendingTextHeadingIndex = null;

      final child = splitValue(item, depth + 1);
      if (child != null) kept.add(child);
    }
    return trimDividers(kept);
  }

  splitValue = (OpenUIValue value, int depth) {
    if (depth > 24) return value;
    if (value is OpenUIList) {
      final kept = splitChildren(value.items, depth + 1);
      return kept.isEmpty ? null : OpenUIList(kept);
    }
    if (value is! OpenUICall) {
      final text = _valueToString(value).trim();
      if (text.isEmpty) return null;
      hasBodyText = true;
      return value;
    }

    switch (value.name) {
      case 'ChoiceList':
        recordChoiceList(value, null);
        return null;
      case 'ActionButtons':
        recordActionButtons(value);
        return null;
      case 'QuickForm':
        recordQuickForm(value);
        return null;
      case 'Card':
        final explicitTitle = value.named['title'] == null
            ? null
            : _valueToString(value.named['title']).trim();
        if (explicitTitle != null && explicitTitle.isNotEmpty) {
          cardTitle ??= explicitTitle;
        }
        final childrenArg = value.positional.isNotEmpty
            ? _valueToList(value.positional.first)
            : _valueToList(value.named['children']);
        final kept = splitChildren(childrenArg, depth + 1);
        final hasTitle = explicitTitle != null && explicitTitle.isNotEmpty;
        if (kept.isEmpty && !hasTitle) return null;
        return OpenUICall(
          'Card',
          [OpenUIList(kept)],
          {
            if (hasTitle) 'title': OpenUIString(explicitTitle),
          },
        );
      case 'Stack':
      case 'Row':
      case 'Grid':
      case 'Tabs':
        final argKey = value.name == 'Tabs' ? 'tabs' : 'children';
        final childrenArg = value.positional.isNotEmpty
            ? _valueToList(value.positional.first)
            : _valueToList(value.named[argKey]);
        final kept = splitChildren(childrenArg, depth + 1);
        if (kept.isEmpty) return null;
        return OpenUICall(value.name, [OpenUIList(kept)], value.named);
      case 'Title':
        final heading = _valueToString(value.arg(0, 'text')).trim();
        if (heading.isEmpty) return null;
        cardTitle ??= heading;
        return value;
      case 'Text':
        final rawText = _valueToString(value.arg(0, 'text')).trim();
        if (rawText.isEmpty) return null;
        hasBodyText = true;
        promptText ??= rawText;
        return value;
      case 'Divider':
        return value;
      default:
        if (!_openUIHelperComponents.contains(value.name)) {
          hasDisplayData = true;
        }
        return value;
    }
  };

  final displayRoot = splitValue(root, 0);

  // Normalize single ChoiceList title duplicating cardTitle (matches renderer/server behavior).
  final normalizedChoices = choiceGroups.length == 1 && cardTitle != null
      ? [
          for (final g in choiceGroups)
            if (!g.explicitTitle && g.title == cardTitle)
              OpenUIChoiceGroupSpec(
                id: g.id,
                title: null,
                explicitTitle: false,
                multi: g.multi,
                options: g.options,
              )
            else
              g,
        ]
      : choiceGroups;

  final spec = OpenUIInteractiveSpec(
    cardTitle: cardTitle,
    promptText: hasDisplayData ? null : promptText,
    choiceGroups: normalizedChoices,
    forms: forms,
    actions: actions,
  );

  // When surrounding Markdown text already frames an interactive-only card,
  // avoid leaving a lonely title-only stub in the bubble (the Dock header shows it).
  OpenUIDocument? displayDoc;
  if (displayRoot != null) {
    final suppressTitleOnlyStub =
        spec.isNotEmpty && hasSurroundingText && !hasDisplayData && !hasBodyText;
    if (!suppressTitleOnlyStub) {
      displayDoc = OpenUIDocument(
        definitions: {'root': displayRoot},
        errors: const [],
      );
    }
  }

  return OpenUISplitResult(
    displayDocument: displayDoc,
    interactive: spec.isNotEmpty ? spec : null,
    hasDisplayData: hasDisplayData,
  );
}

final Expando<ResolvedMessageContent> _splitMessageOpenUICache =
    Expando<ResolvedMessageContent>('splitMessageOpenUI');

ResolvedMessageContent splitMessageOpenUI(Message message) {
  final cached = _splitMessageOpenUICache[message];
  if (cached != null) return cached;
  final computed = _computeSplitMessageOpenUI(message);
  _splitMessageOpenUICache[message] = computed;
  return computed;
}

ResolvedMessageContent _computeSplitMessageOpenUI(Message message) {
  final blocks = message.contentBlocks;
  if (blocks.any((b) => (b.isMarkdown && b.content.trim().isNotEmpty) ||
      (b.isOpenUI && b.dsl.trim().isNotEmpty))) {
    final hasMarkdown = blocks.any((b) => b.isMarkdown && b.content.trim().isNotEmpty);
    final segments = <ResolvedMessageSegment>[];
    OpenUIInteractiveSpec? combinedInteractive;
    var hasDisplayOpenUI = false;

    for (final block in blocks) {
      if (block.isMarkdown) {
        final text = block.content;
        if (text.trim().isNotEmpty) {
          segments.add(ResolvedMessageSegment.markdown(text));
        }
      } else if (block.isOpenUI && block.dsl.trim().isNotEmpty) {
        final doc = parseOpenUI(block.dsl);
        final split = splitOpenUIDocument(doc, hasSurroundingText: hasMarkdown);
        if (split.displayDocument != null) {
          segments.add(ResolvedMessageSegment.openui(split.displayDocument!));
          hasDisplayOpenUI = true;
        }
        if (split.interactive != null) {
          combinedInteractive = combinedInteractive == null
              ? split.interactive
              : combinedInteractive.mergeWith(split.interactive!);
        }
      }
    }

    if (segments.isEmpty && combinedInteractive == null) {
      // A malformed structured block should not erase a legacy text fallback.
      segments.add(ResolvedMessageSegment.markdown(
        message.contentMd.trim().isEmpty ? '[卡片内容不完整]' : message.contentMd,
      ));
    }
    return ResolvedMessageContent(
      segments: segments,
      hasMarkdownText: segments.any((s) => s.isMarkdown),
      hasDisplayOpenUI: hasDisplayOpenUI,
      interactive: combinedInteractive,
    );
  }

  final text = message.contentMd;
  final hasMarkdown = text.trim().isNotEmpty;
  final segments = <ResolvedMessageSegment>[
    if (hasMarkdown) ResolvedMessageSegment.markdown(text),
  ];
  OpenUIInteractiveSpec? interactive;
  var hasDisplayOpenUI = false;

  final dsl = message.openuiDsl?.trim() ?? '';
  if (dsl.isNotEmpty) {
    final doc = parseOpenUI(dsl);
    final split = splitOpenUIDocument(doc, hasSurroundingText: hasMarkdown);
    if (split.displayDocument != null) {
      segments.add(ResolvedMessageSegment.openui(split.displayDocument!));
      hasDisplayOpenUI = true;
    }
    interactive = split.interactive;
    if (segments.isEmpty && interactive == null) {
      segments.add(const ResolvedMessageSegment.markdown('[卡片内容不完整]'));
    }
  }

  return ResolvedMessageContent(
    segments: segments,
    hasMarkdownText: segments.any((s) => s.isMarkdown),
    hasDisplayOpenUI: hasDisplayOpenUI,
    interactive: interactive,
  );
}

final _openFenceRegExp = RegExp(r'^[ ]{0,3}(`{3,}|~{3,})(.*)$');
final _closeFenceRegExp = RegExp(r'^[ ]{0,3}(`{3,}|~{3,})[ \t]*$');

bool _isOpenUIInfoString(String info, String fenceChar) {
  if (fenceChar == '`' && info.contains('`')) return false;
  final trimmed = info.trim();
  if (trimmed.isEmpty) return false;
  final token = trimmed.split(RegExp(r'\s+')).first.toLowerCase();
  return token == 'openui' || token == 'openui-lang';
}

/// Splits in-flight streaming assistant text so raw ```openui source never
/// flashes in the streaming bubble.
List<ResolvedMessageSegment> splitStreamingContent(String raw) {
  if (!raw.contains('```') && !raw.contains('~~~') &&
      !raw.endsWith('`') && !raw.endsWith('~')) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? const [] : [ResolvedMessageSegment.markdown(raw)];
  }

  final lines = raw.split('\n');
  final segments = <ResolvedMessageSegment>[];
  final mdLines = <String>[];
  final openuiLines = <String>[];

  var inFence = false;
  var inOpenUI = false;
  var fenceChar = '';
  var fenceLen = 0;

  void flushMd() {
    if (mdLines.isEmpty) return;
    final text = mdLines.join('\n').trim();
    mdLines.clear();
    if (text.isNotEmpty) {
      segments.add(ResolvedMessageSegment.markdown(text));
    }
  }

  void flushOpenUI({required bool streaming}) {
    final dsl = openuiLines.join('\n').trim();
    openuiLines.clear();
    if (dsl.isEmpty) {
      if (streaming) segments.add(const ResolvedMessageSegment.loadingCard());
      return;
    }
    final source = RegExp(r'^[A-Za-z_]\w*\s*\(').hasMatch(dsl) ? 'root = $dsl' : dsl;
    final doc = streaming ? parseOpenUIStreaming(source) : parseOpenUI(source);
    final split = splitOpenUIDocument(
      doc,
      hasSurroundingText: segments.any((s) => s.isMarkdown),
    );
    if (split.displayDocument != null) {
      segments.add(ResolvedMessageSegment.openui(split.displayDocument!));
    } else if (streaming && !split.hasInteractive) {
      segments.add(const ResolvedMessageSegment.loadingCard());
    }
  }

  for (var index = 0; index < lines.length; index++) {
    final rawLine = lines[index];
    final line = rawLine.endsWith('\r') ? rawLine.substring(0, rawLine.length - 1) : rawLine;
    if (!inFence) {
      if (index == lines.length - 1 && RegExp(r'^ {0,3}(`{1,2}|~{1,2})$').hasMatch(line)) {
        break;
      }
      final match = _openFenceRegExp.firstMatch(line);
      if (match != null) {
        final token = match.group(1)!;
        final info = match.group(2)!;
        if (token.startsWith('`') && info.contains('`')) {
          mdLines.add(rawLine);
          continue;
        }
        inFence = true;
        fenceChar = token[0];
        fenceLen = token.length;
        // Hold back a possible language tag while the final line is incomplete.
        if (index == lines.length - 1 && 'openui-lang'.startsWith(info.trimLeft().toLowerCase())) {
          flushMd();
          return segments;
        }
        if (_isOpenUIInfoString(info, fenceChar)) {
          flushMd();
          inOpenUI = true;
          openuiLines.clear();
        } else {
          inOpenUI = false;
          mdLines.add(rawLine);
        }
        continue;
      }
      mdLines.add(rawLine);
      continue;
    }

    final closeMatch = _closeFenceRegExp.firstMatch(line);
    final isClosing = closeMatch != null &&
        closeMatch.group(1)![0] == fenceChar &&
        closeMatch.group(1)!.length >= fenceLen;
    if (inOpenUI) {
      if (isClosing) {
        inFence = false;
        inOpenUI = false;
        fenceChar = '';
        fenceLen = 0;
        flushOpenUI(streaming: false);
      } else {
        openuiLines.add(rawLine);
      }
    } else {
      mdLines.add(rawLine);
      if (isClosing) {
        inFence = false;
        fenceChar = '';
        fenceLen = 0;
      }
    }
  }

  if (inFence && inOpenUI) {
    flushOpenUI(streaming: true);
  } else {
    flushMd();
  }

  return segments;
}

bool isOpenUIContainerName(String name) => _openUIContainerComponents.contains(name);
