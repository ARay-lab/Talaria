import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/brand.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/ui_primitives.dart';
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
    final filter = ref.watch(feedFilterProvider);
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;

    final filtered = switch (filter) {
      FeedFilter.all => state.items,
      FeedFilter.unread => state.items.where((i) => !i.isRead).toList(),
      FeedFilter.starred => state.items.where((i) => i.isStarred).toList(),
    };

    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 0, 2, 0),
            decoration: BoxDecoration(
              color: p.elevated,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: p.hairline),
              boxShadow: p.cardShadow,
            ),
            child: Row(
              children: [
                const TalariaWingMark(size: 16),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _customController,
                    onSubmitted: (_) => _followTopic(),
                    textInputAction: TextInputAction.send,
                    decoration: InputDecoration(
                      hintText: '想让助手多关注哪些动态…',
                      hintStyle: textTheme.bodySmall?.copyWith(color: p.textSubtle),
                      filled: false,
                      isDense: true,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    style: textTheme.bodySmall?.copyWith(color: p.textPrimary),
                  ),
                ),
                SizedBox(
                  width: 48,
                  height: 48,
                  child: IconButton(
                    tooltip: '和助手聊聊这个话题',
                    padding: EdgeInsets.zero,
                    onPressed: _followTopic,
                    icon: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: p.accentSoft,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: Icon(Icons.arrow_upward_rounded, size: 17, color: p.accent),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (state.items.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _FilterPill(
                      label: '全部',
                      selected: filter == FeedFilter.all,
                      onTap: () => ref.read(feedFilterProvider.notifier).set(FeedFilter.all),
                    ),
                    const SizedBox(width: 8),
                    _FilterPill(
                      label: state.unreadCount > 0 ? '未读 · ${state.unreadCount}' : '未读',
                      selected: filter == FeedFilter.unread,
                      onTap: () => ref.read(feedFilterProvider.notifier).set(FeedFilter.unread),
                    ),
                    const SizedBox(width: 8),
                    _FilterPill(
                      label: '已收藏',
                      selected: filter == FeedFilter.starred,
                      onTap: () => ref.read(feedFilterProvider.notifier).set(FeedFilter.starred),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (state.error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: p.dangerSoft,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  Icon(Icons.error_outline_rounded, size: 15, color: p.danger),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      state.error!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.labelSmall?.copyWith(color: p.danger),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => ref.read(feedControllerProvider.notifier).refresh(),
            child: filtered.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(28, 72, 28, 24 + bottomInset),
                    children: [
                      if (state.loading)
                        const Center(child: TalariaWingMark(size: 36, animated: true))
                      else ...[
                        Center(
                          child: Container(
                            width: 56,
                            height: 56,
                            decoration: BoxDecoration(
                              color: p.surfaceSoft,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.dynamic_feed_outlined,
                              size: 26,
                              color: p.textSubtle,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          state.items.isEmpty ? '暂无动态' : '该筛选下暂无动态',
                          textAlign: TextAlign.center,
                          style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          state.items.isEmpty
                              ? 'Hermes 的定时简报、监控变化与主动发现会汇聚在这里。\n也可以在上方告诉助手你想关注的动态。'
                              : '切换上方筛选标签，查看其他动态条目。',
                          textAlign: TextAlign.center,
                          style: textTheme.bodySmall?.copyWith(color: p.textMuted, height: 1.55),
                        ),
                      ],
                    ],
                  )
                : ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(16, 2, 16, 24 + bottomInset),
                    itemCount: filtered.length,
                    itemBuilder: (context, index) {
                      final item = filtered[index];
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

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final radius = BorderRadius.circular(999);
    return Semantics(
      button: true,
      selected: selected,
      enabled: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                decoration: BoxDecoration(
                  color: selected ? p.textPrimary : p.surfaceSoft,
                  borderRadius: radius,
                ),
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: selected ? p.canvas : p.textMuted,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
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
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final notifier = ref.read(feedControllerProvider.notifier);
    final api = ref.watch(apiProvider);
    final unread = !item.isRead;
    final isImportant = item.priority == 'important';
    final sourceLabel = item.sourceTag.trim().isNotEmpty ? item.sourceTag.trim() : '动态';

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: p.elevated,
        borderRadius: BorderRadius.circular(24),
        boxShadow: p.cardShadow,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      if (unread) ...[
                        StatusDot(
                          color: isImportant ? p.warning : p.accent,
                          size: 7,
                          useBrandGradient: !isImportant,
                        ),
                        const SizedBox(width: 7),
                      ],
                      Flexible(
                        child: Text(
                          isImportant ? '重要 · $sourceLabel' : sourceLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.labelSmall?.copyWith(
                            color: isImportant ? p.warning : p.accent,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (item.isStarred) ...[
                        const SizedBox(width: 6),
                        Icon(Icons.star_rounded, size: 14, color: p.warning),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _timeLabel(),
                  style: textTheme.labelSmall?.copyWith(
                    color: p.textSubtle,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Text(
                item.title,
                style: textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  height: 1.32,
                ),
              ),
            ),
            if (item.summary.trim().isNotEmpty) ...[
              const SizedBox(height: 5),
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: Text(
                  item.summary,
                  style: textTheme.bodySmall?.copyWith(color: p.textMuted, height: 1.5),
                ),
              ),
            ],
            if (item.contentMd.trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: MarkdownView(
                  item.contentMd,
                  compact: true,
                  baseStyle: textTheme.bodySmall?.copyWith(color: p.textPrimary, height: 1.5),
                ),
              ),
            ],
            if (item.media.isNotEmpty)
              AttachmentList(
                attachments: item.media.where((m) => m['id'] != null).map(AttachmentInfo.fromJson).toList(),
              ),
            if (item.openuiDsl != null && item.openuiDsl!.trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              OpenUIRenderer(
                submitted: ref.watch(
                  chatControllerProvider.select((s) => s.cards.contains('feed-${item.id}')),
                ),
                document: parseOpenUI(item.openuiDsl!),
                cardId: 'feed-${item.id}',
                feedItemId: item.id,
                inBubble: true,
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
            const SizedBox(height: 10),
            Divider(color: p.hairline),
            const SizedBox(height: 4),
            Row(
              children: [
                Semantics(
                  button: true,
                  child: Material(
                    color: Colors.transparent,
                    borderRadius: BorderRadius.circular(999),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: onTalk,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            decoration: BoxDecoration(
                              color: p.accentSoft,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.chat_bubble_outline_rounded, size: 15, color: p.accent),
                                const SizedBox(width: 6),
                                Text(
                                  '和助手聊聊',
                                  style: textTheme.labelMedium?.copyWith(
                                    color: p.accent,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: item.isStarred ? '取消收藏' : '收藏',
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  onPressed: () => notifier.toggleStar(item),
                  icon: Icon(
                    item.isStarred ? Icons.star_rounded : Icons.star_border_rounded,
                    size: 20,
                    color: item.isStarred ? p.warning : p.textSubtle,
                  ),
                ),
                if (unread)
                  IconButton(
                    tooltip: '标为已读',
                    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                    onPressed: () => notifier.markRead(item),
                    icon: Icon(Icons.done_rounded, size: 20, color: p.textSubtle),
                  ),
                IconButton(
                  tooltip: '归档',
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  onPressed: () => notifier.archive(item),
                  icon: Icon(Icons.archive_outlined, size: 19, color: p.textSubtle),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
