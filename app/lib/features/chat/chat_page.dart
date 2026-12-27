import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import 'composer.dart';
import 'message_bubble.dart';

class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key, this.onOpenSettings});

  final VoidCallback? onOpenSettings;

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  final ScrollController _scrollController = ScrollController();
  bool _showScrollToBottom = false;
  bool _autoFollow = true;
  int _programmaticScrollDepth = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _updateScrollVisibility() {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final distance = pos.maxScrollExtent - pos.pixels;
    final farFromBottom = _programmaticScrollDepth == 0 && distance > 180;
    if (farFromBottom != _showScrollToBottom) {
      setState(() => _showScrollToBottom = farFromBottom);
    }
  }

  void _scheduleMetricsSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateScrollVisibility());
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final distance = pos.maxScrollExtent - pos.pixels;
    if (_programmaticScrollDepth == 0) {
      if (distance > 80) {
        _autoFollow = false;
      } else if (distance <= 40) {
        _autoFollow = true;
      }
    }
    _updateScrollVisibility();
  }

  void _scrollToBottom({bool animate = true, bool resumeFollow = false}) {
    if (resumeFollow) {
      _autoFollow = true;
      if (_showScrollToBottom) {
        setState(() => _showScrollToBottom = false);
      }
    }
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
    }
  }

  void _scheduleScroll({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_autoFollow || !_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      if ((_scrollController.offset - target).abs() < 24) return;
      _scrollToBottom(animate: animate);
    });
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

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(chatControllerProvider);
    final config = ref.watch(configProvider);
    final profile = ref.watch(profileProvider).value;
    final p = context.talaria;

    ref.listen<ChatState>(chatControllerProvider, (previous, next) {
      final addedMessage = (previous?.messages.length ?? 0) < next.messages.length;
      final userSent = addedMessage && next.messages.isNotEmpty && next.messages.last.isUser;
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

    final assistantName = config.assistantNameOverride.trim().isNotEmpty
        ? config.assistantNameOverride.trim()
        : (profile?.assistantName ?? 'Hermes');

    return Column(
      children: [
        if (!config.isConfigured)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(16, 4, 16, 6),
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
            decoration: BoxDecoration(
              color: p.accentSoft,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Row(
              children: [
                Icon(Icons.sensors_off_rounded, size: 18, color: p.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '尚未连接服务器，请在设置中填写地址与 Token。',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: p.textPrimary,
                          fontWeight: FontWeight.w500,
                        ),
                  ),
                ),
                TextButton(
                  onPressed: widget.onOpenSettings,
                  style: TextButton.styleFrom(
                    foregroundColor: p.accent,
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('去设置'),
                ),
              ],
            ),
          ),
        if (state.error != null)
          Container(
            margin: const EdgeInsets.fromLTRB(16, 2, 16, 6),
            padding: const EdgeInsets.fromLTRB(14, 9, 6, 9),
            decoration: BoxDecoration(
              color: p.dangerSoft,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Row(
              children: [
                Icon(Icons.error_outline_rounded, size: 17, color: p.danger),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    state.error!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.danger),
                  ),
                ),
                if (state.activity == '等待恢复')
                  TextButton(
                    onPressed: () => ref.read(chatControllerProvider.notifier).retryConnection(),
                    style: TextButton.styleFrom(foregroundColor: p.danger),
                    child: const Text('重连'),
                  ),
                IconButton(
                  tooltip: '关闭提示',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => ref.read(chatControllerProvider.notifier).clearError(),
                  icon: Icon(Icons.close_rounded, size: 17, color: p.danger),
                ),
              ],
            ),
          ),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: state.loading && state.messages.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const TalariaWingMark(size: 36, animated: true),
                            const SizedBox(height: 12),
                            Text(
                              '同步时间线…',
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.textSubtle),
                            ),
                          ],
                        ),
                      )
                    : state.isEmpty
                        ? _EmptyChat(
                            assistantName: assistantName,
                            configured: config.isConfigured,
                            onOpenSettings: widget.onOpenSettings,
                            onPickPrompt: (prompt) {
                              ref.read(draftProvider.notifier).set(prompt);
                            },
                          )
                        : Builder(
                            builder: (context) {
                              final activeTurn = state.turns.firstOrNull;
                              final anchor = activeTurn == null
                                  ? -1
                                  : state.messages.indexWhere((m) => m.id == activeTurn);
                              final streamIndex =
                                  anchor >= 0 ? anchor + 1 : state.messages.length;
                              return NotificationListener<ScrollMetricsNotification>(
                                onNotification: (_) {
                                  _updateScrollVisibility();
                                  return false;
                                },
                                child: ListView.builder(
                                  controller: _scrollController,
                                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 18),
                                  itemCount: state.messages.length + (state.streaming ? 1 : 0),
                                  itemBuilder: (context, index) {
                                    if (state.streaming && index == streamIndex) {
                                      return StreamingBubble(
                                        text: state.streamingText,
                                        commentary: state.streamingCommentary,
                                        tools: state.streamingTools,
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
                                    return Column(
                                      key: ValueKey('msg-${message.id}-$msgIndex'),
                                      crossAxisAlignment: CrossAxisAlignment.stretch,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (label.isNotEmpty)
                                          Padding(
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
                                        MessageBubble(
                                          message: message,
                                          grouped: grouped,
                                        ),
                                      ],
                                    );
                                  },
                                ),
                              );
                            },
                          ),
              ),
              // Muse-inspired floating scroll-to-bottom pill
              Positioned(
                left: 0,
                right: 0,
                bottom: 8,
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
        Composer(onOpenSettings: widget.onOpenSettings),
      ],
    );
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
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const TalariaAppBadge(size: 64),
            const SizedBox(height: 20),
            Text(
              '和 $assistantName 聊聊吧',
              textAlign: TextAlign.center,
              style: textTheme.headlineSmall?.copyWith(fontSize: 22),
            ),
            const SizedBox(height: 8),
            Text(
              '直接提问、发送链接或文件，输入 / 查看全部指令。\n长期记忆与上下文都由 Hermes 保留在这条连续时间线里。',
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
                label: const Text('连接与个性化设置'),
              ),
          ],
        ),
      ),
    );
  }
}
