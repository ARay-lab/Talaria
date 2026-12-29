import 'dart:async';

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

String _formatFeedTime(String createdAt) {
  final parsed = DateTime.tryParse(createdAt);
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

String _feedPreviewSummary(FeedItem item) {
  final summary = item.summary.trim();
  if (summary.isNotEmpty) return summary;
  final raw = item.contentMd.trim();
  if (raw.isEmpty) return '';
  final cleaned = raw
      .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
      .replaceAllMapped(RegExp(r'!\[([^\]]*)\]\([^)]*\)'), (m) => m.group(1) ?? '')
      .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]*\)'), (m) => m.group(1) ?? '')
      .replaceAll(RegExp(r'^\s{0,3}#{1,6}\s+', multiLine: true), '')
      .replaceAll(RegExp(r'^\s{0,3}>\s?', multiLine: true), '')
      .replaceAll(RegExp(r'^\s*[-*+]\s+', multiLine: true), '· ')
      .replaceAll(RegExp(r'[*_`~]+'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return cleaned;
}

class FeedPage extends ConsumerStatefulWidget {
  const FeedPage({
    super.key,
    required this.onOpenChat,
    this.topContentPadding = 0.0,
    this.onOpenSettings,
  });

  final VoidCallback onOpenChat;
  final double topContentPadding;
  final VoidCallback? onOpenSettings;

  @override
  ConsumerState<FeedPage> createState() => _FeedPageState();
}

class _FeedPageState extends ConsumerState<FeedPage> {
  void _talkAbout(FeedItem item, {int? expectedFeedGeneration}) {
    if (expectedFeedGeneration != null &&
        expectedFeedGeneration != ref.read(feedControllerProvider).generation) {
      return;
    }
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
                : ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(
                      16,
                      topPad + (state.error != null ? 54 : 6),
                      16,
                      24 + bottomInset,
                    ),
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      final gen = state.generation;
                      return FeedCard(
                        key: ValueKey('feed-$gen-${item.id}'),
                        item: item,
                        generation: gen,
                        onOpenDetail: () => unawaited(_openDetail(item, expectedGeneration: gen)),
                        onTalk: () => _talkAbout(item, expectedFeedGeneration: gen),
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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final notifier = ref.read(feedControllerProvider.notifier);
    final unread = !item.isRead;
    final isImportant = item.priority == 'important';
    final sourceLabel = item.sourceTag.trim().isNotEmpty ? item.sourceTag.trim() : '动态';
    final preview = _feedPreviewSummary(item);
    final hasDetailContent = item.contentMd.trim().isNotEmpty || item.media.isNotEmpty;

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
            Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: onOpenDetail,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(0, 0, 4, 4),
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
                                if (item.isLiked) ...[
                                  const SizedBox(width: 6),
                                  Icon(Icons.favorite_rounded, size: 13, color: p.danger),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _formatFeedTime(item.createdAt),
                            style: textTheme.labelSmall?.copyWith(
                              color: p.textSubtle,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        item.title,
                        style: textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          height: 1.32,
                        ),
                      ),
                      if (preview.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          preview,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(
                            color: p.textMuted,
                            height: 1.55,
                          ),
                        ),
                      ],
                      if (hasDetailContent) ...[
                        const SizedBox(height: 8),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '阅读全文',
                              style: textTheme.labelSmall?.copyWith(
                                color: p.accent,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(Icons.chevron_right_rounded, size: 15, color: p.accent),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            if (item.openuiDsl != null && item.openuiDsl!.trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              OpenUIRenderer(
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
            ],
            const SizedBox(height: 10),
            Divider(color: p.hairline),
            const SizedBox(height: 4),
            Row(
              children: [
                _TalkToAssistantPill(onTap: onTalk),
                const Spacer(),
                IconButton(
                  tooltip: item.isLiked ? '取消喜欢' : '喜欢',
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  onPressed: () => unawaited(
                    notifier.toggleLike(item, expectedGeneration: generation),
                  ),
                  icon: Icon(
                    item.isLiked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                    size: 20,
                    color: item.isLiked ? p.danger : p.textSubtle,
                  ),
                ),
                IconButton(
                  tooltip: '不感兴趣（删除）',
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  onPressed: () => unawaited(_handleDislike(context, notifier)),
                  icon: Icon(
                    Icons.thumb_down_off_alt_outlined,
                    size: 20,
                    color: p.textSubtle,
                  ),
                ),
              ],
            ),
          ],
        ),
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
      if (!widget.item.isRead) {
        unawaited(
          ref
              .read(feedControllerProvider.notifier)
              .markRead(widget.item, expectedGeneration: _openedGeneration),
        );
      }
    });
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
    final isImportant = current.priority == 'important';
    final sourceLabel = current.sourceTag.trim().isNotEmpty ? current.sourceTag.trim() : '动态';
    final hasBody = current.contentMd.trim().isNotEmpty;
    final showSummaryCallout =
        current.summary.trim().isNotEmpty && current.summary.trim() != current.contentMd.trim();
    final attachments =
        current.media.where((m) => m['id'] != null).map(AttachmentInfo.fromJson).toList();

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
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        isImportant ? '重要 · $sourceLabel' : sourceLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelMedium?.copyWith(
                          color: isImportant ? p.warning : p.accent,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _formatFeedTime(current.createdAt),
                      style: textTheme.labelSmall?.copyWith(
                        color: p.textSubtle,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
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
                if (attachments.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  AttachmentList(attachments: attachments),
                ],
                if (current.openuiDsl != null && current.openuiDsl!.trim().isNotEmpty) ...[
                  const SizedBox(height: 16),
                  OpenUIRenderer(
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
                ],
              ],
            ),
          ),
          Container(
            decoration: BoxDecoration(
              color: p.elevated,
              border: Border(top: BorderSide(color: p.hairline)),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
                child: Row(
                  children: [
                    _TalkToAssistantPill(
                      onTap: () {
                        Navigator.of(context).pop();
                        widget.onTalk(current);
                      },
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: current.isLiked ? '取消喜欢' : '喜欢',
                      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                      onPressed: () => unawaited(
                        notifier.toggleLike(
                          current,
                          expectedGeneration: _openedGeneration,
                        ),
                      ),
                      icon: Icon(
                        current.isLiked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                        size: 22,
                        color: current.isLiked ? p.danger : p.textSubtle,
                      ),
                    ),
                    IconButton(
                      tooltip: '不感兴趣（删除）',
                      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                      onPressed: () => unawaited(_handleDislike(current)),
                      icon: Icon(
                        Icons.thumb_down_off_alt_outlined,
                        size: 22,
                        color: p.textSubtle,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TalkToAssistantPill extends StatelessWidget {
  const _TalkToAssistantPill({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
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
    );
  }
}
