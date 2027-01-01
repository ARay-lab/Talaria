import 'dart:async';
import 'dart:ui' show FlutterView;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/error_format.dart';
import '../../core/api_client.dart';
import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import 'composer_action_dock.dart';
import '../resources/library.dart';

class Composer extends ConsumerStatefulWidget {
  const Composer({
    super.key,
    this.onOpenSettings,
    this.onDockedHeightChanged,
  });

  final VoidCallback? onOpenSettings;
  final ValueChanged<double>? onDockedHeightChanged;

  @override
  ConsumerState<Composer> createState() => _ComposerState();
}

class _ComposerState extends ConsumerState<Composer> with WidgetsBindingObserver {
  final TextEditingController _controller = TextEditingController();
  final GlobalKey _compactInputKey = GlobalKey();
  final GlobalKey _expandedInputKey = GlobalKey();
  final FocusNode _focusNode = FocusNode();
  final List<AttachmentInfo> _attachments = [];
  bool _uploading = false;
  double? _progress;
  bool _queueExpanded = false;
  bool _expanded = false;
  String? _requestId;
  double _lastKeyboardInset = 0.0;
  bool _keyboardInsetInitialized = false;
  DateTime? _suppressMetricsUnfocusUntil;
  FlutterView? _view;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _focusNode.addListener(_onFocusChange);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _view = View.maybeOf(context);
    if (!_keyboardInsetInitialized) {
      _lastKeyboardInset = _view?.viewInsets.bottom ?? 0.0;
      _keyboardInsetInitialized = true;
    }
  }

  void _onFocusChange() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted) return;
    final inset = _view?.viewInsets.bottom ?? 0.0;
    final suppressUnfocus = _suppressMetricsUnfocusUntil != null &&
        DateTime.now().isBefore(_suppressMetricsUnfocusUntil!);
    if (!suppressUnfocus &&
        _lastKeyboardInset > 0 &&
        inset == 0 &&
        _focusNode.hasFocus) {
      _focusNode.unfocus();
    }
    _lastKeyboardInset = inset;
  }

  EditableTextState? _findEditableTextState(BuildContext? root) {
    if (root == null) return null;
    EditableTextState? found;
    void visit(Element element) {
      if (found != null) return;
      if (element is StatefulElement && element.state is EditableTextState) {
        found = element.state as EditableTextState;
        return;
      }
      element.visitChildren(visit);
    }

    root.visitChildElements(visit);
    return found;
  }

  void _toggleExpanded() {
    final hadFocus = _focusNode.hasFocus;
    final savedSelection = _controller.selection;
    _suppressMetricsUnfocusUntil =
        DateTime.now().add(const Duration(milliseconds: 500));
    setState(() => _expanded = !_expanded);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final len = _controller.text.length;
      if (savedSelection.isValid &&
          savedSelection.start <= len &&
          savedSelection.end <= len) {
        _controller.selection = savedSelection;
      }
      if (hadFocus) {
        final activeKey = _expanded ? _expandedInputKey : _compactInputKey;
        final editable = _findEditableTextState(activeKey.currentContext);
        if (editable != null) {
          editable.requestKeyboard();
        } else {
          _focusNode.requestFocus();
        }
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusNode.removeListener(_onFocusChange);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _addResources(List<AttachmentInfo> files) {
    if (files.isEmpty) return;
    setState(() {
      _requestId = null;
      final ids = _attachments.map((a) => a.id).toSet();
      _attachments.addAll(files.where((a) => ids.add(a.id)));
    });
    _focusNode.requestFocus();
  }

  Future<void> _chooseSource() async {
    _focusNode.unfocus();
    final api = ref.read(apiProvider);
    if (api == null) {
      widget.onOpenSettings?.call();
      return;
    }
    final library = await showModalBottomSheet<bool>(
      context: context, showDragHandle: true, useSafeArea: true,
      builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: const Icon(Icons.attach_file), title: const Text('本地文件'),
          onTap: () => Navigator.pop(ctx, false)),
        ListTile(leading: const Icon(Icons.folder_outlined), title: const Text('资源库'),
          onTap: () => Navigator.pop(ctx, true)),
      ])),
    );
    if (!mounted || library == null || !identical(api, ref.read(apiProvider))) return;
    if (!library) return _pickFiles();
    final files = await openLibrary(context, picking: true);
    if (mounted && identical(api, ref.read(apiProvider))) _addResources(files);
  }

  Future<void> _pickFiles() async {
    if (_uploading) return;
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final files = await FilePicker.pickFiles();
      if (files.isEmpty || !mounted) return;
      final api = ref.read(apiProvider);
      if (api == null) return;
      if (_attachments.length + files.length > 20) throw TalariaApiException('每次最多发送 20 个附件');
      setState(() { _uploading = true; _progress = null; });
      for (final file in files) {
        final length = await file.length();
        if (length == null) throw TalariaApiException('无法读取文件大小');
        if (!mounted || !identical(api, ref.read(apiProvider))) return;
        final attachment = await api.uploadStream(file.name, length, file.readAsByteStream(),
          onProgress: (v) { if (mounted) setState(() => _progress = v); });
        if (!mounted || !identical(api, ref.read(apiProvider))) return;
        if (mounted) {
          setState(() {
            _requestId = null;
            _attachments.add(attachment);
          });
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(formatUserError(e, prefix: '附件上传失败'))));
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _send({bool queue = false}) async {
    if (_uploading) return;
    final chat = ref.read(chatControllerProvider);
    if (chat.accepting || chat.command.isNotEmpty) return;
    if (chat.streaming && !chat.supportsTurns) return;
    final text = _controller.text.trim();
    if (text.isEmpty && _attachments.isEmpty) return;
    if (_attachments.length > 20) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('每次最多发送 20 个附件，请分开发送')));
      return;
    }
    if (!ref.read(configProvider).isConfigured) {
      widget.onOpenSettings?.call();
      return;
    }
    final quote = ref.read(pendingQuoteProvider);
    final quoteValid =
        quote != null && (quote.chatGeneration == null || quote.chatGeneration == chat.generation);
    if (quote != null && !quoteValid) {
      ref.read(pendingQuoteProvider.notifier).clear();
    }
    final ok = await ref.read(chatControllerProvider.notifier).sendMessage(
          text: text,
          quoteRef: quoteValid ? quote.toRef() : null,
          attachmentIds: _attachments.map((a) => a.id).toList(),
          interrupt: !queue && ref.read(displayPrefs)['interrupt'] == '直接插嘴',
          requestId: _requestId ??= DateTime.now().microsecondsSinceEpoch.toString(),
        );
    if (!mounted || !ok) return;
    _controller.clear();
    setState(() {
      _attachments.clear();
      _requestId = null;
      _expanded = false;
    });
    ref.read(pendingQuoteProvider.notifier).clear();
  }

  void _pickCommand(SlashCommand command) {
    _requestId = null;
    final next = '/${command.name} ';
    _controller.text = next;
    _controller.selection = TextSelection.collapsed(offset: next.length);
    _focusNode.requestFocus();
    setState(() {});
  }

  String _previewForQueued(Message? msg, int turnId) {
    if (msg == null) return '等待发送 #$turnId';
    final text = msg.contentMd.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (text.isNotEmpty) return text;
    if (msg.attachments.isNotEmpty) {
      return '[${msg.attachments.length} 个附件]';
    }
    return '等待发送';
  }

  static const _compactPadding = EdgeInsets.fromLTRB(4, 2, 4, 2);
  static const _fieldPadding = EdgeInsets.symmetric(horizontal: 6, vertical: 13);
  static const _borderWidth = 1.0;
  static const _buttonWidth = 48.0;
  static const _cursorWidth = 2.0;

  /// True when the draft wraps beyond one line in the compact capsule row.
  /// The composer then switches to a two-row layout: full-width field above,
  /// attachment/send actions below, so tall inputs never leave button gaps.
  bool _needsMultilineLayout(BuildContext context, double capsuleWidth) {
    final text = _controller.text;
    if (text.isEmpty) return false;
    if (text.contains('\n')) return true;
    final style = Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    // RenderEditable reserves the cursor width and a 1 dp gap for the caret.
    const caretMargin = _cursorWidth + 1;
    final maxTextWidth = capsuleWidth -
        _compactPadding.horizontal -
        2 * _borderWidth -
        2 * _buttonWidth -
        _fieldPadding.horizontal -
        caretMargin;
    if (maxTextWidth <= 0) return true;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: maxTextWidth);
    final wraps = painter.didExceedMaxLines;
    painter.dispose();
    return wraps;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final config = ref.watch(configProvider);
    final profile = ref.watch(profileProvider).value;
    final chat = ref.watch(
      chatControllerProvider.select(
        (s) => (
          generation: s.generation,
          turns: s.turns,
          queuedMessages: s.queuedMessages,
          accepting: s.accepting,
          command: s.command,
          streaming: s.streaming,
          supportsTurns: s.supportsTurns,
          activity: s.activity,
          hasPendingApproval: s.pendingApproval != null,
        ),
      ),
    );
    final resolvedDockItem = ref.watch(pendingComposerDockItemProvider);
    final quote = ref.watch(pendingQuoteProvider);
    final commands = ref.watch(commandsProvider).when(
          data: (data) => data,
          loading: () => const <SlashCommand>[],
          error: (_, _) => const <SlashCommand>[],
        );

    ref.listen<int>(chatControllerProvider.select((s) => s.generation), (_, __) {
      if (_controller.text.isNotEmpty || _attachments.isNotEmpty || _requestId != null || _expanded) {
        _controller.clear();
        _attachments.clear();
        _requestId = null;
        _expanded = false;
        if (mounted) setState(() {});
      }
    });

    ref.listen(resourceDraftProvider, (_, next) {
      if (next.isNotEmpty) {
        _addResources(next);
        ref.read(resourceDraftProvider.notifier).select([]);
      }
    });
    ref.listen<String>(draftProvider, (previous, next) {
      if (next.isNotEmpty) {
        _requestId = null;
        _controller.text = next;
        _controller.selection = TextSelection.collapsed(offset: next.length);
        _focusNode.requestFocus();
        ref.read(draftProvider.notifier).clear();
        if (mounted) setState(() {});
      }
    });

    final queueControls = ref.watch(apiProvider)?.queueControls == true;
    final queuedTurnIds = chat.turns.length > 1 ? chat.turns.sublist(1) : const <int>[];
    if (queuedTurnIds.isEmpty && _queueExpanded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _queueExpanded) setState(() => _queueExpanded = false);
      });
    }

    final assistantName = effectiveAssistantName(config, profile);

    final busy = chat.accepting || chat.command.isNotEmpty;
    final rawText = _controller.text.trimLeft();
    final slashToken = !busy && rawText.startsWith('/') && !rawText.contains(' ') && !rawText.contains('\n');
    final query = slashToken ? rawText.substring(1).toLowerCase() : '';
    final suggestions = slashToken
        ? commands.where((c) => c.name.toLowerCase().startsWith(query)).take(8).toList()
        : const <SlashCommand>[];
    final hasInput = _controller.text.trim().isNotEmpty || _attachments.isNotEmpty;
    final canSend = !busy && !_uploading && !(chat.streaming && !chat.supportsTurns) && hasInput;
    final stopping = chat.activity == '正在停止';

    final hintText = !config.isConfigured
        ? '先配置服务器'
        : (_focusNode.hasFocus ? null : '发消息给 $assistantName…');

    final addButton = SizedBox(
      width: _ComposerState._buttonWidth,
      height: 48,
      child: IconButton(
        tooltip: '添加图片或文件',
        padding: EdgeInsets.zero,
        onPressed: _uploading || busy ? null : _chooseSource,
        icon: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: p.surfaceSoft,
            shape: BoxShape.circle,
          ),
          alignment: Alignment.center,
          child: _uploading
              ? SizedBox(
                  width: 17,
                  height: 17,
                  child: CircularProgressIndicator(value: _progress, strokeWidth: 2),
                )
              : Icon(Icons.add_rounded, color: p.textPrimary, size: 22),
        ),
      ),
    );

    final showQueue = chat.streaming && chat.supportsTurns && hasInput;
    final actionButton = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showQueue)
          _ComposerActionButton(
            streaming: false,
            stopping: false,
            tooltip: '发送（加入队列）',
            enabled: canSend,
            busy: busy,
            onPressed: canSend ? () => _send(queue: true) : null,
          ),
        _ComposerActionButton(
          streaming: chat.streaming,
          stopping: stopping,
          tooltip: chat.streaming ? '停止生成' : '发送',
          enabled: chat.streaming ? !stopping : canSend,
          busy: !chat.streaming && busy,
          onPressed: chat.streaming
              ? (stopping ? null : () => ref.read(chatControllerProvider.notifier).stop())
              : (canSend ? _send : null),
        ),
      ],
    );

    Widget buildInputField(EdgeInsets contentPadding, {required bool expanded}) => TextField(
          key: expanded ? _expandedInputKey : _compactInputKey,
          cursorWidth: _cursorWidth,
          controller: _controller,
          focusNode: _focusNode,
          readOnly: busy,
          onChanged: (_) => setState(() {
            _requestId = null;
          }),
          onSubmitted: expanded ? null : (_) => unawaited(_send()),
          expands: expanded,
          minLines: expanded ? null : 1,
          maxLines: expanded ? null : 5,
          textAlignVertical: expanded ? TextAlignVertical.top : null,
          keyboardType: expanded ? TextInputType.multiline : TextInputType.text,
          textInputAction: expanded ? TextInputAction.newline : TextInputAction.send,
          style: textTheme.bodyMedium,
          decoration: InputDecoration(
            hintText: hintText,
            hintMaxLines: 1,
            hintStyle: textTheme.bodyMedium?.copyWith(color: p.textSubtle),
            filled: false,
            isDense: true,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            contentPadding: contentPadding,
          ),
        );

    final pendingDockItem = _expanded && !chat.hasPendingApproval
        ? null
        : resolvedDockItem;

    return _HeightReporter(
      onHeightChanged: widget.onDockedHeightChanged,
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(14, 6, 14, 12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final dockBodyMaxHeight = constraints.maxHeight.isFinite
                ? (constraints.maxHeight * 0.42).clamp(110.0, 320.0)
                : 280.0;
            final extras = <Widget>[
            ComposerActionDock(
              key: ValueKey(chat.generation),
              item: pendingDockItem,
              maxBodyHeight: dockBodyMaxHeight,
            ),
            if (queuedTurnIds.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Container(
                  decoration: BoxDecoration(
                    color: p.elevated,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: p.hairline),
                    boxShadow: p.pillShadow,
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      InkWell(
                        onTap: () => setState(() => _queueExpanded = !_queueExpanded),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                          child: Row(
                            children: [
                              Icon(Icons.schedule_rounded, size: 15, color: p.accent),
                              const SizedBox(width: 7),
                              Expanded(
                                child: queueControls && _queueExpanded && queuedTurnIds.length >= 2
                                    ? Row(
                                        children: [
                                          Text(
                                            '已排队 ${queuedTurnIds.length} 条',
                                            style: textTheme.labelMedium?.copyWith(
                                              color: p.textPrimary,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Flexible(
                                            child: Text(
                                              '长按拖动排序',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: textTheme.labelSmall?.copyWith(
                                                color: p.textSubtle,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w400,
                                              ),
                                            ),
                                          ),
                                        ],
                                      )
                                    : Text(
                                        '已排队 ${queuedTurnIds.length} 条 · ${_previewForQueued(chat.queuedMessages[queuedTurnIds.first], queuedTurnIds.first)}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: textTheme.labelMedium?.copyWith(
                                          color: p.textPrimary,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                              ),
                              Icon(
                                _queueExpanded
                                    ? Icons.keyboard_arrow_down_rounded
                                    : Icons.keyboard_arrow_up_rounded,
                                size: 18,
                                color: p.textSubtle,
                              ),
                              if (queueControls && !_queueExpanded && queuedTurnIds.length == 1) ...[
                                const SizedBox(width: 2),
                                IconButton(
                                  key: ValueKey('queue-collapsed-send-now-${queuedTurnIds.first}'),
                                  tooltip: '立即发送',
                                  visualDensity: VisualDensity.compact,
                                  constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                                  padding: EdgeInsets.zero,
                                  onPressed: () => unawaited(
                                    ref
                                        .read(chatControllerProvider.notifier)
                                        .sendQueuedTurnNow(queuedTurnIds.first),
                                  ),
                                  icon: Icon(
                                    Icons.keyboard_return_rounded,
                                    size: 17,
                                    color: p.accent,
                                  ),
                                ),
                              ] else
                                const SizedBox(width: 2),
                              TextButton(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  foregroundColor: p.danger,
                                ),
                                onPressed: () => ref
                                    .read(chatControllerProvider.notifier)
                                    .stop(queuedTurnIds.first),
                                child: Text(queuedTurnIds.length == 1 ? '取消' : '取消首条'),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_queueExpanded) ...[
                        Divider(height: 1, color: p.hairline),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 190),
                          child: ReorderableListView.builder(
                            shrinkWrap: true,
                            primary: false,
                            buildDefaultDragHandles: queueControls,
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            itemCount: queuedTurnIds.length,
                            onReorderStart: (_) => unawaited(HapticFeedback.lightImpact()),
                            proxyDecorator: (child, index, animation) => Material(
                              elevation: 4,
                              color: p.elevated,
                              borderRadius: BorderRadius.circular(12),
                              clipBehavior: Clip.antiAlias,
                              child: child,
                            ),
                            onReorderItem: (oldIndex, newIndex) {
                              if (oldIndex == newIndex) return;
                              final next = [...queuedTurnIds];
                              final moved = next.removeAt(oldIndex);
                              next.insert(newIndex, moved);
                              unawaited(
                                ref
                                    .read(chatControllerProvider.notifier)
                                    .reorderQueuedTurns(next),
                              );
                            },
                            itemBuilder: (context, idx) {
                              final turnId = queuedTurnIds[idx];
                              final queuedMsg = chat.queuedMessages[turnId];
                              final preview = _previewForQueued(queuedMsg, turnId);
                              final attachCount = queuedMsg?.attachments.length ?? 0;
                              final isLast = idx == queuedTurnIds.length - 1;
                              return Container(
                                key: ValueKey('queued-turn-$turnId'),
                                decoration: isLast
                                    ? null
                                    : BoxDecoration(
                                        border: Border(
                                          bottom: BorderSide(color: p.hairline),
                                        ),
                                      ),
                                padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 20,
                                      height: 20,
                                      decoration: BoxDecoration(
                                        color: p.accentSoft,
                                        shape: BoxShape.circle,
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        '${idx + 1}',
                                        style: textTheme.labelSmall?.copyWith(
                                          color: p.accent,
                                          fontWeight: FontWeight.w700,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            preview,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: textTheme.bodySmall?.copyWith(
                                              color: p.textPrimary,
                                              height: 1.35,
                                            ),
                                          ),
                                          if (attachCount > 0)
                                            Text(
                                              '含 $attachCount 个附件',
                                              style: textTheme.labelSmall?.copyWith(
                                                color: p.textSubtle,
                                                fontSize: 11,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    if (queueControls) IconButton(
                                      key: ValueKey('queue-send-now-$turnId'),
                                      tooltip: '立即发送',
                                      visualDensity: VisualDensity.compact,
                                      onPressed: () => unawaited(
                                        ref
                                            .read(chatControllerProvider.notifier)
                                            .sendQueuedTurnNow(turnId),
                                      ),
                                      icon: Icon(
                                        Icons.keyboard_return_rounded,
                                        size: 17,
                                        color: p.accent,
                                      ),
                                    ),
                                    IconButton(
                                      key: ValueKey('queue-cancel-$turnId'),
                                      tooltip: '取消此条排队消息',
                                      visualDensity: VisualDensity.compact,
                                      onPressed: () =>
                                          ref.read(chatControllerProvider.notifier).stop(turnId),
                                      icon: Icon(Icons.close_rounded, size: 17, color: p.danger),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            if (chat.command.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    semanticsLabel: '正在执行 ${chat.command}',
                  ),
                ),
              ),
            if (quote != null) ...[
              Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                decoration: BoxDecoration(
                  color: p.elevated,
                  borderRadius: BorderRadius.circular(18),
                  boxShadow: p.cardShadow,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 3,
                      height: 28,
                      decoration: BoxDecoration(
                        gradient: TalariaBrandColors.wingGradient,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            quote.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.labelSmall?.copyWith(
                              color: p.accent,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (quote.content.trim().isNotEmpty)
                            Text(
                              quote.content.trim(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.labelSmall?.copyWith(color: p.textMuted),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: '取消引用',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => ref.read(pendingQuoteProvider.notifier).clear(),
                      icon: Icon(Icons.close_rounded, size: 17, color: p.textSubtle),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
            ],
            if (_attachments.isNotEmpty) ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final attachment in _attachments)
                    InputChip(
                      backgroundColor: p.elevated,
                      side: BorderSide(color: p.hairline),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                      avatar: Icon(
                        attachment.isImage ? Icons.image_outlined : Icons.attach_file_rounded,
                        size: 16,
                        color: p.accent,
                      ),
                      label: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 160),
                        child: Text(attachment.filename, overflow: TextOverflow.ellipsis),
                      ),
                      onDeleted: busy
                          ? null
                          : () => setState(() {
                                _requestId = null;
                                _attachments.remove(attachment);
                              }),
                    ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            if (suggestions.isNotEmpty) ...[
              Container(
                clipBehavior: Clip.antiAlias,
                constraints: const BoxConstraints(maxHeight: 220),
                decoration: BoxDecoration(
                  color: p.elevated,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: p.hairline),
                  boxShadow: p.pillShadow,
                ),
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  itemCount: suggestions.length,
                  itemBuilder: (context, index) {
                    final command = suggestions[index];
                    return ListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      leading: Icon(Icons.terminal_rounded, size: 18, color: p.accent),
                      title: Row(
                        children: [
                          Flexible(child: Text(
                            command.slash, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                          )),
                          if (command.args.trim().isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                command.args,
                                overflow: TextOverflow.ellipsis,
                                style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
                              ),
                            ),
                          ],
                        ],
                      ),
                      subtitle: command.description.isEmpty
                          ? null
                          : Text(
                              command.description,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.labelSmall?.copyWith(color: p.textMuted),
                            ),
                      onTap: () => _pickCommand(command),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
            ];
            final multiline = _needsMultilineLayout(
              context,
              constraints.maxWidth - (showQueue ? _buttonWidth : 0),
            );
            final showExpandButton = _expanded || multiline;
            const expandBarHeight = 42.0; // 36px button + 6px bottom gap.
            // Keep space for a scrollable quote, queue or attachment strip.
            const minEditorHeight = 104.0; // One line, action row and padding.
            // With a landscape keyboard, keep the actions beside the editor.
            final inlineActions = showExpandButton &&
                constraints.maxHeight < minEditorHeight + expandBarHeight;
            final useTwoRow = showExpandButton && !inlineActions;
            final expandButton = _ExpandComposerButton(
              expanded: _expanded,
              onPressed: _toggleExpanded,
            );
            final reservedExpandHeight = useTwoRow ? expandBarHeight : 0.0;
            final hasVisibleExtras = pendingDockItem != null ||
                queuedTurnIds.isNotEmpty ||
                chat.command.isNotEmpty ||
                quote != null ||
                _attachments.isNotEmpty ||
                suggestions.isNotEmpty;
            final extrasHeight = !hasVisibleExtras
                ? 0.0
                : (constraints.maxHeight - minEditorHeight - reservedExpandHeight)
                    .clamp(0.0, 56.0);
            final maxHeight =
                (constraints.maxHeight - extrasHeight - reservedExpandHeight)
                    .clamp(0.0, constraints.maxHeight);
            final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
            final availableHeight = constraints.maxHeight.isFinite
                ? constraints.maxHeight
                : (MediaQuery.sizeOf(context).height - keyboardInset).clamp(0.0, double.infinity);
            final targetExpandedHeight =
                keyboardInset > 0 ? (availableHeight * 0.55) : (availableHeight * 0.50);
            final expandedHeight = inlineActions || maxHeight < minEditorHeight
                ? maxHeight
                : targetExpandedHeight.clamp(minEditorHeight, maxHeight);

            final capsule = AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              alignment: Alignment.bottomCenter,
              child: Container(
                height: _expanded ? expandedHeight : null,
                constraints: BoxConstraints(maxHeight: maxHeight),
                padding: useTwoRow
                    ? const EdgeInsets.fromLTRB(6, 6, 6, 4)
                    : _compactPadding,
                decoration: BoxDecoration(
                  color: p.elevated,
                  borderRadius: BorderRadius.circular(useTwoRow ? 26 : 30),
                  border: Border.all(color: p.hairline, width: _borderWidth),
                  boxShadow: p.pillShadow,
                ),
                child: useTwoRow
                    ? Column(
                        mainAxisSize: _expanded ? MainAxisSize.max : MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_expanded)
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                child: buildInputField(
                                  const EdgeInsets.fromLTRB(6, 8, 6, 4),
                                  expanded: true,
                                ),
                              ),
                            )
                          else
                            Flexible(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                child: buildInputField(
                                  const EdgeInsets.fromLTRB(6, 8, 6, 4),
                                  expanded: false,
                                ),
                              ),
                            ),
                          Row(
                            children: [
                              addButton,
                              const Spacer(),
                              actionButton,
                            ],
                          ),
                        ],
                      )
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          addButton,
                          Expanded(
                            child: buildInputField(_fieldPadding, expanded: _expanded),
                          ),
                          if (inlineActions) SizedBox(height: 48, child: Center(child: expandButton)),
                          actionButton,
                        ],
                      ),
              ),
            );
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (extras.isNotEmpty)
                  Flexible(
                    child: SingleChildScrollView(
                      primary: false,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: extras,
                      ),
                    ),
                  ),
                if (useTwoRow)
                  Padding(
                    padding: const EdgeInsets.only(right: 4, bottom: 6),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: expandButton,
                    ),
                  ),
                // Clamp the animation itself when rotation shrinks the viewport.
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxHeight),
                  child: capsule,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ExpandComposerButton extends StatelessWidget {
  const _ExpandComposerButton({
    required this.expanded,
    required this.onPressed,
  });

  final bool expanded;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final tooltip = expanded ? '缩小输入框' : '放大输入框';
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: SizedBox(
          width: 36,
          height: 36,
          child: Material(
            color: Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: Center(
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: p.elevated,
                    shape: BoxShape.circle,
                    border: Border.all(color: p.hairline),
                    boxShadow: p.cardShadow,
                  ),
                  child: Icon(
                    expanded ? Icons.close_fullscreen_rounded : Icons.open_in_full_rounded,
                    size: 15,
                    color: p.textMuted,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HeightReporter extends SingleChildRenderObjectWidget {
  const _HeightReporter({required this.onHeightChanged, required super.child});

  final ValueChanged<double>? onHeightChanged;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeightReporter(onHeightChanged: onHeightChanged);

  @override
  void updateRenderObject(BuildContext context, _RenderHeightReporter renderObject) {
    renderObject.onHeightChanged = onHeightChanged;
  }
}

class _RenderHeightReporter extends RenderProxyBox {
  _RenderHeightReporter({required this.onHeightChanged});

  ValueChanged<double>? onHeightChanged;
  double? _lastReported;

  @override
  void performLayout() {
    super.performLayout();
    if (onHeightChanged == null) return;
    final height = size.height;
    if (_lastReported == null || (height - _lastReported!).abs() >= 0.5) {
      _lastReported = height;
      final cb = onHeightChanged;
      WidgetsBinding.instance.addPostFrameCallback((_) => cb?.call(height));
    }
  }
}

class _ComposerActionButton extends StatelessWidget {
  const _ComposerActionButton({
    required this.streaming,
    required this.stopping,
    required this.tooltip,
    required this.enabled,
    required this.busy,
    required this.onPressed,
  });

  final bool streaming;
  final bool stopping;
  final String tooltip;
  final bool enabled;
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: onPressed != null,
        label: tooltip,
        child: SizedBox(
          width: _ComposerState._buttonWidth,
          height: 48,
          child: Material(
            color: Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: !streaming && enabled ? TalariaBrandColors.wingActionGradient : null,
                    color: streaming
                        ? p.dangerSoft
                        : (enabled ? null : p.surfaceSoft),
                    boxShadow: !streaming && enabled
                        ? [
                            BoxShadow(
                              color: p.accent.withValues(alpha: 0.34),
                              blurRadius: 12,
                              offset: const Offset(0, 3),
                            ),
                          ]
                        : null,
                  ),
                  child: Center(
                    child: streaming
                        ? (stopping
                            ? SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: p.danger,
                                ),
                              )
                            : Icon(Icons.stop_rounded, size: 20, color: p.danger))
                        : (busy
                            ? SizedBox.square(
                                dimension: 17,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: enabled ? Colors.white : p.textSubtle,
                                ),
                              )
                            : Icon(
                                Icons.arrow_upward_rounded,
                                size: 20,
                                color: enabled ? Colors.white : p.textSubtle,
                              )),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
