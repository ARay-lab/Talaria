import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/error_format.dart';
import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../design_system/components/gestures.dart';
import '../../openui/renderer.dart';
import '../../openui/splitter.dart';
import 'image_preview.dart';
import 'attachment_transfer.dart';
import 'interaction_receipt.dart';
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
    final profile = ref.read(profileProvider).value;
    return effectiveAssistantName(config, profile);
  }

  String _messagePlainText() {
    if (message.isInteraction) {
      return InteractionReceiptData.fromMessage(message).copyText.trim();
    }
    return message.contentMd.trim();
  }

  Future<void> _copyMessage(BuildContext context) async {
    final text = _messagePlainText();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('已复制到剪贴板')),
      );
    }
  }

  void _quoteMessage(WidgetRef ref) {
    final text = _messagePlainText();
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
          onQuote: () => _quoteMessage(ref),
        ),
      );
    }

    final isError = message.sourceType == 'system';
    final quote = message.quoteRef;
    final imageAttachments = message.attachments.where((a) => a.isImage).toList();
    final fileAttachments = message.attachments.where((a) => !a.isImage).toList();
    final resolvedContent = splitMessageOpenUI(message);
    final hasText = resolvedContent.hasMarkdownText;
    final hasDisplayOpenUI = resolvedContent.hasDisplayOpenUI;
    final isPureDisplayCard = !isError &&
        resolvedContent.isPureDisplayCard &&
        imageAttachments.isEmpty &&
        fileAttachments.isEmpty;
    final hasAnyBubbleBody = isError ||
        imageAttachments.isNotEmpty ||
        fileAttachments.isNotEmpty ||
        resolvedContent.segments.isNotEmpty ||
        message.toolTrace.isNotEmpty;
    if (!hasAnyBubbleBody) {
      return const SizedBox.shrink();
    }
    final pureImages = imageAttachments.isNotEmpty &&
        !hasText &&
        fileAttachments.isEmpty &&
        !isError &&
        !hasDisplayOpenUI &&
        message.toolTrace.isEmpty;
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

    // Rule 2: Pure OpenUI card without surrounding prose text -> skip the grey
    // AI bubble shell and render directly as a first-level white card (2 layers).
    if (isPureDisplayCard) {
      final openuiSegments =
          resolvedContent.segments.where((s) => s.isOpenUI).toList(growable: false);
      return wrapStandaloneSelection(
        Padding(
          padding: EdgeInsets.only(
            bottom: 10,
            top: grouped ? 0 : 2,
            right: 14,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (quote != null) SelectionContainer.disabled(child: _QuoteBlock(quote: quote)),
              for (var i = 0; i < openuiSegments.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                SelectionContainer.disabled(
                  child: OpenUIRenderer(
                    document: openuiSegments[i].openuiDocument!,
                    cardId: 'message-${message.id}',
                    messageId: message.id > 0 ? message.id : null,
                    surfaceMode: OpenUISurfaceMode.standaloneCard,
                    displayOnly: true,
                    highlighted: highlighted,
                    borderRadius: radius,
                    onSubmit: (_, _) async {},
                  ),
                ),
              ],
              if (message.toolTrace.isNotEmpty) ...[
                const SizedBox(height: 6),
                SelectionContainer.disabled(child: _ToolList(message.toolTrace)),
              ],
            ],
          ),
        ),
      );
    }

    // Rule 1: Context text (+ optional display OpenUI) fused inside a single
    // grey AI bubble (top-level Card stripped -> white atomic blocks, 2 layers).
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
                width: pureImages ? null : double.infinity,
                padding: pureImages
                    ? const EdgeInsets.all(8)
                    : const EdgeInsets.fromLTRB(16, 13, 16, 13),
                decoration: BoxDecoration(
                  color: isError ? p.dangerSoft : p.aiBubble,
                  border: isError ? Border.all(color: p.danger.withValues(alpha: .22)) : null,
                  borderRadius: radius,
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: highlighted ? p.accent : p.accent.withValues(alpha: 0),
                    width: 1.6,
                  ),
                ),
                child: Column(
                  crossAxisAlignment:
                      pureImages ? CrossAxisAlignment.start : CrossAxisAlignment.stretch,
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
                          hasFollowingText: resolvedContent.segments.isNotEmpty,
                        ),
                      ),
                    for (var i = 0; i < resolvedContent.segments.length; i++) ...[
                      if (i > 0) const SizedBox(height: 10),
                      if (resolvedContent.segments[i].isMarkdown)
                        MarkdownView(
                          resolvedContent.segments[i].markdown!,
                          baseStyle: Theme.of(context).textTheme.bodyMedium,
                          selectable: true,
                        )
                      else if (resolvedContent.segments[i].isOpenUI)
                        SelectionContainer.disabled(
                          child: OpenUIRenderer(
                            document: resolvedContent.segments[i].openuiDocument!,
                            cardId: 'message-${message.id}',
                            messageId: message.id > 0 ? message.id : null,
                            surfaceMode: OpenUISurfaceMode.bubbleFused,
                            displayOnly: true,
                            onSubmit: (_, _) async {},
                          ),
                        ),
                    ],
                    if (fileAttachments.isNotEmpty)
                      SelectionContainer.disabled(
                        child: AttachmentList(attachments: fileAttachments),
                      ),
                    if (message.toolTrace.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      SelectionContainer.disabled(child: _ToolList(message.toolTrace)),
                    ],
                  ],
                ),
              ),
              if (hasText)
                SelectionContainer.disabled(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: _BubbleFooterActions(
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
    required this.onCopy,
    required this.onQuote,
  });

  final VoidCallback onCopy;
  final VoidCallback onQuote;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final fg = p.textSubtle.withValues(alpha: 0.72);
    final splash = p.accent.withValues(alpha: 0.10);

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
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
                child: Icon(icon, size: 14, color: fg),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          actionIcon(
            icon: Icons.copy_rounded,
            tooltip: '复制消息内容',
            onTap: onCopy,
          ),
          const SizedBox(width: 2),
          actionIcon(
            icon: Icons.reply_rounded,
            tooltip: '引用并回复',
            onTap: onQuote,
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
              DirectionalHorizontalDragGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                      DirectionalHorizontalDragGestureRecognizer>(
                () => DirectionalHorizontalDragGestureRecognizer(
                  direction: HorizontalSwipeDirection.leftOnly,
                  debugOwner: this,
                ),
                (DirectionalHorizontalDragGestureRecognizer instance) {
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

class _UserBubble extends StatelessWidget {
  const _UserBubble({
    required this.message,
    required this.grouped,
    required this.highlighted,
    required this.swipeEnabled,
    required this.onQuote,
  });

  final Message message;
  final bool grouped;
  final bool highlighted;
  final bool swipeEnabled;
  final VoidCallback onQuote;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final quote = message.quoteRef;
    final imageAttachments = message.attachments.where((a) => a.isImage).toList();
    final fileAttachments = message.attachments.where((a) => !a.isImage).toList();
    final isInteraction = message.isInteraction;
    final receipt = isInteraction ? InteractionReceiptData.fromMessage(message) : null;
    final hasText = isInteraction
        ? (receipt!.copyText.isNotEmpty || receipt.hasStructuredDetails || receipt.displayAction != null)
        : message.contentMd.trim().isNotEmpty;
    final pureImages =
        !isInteraction && imageAttachments.isNotEmpty && !hasText && fileAttachments.isEmpty;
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
            if (isInteraction)
              InteractionReceiptCard(
                receipt: receipt!,
                borderRadius: radius,
                highlighted: highlighted,
              )
            else
              AnimatedContainer(
                duration: const Duration(milliseconds: 240),
                constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.82),
                padding: pureImages
                    ? const EdgeInsets.all(8)
                    : const EdgeInsets.fromLTRB(16, 11, 16, 11),
                decoration: BoxDecoration(
                  color: p.userBubble,
                  borderRadius: radius,
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: highlighted ? p.accent : p.accent.withValues(alpha: 0),
                    width: 1.6,
                  ),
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

  static String _cleanTitle(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '引用';
    return trimmed.replaceFirst(RegExp(r'^引用\s*[·・:：-]\s*'), '').trim().isEmpty
        ? '引用'
        : trimmed.replaceFirst(RegExp(r'^引用\s*[·・:：-]\s*'), '').trim();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final rawTitle = '${quote['title'] ?? quote['summary'] ?? ''}'.trim();
    final title = _cleanTitle(rawTitle);
    final content = '${quote['content_md'] ?? quote['text'] ?? quote['summary'] ?? ''}'.trim();
    final showContent = content.isNotEmpty && content != rawTitle;

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.82),
      child: Container(
        key: const ValueKey('quote-block'),
        margin: const EdgeInsets.only(bottom: 5),
        padding: const EdgeInsets.fromLTRB(10, 7, 12, 7),
        decoration: BoxDecoration(
          color: p.surfaceSoft.withValues(alpha: 0.78),
          borderRadius: BorderRadius.circular(12),
        ),
        child: IntrinsicHeight(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                key: const ValueKey('quote-accent-bar'),
                width: 2.5,
                margin: const EdgeInsets.symmetric(vertical: 1.5),
                decoration: BoxDecoration(
                  color: p.accent.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.start,
                      style: textTheme.labelSmall?.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: p.textSubtle,
                        height: 1.25,
                      ),
                    ),
                    if (showContent)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          content,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.start,
                          style: textTheme.labelSmall?.copyWith(
                            fontSize: 12,
                            fontWeight: FontWeight.w400,
                            color: p.textMuted.withValues(alpha: 0.88),
                            height: 1.35,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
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
    final visibleCommentary = splitStreamingContent(commentary)
        .where((segment) => segment.isMarkdown)
        .map((segment) => segment.markdown!)
        .join('\n')
        .trim();
    final streamingSegments = splitStreamingContent(text);
    final hasBody = streamingSegments.isNotEmpty;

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
            if (visibleCommentary.isNotEmpty)
              SelectionContainer.disabled(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      const TalariaWingMark(size: 16, animated: true),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          visibleCommentary,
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
            if (hasBody)
              for (var i = 0; i < streamingSegments.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                if (streamingSegments[i].isMarkdown)
                  MarkdownView(
                    streamingSegments[i].markdown!,
                    baseStyle: Theme.of(context).textTheme.bodyMedium,
                  )
                else if (streamingSegments[i].isOpenUI)
                  SelectionContainer.disabled(
                    child: OpenUIRenderer(
                      document: streamingSegments[i].openuiDocument!,
                      cardId: 'streaming-preview',
                      surfaceMode: OpenUISurfaceMode.bubbleFused,
                      displayOnly: true,
                      onSubmit: (_, _) async {},
                    ),
                  )
                else if (streamingSegments[i].isLoadingCard)
                  SelectionContainer.disabled(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const _TypingDots(),
                        const SizedBox(width: 8),
                        Text(
                          '正在生成卡片…',
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                color: p.textMuted,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ],
                    ),
                  ),
              ]
            else if (visibleCommentary.isEmpty)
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

/// Subscribes narrowly to live streaming chunks so the surrounding timeline
/// and app shell do not rebuild on every streamed token.
class LiveStreamingBubble extends ConsumerWidget {
  const LiveStreamingBubble({
    super.key,
    required this.assistantName,
  });

  final String assistantName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stream = ref.watch(
      chatControllerProvider.select(
        (s) => (
          text: s.streamingText,
          commentary: s.streamingCommentary,
          tools: s.streamingTools,
        ),
      ),
    );
    return StreamingBubble(
      text: stream.text,
      commentary: stream.commentary,
      tools: stream.tools,
      assistantName: assistantName,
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
    final deleted = ref.watch(deletedResourcesProvider).value ?? const <String>{};
    final visible = attachments.where((a) => a.kind != 'deleted' && !deleted.contains(a.id));
    final images = visible.where((a) => a.isImage).toList(growable: false);
    final files = visible.where((a) => !a.isImage).toList(growable: false);
    return Padding(
      padding: aboveText
          ? EdgeInsets.only(bottom: hasFollowingText ? (userStyle ? 8 : 10) : 0)
          : const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (images.length + files.length < attachments.length)
            const Text('文件已删除'),
          if (images.length == 1)
            _AttachmentImage(
              attachment: images.first,
              allImages: images,
              index: 0,
              onUserBubble: userStyle,
            )
          else if (images.length > 1)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < images.length; i++)
                  _AttachmentImage(
                    attachment: images[i],
                    allImages: images,
                    index: i,
                    onUserBubble: userStyle,
                    maxSize: 136,
                    radius: 12,
                  ),
              ],
            ),
          if (images.isNotEmpty && files.isNotEmpty) const SizedBox(height: 8),
          for (final file in files)
            _FileAttachmentTile(attachment: file, onUserBubble: userStyle),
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

class _AttachmentImage extends ConsumerWidget {
  const _AttachmentImage({
    required this.attachment,
    required this.allImages,
    required this.index,
    required this.onUserBubble,
    this.maxSize,
    this.radius = 14,
  });

  final AttachmentInfo attachment;
  final List<AttachmentInfo> allImages;
  final int index;
  final bool onUserBubble;
  final double? maxSize;
  final double radius;

  void _openPreview(BuildContext context, Uint8List bytes) {
    final items = allImages.length <= 1
        ? [ImagePreviewItem.attachment(attachment: attachment, bytes: bytes)]
        : [
            for (var i = 0; i < allImages.length; i++)
              if (i == index)
                ImagePreviewItem.attachment(attachment: attachment, bytes: bytes)
              else
                ImagePreviewItem.managed(
                  attachmentId: allImages[i].id,
                  semanticLabel: allImages[i].filename,
                  filename: allImages[i].filename,
                  mimeType: allImages[i].mimeType,
                ),
          ];
    unawaited(showImagePreview(context, items, initialIndex: index));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final side = maxSize ?? (onUserBubble ? 196.0 : 216.0);
    final source = attachmentBytesProvider(attachment.id);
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
            constraints: BoxConstraints(maxWidth: side),
            child: AspectRatio(
              aspectRatio: 1,
              child: Container(
                decoration: BoxDecoration(
                  color: p.surfaceSoft,
                  borderRadius: BorderRadius.circular(radius),
                  border: Border.all(color: p.hairline),
                ),
                child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
              ),
            ),
          ),
          error: (error, _) => failed(formatUserError(error)),
          data: (bytes) {
            final single = maxSize == null;
            final corners = BorderRadius.circular(radius);
            return ConstrainedBox(
              constraints: single
                  ? BoxConstraints(maxWidth: side, maxHeight: side * 1.6)
                  : BoxConstraints.tightFor(width: side, height: side),
              child: InkWell(
                borderRadius: corners,
                onTap: () => _openPreview(context, bytes),
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    borderRadius: corners,
                    border: Border.all(color: p.hairline),
                  ),
                  child: ClipRRect(
                    borderRadius: corners,
                    child: Image.memory(
                      bytes,
                      cacheWidth: 560,
                      fit: single ? BoxFit.contain : BoxFit.cover,
                      semanticLabel: attachment.filename,
                      frameBuilder: (_, child, frame, _) => frame == null
                          ? ColoredBox(color: p.surfaceSoft, child: const AspectRatio(aspectRatio: 1))
                          : child,
                      errorBuilder: (_, _, _) => failed('无法解码图片'),
                    ),
                  ),
                ),
              ),
            );
          },
        );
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
        border: Border.all(color: p.hairline),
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
                final saved = await saveOriginal(context, api, attachment);
                if (saved != null && messenger != null && messenger.mounted) {
                  messenger.showSnackBar(const SnackBar(content: Text('附件已保存')));
                }
              } catch (e) {
                messenger?.showSnackBar(SnackBar(content: Text(formatUserError(e, prefix: '下载失败'))));
              }
            },
          ),
        ],
      ),
    );
  }
}
