import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../openui/parser.dart';
import '../../openui/renderer.dart';
import '../chat/markdown_view.dart';
import '../chat/message_bubble.dart';

class FeedPage extends ConsumerStatefulWidget {
  const FeedPage({
    super.key,
    required this.onOpenChat,
    this.onOpenSettings,
  });

  final VoidCallback onOpenChat;
  final VoidCallback? onOpenSettings;

  @override
  ConsumerState<FeedPage> createState() => _FeedPageState();
}

class _FeedPageState extends ConsumerState<FeedPage> {
  final _customController = TextEditingController();

  @override
  void dispose() {
    _customController.dispose();
    super.dispose();
  }

  void _followTopic() {
    final text = _customController.text.trim();
    if (text.isEmpty) return;
    _customController.clear();
    ref.read(draftProvider.notifier).set('请帮我关注这些动态：$text');
    widget.onOpenChat();
  }

  void _talkAbout(FeedItem item) {
    ref.read(pendingQuoteProvider.notifier).set(
          PendingQuote(
            title: item.title,
            content: item.contentMd.isEmpty ? item.summary : item.contentMd,
            feedItemId: item.id,
          ),
        );
    widget.onOpenChat();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(feedControllerProvider);
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.8)),
            ),
            child: Row(
              children: [
                Icon(Icons.auto_awesome_rounded, size: 17, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _customController,
                    onSubmitted: (_) => _followTopic(),
                    textInputAction: TextInputAction.send,
                    decoration: InputDecoration(
                      hintText: '想让助手多关注哪些动态…',
                      hintStyle: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      filled: false,
                      isDense: true,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                    style: textTheme.bodySmall,
                  ),
                ),
                IconButton(
                  tooltip: '和助手聊聊这个话题',
                  visualDensity: VisualDensity.compact,
                  onPressed: _followTopic,
                  icon: Icon(Icons.arrow_upward_rounded, size: 19, color: scheme.primary),
                ),
              ],
            ),
          ),
        ),
        if (state.error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
            child: Row(
              children: [
                Icon(Icons.error_outline_rounded, size: 15, color: scheme.error),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    state.error!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelSmall?.copyWith(color: scheme.error),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => ref.read(feedControllerProvider.notifier).refresh(),
            child: state.items.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(24, 70, 24, 24),
                    children: [
                      if (state.loading)
                        const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
                      else ...[
                        Icon(Icons.dynamic_feed_outlined, size: 42, color: scheme.onSurfaceVariant.withValues(alpha: 0.7)),
                        const SizedBox(height: 12),
                        Text(
                          '暂无动态',
                          textAlign: TextAlign.center,
                          style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Hermes 的定时简报、监控变化与主动发现会汇聚在这里。\n也可以在上方告诉助手你想关注的动态。',
                          textAlign: TextAlign.center,
                          style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.5),
                        ),
                      ],
                    ],
                  )
                : ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(14, 2, 14, 18),
                    itemCount: state.items.length,
                    itemBuilder: (context, index) {
                      final item = state.items[index];
                      return FeedCard(
                        key: ValueKey('feed-${item.id}'),
                        item: item,
                        onTalk: () => _talkAbout(item),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

class FeedCard extends ConsumerWidget {
  const FeedCard({super.key, required this.item, required this.onTalk});

  final FeedItem item;
  final VoidCallback onTalk;

  String _timeLabel() {
    final parsed = DateTime.tryParse(item.createdAt);
    if (parsed == null) return '';
    final local = parsed.toLocal();
    final now = DateTime.now();
    final diff = now.difference(local);
    if (diff.inSeconds < 60) return '刚刚';
    if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
    if (diff.inHours < 24) return '${diff.inHours} 小时前';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.month}-${local.day} ${two(local.hour)}:${two(local.minute)}';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final notifier = ref.read(feedControllerProvider.notifier);
    final api = ref.watch(apiProvider);
    final unread = !item.isRead;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: unread ? scheme.primary.withValues(alpha: 0.35) : scheme.outlineVariant.withValues(alpha: 0.65),
          width: unread ? 1.2 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                if (unread)
                  Container(
                    width: 7,
                    height: 7,
                    margin: const EdgeInsets.only(right: 7),
                    decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
                  ),
                _MetaPill(
                  label: switch (item.priority) {
                    'important' => '重要',
                    'low' => '低干扰',
                    _ => item.sourceTag,
                  },
                  tone: switch (item.priority) {
                    'important' => 'important',
                    'low' => 'low',
                    _ => 'neutral',
                  },
                ),
                if (item.priority == 'normal' && item.sourceTag.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(item.sourceTag, style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                ],
                if (item.isStarred) ...[
                  const SizedBox(width: 5),
                  Icon(Icons.star_rounded, size: 15, color: Colors.amber.shade600),
                ],
                const Spacer(),
                Text(_timeLabel(), style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
              ],
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Text(item.title, style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, height: 1.3)),
            ),
            if (item.summary.trim().isNotEmpty) ...[
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: Text(item.summary, style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.45)),
              ),
            ],
            if (item.contentMd.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: MarkdownView(
                  item.contentMd,
                  compact: true,
                  baseStyle: textTheme.bodySmall?.copyWith(color: scheme.onSurface, height: 1.45),
                ),
              ),
            ],
            if (item.media.isNotEmpty)
              AttachmentList(
                attachments: item.media.where((m) => m['id'] != null).map(AttachmentInfo.fromJson).toList(),
              ),
            if (item.openuiDsl != null && item.openuiDsl!.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              OpenUIRenderer(
                submitted: ref.watch(
                  chatControllerProvider.select((s) => s.cards.contains('feed-' + item.id.toString())),
                ),
                document: parseOpenUI(item.openuiDsl!),
                cardId: 'feed-${item.id}',
                feedItemId: item.id,
                onSubmit: (actionId, payload) async {
                  if (api == null || !api.turns) throw StateError('请升级服务端');
                  final chat = ref.read(chatControllerProvider.notifier);
                  chat.accept(
                    await api.postInteraction(
                      cardId: 'feed-${item.id}',
                      feedItemId: item.id,
                      actionId: actionId,
                      payload: payload,
                    ),
                  );
                },
              ),
            ],
            const SizedBox(height: 4),
            Row(
              children: [
                TextButton.icon(
                  onPressed: onTalk,
                  icon: const Icon(Icons.chat_bubble_outline_rounded, size: 16),
                  label: const Text('和助手聊聊'),
                ),
                const Spacer(),
                IconButton(
                  tooltip: item.isStarred ? '取消收藏' : '收藏',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => notifier.toggleStar(item),
                  icon: Icon(
                    item.isStarred ? Icons.star_rounded : Icons.star_border_rounded,
                    size: 20,
                    color: item.isStarred ? Colors.amber.shade700 : scheme.onSurfaceVariant,
                  ),
                ),
                if (unread)
                  IconButton(
                    tooltip: '标为已读',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => notifier.markRead(item),
                    icon: Icon(Icons.done_rounded, size: 20, color: scheme.onSurfaceVariant),
                  ),
                IconButton(
                  tooltip: '归档',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => notifier.archive(item),
                  icon: Icon(Icons.archive_outlined, size: 19, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({required this.label, required this.tone});

  final String label;
  final String tone;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (bg, fg) = switch (tone) {
      'important' => (const Color(0xFFF7E4D8), const Color(0xFF8A4420)),
      'low' => (scheme.surfaceContainerHighest, scheme.onSurfaceVariant),
      _ => (scheme.primaryContainer, scheme.onPrimaryContainer),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(99)),
      child: Text(label, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: fg, fontWeight: FontWeight.w700)),
    );
  }
}
