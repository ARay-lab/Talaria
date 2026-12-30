import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/brand.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../openui/parser.dart';
import '../../openui/renderer.dart';
import '../chat/markdown_view.dart';
import '../chat/message_bubble.dart';
import 'feed_widgets.dart';

enum _FeedMenuAction { detail, dislike, copy }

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

  Future<void> _openDetail(FeedItem item, {int? expectedGeneration}) async {
    final openedGeneration = expectedGeneration ?? ref.read(feedControllerProvider).generation;
    if (openedGeneration != ref.read(feedControllerProvider).generation) return;
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FeedDetailPage(
          item: item,
          openedGeneration: openedGeneration,
          onTalk: (current) => _talkAbout(current, expectedFeedGeneration: openedGeneration),
        ),
      ),
    );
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
                          onOpenDetail: () => unawaited(_openDetail(item, expectedGeneration: gen)),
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
    required this.onOpenDetail,
    required this.onTalk,
  });

  final FeedItem item;
  final int generation;
  final VoidCallback onOpenDetail;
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

  Future<void> _copyBody(BuildContext context) async {
    final text = item.contentMd.trim().isNotEmpty
        ? item.contentMd.trim()
        : item.summary.trim();
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('已复制正文')),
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
    final hasBody = feedDisplayBody(item).isNotEmpty;
    final hasMedia = extractFeedMediaItems(item.media).isNotEmpty;
    final openui = item.openuiDsl?.trim() ?? '';

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FeedTopicBadge(
            key: ValueKey('feed-topic-badge-${item.id}'),
            topic: item.topic,
            unread: !item.isRead,
            important: isImportant,
            itemId: item.id,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onOpenDetail,
                        child: Text(
                          item.title,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.titleMedium?.copyWith(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            height: 1.35,
                            color: p.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        formatFeedRelativeTime(item.createdAt),
                        style: textTheme.labelSmall?.copyWith(
                          color: p.textSubtle,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    SizedBox(
                      width: 36,
                      height: 34,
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
                            case _FeedMenuAction.detail:
                              onOpenDetail();
                            case _FeedMenuAction.dislike:
                              unawaited(_handleDislike(context, notifier));
                            case _FeedMenuAction.copy:
                              unawaited(_copyBody(context));
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: _FeedMenuAction.detail,
                            height: 40,
                            child: Text('查看全文详情'),
                          ),
                          PopupMenuItem(
                            value: _FeedMenuAction.dislike,
                            height: 40,
                            child: Text('不感兴趣（减少同类推荐）'),
                          ),
                          PopupMenuItem(
                            value: _FeedMenuAction.copy,
                            height: 40,
                            child: Text('复制正文'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (hasBody) ...[
                  const SizedBox(height: 6),
                  FeedBodySection(item: item, onOpenDetail: onOpenDetail),
                ],
                if (hasMedia) ...[
                  const SizedBox(height: 10),
                  FeedMediaGallery(
                    key: ValueKey('feed-media-gallery-${item.id}'),
                    media: item.media,
                    itemId: item.id,
                  ),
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
                const SizedBox(height: 2),
                FeedActionBar(
                  liked: item.isLiked,
                  onLike: () => unawaited(_handleLike(notifier)),
                  onTalk: onTalk,
                  topic: item.topic,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class FeedDetailPage extends ConsumerStatefulWidget {
  const FeedDetailPage({
    super.key,
    required this.item,
    required this.onTalk,
    this.openedGeneration,
  });

  final FeedItem item;
  final ValueChanged<FeedItem> onTalk;
  final int? openedGeneration;

  @override
  ConsumerState<FeedDetailPage> createState() => _FeedDetailPageState();
}

class _FeedDetailPageState extends ConsumerState<FeedDetailPage> {
  late final int _openedGeneration;
  bool _closingStale = false;

  void _closeStaleRoute() {
    if (_closingStale || !mounted) return;
    _closingStale = true;
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
  }

  @override
  void initState() {
    super.initState();
    _openedGeneration = widget.openedGeneration ?? ref.read(feedControllerProvider).generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(feedControllerProvider).generation != _openedGeneration) {
        _closeStaleRoute();
        return;
      }
      final current = ref
              .read(feedControllerProvider)
              .items
              .where((entry) => entry.id == widget.item.id)
              .firstOrNull ??
          widget.item;
      if (!current.isRead) {
        unawaited(
          ref
              .read(feedControllerProvider.notifier)
              .markRead(current, expectedGeneration: _openedGeneration),
        );
      }
    });
  }

  Future<void> _handleLike(FeedItem current) async {
    final notifier = ref.read(feedControllerProvider.notifier);
    if (!current.isRead) {
      await notifier.markRead(current, expectedGeneration: _openedGeneration);
    }
    await notifier.toggleLike(current, expectedGeneration: _openedGeneration);
  }

  Future<void> _handleDislike(FeedItem current) async {
    final ok = await ref
        .read(feedControllerProvider.notifier)
        .dislike(current, expectedGeneration: _openedGeneration);
    if (!ok || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('已标记不感兴趣')),
      );
  }

  Future<void> _copyBody(FeedItem current) async {
    final text = current.contentMd.trim().isNotEmpty
        ? current.contentMd.trim()
        : current.summary.trim();
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('已复制正文')),
      );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(feedControllerProvider.select((s) => s.generation), (_, nextGen) {
      if (nextGen != _openedGeneration && mounted) {
        _closeStaleRoute();
      }
    });
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final state = ref.watch(feedControllerProvider);
    final staleSession = state.generation != _openedGeneration;
    if (staleSession) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _closeStaleRoute());
      return Scaffold(
        backgroundColor: p.canvas,
        appBar: AppBar(
          backgroundColor: p.canvas,
          surfaceTintColor: Colors.transparent,
          title: Text(
            '动态详情',
            style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        body: Center(
          child: Text(
            '连接已切换，正在关闭…',
            style: textTheme.bodySmall?.copyWith(color: p.textSubtle),
          ),
        ),
      );
    }
    final current = state.items.where((e) => e.id == widget.item.id).firstOrNull ?? widget.item;
    final notifier = ref.read(feedControllerProvider.notifier);
    final cleanTopic = current.topic?.trim() ?? '';
    final hasBody = current.contentMd.trim().isNotEmpty;
    final showSummaryCallout =
        current.summary.trim().isNotEmpty && current.summary.trim() != current.contentMd.trim();
    final hasMedia = extractFeedMediaItems(current.media).isNotEmpty;
    final fileAttachments = extractFeedFileAttachments(current.media);
    final openui = current.openuiDsl?.trim() ?? '';

    return Scaffold(
      backgroundColor: p.canvas,
      appBar: AppBar(
        backgroundColor: p.canvas,
        surfaceTintColor: Colors.transparent,
        title: Text(
          '动态详情',
          style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
      ),
      body: Column(
        children: [
          if (state.error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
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
                    IconButton(
                      tooltip: '关闭提示',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                      onPressed: notifier.clearError,
                      icon: Icon(Icons.close_rounded, size: 16, color: p.danger),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FeedTopicBadge(
                      key: ValueKey('feed-topic-badge-${current.id}'),
                      topic: current.topic,
                      important: current.priority == 'important',
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: cleanTopic.isEmpty
                                  ? const SizedBox.shrink()
                                  : Text(
                                      '#$cleanTopic',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: textTheme.labelMedium?.copyWith(
                                        color: p.accent,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              formatFeedRelativeTime(current.createdAt),
                              style: textTheme.labelSmall?.copyWith(
                                color: p.textSubtle,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SelectableText(
                  current.title,
                  style: textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    height: 1.3,
                  ),
                ),
                if (showSummaryCallout) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: p.surfaceSoft,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: SelectableText(
                      current.summary.trim(),
                      style: textTheme.bodyMedium?.copyWith(
                        color: p.textMuted,
                        height: 1.55,
                      ),
                    ),
                  ),
                ],
                if (hasBody) ...[
                  const SizedBox(height: 16),
                  MarkdownView(
                    current.contentMd,
                    baseStyle: textTheme.bodyMedium?.copyWith(
                      color: p.textPrimary,
                      height: 1.65,
                    ),
                  ),
                ] else if (!showSummaryCallout && current.summary.trim().isNotEmpty) ...[
                  const SizedBox(height: 16),
                  SelectableText(
                    current.summary.trim(),
                    style: textTheme.bodyMedium?.copyWith(
                      color: p.textPrimary,
                      height: 1.65,
                    ),
                  ),
                ],
                if (hasMedia) ...[
                  const SizedBox(height: 16),
                  FeedMediaGallery(
                    key: ValueKey('feed-media-gallery-${current.id}'),
                    media: current.media,
                    itemId: current.id,
                  ),
                ],
                if (fileAttachments.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  AttachmentList(attachments: fileAttachments),
                ],
                if (openui.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Container(
                    decoration: BoxDecoration(
                      color: p.surfaceSoft,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: p.hairline),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: OpenUIRenderer(
                      key: ValueKey('openui-detail-$_openedGeneration-${current.id}'),
                      submitted: ref.watch(
                        chatControllerProvider.select((s) => s.cards.contains('feed-${current.id}')),
                      ),
                      document: parseOpenUI(current.openuiDsl!),
                      cardId: 'feed-${current.id}',
                      feedItemId: current.id,
                      inBubble: true,
                      onSubmit: (actionId, payload) => notifier.submitOpenUIAction(
                        item: current,
                        expectedGeneration: _openedGeneration,
                        actionId: actionId,
                        payload: payload,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Container(
            color: p.canvas,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
                child: FeedActionBar(
                  liked: current.isLiked,
                  onLike: () => unawaited(_handleLike(current)),
                  onTalk: () {
                    Navigator.of(context).pop();
                    widget.onTalk(current);
                  },
                  trailing: SizedBox(
                    width: 40,
                    height: 44,
                    child: PopupMenuButton<_FeedMenuAction>(
                      tooltip: '更多',
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: 20,
                        color: p.textSubtle,
                      ),
                      iconSize: 20,
                      position: PopupMenuPosition.under,
                      onSelected: (action) {
                        switch (action) {
                          case _FeedMenuAction.dislike:
                            unawaited(_handleDislike(current));
                          case _FeedMenuAction.copy:
                            unawaited(_copyBody(current));
                          case _FeedMenuAction.detail:
                            break;
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: _FeedMenuAction.dislike,
                          height: 40,
                          child: Text('不感兴趣（减少同类推荐）'),
                        ),
                        PopupMenuItem(
                          value: _FeedMenuAction.copy,
                          height: 40,
                          child: Text('复制正文'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
