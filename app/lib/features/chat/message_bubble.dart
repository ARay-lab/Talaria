import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/api_client.dart';
import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../openui/parser.dart';
import '../../openui/renderer.dart';
import 'markdown_view.dart';
import 'tool_capsule.dart';

class MessageBubble extends ConsumerWidget {
  const MessageBubble({
    super.key,
    required this.message,
    this.showAvatar = false,
    this.grouped = false,
    this.highlighted = false,
  });

  final Message message;
  final bool showAvatar;
  final bool grouped;
  final bool highlighted;

  String _assistantName(WidgetRef ref) {
    final config = ref.read(configProvider);
    if (config.assistantNameOverride.trim().isNotEmpty) {
      return config.assistantNameOverride.trim();
    }
    return ref.read(profileProvider).value?.assistantName ?? 'Hermes';
  }

  Future<void> _copyMessage(BuildContext context) async {
    final text = message.contentMd.trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('已复制到剪贴板')),
      );
    }
  }

  void _quoteMessage(WidgetRef ref) {
    final text = message.contentMd.trim();
    if (text.isEmpty) return;
    final assistantName = _assistantName(ref);
    ref.read(pendingQuoteProvider.notifier).set(
          PendingQuote(
            title: message.isUser ? '你之前的消息' : '$assistantName 的回复',
            content: text,
            messageId: message.id > 0 ? message.id : null,
            chatGeneration: ref.read(chatControllerProvider).generation,
          ),
        );
  }

  String _formattedTime() {
    final parsed = DateTime.tryParse(message.createdAt);
    if (parsed == null) return '';
    final local = parsed.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(local.hour)}:${two(local.minute)}';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;

    if (message.role == 'system') {
      final content = message.contentMd.trim();
      if (content.startsWith('──')) {
        final clean = content.replaceAll('──', '').trim();
        return SelectionContainer.disabled(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Row(
              children: [
                Expanded(child: Divider(color: p.hairline)),
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: p.surfaceSoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    clean.isEmpty ? content : clean,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: p.textSubtle,
                          letterSpacing: 0.3,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ),
                Expanded(child: Divider(color: p.hairline)),
              ],
            ),
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 560),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: p.elevated,
              borderRadius: BorderRadius.circular(16),
              boxShadow: p.cardShadow,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(Icons.terminal_rounded, size: 15, color: p.accent),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: MarkdownView(
                    message.contentMd,
                    compact: true,
                    baseStyle: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.textPrimary),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final timeLabel = _formattedTime();
    final hasActiveSelection = ref.watch(activeTextSelectionProvider);
    final hasAncestorSelection = SelectionContainer.maybeOf(context) != null;

    Widget wrapStandaloneSelection(Widget child) {
      if (hasAncestorSelection) return child;
      return SelectionArea(
        onSelectionChanged: (selected) => ref
            .read(activeTextSelectionProvider.notifier)
            .setActive(selected != null && selected.plainText.isNotEmpty),
        contextMenuBuilder: (context, state) =>
            AdaptiveTextSelectionToolbar.selectableRegion(
          selectableRegionState: state,
        ),
        child: child,
      );
    }

    if (message.isUser) {
      return wrapStandaloneSelection(
        _UserBubble(
          message: message,
          grouped: grouped,
          highlighted: highlighted,
          swipeEnabled: !hasActiveSelection,
          timeLabel: timeLabel,
          onQuote: () => _quoteMessage(ref),
          onCopyAll: () => _copyMessage(context),
        ),
      );
    }

    final isError = message.sourceType == 'system';
    final quote = message.quoteRef;
    final imageAttachments = message.attachments.where((a) => a.isImage).toList();
    final fileAttachments = message.attachments.where((a) => !a.isImage).toList();
    final hasText = message.contentMd.trim().isNotEmpty;
    final radius = grouped
        ? const BorderRadius.only(
            topLeft: Radius.circular(8),
            topRight: Radius.circular(22),
            bottomLeft: Radius.circular(22),
            bottomRight: Radius.circular(22),
          )
        : const BorderRadius.only(
            topLeft: Radius.circular(22),
            topRight: Radius.circular(22),
            bottomLeft: Radius.circular(8),
            bottomRight: Radius.circular(22),
          );

    return wrapStandaloneSelection(
      Padding(
        padding: EdgeInsets.only(
          bottom: 10,
          top: grouped ? 0 : 2,
          right: 14,
        ),
        child: _SwipeToQuoteWrapper(
          enabled: !hasActiveSelection && hasText,
          onQuote: () => _quoteMessage(ref),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (quote != null) SelectionContainer.disabled(child: _QuoteBlock(quote: quote)),
              AnimatedContainer(
                duration: const Duration(milliseconds: 240),
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
                decoration: BoxDecoration(
                  color: isError ? p.dangerSoft : p.aiBubble,
                  borderRadius: radius,
                  border: highlighted
                      ? Border.all(color: p.accent, width: 1.6)
                      : null,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isError)
                      SelectionContainer.disabled(
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            children: [
                              Icon(Icons.error_outline_rounded, size: 16, color: p.danger),
                              const SizedBox(width: 6),
                              Text(
                                '执行未完成',
                                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                      color: p.danger,
                                      fontWeight: FontWeight.w700,
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (imageAttachments.isNotEmpty)
                      SelectionContainer.disabled(
                        child: AttachmentList(
                          attachments: imageAttachments,
                          aboveText: true,
                          hasFollowingText: hasText,
                        ),
                      ),
                    if (hasText)
                      MarkdownView(
                        message.contentMd,
                        baseStyle: Theme.of(context).textTheme.bodyMedium,
                        selectable: true,
                      ),
                    if (fileAttachments.isNotEmpty)
                      SelectionContainer.disabled(
                        child: AttachmentList(attachments: fileAttachments),
                      ),
                    if (message.openuiDsl != null && message.openuiDsl!.trim().isNotEmpty)
                      SelectionContainer.disabled(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: OpenUIRenderer(
                            submitted: ref.watch(
                              chatControllerProvider.select(
                                (s) => s.cards.contains('message-${message.id}'),
                              ),
                            ),
                            document: parseOpenUI(message.openuiDsl!),
                            cardId: 'message-${message.id}',
                            messageId: message.id > 0 ? message.id : null,
                            inBubble: true,
                            onSubmit: (actionId, payload) async {
                              final api = ref.read(apiProvider);
                              if (api == null || !api.turns) throw StateError('请升级服务端');
                              final chat = ref.read(chatControllerProvider.notifier);
                              chat.accept(
                                await api.postInteraction(
                                  cardId: 'message-${message.id}',
                                  actionId: actionId,
                                  payload: payload,
                                  messageId: message.id > 0 ? message.id : null,
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    if (message.toolTrace.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      SelectionContainer.disabled(child: _ToolList(message.toolTrace)),
                    ],
                  ],
                ),
              ),
              if (hasText || timeLabel.isNotEmpty)
                SelectionContainer.disabled(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: _BubbleFooterActions(
                      hasText: hasText,
                      timeLabel: timeLabel,
                      onCopy: () => _copyMessage(context),
                      onQuote: () => _quoteMessage(ref),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BubbleFooterActions extends StatelessWidget {
  const _BubbleFooterActions({
    required this.hasText,
    required this.timeLabel,
    required this.onCopy,
    required this.onQuote,
  });

  final bool hasText;
  final String timeLabel;
  final VoidCallback onCopy;
  final VoidCallback onQuote;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final fg = p.textSubtle;
    final splash = p.accent.withValues(alpha: 0.12);

    Widget actionIcon({
      required IconData icon,
      required String tooltip,
      required VoidCallback onTap,
    }) {
      return Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          label: tooltip,
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              splashColor: splash,
              highlightColor: splash,
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                child: Icon(icon, size: 15, color: fg),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasText) ...[
            actionIcon(
              icon: Icons.copy_rounded,
              tooltip: '复制消息内容',
              onTap: onCopy,
            ),
            const SizedBox(width: 4),
            actionIcon(
              icon: Icons.reply_rounded,
              tooltip: '引用并回复',
              onTap: onQuote,
            ),
            if (timeLabel.isNotEmpty) const SizedBox(width: 6),
          ],
          if (timeLabel.isNotEmpty)
            Text(
              timeLabel,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: fg,
                    fontSize: 11,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
            ),
        ],
      ),
    );
  }
}

class _SwipeToQuoteWrapper extends StatefulWidget {
  const _SwipeToQuoteWrapper({
    required this.enabled,
    required this.onQuote,
    required this.child,
  });

  final bool enabled;
  final VoidCallback onQuote;
  final Widget child;

  @override
  State<_SwipeToQuoteWrapper> createState() => _SwipeToQuoteWrapperState();
}

class _SwipeToQuoteWrapperState extends State<_SwipeToQuoteWrapper>
    with SingleTickerProviderStateMixin {
  static const double _maxDrag = 72.0;
  static const double _triggerThreshold = 52.0;

  double _dragOffset = 0.0;
  bool _crossedThreshold = false;
  late final AnimationController _resetController;
  Animation<double>? _resetAnimation;

  @override
  void initState() {
    super.initState();
    _resetController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addListener(() {
        if (_resetAnimation != null && mounted) {
          setState(() => _dragOffset = _resetAnimation!.value);
        }
      });
  }

  @override
  void dispose() {
    _resetController.dispose();
    super.dispose();
  }

  void _animateBack() {
    _resetAnimation = Tween<double>(begin: _dragOffset, end: 0.0).animate(
      CurvedAnimation(parent: _resetController, curve: Curves.easeOutCubic),
    );
    _resetController.forward(from: 0.0);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!widget.enabled) return;
    _resetController.stop();
    final next = (_dragOffset + details.delta.dx).clamp(-_maxDrag, 0.0);
    if (next != _dragOffset) {
      if (!_crossedThreshold && next <= -_triggerThreshold) {
        _crossedThreshold = true;
        HapticFeedback.lightImpact();
      } else if (_crossedThreshold && next > -_triggerThreshold) {
        _crossedThreshold = false;
      }
      setState(() => _dragOffset = next);
    }
  }

  void _onDragEnd(DragEndDetails details) {
    if (!widget.enabled) return;
    final velocity = details.primaryVelocity ?? 0.0;
    final shouldQuote = _dragOffset <= -_triggerThreshold || (_dragOffset < -24 && velocity < -450);
    _crossedThreshold = false;
    if (shouldQuote) {
      widget.onQuote();
    }
    if (_dragOffset != 0.0) _animateBack();
  }

  void _onDragCancel() {
    _crossedThreshold = false;
    if (_dragOffset != 0.0) _animateBack();
  }

  @override
  void didUpdateWidget(covariant _SwipeToQuoteWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled && !widget.enabled) {
      _crossedThreshold = false;
      if (_dragOffset != 0.0) {
        _resetController.stop();
        _dragOffset = 0.0;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final progress = (-_dragOffset / _triggerThreshold).clamp(0.0, 1.0);
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: widget.enabled
          ? <Type, GestureRecognizerFactory>{
              _LeftOnlyHorizontalDragGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<_LeftOnlyHorizontalDragGestureRecognizer>(
                () => _LeftOnlyHorizontalDragGestureRecognizer(debugOwner: this),
                (_LeftOnlyHorizontalDragGestureRecognizer instance) {
                  instance
                    ..dragStartBehavior = DragStartBehavior.down
                    ..onlyAcceptDragOnThreshold = true
                    ..onUpdate = _onDragUpdate
                    ..onEnd = _onDragEnd
                    ..onCancel = _onDragCancel;
                },
              ),
            }
          : const <Type, GestureRecognizerFactory>{},
      child: Stack(
        alignment: Alignment.centerRight,
        children: [
          if (_dragOffset < -4)
            Positioned(
              right: 4,
              child: SelectionContainer.disabled(
                child: Opacity(
                  opacity: progress,
                  child: Transform.scale(
                    scale: 0.72 + 0.28 * progress,
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: progress >= 1.0 ? p.accent : p.surfaceSoft,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.format_quote_rounded,
                        size: 18,
                        color: progress >= 1.0
                            ? (p.accent.computeLuminance() > 0.35
                                ? const Color(0xFF0F1221)
                                : Colors.white)
                            : p.accent,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          Transform.translate(
            offset: Offset(_dragOffset, 0),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

/// Accepts only leftward horizontal drags (for swipe-to-quote) and immediately
/// yields rightward drags so drawer edge/body swipe gestures are never blocked.
class _LeftOnlyHorizontalDragGestureRecognizer extends HorizontalDragGestureRecognizer {
  _LeftOnlyHorizontalDragGestureRecognizer({super.debugOwner});

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    final slop = computeHitSlop(pointerDeviceKind, gestureSettings);
    if (globalDistanceMoved > slop * 0.5) {
      resolve(GestureDisposition.rejected);
      return false;
    }
    return globalDistanceMoved < -slop;
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({
    required this.message,
    required this.grouped,
    required this.highlighted,
    required this.swipeEnabled,
    required this.timeLabel,
    required this.onQuote,
    required this.onCopyAll,
  });

  final Message message;
  final bool grouped;
  final bool highlighted;
  final bool swipeEnabled;
  final String timeLabel;
  final VoidCallback onQuote;
  final VoidCallback onCopyAll;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final quote = message.quoteRef;
    final imageAttachments = message.attachments.where((a) => a.isImage).toList();
    final fileAttachments = message.attachments.where((a) => !a.isImage).toList();
    final hasText = message.contentMd.trim().isNotEmpty;
    final radius = grouped
        ? const BorderRadius.only(
            topLeft: Radius.circular(22),
            topRight: Radius.circular(8),
            bottomLeft: Radius.circular(22),
            bottomRight: Radius.circular(22),
          )
        : const BorderRadius.only(
            topLeft: Radius.circular(22),
            topRight: Radius.circular(22),
            bottomLeft: Radius.circular(22),
            bottomRight: Radius.circular(8),
          );
    return Padding(
      padding: EdgeInsets.only(
        bottom: 10,
        top: grouped ? 0 : 2,
        left: 44,
      ),
      child: _SwipeToQuoteWrapper(
        enabled: swipeEnabled && hasText,
        onQuote: onQuote,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (quote != null)
              SelectionContainer.disabled(child: _QuoteBlock(quote: quote, alignEnd: true)),
            AnimatedContainer(
              duration: const Duration(milliseconds: 240),
              constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.82),
              padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
              decoration: BoxDecoration(
                color: p.userBubble,
                borderRadius: radius,
                border: highlighted
                    ? Border.all(color: p.accent, width: 1.6)
                    : null,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (imageAttachments.isNotEmpty)
                    SelectionContainer.disabled(
                      child: AttachmentList(
                        attachments: imageAttachments,
                        onUserBubble: true,
                        aboveText: true,
                        hasFollowingText: hasText,
                      ),
                    ),
                  if (hasText)
                    MarkdownView(
                      message.contentMd,
                      compact: true,
                      selectable: true,
                      onUserBubble: true,
                      baseStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: p.userBubbleText,
                            fontWeight: FontWeight.w500,
                            height: 1.46,
                          ),
                    ),
                  if (fileAttachments.isNotEmpty)
                    SelectionContainer.disabled(
                      child: AttachmentList(attachments: fileAttachments, onUserBubble: true),
                    ),
                ],
              ),
            ),
            if (hasText || timeLabel.isNotEmpty)
              SelectionContainer.disabled(
                child: Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: _BubbleFooterActions(
                    hasText: hasText,
                    timeLabel: timeLabel,
                    onCopy: onCopyAll,
                    onQuote: onQuote,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _QuoteBlock extends StatelessWidget {
  const _QuoteBlock({required this.quote, this.alignEnd = false});

  final Map<String, dynamic> quote;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final title = '${quote['title'] ?? quote['summary'] ?? '引用内容'}';
    final content = '${quote['content_md'] ?? quote['text'] ?? quote['summary'] ?? ''}'.trim();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: p.surfaceSoft,
        borderRadius: BorderRadius.circular(14),
        border: Border(left: BorderSide(color: p.accent, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '引用 · $title',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: p.accent,
                ),
          ),
          if (content.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                content,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(color: p.textMuted),
              ),
            ),
        ],
      ),
    );
  }
}

class StreamingBubble extends StatelessWidget {
  const StreamingBubble({
    super.key,
    required this.text,
    required this.commentary,
    required this.tools,
    this.assistantName = 'Hermes',
  });

  final String text;
  final String commentary;
  final List<ToolTraceEntry> tools;
  final String assistantName;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final hasText = text.trim().isNotEmpty;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10, top: 2, right: 14),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
        decoration: BoxDecoration(
          color: p.aiBubble,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(22),
            topRight: Radius.circular(22),
            bottomLeft: Radius.circular(8),
            bottomRight: Radius.circular(22),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (commentary.trim().isNotEmpty)
              SelectionContainer.disabled(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      const TalariaWingMark(size: 16, animated: true),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          commentary.trim(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                color: p.accent,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (hasText)
              MarkdownView(text, baseStyle: Theme.of(context).textTheme.bodyMedium)
            else if (commentary.trim().isEmpty)
              SelectionContainer.disabled(
                child: Row(
                  children: [
                    const TalariaWingMark(size: 18, animated: true),
                    const SizedBox(width: 10),
                    const _TypingDots(),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        '$assistantName 正在思考…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.textMuted),
                      ),
                    ),
                  ],
                ),
              ),
            if (tools.isNotEmpty) ...[
              const SizedBox(height: 6),
              SelectionContainer.disabled(child: _ToolList(tools)),
            ],
          ],
        ),
      ),
    );
  }
}

class _TypingDots extends StatefulWidget {
  const _TypingDots();

  @override
  State<_TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<_TypingDots> with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduce) {
      _controller?.dispose();
      _controller = null;
    } else {
      _controller ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 950),
      )..repeat();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final ctrl = _controller;
    if (ctrl == null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.only(right: 3.5),
              child: Opacity(
                opacity: 0.45 + 0.25 * i,
                child: Container(
                  width: 5.5,
                  height: 5.5,
                  decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
                ),
              ),
            ),
        ],
      );
    }
    return AnimatedBuilder(
      animation: ctrl,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i++)
              Padding(
                padding: const EdgeInsets.only(right: 3.5),
                child: Opacity(
                  opacity: 0.3 + 0.7 * ((ctrl.value * 3 - i) % 1).clamp(0.0, 1.0),
                  child: Container(
                    width: 5.5,
                    height: 5.5,
                    decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class AttachmentList extends ConsumerWidget {
  const AttachmentList({
    super.key,
    required this.attachments,
    this.onPrimary = false,
    this.onUserBubble = false,
    this.aboveText = false,
    this.hasFollowingText = false,
  });

  final List<AttachmentInfo> attachments;
  final bool onPrimary;
  final bool onUserBubble;
  final bool aboveText;
  final bool hasFollowingText;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userStyle = onPrimary || onUserBubble;
    return Padding(
      padding: aboveText
          ? EdgeInsets.only(bottom: hasFollowingText ? 8 : 0)
          : const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < attachments.length; i++)
            if (attachments[i].isImage) ...[
              _AttachmentImage(attachment: attachments[i], onUserBubble: userStyle),
              if (i < attachments.length - 1) const SizedBox(height: 6),
            ] else
              _FileAttachmentTile(attachment: attachments[i], onUserBubble: userStyle),
        ],
      ),
    );
  }
}

class _ToolList extends ConsumerWidget {
  const _ToolList(this.tools);
  final List<ToolTraceEntry> tools;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(displayPrefs.select((m) => m['tools']));
    if (mode == '隐藏') return const SizedBox.shrink();
    final children = [for (final tool in tools) ToolCapsule(key: ValueKey(tool.id), entry: tool)];
    if (mode == '折叠') {
      final p = context.talaria;
      return Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 4),
          dense: true,
          title: Text(
            '调用了 ${tools.length} 个工具',
            style: Theme.of(context).textTheme.labelMedium?.copyWith(color: p.textMuted),
          ),
          children: children,
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }
}

final _imageBytes = FutureProvider.autoDispose.family<Uint8List, String>((ref, id) async {
  final api = ref.watch(apiProvider);
  if (api == null || !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id)) throw const FormatException('缺少附件编号');
  return Uint8List.fromList(await api.downloadAttachment(id));
}, retry: (_, _) => null);

class _AttachmentImage extends ConsumerWidget {
  const _AttachmentImage({required this.attachment, required this.onUserBubble});
  final AttachmentInfo attachment;
  final bool onUserBubble;

  void _openPreview(BuildContext context, Uint8List bytes) {
    FocusManager.instance.primaryFocus?.unfocus();
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭图片预览',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (ctx, animation, secondaryAnimation) => LayoutBuilder(
        // A transform in the old viewport can place the whole image offscreen.
        builder: (context, constraints) => _ImagePreviewOverlay(
          key: ValueKey(constraints.biggest),
          size: constraints.biggest,
          bytes: bytes,
          semanticLabel: attachment.filename,
        ),
      ),
      transitionBuilder: (ctx, animation, secondaryAnimation, child) => FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final source = _imageBytes(attachment.id);
    Widget failed(String error) => TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: onUserBubble ? p.userBubbleText : p.textMuted,
          ),
          icon: const Icon(Icons.refresh_rounded, size: 17),
          label: Text('$error · 点按重试', maxLines: 2, overflow: TextOverflow.ellipsis),
          onPressed: () => ref.invalidate(source),
        );
    return ref.watch(source).when(
          loading: () => ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 196),
            child: AspectRatio(
              aspectRatio: 1,
              child: Container(
                decoration: BoxDecoration(
                  color: p.surfaceSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
              ),
            ),
          ),
          error: (error, _) => failed(error is TalariaApiException ? error.message : '图片加载失败'),
          data: (bytes) => ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 196),
            child: AspectRatio(
              aspectRatio: 1,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => _openPreview(context, bytes),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Image.memory(
                    bytes,
                    cacheWidth: 560,
                    fit: BoxFit.cover,
                    semanticLabel: attachment.filename,
                    errorBuilder: (_, _, _) => failed('无法解码图片'),
                  ),
                ),
              ),
            ),
          ),
        );
  }
}

class _ImagePreviewOverlay extends StatefulWidget {
  final Size size;

  const _ImagePreviewOverlay({
    super.key,
    required this.size,
    required this.bytes,
    required this.semanticLabel,
  });

  final Uint8List bytes;
  final String semanticLabel;

  @override
  State<_ImagePreviewOverlay> createState() => _ImagePreviewOverlayState();
}

class _ImagePreviewOverlayState extends State<_ImagePreviewOverlay>
    with SingleTickerProviderStateMixin {
  final TransformationController _transform = TransformationController();
  late final AnimationController _snapController;
  Animation<double>? _snapAnimation;
  double _dragY = 0.0;
  bool _zoomed = false;
  bool _panned = false;
  Size? _imageSize;

  void _onTransformChanged() {
    final matrix = _transform.value;
    final nextZoomed = matrix.getMaxScaleOnAxis() > 1.05;
    final nextPanned = matrix.getTranslation().y.abs() > 0.5;
    if (nextZoomed != _zoomed || nextPanned != _panned) {
      setState(() {
        _zoomed = nextZoomed;
        _panned = nextPanned;
        if (_zoomed && _dragY != 0.0) {
          _snapController.stop();
          _dragY = 0.0;
        }
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransformChanged);
    _snapController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addListener(() {
        if (_snapAnimation != null && mounted) {
          setState(() => _dragY = _snapAnimation!.value);
        }
      });
    final encodedSize = _readEncodedImageSize(widget.bytes);
    if (encodedSize != null) {
      _imageSize = encodedSize;
    } else {
      unawaited(_decodeImageSize());
    }
  }

  /// Reads image dimensions from common headers synchronously so the preview
  /// picks fit-width vs contain immediately without an async decode flash.
  static Size? _readEncodedImageSize(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    bool hasPrefix(List<int> prefix, [int offset = 0]) {
      if (bytes.length < offset + prefix.length) return false;
      for (var i = 0; i < prefix.length; i++) {
        if (bytes[offset + i] != prefix[i]) return false;
      }
      return true;
    }

    if (hasPrefix(const [0x89, 0x50, 0x4E, 0x47], 0) && bytes.length >= 24) {
      final width = data.getUint32(16);
      final height = data.getUint32(20);
      if (width > 0 && height > 0) return Size(width.toDouble(), height.toDouble());
    }
    if (hasPrefix(const [0x47, 0x49, 0x46], 0) && bytes.length >= 10) {
      final width = data.getUint16(6, Endian.little);
      final height = data.getUint16(8, Endian.little);
      if (width > 0 && height > 0) return Size(width.toDouble(), height.toDouble());
    }
    if (hasPrefix(const [0xFF, 0xD8], 0)) {
      var offset = 2;
      while (offset + 9 < bytes.length) {
        while (offset < bytes.length && bytes[offset] != 0xFF) {
          offset++;
        }
        while (offset < bytes.length && bytes[offset] == 0xFF) {
          offset++;
        }
        if (offset >= bytes.length) break;
        final marker = bytes[offset++];
        if (marker == 0xD8 || marker == 0xD9 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
          continue;
        }
        if (offset + 1 >= bytes.length) break;
        final length = data.getUint16(offset);
        if (length < 2) break;
        final isSof = marker >= 0xC0 &&
            marker <= 0xCF &&
            marker != 0xC4 &&
            marker != 0xC8 &&
            marker != 0xCC;
        if (isSof && offset + 7 < bytes.length) {
          final height = data.getUint16(offset + 3);
          final width = data.getUint16(offset + 5);
          if (width > 0 && height > 0) return Size(width.toDouble(), height.toDouble());
        }
        offset += length;
      }
    }
    if (hasPrefix(const [0x52, 0x49, 0x46, 0x46], 0) &&
        hasPrefix(const [0x57, 0x45, 0x42, 0x50], 8) &&
        bytes.length >= 30) {
      final chunk = String.fromCharCodes(bytes.sublist(12, 16));
      if (chunk == 'VP8X') {
        final width = 1 + (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16));
        final height = 1 + (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16));
        if (width > 0 && height > 0) return Size(width.toDouble(), height.toDouble());
      }
    }
    return null;
  }

  Future<void> _decodeImageSize() async {
    try {
      final codec = await ui.instantiateImageCodec(widget.bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      if (!mounted) {
        image.dispose();
        codec.dispose();
        return;
      }
      final decoded = Size(image.width.toDouble(), image.height.toDouble());
      image.dispose();
      codec.dispose();
      if (decoded.width > 0 && decoded.height > 0) {
        setState(() => _imageSize = decoded);
      }
    } catch (_) {
      // Fall back to the full available preview viewport if decoding fails.
    }
  }

  @override
  void dispose() {
    _transform.removeListener(_onTransformChanged);
    _snapController.dispose();
    _transform.dispose();
    super.dispose();
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (_zoomed) return;
    _snapController.stop();
    final next = (_dragY + details.delta.dy).clamp(0.0, 420.0);
    if (next != _dragY) {
      setState(() => _dragY = next);
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (_zoomed) return;
    final velocity = details.primaryVelocity ?? 0.0;
    if (_dragY >= 96.0 || (_dragY > 24.0 && velocity > 480.0)) {
      Navigator.of(context).pop();
      return;
    }
    _snapAnimation = Tween<double>(begin: _dragY, end: 0.0).animate(
      CurvedAnimation(parent: _snapController, curve: Curves.easeOutCubic),
    );
    _snapController.forward(from: 0.0);
  }

  void _onVerticalDragCancel() {
    if (_dragY != 0.0) {
      _snapAnimation = Tween<double>(begin: _dragY, end: 0.0).animate(
        CurvedAnimation(parent: _snapController, curve: Curves.easeOutCubic),
      );
      _snapController.forward(from: 0.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final viewportWidth = widget.size.width * 0.90;
    final viewportHeight = widget.size.height * 0.78;
    final imageSize = _imageSize;

    double displayWidth = viewportWidth;
    double displayHeight = viewportHeight;
    var fitWidthTall = false;
    if (imageSize != null && imageSize.width > 0 && imageSize.height > 0) {
      final aspect = imageSize.width / imageSize.height;
      final heightAtFullWidth = viewportWidth / aspect;
      if (heightAtFullWidth <= viewportHeight) {
        // Landscape/square (or moderately tall) images fit normally.
        displayWidth = viewportWidth;
        displayHeight = heightAtFullWidth;
      } else if (aspect < 0.75) {
        // High-aspect portrait screenshots use fit-width so they fill the
        // available horizontal area and can be panned vertically.
        fitWidthTall = true;
        displayWidth = viewportWidth;
        displayHeight = heightAtFullWidth;
      } else {
        displayHeight = viewportHeight;
        displayWidth = viewportHeight * aspect;
      }
    }

    final dismissProgress = (_dragY / 260.0).clamp(0.0, 1.0);
    final backdropAlpha = (0.72 * (1.0 - dismissProgress * 0.75)).clamp(0.12, 0.72);
    final scale = 1.0 - dismissProgress * 0.12;
    final dismissDragEnabled = !_zoomed && !(fitWidthTall && _panned);

    final previewBox = SizedBox(
      width: fitWidthTall ? viewportWidth : displayWidth,
      height: fitWidthTall ? viewportHeight : displayHeight,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.38),
              blurRadius: 28,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: InteractiveViewer(
            transformationController: _transform,
            constrained: !fitWidthTall,
            minScale: 1.0,
            maxScale: 6.0,
            child: SizedBox(
              width: displayWidth,
              height: displayHeight,
              child: Image.memory(
                widget.bytes,
                fit: fitWidthTall ? BoxFit.fill : BoxFit.contain,
                semanticLabel: widget.semanticLabel,
              ),
            ),
          ),
        ),
      ),
    );

    return Material(
      color: Colors.transparent,
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: <Type, GestureRecognizerFactory>{
          TapGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
            () => TapGestureRecognizer(debugOwner: this),
            (TapGestureRecognizer instance) {
              instance.onTap = () => Navigator.of(context).maybePop();
            },
          ),
          if (dismissDragEnabled)
            _DownOnlyVerticalDragGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<_DownOnlyVerticalDragGestureRecognizer>(
              () => _DownOnlyVerticalDragGestureRecognizer(debugOwner: this),
              (_DownOnlyVerticalDragGestureRecognizer instance) {
                instance
                  ..dragStartBehavior = DragStartBehavior.down
                  ..onUpdate = _onVerticalDragUpdate
                  ..onEnd = _onVerticalDragEnd
                  ..onCancel = _onVerticalDragCancel;
              },
            ),
        },
        child: ColoredBox(
          color: Colors.black.withValues(alpha: backdropAlpha),
          child: Center(
            child: Transform.translate(
              offset: Offset(0, _dragY),
              child: Transform.scale(
                scale: scale,
                child: GestureDetector(
                  // Swallow taps on the image itself so tapping outside dismisses.
                  onTap: () {},
                  child: previewBox,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Accepts only downward vertical drags (for swipe-to-dismiss) and yields
/// upward drags to InteractiveViewer so tall screenshots can pan vertically.
class _DownOnlyVerticalDragGestureRecognizer extends VerticalDragGestureRecognizer {
  _DownOnlyVerticalDragGestureRecognizer({super.debugOwner});

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    final slop = computeHitSlop(pointerDeviceKind, gestureSettings);
    if (globalDistanceMoved < -slop * 0.5) {
      resolve(GestureDisposition.rejected);
      return false;
    }
    return globalDistanceMoved > slop;
  }
}

class _FileAttachmentTile extends ConsumerWidget {
  const _FileAttachmentTile({required this.attachment, required this.onUserBubble});

  final AttachmentInfo attachment;
  final bool onUserBubble;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final fg = onUserBubble ? p.userBubbleText : p.textPrimary;
    final sizeLabel = attachment.size >= 1024 * 1024
        ? '${(attachment.size / (1024 * 1024)).toStringAsFixed(1)} MB'
        : '${(attachment.size / 1024).toStringAsFixed(attachment.size < 1024 * 10 ? 1 : 0)} KB';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: onUserBubble ? p.elevated.withValues(alpha: 0.45) : p.elevated,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(Icons.insert_drive_file_outlined, size: 18, color: p.accent),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  attachment.filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: fg,
                        fontWeight: FontWeight.w600,
                      ),
                ),
                Text(
                  sizeLabel,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: onUserBubble ? p.userBubbleText.withValues(alpha: 0.72) : p.textSubtle,
                      ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '下载附件',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.download_rounded, size: 18, color: fg),
            onPressed: () async {
              final api = ref.read(apiProvider);
              if (api == null) return;
              final messenger = ScaffoldMessenger.maybeOf(context);
              try {
                final bytes = await api.downloadAttachment(attachment.id);
                final docs = await getApplicationDocumentsDirectory();
                final dir = Directory('${docs.path}/talaria_downloads');
                await dir.create(recursive: true);
                final safeName = attachment.filename.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
                final file = File('${dir.path}/$safeName');
                await file.writeAsBytes(bytes, flush: true);
                messenger?.showSnackBar(SnackBar(content: Text('已保存到 ${file.path}')));
              } catch (e) {
                messenger?.showSnackBar(SnackBar(content: Text('下载失败：$e')));
              }
            },
          ),
        ],
      ),
    );
  }
}
