import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/config.dart';
import '../../core/providers.dart';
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

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scheduleScroll({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      if ((_scrollController.offset - target).abs() < 24) return;
      if (animate) {
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      } else {
        _scrollController.jumpTo(target);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(chatControllerProvider);
    final config = ref.watch(configProvider);
    final profile = ref.watch(profileProvider).value;
    final scheme = Theme.of(context).colorScheme;

    ref.listen<ChatState>(chatControllerProvider, (previous, next) {
      if (previous?.messages.length != next.messages.length ||
          previous?.streaming != next.streaming) {
        _scheduleScroll(animate: true);
      } else if (previous?.streamingText != next.streamingText) {
        _scheduleScroll(animate: false);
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
            margin: const EdgeInsets.fromLTRB(12, 4, 12, 2),
            padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: [
                Icon(Icons.settings_ethernet_rounded, size: 18, color: scheme.onPrimaryContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '尚未连接服务器，请在设置中填写地址与 Token。',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onPrimaryContainer),
                  ),
                ),
                TextButton(
                  onPressed: widget.onOpenSettings,
                  child: const Text('去设置'),
                ),
              ],
            ),
          ),
        if (state.error != null)
          Container(
            margin: const EdgeInsets.fromLTRB(12, 4, 12, 2),
            padding: const EdgeInsets.fromLTRB(12, 7, 4, 7),
            decoration: BoxDecoration(
              color: scheme.errorContainer.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                Icon(Icons.error_outline_rounded, size: 17, color: scheme.onErrorContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    state.error!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onErrorContainer),
                  ),
                ),
                if (state.activity == '等待恢复')
                  TextButton(
                    onPressed: () => ref.read(chatControllerProvider.notifier).retryConnection(),
                    child: const Text('重连'),
                  ),
                IconButton(
                  tooltip: '关闭提示',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => ref.read(chatControllerProvider.notifier).clearError(),
                  icon: Icon(Icons.close_rounded, size: 17, color: scheme.onErrorContainer),
                ),
              ],
            ),
          ),
        Expanded(
          child: state.loading && state.messages.isEmpty
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
              : state.isEmpty
                  ? _EmptyChat(assistantName: assistantName, onOpenSettings: widget.onOpenSettings)
                  : Builder(
                      builder: (context) {
                        final activeTurn = state.turns.firstOrNull;
                        final anchor = activeTurn == null
                            ? -1
                            : state.messages.indexWhere((m) => m.id == activeTurn);
                        final streamIndex =
                            anchor >= 0 ? anchor + 1 : state.messages.length;
                        return ListView.builder(
                          controller: _scrollController,
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                          itemCount:
                              state.messages.length + (state.streaming ? 1 : 0),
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
                            return MessageBubble(
                              key: ValueKey('msg-${message.id}-$msgIndex'),
                              message: message,
                            );
                          },
                        );
                      },
                    ),
        ),
        Composer(onOpenSettings: widget.onOpenSettings),
      ],
    );
  }
}

class _EmptyChat extends StatelessWidget {
  const _EmptyChat({required this.assistantName, this.onOpenSettings});

  final String assistantName;
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 68,
              height: 68,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.auto_awesome_rounded, size: 31, color: scheme.onPrimaryContainer),
            ),
            const SizedBox(height: 18),
            Text(
              '和 $assistantName 聊聊吧',
              textAlign: TextAlign.center,
              style: textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              '直接提问、发送链接或文件，输入 / 查看全部指令。\n长期记忆与上下文都由 Hermes 保留在这条连续时间线里。',
              textAlign: TextAlign.center,
              style: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant, height: 1.5),
            ),
            if (onOpenSettings != null) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: onOpenSettings,
                icon: const Icon(Icons.tune_rounded, size: 17),
                label: const Text('连接与个性化设置'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
