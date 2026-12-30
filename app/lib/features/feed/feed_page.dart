import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/brand.dart';
import '../../core/links.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../openui/parser.dart';
import '../../openui/renderer.dart';
import '../chat/message_bubble.dart';
import 'feed_widgets.dart';

enum _FeedMenuAction { openSource, dislike, copy }

class FeedPage extends ConsumerStatefulWidget {
  const FeedPage({
    super.key,
    required this.onOpenChat,
    this.active = true,
    this.topContentPadding = 0.0,
    this.onOpenSettings,
  });

  final VoidCallback onOpenChat;
  final bool active;
  final double topContentPadding;
  final VoidCallback? onOpenSettings;

  @override
  ConsumerState<FeedPage> createState() => _FeedPageState();
}

class _FeedPageState extends ConsumerState<FeedPage> {
  final Set<int> _pendingBatchReadIds = {};
  int? _pendingGeneration;
  Timer? _batchReadDebounce;

  @override
  void dispose() {
    _batchReadDebounce?.cancel();
    super.dispose();
  }

  void _markAfterInteraction(FeedItem item, {int? expectedGeneration}) {
    if (item.isRead) return;
    unawaited(
      ref.read(feedControllerProvider.notifier).markRead(
            item,
            expectedGeneration: expectedGeneration,
          ),
    );
  }

  void _queueBatchRead(int itemId) {
    if (!mounted) return;
    final state = ref.read(feedControllerProvider);
    final item = state.items.where((entry) => entry.id == itemId).firstOrNull;
    if (item == null || item.isRead) return;
    if (_pendingGeneration != state.generation) {
      _pendingBatchReadIds.clear();
      _pendingGeneration = state.generation;
    }
    _pendingBatchReadIds.add(itemId);
    _batchReadDebounce?.cancel();
    _batchReadDebounce = Timer(const Duration(milliseconds: 250), () {
      final ids = _pendingBatchReadIds.toList(growable: false);
      _pendingBatchReadIds.clear();
      if (ids.isEmpty || !mounted) return;
      unawaited(ref.read(feedControllerProvider.notifier).markReadBatch(
            ids,
            expectedGeneration: _pendingGeneration,
          ));
    });
  }

  void _talkAbout(FeedItem item, {int? expectedFeedGeneration}) {
    if (expectedFeedGeneration != null &&
        expectedFeedGeneration != ref.read(feedControllerProvider).generation) {
      return;
    }
    _markAfterInteraction(item, expectedGeneration: expectedFeedGeneration);
    ref.read(pendingQuoteProvider.notifier).set(
          PendingQuote(
            title: item.title,
            content: item.contentMd.isEmpty ? item.summary : item.contentMd,
            feedItemId: item.id,
            chatGeneration: ref.read(chatControllerProvider).generation,
          ),
        );
    widget.onOpenChat();
  }

  Future<void> _openSourceUrl(
    FeedItem item,
    String url, {
    int? expectedGeneration,
  }) async {
    _markAfterInteraction(item, expectedGeneration: expectedGeneration);
    if (!mounted) return;
    await openWebLink(context, url);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(feedControllerProvider);
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final items = state.items;
    final trackDwell = widget.active && ModalRoute.isCurrentOf(context) == true;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final topPad = widget.topContentPadding;

    return Stack(
      children: [
        Positioned.fill(
          child: RefreshIndicator(
            edgeOffset: topPad,
            onRefresh: () => ref.read(feedControllerProvider.notifier).refresh(),
            child: items.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(28, topPad + 72, 28, 24 + bottomInset),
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
                          '暂无动态',
                          textAlign: TextAlign.center,
                          style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '新动态会出现在这里',
                          textAlign: TextAlign.center,
                          style: textTheme.bodySmall?.copyWith(color: p.textMuted, height: 1.5),
                        ),
                      ],
                    ],
                  )
                : ListView.separated(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.only(
                      top: topPad + (state.error != null ? 54 : 4),
                      bottom: 24 + bottomInset,
                    ),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => Divider(
                      height: 1,
                      thickness: 1,
                      color: p.hairline,
                    ),
                    itemBuilder: (context, index) {
                      final item = items[index];
                      final gen = state.generation;
                      return FeedDwellTracker(
                        key: ValueKey('feed-dwell-$gen-${item.id}'),
                        itemId: item.id,
                        tracking: trackDwell && !item.isRead,
                        onDwell: _queueBatchRead,
                        child: FeedCard(
                          key: ValueKey('feed-$gen-${item.id}'),
                          item: item,
                          generation: gen,
                          onOpenUrl: (url) => unawaited(
                            _openSourceUrl(item, url, expectedGeneration: gen),
                          ),
                          onTalk: () => _talkAbout(item, expectedFeedGeneration: gen),
                        ),
                      );
                    },
                  ),
          ),
        ),
        if (state.error != null)
          Positioned(
            top: topPad + 4,
            left: 16,
            right: 16,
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
      ],
    );
  }
}

class FeedCard extends ConsumerWidget {
  const FeedCard({
    super.key,
    required this.item,
    required this.generation,
    required this.onOpenUrl,
    required this.onTalk,
  });

  final FeedItem item;
  final int generation;
  final ValueChanged<String> onOpenUrl;
  final VoidCallback onTalk;

  Future<void> _handleDislike(BuildContext context, FeedController notifier) async {
    final ok = await notifier.dislike(item, expectedGeneration: generation);
    if (!ok || !context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('已标记不感兴趣')),
      );
  }

  Future<void> _copyContent(BuildContext context) async {
    final body = item.contentMd.trim().isNotEmpty
        ? item.contentMd.trim()
        : item.summary.trim();
    final text = body.isNotEmpty ? body : item.title.trim();
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('已复制内容')),
      );
  }

  Future<void> _handleLike(FeedController notifier) async {
    if (!item.isRead) {
      await notifier.markRead(item, expectedGeneration: generation);
    }
    await notifier.toggleLike(item, expectedGeneration: generation);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final notifier = ref.read(feedControllerProvider.notifier);
    final isImportant = item.priority == 'important';
    final hasBody = item.summary.trim().isNotEmpty || item.contentMd.trim().isNotEmpty;
    final hasMedia = extractFeedMediaItems(item.media).isNotEmpty;
    final fileAttachments = extractFeedFileAttachments(item.media);
    final openui = item.openuiDsl?.trim() ?? '';
    final sources = resolveFeedSources(item);
    final sourceLabel = sources.isEmpty
        ? null
        : (sources.length == 1
            ? (sources.first.domain.isNotEmpty ? sources.first.domain : '原文')
            : '${sources.length} 个来源');

    void handleCardTap() {
      if (sources.length == 1) {
        onOpenUrl(sources.first.url);
      } else if (sources.length >= 2) {
        if (!item.isRead) {
          unawaited(notifier.markRead(item, expectedGeneration: generation));
        }
        unawaited(
          showFeedSourcesSheet(
            context,
            sources: sources,
            onSelectUrl: onOpenUrl,
          ),
        );
      } else if (!item.isRead) {
        unawaited(notifier.markRead(item, expectedGeneration: generation));
      }
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 14, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Top meta row: low-saturation topic capsule + unread dot + time + overflow menu
          Row(
            children: [
              FeedTopicBadge(
                key: ValueKey('feed-topic-badge-${item.id}'),
                topic: item.topic,
                unread: !item.isRead,
                important: isImportant,
                itemId: item.id,
              ),
              const Spacer(),
              Text(
                formatFeedRelativeTime(item.createdAt),
                style: textTheme.labelSmall?.copyWith(
                  color: p.textSubtle,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 2),
              SizedBox(
                width: 34,
                height: 32,
                child: PopupMenuButton<_FeedMenuAction>(
                  key: ValueKey('feed-menu-${item.id}'),
                  tooltip: '更多',
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    size: 18,
                    color: p.textSubtle,
                  ),
                  iconSize: 18,
                  position: PopupMenuPosition.under,
                  onSelected: (action) {
                    switch (action) {
                      case _FeedMenuAction.openSource:
                        handleCardTap();
                      case _FeedMenuAction.dislike:
                        unawaited(_handleDislike(context, notifier));
                      case _FeedMenuAction.copy:
                        unawaited(_copyContent(context));
                    }
                  },
                  itemBuilder: (_) => [
                    if (sources.isNotEmpty)
                      PopupMenuItem(
                        value: _FeedMenuAction.openSource,
                        height: 40,
                        child: Text(
                          sources.length == 1 ? '打开原文' : '查看来源 (${sources.length})',
                        ),
                      ),
                    const PopupMenuItem(
                      value: _FeedMenuAction.dislike,
                      height: 40,
                      child: Text('不感兴趣（减少同类推荐）'),
                    ),
                    const PopupMenuItem(
                      value: _FeedMenuAction.copy,
                      height: 40,
                      child: Text('复制内容'),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Title (full width, routes by source count: 0=mark read, 1=open URL, >=2=source sheet)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: handleCardTap,
            child: Text(
              item.title,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: textTheme.titleMedium?.copyWith(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                height: 1.36,
                color: p.textPrimary,
              ),
            ),
          ),
          if (hasBody) ...[
            const SizedBox(height: 6),
            FeedBodySection(
              item: item,
              onTapBody: handleCardTap,
              onExpand: () {
                if (!item.isRead) {
                  unawaited(notifier.markRead(item, expectedGeneration: generation));
                }
              },
              onLinkTap: onOpenUrl,
            ),
          ],
          if (hasMedia) ...[
            const SizedBox(height: 10),
            FeedMediaGallery(
              key: ValueKey('feed-media-gallery-${item.id}'),
              media: item.media,
              itemId: item.id,
            ),
          ],
          if (fileAttachments.isNotEmpty) ...[
            const SizedBox(height: 6),
            AttachmentList(attachments: fileAttachments),
          ],
          if (openui.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: p.surfaceSoft,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: p.hairline),
              ),
              clipBehavior: Clip.antiAlias,
              child: OpenUIRenderer(
                key: ValueKey('openui-list-$generation-${item.id}'),
                submitted: ref.watch(
                  chatControllerProvider.select((s) => s.cards.contains('feed-${item.id}')),
                ),
                document: parseOpenUI(item.openuiDsl!),
                cardId: 'feed-${item.id}',
                feedItemId: item.id,
                inBubble: true,
                onSubmit: (actionId, payload) => notifier.submitOpenUIAction(
                  item: item,
                  expectedGeneration: generation,
                  actionId: actionId,
                  payload: payload,
                ),
              ),
            ),
          ],
          const SizedBox(height: 4),
          FeedActionBar(
            itemId: item.id,
            liked: item.isLiked,
            onLike: () => unawaited(_handleLike(notifier)),
            onTalk: onTalk,
            sourceLabel: sourceLabel,
            onOpenSource: sources.isNotEmpty ? handleCardTap : null,
          ),
        ],
      ),
    );
  }
}
