import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui_primitives.dart';
import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import 'composer.dart';
import 'message_bubble.dart';

class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({
    super.key,
    this.topContentPadding = 0.0,
    this.onOpenSettings,
    this.onOpenDrawer,
  });

  final double topContentPadding;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenDrawer;

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> with WidgetsBindingObserver {
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _messageKeys = {};
  final _timelineCenter = GlobalKey();
  int? _firstPageId;
  double _drawerSwipeDx = 0.0;
  bool _drawerOpenedInSwipe = false;
  bool _showScrollToBottom = false;
  bool _autoFollow = true;
  bool _userDragging = false;
  bool _pendingScrollToBottom = false;
  bool _pendingScrollAnimate = false;
  int _programmaticScrollDepth = 0;
  double? _lastViewportDimension;
  double? _lastMaxScrollExtent;
  double _lastViewInsetBottom = 0;
  double _composerHeight = 84.0;
  int? _highlightedMessageId;
  Timer? _highlightTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final view = View.maybeOf(context);
      final insetBottom =
          view == null ? 0.0 : view.viewInsets.bottom / view.devicePixelRatio;
      final grew = insetBottom > _lastViewInsetBottom + 1.0;
      _lastViewInsetBottom = insetBottom;
      if (grew && _autoFollow) {
        if (_userDragging) {
          _queueDeferredScroll(animate: false);
        } else {
          if (_showScrollToBottom) {
            setState(() => _showScrollToBottom = false);
          }
          _scrollToBottom(animate: false);
        }
      } else {
        _updateScrollVisibility();
      }
    });
  }

  void _updateScrollVisibility() {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final distance = pos.maxScrollExtent - pos.pixels;
    final farFromBottom = _programmaticScrollDepth == 0 && !_autoFollow && distance > 180;
    if (farFromBottom != _showScrollToBottom) {
      setState(() => _showScrollToBottom = farFromBottom);
    }
  }

  void _scheduleMetricsSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateScrollVisibility());
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _clearPendingScroll() {
    _pendingScrollToBottom = false;
    _pendingScrollAnimate = false;
  }

  void _queueDeferredScroll({required bool animate}) {
    _pendingScrollToBottom = true;
    _pendingScrollAnimate = _pendingScrollAnimate || animate;
  }

  void _flushPendingScroll() {
    if (!_pendingScrollToBottom || !_autoFollow || _userDragging) return;
    final animate = _pendingScrollAnimate;
    _clearPendingScroll();
    _scheduleScroll(animate: animate);
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final distance = pos.maxScrollExtent - pos.pixels;
    if (_programmaticScrollDepth == 0 &&
        !_pendingScrollToBottom &&
        pos.userScrollDirection != ScrollDirection.reverse &&
        distance > 80) {
      _autoFollow = false;
      _clearPendingScroll();
    }
    _updateScrollVisibility();
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollUpdateNotification &&
        _programmaticScrollDepth == 0 &&
        (notification.scrollDelta ?? 0) < 0 &&
        notification.metrics.extentBefore < 180) {
      final chat = ref.read(chatControllerProvider);
      if (chat.hasOlder && !chat.loadingOlder && !chat.olderFailed) {
        unawaited(ref.read(chatControllerProvider.notifier).loadOlder());
      }
    }
    if (notification is ScrollStartNotification) {
      if (notification.dragDetails != null) {
        _userDragging = true;
      }
    } else if (notification is UserScrollNotification) {
      if (notification.direction == ScrollDirection.forward) {
        _autoFollow = false;
        _clearPendingScroll();
      } else if (notification.direction == ScrollDirection.idle) {
        _userDragging = false;
        _flushPendingScroll();
      }
    } else if (notification is ScrollUpdateNotification) {
      final delta = notification.scrollDelta ?? 0.0;
      final distance = notification.metrics.maxScrollExtent - notification.metrics.pixels;
      if (notification.dragDetails != null) {
        _userDragging = true;
        if (delta < -0.5) {
          _autoFollow = false;
          _clearPendingScroll();
        } else if (delta > 0.5 && distance <= 36) {
          _autoFollow = true;
        }
      } else if (_programmaticScrollDepth == 0) {
        if (delta < -0.5) {
          _autoFollow = false;
          _clearPendingScroll();
        } else if (delta > 0.5 && distance <= 36) {
          _autoFollow = true;
        }
      }
    } else if (notification is ScrollEndNotification) {
      _userDragging = false;
      if (_programmaticScrollDepth == 0) {
        final distance = notification.metrics.maxScrollExtent - notification.metrics.pixels;
        if (distance <= 4.0) {
          _autoFollow = true;
        }
      }
      _flushPendingScroll();
    }
    _updateScrollVisibility();
    return false;
  }

  bool _onScrollMetricsNotification(ScrollMetricsNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    final currentViewport = metrics.viewportDimension;
    final currentMaxExtent = metrics.maxScrollExtent;
    final viewportChanged =
        _lastViewportDimension != null && (currentViewport - _lastViewportDimension!).abs() > 1.0;
    final extentGrew =
        _lastMaxScrollExtent != null && currentMaxExtent > _lastMaxScrollExtent! + 1.0;
    _lastViewportDimension = currentViewport;
    _lastMaxScrollExtent = currentMaxExtent;
    final distance = currentMaxExtent - metrics.pixels;
    if (_autoFollow &&
        _programmaticScrollDepth == 0 &&
        (viewportChanged || extentGrew) &&
        distance > 1.0) {
      if (_userDragging) {
        _queueDeferredScroll(animate: false);
      } else {
        _scheduleScroll(animate: false);
      }
    } else {
      _updateScrollVisibility();
    }
    return false;
  }

  Future<void> _focusMessage(int messageId) async {
    if (!mounted) return;
    var messages = ref.read(chatControllerProvider).messages;
    var idx = messages.indexWhere((m) => m.id == messageId);
    if (idx < 0) {
      await ref.read(chatControllerProvider.notifier).refresh();
      if (!mounted) return;
      messages = ref.read(chatControllerProvider).messages;
      idx = messages.indexWhere((m) => m.id == messageId);
    }
    if (idx < 0) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('这条通知对应的内容已不可用')),
      );
      return;
    }

    _autoFollow = false;
    _clearPendingScroll();
    setState(() => _highlightedMessageId = messageId);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      if (mounted && _highlightedMessageId == messageId) {
        setState(() => _highlightedMessageId = null);
      }
    });

    Future<void> nextFrame() {
      final completer = Completer<void>();
      WidgetsBinding.instance.addPostFrameCallback((_) => completer.complete());
      return completer.future;
    }

    await nextFrame();
    if (!mounted || !_scrollController.hasClients) return;

    Future<bool> tryEnsureVisible() async {
      final key = _messageKeys[messageId];
      if (key?.currentContext == null) return false;
      _programmaticScrollDepth++;
      try {
        await Scrollable.ensureVisible(
          key!.currentContext!,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          alignment: 0.35,
        );
      } finally {
        _programmaticScrollDepth = (_programmaticScrollDepth - 1).clamp(0, 99);
        _updateScrollVisibility();
      }
      return true;
    }

    if (await tryEnsureVisible()) return;

    final total = messages.length;
    if (total <= 1) return;

    void showFallback(Message target) {
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.showSnackBar(
        SnackBar(
          content: const Text('目标消息位置较远，未能自动滚动到位'),
          action: SnackBarAction(
            label: '查看内容',
            onPressed: () {
              if (!mounted) return;
              showModalBottomSheet<void>(
                context: context,
                useSafeArea: true,
                isScrollControlled: true,
                builder: (_) => SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                    child: MessageBubble(message: target),
                  ),
                ),
              );
            },
          ),
        ),
      );
    }

    // Monotonic binary search over [low, high] scroll extent converges in O(log H)
    // even across hundreds of messages with extreme height variance.
    double low = _scrollController.position.minScrollExtent;
    double high = _scrollController.position.maxScrollExtent;
    double nextOffset = low + (high - low) * (idx / (total - 1)).clamp(0.0, 1.0);

    for (var attempt = 0; attempt < 36; attempt++) {
      if (!mounted || !_scrollController.hasClients) return;
      final pos = _scrollController.position;
      final clamped = nextOffset.clamp(pos.minScrollExtent, pos.maxScrollExtent);

      _programmaticScrollDepth++;
      try {
        _scrollController.jumpTo(clamped);
      } finally {
        _programmaticScrollDepth = (_programmaticScrollDepth - 1).clamp(0, 99);
      }
      await nextFrame();
      if (!mounted || !_scrollController.hasClients) return;
      if (await tryEnsureVisible()) return;

      final currentMessages = ref.read(chatControllerProvider).messages;
      final targetIdx = currentMessages.indexWhere((m) => m.id == messageId);
      if (targetIdx < 0) return;

      final builtIndices = <int>[];
      for (var i = 0; i < currentMessages.length; i++) {
        final key = _messageKeys[currentMessages[i].id];
        if (key?.currentContext != null) builtIndices.add(i);
      }
      if (builtIndices.isEmpty) break;
      final minBuilt = builtIndices.first;
      final maxBuilt = builtIndices.last;
      if (targetIdx >= minBuilt && targetIdx <= maxBuilt) {
        if (await tryEnsureVisible()) return;
        break;
      }

      final updated = _scrollController.position;
      final step = (updated.viewportDimension * 0.65).clamp(120.0, 720.0);
      if (targetIdx > maxBuilt) {
        low = updated.pixels;
        if (updated.maxScrollExtent > high) high = updated.maxScrollExtent;
        if (high - low <= step * 0.6) {
          nextOffset = (updated.pixels + step).clamp(updated.minScrollExtent, updated.maxScrollExtent);
          high = updated.maxScrollExtent;
        } else {
          nextOffset = (low + high) / 2;
        }
        if ((nextOffset - updated.pixels).abs() < 1.0 && updated.pixels >= updated.maxScrollExtent - 1.0) {
          break;
        }
      } else {
        high = updated.pixels;
        if (high - low <= step * 0.6) {
          nextOffset = (updated.pixels - step).clamp(updated.minScrollExtent, updated.maxScrollExtent);
          low = updated.minScrollExtent;
        } else {
          nextOffset = (low + high) / 2;
        }
        if ((nextOffset - updated.pixels).abs() < 1.0 && updated.pixels <= 1.0) {
          break;
        }
      }
    }

    if (!mounted) return;
    final targetMsg =
        ref.read(chatControllerProvider).messages.where((m) => m.id == messageId).firstOrNull;
    if (targetMsg != null && _messageKeys[messageId]?.currentContext == null) {
      showFallback(targetMsg);
    }
  }

  void _scrollToBottom({bool animate = true, bool resumeFollow = false}) {
    if (resumeFollow) {
      _autoFollow = true;
      if (_showScrollToBottom) {
        setState(() => _showScrollToBottom = false);
      }
    }
    _clearPendingScroll();
    if (!_scrollController.hasClients) return;
    final target = _scrollController.position.maxScrollExtent;
    if (animate) {
      _programmaticScrollDepth++;
      _scrollController
          .animateTo(
            target,
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(() {
        _programmaticScrollDepth = (_programmaticScrollDepth - 1).clamp(0, 99);
        if (!mounted || !_autoFollow || !_scrollController.hasClients) return;
        if (_userDragging) {
          _queueDeferredScroll(animate: false);
          return;
        }
        final latest = _scrollController.position.maxScrollExtent;
        if ((latest - _scrollController.offset).abs() > 8) {
          _programmaticScrollDepth++;
          try {
            _scrollController.jumpTo(latest);
          } finally {
            _programmaticScrollDepth = (_programmaticScrollDepth - 1).clamp(0, 99);
          }
        }
      });
    } else {
      _programmaticScrollDepth++;
      try {
        _scrollController.jumpTo(target);
      } finally {
        _programmaticScrollDepth = (_programmaticScrollDepth - 1).clamp(0, 99);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_autoFollow || !_scrollController.hasClients) return;
        if (_userDragging) {
          _queueDeferredScroll(animate: false);
          return;
        }
        final settled = _scrollController.position.maxScrollExtent;
        if ((settled - _scrollController.offset).abs() > 1.0) {
          _programmaticScrollDepth++;
          try {
            _scrollController.jumpTo(settled);
          } finally {
            _programmaticScrollDepth = (_programmaticScrollDepth - 1).clamp(0, 99);
          }
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  void _scheduleScroll({required bool animate}) {
    if (_userDragging) {
      if (_autoFollow) _queueDeferredScroll(animate: animate);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_autoFollow || !_scrollController.hasClients) return;
      if (_userDragging) {
        _queueDeferredScroll(animate: animate);
        return;
      }
      final target = _scrollController.position.maxScrollExtent;
      if ((_scrollController.offset - target).abs() < (animate ? 4.0 : 1.0)) return;
      _scrollToBottom(animate: animate);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _shouldShowTimestamp(List<Message> messages, int index) {
    final current = DateTime.tryParse(messages[index].createdAt)?.toLocal();
    if (current == null) return false;
    if (index == 0) return true;
    final prev = DateTime.tryParse(messages[index - 1].createdAt)?.toLocal();
    if (prev == null) return true;
    return current.difference(prev).inMinutes.abs() >= 10;
  }

  bool _isGroupedWithPrevious(List<Message> messages, int index, bool hasTimestamp) {
    if (index == 0 || hasTimestamp) return false;
    final curr = messages[index];
    final prev = messages[index - 1];
    if (curr.role == 'system' || prev.role == 'system') return false;
    return curr.role == prev.role;
  }

  String _formatTimestamp(String raw) {
    final dt = DateTime.tryParse(raw)?.toLocal();
    if (dt == null) return '';
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final hm = '${two(dt.hour)}:${two(dt.minute)}';
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      return hm;
    }
    final yesterday = now.subtract(const Duration(days: 1));
    if (dt.year == yesterday.year && dt.month == yesterday.month && dt.day == yesterday.day) {
      return '昨天 $hm';
    }
    return '${dt.month}月${dt.day}日 $hm';
  }

  void _onComposerHeightChanged(double height) {
    if (!mounted || (height - _composerHeight).abs() < 0.5) return;
    setState(() => _composerHeight = height);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(chatControllerProvider);
    final config = ref.watch(configProvider);
    final profile = ref.watch(profileProvider).value;
    final p = context.talaria;

    ref.listen<FocusMessageRequest?>(focusMessageProvider, (previous, next) {
      if (next != null && next.nonce != previous?.nonce) {
        _focusMessage(next.messageId);
      }
    });

    ref.listen<ChatState>(chatControllerProvider, (previous, next) {
      if (previous?.generation != next.generation) {
        _messageKeys.clear();
        _firstPageId = null;
        _highlightedMessageId = null;
      }
      final addedMessage = (previous?.messages.length ?? 0) < next.messages.length;
      final userSent = addedMessage && next.messages.isNotEmpty && next.messages.last.isUser &&
          previous?.messages.lastOrNull?.id != next.messages.last.id;
      if (userSent) {
        _autoFollow = true;
        _scheduleScroll(animate: true);
      } else if (previous?.messages.length != next.messages.length ||
          previous?.streaming != next.streaming) {
        if (_autoFollow) {
          _scheduleScroll(animate: true);
        } else {
          _scheduleMetricsSync();
        }
      } else if (previous?.streamingText != next.streamingText) {
        if (_autoFollow) {
          _scheduleScroll(animate: false);
        } else {
          _scheduleMetricsSync();
        }
      }
    });

    final assistantName = effectiveAssistantName(config, profile);

    final hasUnconfiguredBanner = !config.isConfigured;
    final hasErrorBanner = state.error != null;
    final topPad = hasErrorBanner || hasUnconfiguredBanner ? 0.0 : widget.topContentPadding;
    final listTopPadding = topPad + 12.0;
    final listBottomPadding = _composerHeight + 16.0;
    final controller = ref.read(chatControllerProvider.notifier);
    final banners = <Widget>[
      if (hasErrorBanner)
        TalariaFloatingBanner(
          message: state.error!,
          detail: state.errorDetail,
          onRetry: controller.retryConnection,
          onClose: controller.clearError,
        )
      else if (hasUnconfiguredBanner)
        TalariaFloatingBanner(
          message: '尚未连接服务器',
          info: true,
          action: '去设置',
          onRetry: widget.onOpenSettings,
        ),
    ];

    return _timelineWithComposer(
      banners: banners,
      timeline: SelectionArea(
            onSelectionChanged: (selected) => ref
                .read(activeTextSelectionProvider.notifier)
                .setActive(selected != null && selected.plainText.isNotEmpty),
            contextMenuBuilder: (context, state) =>
                AdaptiveTextSelectionToolbar.selectableRegion(
              selectableRegionState: state,
            ),
            child: RawGestureDetector(
              behavior: HitTestBehavior.translucent,
              gestures: widget.onOpenDrawer == null ||
                      ref.watch(activeTextSelectionProvider)
                  ? const <Type, GestureRecognizerFactory>{}
                  : <Type, GestureRecognizerFactory>{
                      _ChatRightSwipeDrawerRecognizer:
                          GestureRecognizerFactoryWithHandlers<
                              _ChatRightSwipeDrawerRecognizer>(
                        () => _ChatRightSwipeDrawerRecognizer(debugOwner: this),
                        (_ChatRightSwipeDrawerRecognizer instance) {
                          instance
                            ..dragStartBehavior = DragStartBehavior.down
                            ..onlyAcceptDragOnThreshold = true
                            ..onStart = (_) {
                              _drawerSwipeDx = 0.0;
                              _drawerOpenedInSwipe = false;
                            }
                            ..onUpdate = (details) {
                              _drawerSwipeDx += details.delta.dx;
                              if (!_drawerOpenedInSwipe && _drawerSwipeDx >= 48.0) {
                                _drawerOpenedInSwipe = true;
                                widget.onOpenDrawer?.call();
                              }
                            }
                            ..onEnd = (details) {
                              final velocity = details.primaryVelocity ?? 0.0;
                              if (!_drawerOpenedInSwipe &&
                                  _drawerSwipeDx > 16.0 &&
                                  velocity > 260.0) {
                                _drawerOpenedInSwipe = true;
                                widget.onOpenDrawer?.call();
                              }
                              _drawerSwipeDx = 0.0;
                              _drawerOpenedInSwipe = false;
                            }
                            ..onCancel = () {
                              _drawerSwipeDx = 0.0;
                              _drawerOpenedInSwipe = false;
                            };
                        },
                      ),
                    },
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
                child: Stack(
                  children: [
              Positioned.fill(
                child: state.loading && state.messages.isEmpty
                    ? SelectionContainer.disabled(
                        child: Padding(
                          padding: EdgeInsets.only(
                            top: topPad,
                            bottom: _composerHeight,
                          ),
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const TalariaWingMark(size: 36, animated: true),
                                const SizedBox(height: 12),
                                Text(
                                  '同步中…',
                                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.textSubtle),
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    : state.isEmpty && !state.hasOlder
                        ? SelectionContainer.disabled(
                            child: Padding(
                              padding: EdgeInsets.only(
                                top: topPad,
                                bottom: _composerHeight,
                              ),
                              child: hasErrorBanner ? const SizedBox.shrink() : _EmptyChat(
                                assistantName: assistantName,
                                configured: config.isConfigured,
                                onOpenSettings: widget.onOpenSettings,
                                onPickPrompt: (prompt) {
                                  ref.read(draftProvider.notifier).set(prompt);
                                },
                              ),
                            ),
                          )
                        : Builder(
                            builder: (context) {
                              final activeTurn = state.turns.firstOrNull;
                              final anchor = activeTurn == null
                                  ? -1
                                  : state.messages.indexWhere((m) => m.id == activeTurn);
                              final streamIndex =
                                  anchor >= 0 ? anchor + 1 : state.messages.length;
                              final count = state.messages.length + (state.streaming ? 1 : 0);
                              Widget row(BuildContext context, int index) {
                                if (state.streaming && index == streamIndex) {
                                  return StreamingBubble(
                                    text: state.streamingText,
                                    commentary: state.streamingCommentary,
                                    tools: state.streamingTools,
                                    assistantName: assistantName,
                                  );
                                }
                                final msgIndex =
                                    state.streaming && index > streamIndex
                                        ? index - 1
                                        : index;
                                final message = state.messages[msgIndex];
                                final showTime = _shouldShowTimestamp(state.messages, msgIndex);
                                final grouped = _isGroupedWithPrevious(
                                  state.messages,
                                  msgIndex,
                                  showTime,
                                );
                                final label = showTime ? _formatTimestamp(message.createdAt) : '';
                                final itemKey = message.id > 0
                                    ? _messageKeys.putIfAbsent(message.id, GlobalKey.new)
                                    : null;
                                return Column(
                                  key: itemKey ?? ValueKey('msg-${message.id}-$msgIndex'),
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (label.isNotEmpty)
                                      SelectionContainer.disabled(
                                        child: Padding(
                                          padding: const EdgeInsets.fromLTRB(0, 10, 0, 10),
                                          child: Text(
                                            label,
                                            textAlign: TextAlign.center,
                                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                                  color: p.textSubtle,
                                                  fontSize: 11.5,
                                                  fontFeatures: const [FontFeature.tabularFigures()],
                                                ),
                                          ),
                                        ),
                                      ),
                                    MessageBubble(
                                      message: message,
                                      grouped: grouped,
                                      highlighted: _highlightedMessageId == message.id && message.id > 0,
                                    ),
                                  ],
                                );
                              }

                              // Slivers before the center grow upwards. Prepending
                              // variable-height Markdown or images keeps the same
                              // viewport without estimating the inserted height.
                              if (state.hasOlder && state.messages.isNotEmpty) {
                                _firstPageId ??= state.messages.first.id;
                              }
                              var split = state.messages.indexWhere((m) => m.id == _firstPageId);
                              if (split < 0) {
                                _firstPageId = state.hasOlder ? state.messages.firstOrNull?.id : null;
                                split = 0;
                              }
                              final padding = EdgeInsets.fromLTRB(
                                16, listTopPadding, 16, listBottomPadding,
                              );
                              return NotificationListener<ScrollNotification>(
                                onNotification: _onScrollNotification,
                                child: NotificationListener<ScrollMetricsNotification>(
                                  onNotification: _onScrollMetricsNotification,
                                  child: _firstPageId == null && !state.hasOlder
                                      ? ListView.builder(
                                          controller: _scrollController,
                                          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                                          padding: padding,
                                          itemCount: count,
                                          itemBuilder: row,
                                        )
                                      : CustomScrollView(
                                          controller: _scrollController,
                                          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                                          center: _timelineCenter,
                                          slivers: [
                                            SliverToBoxAdapter(
                                              child: Padding(
                                                padding: EdgeInsets.only(top: listTopPadding),
                                                child: state.hasOlder
                                                    ? Center(child: TextButton(
                                                        onPressed: state.loadingOlder ? null : controller.loadOlder,
                                                        child: Text(state.loadingOlder
                                                            ? '正在加载…'
                                                            : state.olderFailed ? '加载失败，点此重试' : '加载更早消息'),
                                                      ))
                                                    : null,
                                              ),
                                            ),
                                            SliverPadding(
                                              padding: const EdgeInsets.symmetric(horizontal: 16),
                                              sliver: SliverList.builder(
                                                itemCount: split,
                                                itemBuilder: (context, i) => row(context, split - 1 - i),
                                              ),
                                            ),
                                            SliverPadding(
                                              key: _timelineCenter,
                                              padding: EdgeInsets.fromLTRB(16, 0, 16, listBottomPadding),
                                              sliver: SliverList.builder(
                                                itemCount: count - split,
                                                itemBuilder: (context, i) => row(context, split + i),
                                              ),
                                            ),
                                          ],
                                        ),
                                ),
                              );
                            },
                          ),
              ),
              // Floating scroll-to-bottom pill above floating composer
              Positioned(
                left: 0,
                right: 0,
                bottom: _composerHeight + 10,
                child: IgnorePointer(
                  ignoring: !_showScrollToBottom,
                  child: Center(
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 180),
                      opacity: _showScrollToBottom ? 1.0 : 0.0,
                      child: AnimatedScale(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        scale: _showScrollToBottom ? 1.0 : 0.82,
                        child: Tooltip(
                          message: '回到底部',
                          child: Semantics(
                            button: true,
                            label: '回到底部',
                            child: SizedBox(
                              width: 48,
                              height: 48,
                              child: Material(
                                color: Colors.transparent,
                                shape: const CircleBorder(),
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: () => _scrollToBottom(animate: true, resumeFollow: true),
                                  child: Center(
                                    child: Container(
                                      width: 38,
                                      height: 38,
                                      decoration: BoxDecoration(
                                        color: p.userBubble,
                                        shape: BoxShape.circle,
                                        boxShadow: p.pillShadow,
                                      ),
                                      child: Icon(
                                        Icons.arrow_downward_rounded,
                                        size: 19,
                                        color: p.userBubbleText,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
                  ],
                ),
              ),
            ),
          ),
    );
  }

  // Timeline extends edge-to-edge while the floating Composer hovers above it.
  Widget _timelineWithComposer({required Widget timeline, required List<Widget> banners}) {
    return LayoutBuilder(
      builder: (context, constraints) => Stack(
        children: [
          Positioned.fill(
            child: Column(
              children: [
                if (banners.isNotEmpty) SizedBox(height: widget.topContentPadding),
                ...banners,
                Expanded(child: timeline),
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: (constraints.maxHeight - widget.topContentPadding).clamp(
                  0.0,
                  constraints.maxHeight,
                ),
              ),
              child: Composer(
                onOpenSettings: widget.onOpenSettings,
                onDockedHeightChanged: _onComposerHeightChanged,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatRightSwipeDrawerRecognizer extends HorizontalDragGestureRecognizer {
  _ChatRightSwipeDrawerRecognizer({super.debugOwner});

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

class _EmptyChat extends StatelessWidget {
  const _EmptyChat({
    required this.assistantName,
    required this.configured,
    this.onOpenSettings,
    this.onPickPrompt,
  });

  final String assistantName;
  final bool configured;
  final VoidCallback? onOpenSettings;
  final ValueChanged<String>? onPickPrompt;

  static const _starters = [
    '帮我整理一下今天的待办重点',
    '看看 HomeLab 最近有没有异常',
    '记住一个新想法，晚点提醒我',
  ];

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '和 $assistantName 聊聊吧',
              textAlign: TextAlign.center,
              style: textTheme.headlineSmall?.copyWith(fontSize: 22),
            ),
            const SizedBox(height: 8),
            Text(
              '发消息、链接或输入 /',
              textAlign: TextAlign.center,
              style: textTheme.bodySmall?.copyWith(color: p.textMuted, height: 1.55),
            ),
            const SizedBox(height: 22),
            if (configured && onPickPrompt != null)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  for (final prompt in _starters)
                    ActionChip(
                      label: Text(prompt),
                      backgroundColor: p.elevated,
                      side: BorderSide(color: p.hairline),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                      labelStyle: textTheme.bodySmall?.copyWith(
                        color: p.textPrimary,
                        fontWeight: FontWeight.w500,
                      ),
                      onPressed: () => onPickPrompt!(prompt),
                    ),
                ],
              )
            else if (onOpenSettings != null)
              FilledButton.icon(
                onPressed: onOpenSettings,
                icon: const Icon(Icons.tune_rounded, size: 17),
                label: const Text('配置服务器'),
              ),
          ],
        ),
      ),
    );
  }
}
