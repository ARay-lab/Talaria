import 'dart:async';
import 'dart:io';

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
    if (config.assistantNameOverride.trim().isNotEmpty) {
      return config.assistantNameOverride.trim();
    }
    return ref.read(profileProvider).value?.assistantName ?? 'Hermes';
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
    final isInteraction = message.isInteraction;
    final receipt = isInteraction ? InteractionReceiptData.fromMessage(message) : null;
    final hasText = isInteraction
        ? (receipt!.copyText.isNotEmpty || receipt.hasStructuredDetails || receipt.displayAction != null)
        : message.contentMd.trim().isNotEmpty;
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

Future<File> _saveBytesToDownloads({
  required List<int> bytes,
  required String filename,
}) async {
  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory('${docs.path}/talaria_downloads');
  await dir.create(recursive: true);
  final rawName = filename.trim().isEmpty ? 'image_${DateTime.now().millisecondsSinceEpoch}.png' : filename.trim();
  final safeName = rawName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  final file = File('${dir.path}/$safeName');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

class _AttachmentImage extends ConsumerWidget {
  const _AttachmentImage({required this.attachment, required this.onUserBubble});
  final AttachmentInfo attachment;
  final bool onUserBubble;

  void _openPreview(BuildContext context, Uint8List bytes) {
    FocusManager.instance.primaryFocus?.unfocus();
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierLabel: '关闭图片预览',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (ctx, animation, secondaryAnimation) => LayoutBuilder(
        // A transform in the old viewport can place the whole image offscreen.
        builder: (context, constraints) => _ImagePreviewOverlay(
          key: ValueKey(constraints.biggest),
          size: constraints.biggest,
          bytes: bytes,
          filename: attachment.filename,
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
    required this.filename,
    required this.semanticLabel,
  });

  final Uint8List bytes;
  final String filename;
  final String semanticLabel;

  @override
  State<_ImagePreviewOverlay> createState() => _ImagePreviewOverlayState();
}

class _ImagePreviewOverlayState extends State<_ImagePreviewOverlay>
    with TickerProviderStateMixin {
  final TransformationController _transform = TransformationController();
  late final AnimationController _snapController;
  late final AnimationController _zoomController;
  Animation<double>? _snapAnimation;
  Animation<Matrix4>? _zoomAnimation;
  double _dragY = 0.0;
  bool _zoomed = false;
  bool _pannedDown = false;
  bool _showControls = true;
  bool _saving = false;
  Offset? _doubleTapLocalPosition;
  Size? _imageSize;
  late final ImageStream _imageStream;
  late final ImageStreamListener _sizeListener;

  void _onTransformChanged() {
    final matrix = _transform.value;
    final nextZoomed = matrix.getMaxScaleOnAxis() > 1.01;
    final nextPannedDown = matrix.getTranslation().y < -0.5;
    if (nextZoomed != _zoomed || nextPannedDown != _pannedDown) {
      setState(() {
        _zoomed = nextZoomed;
        _pannedDown = nextPannedDown;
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
    _zoomController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(() {
        if (_zoomAnimation != null && mounted) {
          _transform.value = _zoomAnimation!.value;
        }
      });
    // Resolve the same image as Image.memory so EXIF rotation and the
    // preview dimensions agree without decoding a second full-size frame.
    _imageStream = MemoryImage(widget.bytes).resolve(ImageConfiguration.empty);
    _sizeListener = ImageStreamListener((info, synchronous) {
      final size = Size(info.image.width.toDouble(), info.image.height.toDouble());
      info.dispose();
      if (synchronous) {
        _imageSize = size;
      } else if (mounted && size != _imageSize) {
        setState(() => _imageSize = size);
      }
    }, onError: (_, __) {
      // Image.memory handles display errors.
    });
    _imageStream.addListener(_sizeListener);
  }

  @override
  void dispose() {
    _imageStream.removeListener(_sizeListener);
    _transform.removeListener(_onTransformChanged);
    _snapController.dispose();
    _zoomController.dispose();
    _transform.dispose();
    super.dispose();
  }

  ({bool fitWidthTall, double contentWidth, double contentHeight}) _layoutMetrics() {
    final screenW = widget.size.width;
    final screenH = widget.size.height;
    final imageSize = _imageSize;
    if (imageSize != null && imageSize.width > 0 && imageSize.height > 0) {
      final aspect = imageSize.width / imageSize.height;
      final heightAtFullWidth = screenW / aspect;
      if (heightAtFullWidth > screenH && aspect < 0.75) {
        return (
          fitWidthTall: true,
          contentWidth: screenW,
          contentHeight: heightAtFullWidth,
        );
      }
    }
    return (
      fitWidthTall: false,
      contentWidth: screenW,
      contentHeight: screenH,
    );
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
  }

  void _handleDoubleTap() {
    _zoomController.stop();
    final current = _transform.value;
    final currentScale = current.getMaxScaleOnAxis();
    final Matrix4 target;
    if (currentScale > 1.05) {
      target = Matrix4.identity();
    } else {
      const targetScale = 2.5;
      final metrics = _layoutMetrics();
      final tap = _doubleTapLocalPosition ?? Offset(widget.size.width / 2, widget.size.height / 2);
      final currentTx = current.getTranslation().x;
      final currentTy = current.getTranslation().y;
      final childX = (tap.dx - currentTx) / currentScale;
      final childY = (tap.dy - currentTy) / currentScale;
      final minTx = (widget.size.width - metrics.contentWidth * targetScale).clamp(-double.infinity, 0.0);
      final minTy = (widget.size.height - metrics.contentHeight * targetScale).clamp(-double.infinity, 0.0);
      final tx = (tap.dx - childX * targetScale).clamp(minTx, 0.0);
      final ty = (tap.dy - childY * targetScale).clamp(minTy, 0.0);
      target = Matrix4.diagonal3Values(targetScale, targetScale, 1.0)
        ..setTranslationRaw(tx, ty, 0.0);
    }
    _zoomAnimation = Matrix4Tween(begin: current.clone(), end: target).animate(
      CurvedAnimation(parent: _zoomController, curve: Curves.easeOutCubic),
    );
    _zoomController.forward(from: 0.0);
  }

  Future<void> _saveImage(BuildContext scaffoldContext) async {
    if (_saving) return;
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.maybeOf(scaffoldContext);
    try {
      final file = await _saveBytesToDownloads(
        bytes: widget.bytes,
        filename: widget.filename,
      );
      messenger?.showSnackBar(SnackBar(content: Text('已保存到 ${file.path}')));
    } catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text('保存失败：$e')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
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
    final metrics = _layoutMetrics();
    final fitWidthTall = metrics.fitWidthTall;
    final dismissProgress = (_dragY / 260.0).clamp(0.0, 1.0);
    final backdropAlpha = (0.90 * (1.0 - dismissProgress * 0.80)).clamp(0.10, 0.90);
    final dragScale = 1.0 - dismissProgress * 0.16;
    final dismissDragEnabled = !_zoomed && !(fitWidthTall && _pannedDown);
    final safePadding = MediaQuery.paddingOf(context);

    final imageChild = fitWidthTall
        ? SizedBox(
            width: metrics.contentWidth,
            height: metrics.contentHeight,
            child: Image.memory(
              widget.bytes,
              fit: BoxFit.contain,
              semanticLabel: widget.semanticLabel,
            ),
          )
        : SizedBox.expand(
            child: Image.memory(
              widget.bytes,
              fit: BoxFit.contain,
              alignment: Alignment.center,
              semanticLabel: widget.semanticLabel,
            ),
          );

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Builder(
        builder: (scaffoldCtx) => Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: ColoredBox(
                key: const ValueKey('image-preview-backdrop'),
                color: Colors.black.withValues(alpha: backdropAlpha),
              ),
            ),
            Positioned.fill(
              child: RawGestureDetector(
                behavior: HitTestBehavior.opaque,
                gestures: <Type, GestureRecognizerFactory>{
                  TapGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                    () => TapGestureRecognizer(debugOwner: this),
                    (TapGestureRecognizer instance) {
                      instance.onTap = _toggleControls;
                    },
                  ),
                  DoubleTapGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
                    () => DoubleTapGestureRecognizer(debugOwner: this),
                    (DoubleTapGestureRecognizer instance) {
                      instance
                        ..onDoubleTapDown = (details) {
                          _doubleTapLocalPosition = details.localPosition;
                        }
                        ..onDoubleTap = _handleDoubleTap;
                    },
                  ),
                  if (dismissDragEnabled)
                    _DownOnlyVerticalDragGestureRecognizer:
                        GestureRecognizerFactoryWithHandlers<
                            _DownOnlyVerticalDragGestureRecognizer>(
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
                child: Transform.translate(
                  offset: Offset(0, _dragY),
                  child: Transform.scale(
                    scale: dragScale,
                    child: SizedBox.expand(
                      child: InteractiveViewer(
                        transformationController: _transform,
                        constrained: !fitWidthTall,
                        panEnabled: _zoomed || fitWidthTall,
                        scaleEnabled: true,
                        minScale: 1.0,
                        maxScale: 6.0,
                        child: imageChild,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Top-right close button (inside SafeArea)
            Positioned(
              top: safePadding.top + 12,
              right: safePadding.right + 16,
              child: IgnorePointer(
                ignoring: !_showControls,
                child: AnimatedOpacity(
                  key: const ValueKey('image-preview-close-opacity'),
                  duration: const Duration(milliseconds: 180),
                  opacity: _showControls ? 1.0 : 0.0,
                  child: _PreviewOverlayCircleButton(
                    tooltip: '关闭预览',
                    icon: const Icon(Icons.close_rounded, color: Colors.white, size: 22),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ),
              ),
            ),
            // Bottom-right save/download button (above SafeArea)
            Positioned(
              right: safePadding.right + 16,
              bottom: safePadding.bottom + 18,
              child: IgnorePointer(
                ignoring: !_showControls,
                child: AnimatedOpacity(
                  key: const ValueKey('image-preview-save-opacity'),
                  duration: const Duration(milliseconds: 180),
                  opacity: _showControls ? 1.0 : 0.0,
                  child: _PreviewOverlayCircleButton(
                    tooltip: '保存图片',
                    icon: _saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.download_rounded, color: Colors.white, size: 22),
                    onPressed: _saving ? null : () => unawaited(_saveImage(scaffoldCtx)),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PreviewOverlayCircleButton extends StatelessWidget {
  const _PreviewOverlayCircleButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final Widget icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: onPressed != null,
        label: tooltip,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Material(
            color: Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: Center(
                child: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.54),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: icon,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Accepts only single-finger downward vertical drags (for swipe-to-dismiss)
/// and yields upward drags or multi-touch gestures to InteractiveViewer.
class _DownOnlyVerticalDragGestureRecognizer extends VerticalDragGestureRecognizer {
  _DownOnlyVerticalDragGestureRecognizer({super.debugOwner});

  final Set<int> _pointers = <int>{};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _pointers.add(event.pointer);
    if (_pointers.length > 1) {
      resolve(GestureDisposition.rejected);
      return;
    }
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _pointers.remove(event.pointer);
    }
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    if (_pointers.length > 1) {
      resolve(GestureDisposition.rejected);
      return false;
    }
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
                final file = await _saveBytesToDownloads(
                  bytes: bytes,
                  filename: attachment.filename,
                );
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
