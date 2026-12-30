import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/brand.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/ui_primitives.dart';
import 'goal_detail_page.dart';

String formatGoalRelativeTime(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '';
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return '';
  final local = parsed.toLocal();
  final diff = DateTime.now().difference(local);
  if (diff.isNegative && diff.inMinutes > -2) return '刚刚';
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 7) return '${diff.inDays} 天前';
  String two(int n) => n.toString().padLeft(2, '0');
  if (local.year == DateTime.now().year) {
    return '${local.month}月${local.day}日';
  }
  return '${local.year}-${two(local.month)}-${two(local.day)}';
}

String goalMarkdownPreview(String raw, {int maxLength = 120}) {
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
  if (cleaned.length <= maxLength) return cleaned;
  return '${cleaned.substring(0, maxLength - 1)}…';
}

void startGoalChatCreation(WidgetRef ref, VoidCallback? onOpenChat) {
  ref.read(draftProvider.notifier).set('我想聊聊一个新目标：');
  onOpenChat?.call();
}

void quoteGoalToChat(WidgetRef ref, GoalItem item, VoidCallback? onOpenChat) {
  final latest = item.recentLogs.firstOrNull ?? item.latestLog;
  final content = item.description.trim().isNotEmpty
      ? item.description.trim()
      : (latest?.contentMd.trim() ?? '');
  ref.read(pendingQuoteProvider.notifier).set(
        PendingQuote(
          title: item.title,
          content: content,
          goalId: item.id,
          chatGeneration: ref.read(chatControllerProvider).generation,
        ),
      );
  onOpenChat?.call();
}

Future<bool> confirmDeleteGoalDialog(
  BuildContext context, {
  required String title,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final p = ctx.talaria;
      return AlertDialog(
        backgroundColor: p.elevated,
        title: Text('删除「$title」？'),
        content: const Text('目标下的所有时间线动态都会一并删除，无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: p.danger),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      );
    },
  );
  return result == true;
}

class GoalsPage extends ConsumerStatefulWidget {
  const GoalsPage({
    super.key,
    required this.onOpenChat,
    this.topContentPadding = 0.0,
  });

  final VoidCallback onOpenChat;
  final double topContentPadding;

  @override
  ConsumerState<GoalsPage> createState() => _GoalsPageState();
}

class _GoalsPageState extends ConsumerState<GoalsPage> {
  Future<void> _openDetail(GoalItem item) async {
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GoalDetailPage(
          goalId: item.id,
          initial: item,
          onOpenChat: widget.onOpenChat,
        ),
      ),
    );
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _toggleMute(GoalItem item) async {
    try {
      await ref.read(goalsControllerProvider.notifier).updateGoal(item.id, {
        'allow_proactive': !item.allowProactive,
      });
      _showSnack(item.allowProactive ? '已开启静音跟进' : '已关闭静音跟进');
    } catch (e) {
      _showSnack('更新失败：$e');
    }
  }

  Future<void> _archiveGoal(GoalItem item) async {
    try {
      await ref.read(goalsControllerProvider.notifier).updateGoal(item.id, {
        'status': 'archived',
      });
      _showSnack('已归档目标');
    } catch (e) {
      _showSnack('归档失败：$e');
    }
  }

  Future<void> _deleteGoal(GoalItem item) async {
    final confirmed = await confirmDeleteGoalDialog(context, title: item.title);
    if (!confirmed || !mounted) return;
    try {
      await ref.read(goalsControllerProvider.notifier).deleteGoal(item.id);
      _showSnack('已删除目标');
    } catch (e) {
      _showSnack('删除失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(goalsControllerProvider);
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
            onRefresh: () => ref.read(goalsControllerProvider.notifier).refresh(),
            child: items.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(
                      28,
                      topPad + 72,
                      28,
                      24 + bottomInset,
                    ),
                    children: [
                      if (state.loading)
                        const Center(
                          child: TalariaWingMark(size: 36, animated: true),
                        )
                      else
                        _GoalsEmptyState(
                          onChatCreate: () => startGoalChatCreation(
                            ref,
                            widget.onOpenChat,
                          ),
                        ),
                    ],
                  )
                : ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(
                      16,
                      topPad + (state.error != null ? 54 : 8),
                      16,
                      24 + bottomInset,
                    ),
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      return _GoalCard(
                        key: ValueKey('goal-card-${item.id}'),
                        item: item,
                        onTap: () => quoteGoalToChat(ref, item, widget.onOpenChat),
                        onViewDetail: () => unawaited(_openDetail(item)),
                        onToggleMute: () => unawaited(_toggleMute(item)),
                        onArchiveOrRestore: () => unawaited(_archiveGoal(item)),
                        onDelete: () => unawaited(_deleteGoal(item)),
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
              padding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 8,
              ),
              decoration: BoxDecoration(
                color: p.dangerSoft,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 15,
                    color: p.danger,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      state.error!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.labelSmall?.copyWith(
                        color: p.danger,
                      ),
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

class ArchivedGoalsPage extends ConsumerStatefulWidget {
  const ArchivedGoalsPage({super.key, required this.onOpenChat});

  final VoidCallback onOpenChat;

  @override
  ConsumerState<ArchivedGoalsPage> createState() => _ArchivedGoalsPageState();
}

class _ArchivedGoalsPageState extends ConsumerState<ArchivedGoalsPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(goalsControllerProvider.notifier).loadArchived());
    });
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openDetail(GoalItem item) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GoalDetailPage(
          goalId: item.id,
          initial: item,
          onOpenChat: widget.onOpenChat,
        ),
      ),
    );
  }

  Future<void> _restoreGoal(GoalItem item) async {
    try {
      await ref.read(goalsControllerProvider.notifier).updateGoal(item.id, {
        'status': 'active',
      });
      _showSnack('已恢复进行中');
    } catch (e) {
      _showSnack('恢复失败：$e');
    }
  }

  Future<void> _deleteGoal(GoalItem item) async {
    final confirmed = await confirmDeleteGoalDialog(context, title: item.title);
    if (!confirmed || !mounted) return;
    try {
      await ref.read(goalsControllerProvider.notifier).deleteGoal(item.id);
      _showSnack('已删除目标');
    } catch (e) {
      _showSnack('删除失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(goalsControllerProvider);
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final items = state.archivedItems;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return Scaffold(
      backgroundColor: p.canvas,
      body: Column(
        children: [
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
              child: Row(
                children: [
                  FloatingCircleButton(
                    tooltip: '返回',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                  ),
                  Expanded(
                    child: Center(
                      child: Text(
                        '已归档目标',
                        style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const SizedBox(width: 48),
                ],
              ),
            ),
          ),
          if (state.archivedError != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '归档加载失败：${state.archivedError}',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(color: p.danger),
                    ),
                  ),
                  TextButton(
                    onPressed: () => ref.read(goalsControllerProvider.notifier).loadArchived(),
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () =>
                  ref.read(goalsControllerProvider.notifier).loadArchived(),
              child: items.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: EdgeInsets.fromLTRB(28, 72, 28, 24 + bottomInset),
                      children: [
                        if (state.archivedLoading)
                          const Center(
                            child: TalariaWingMark(size: 36, animated: true),
                          )
                        else if (state.archivedError == null) ...[
                          Center(
                            child: Container(
                              width: 56,
                              height: 56,
                              decoration: BoxDecoration(
                                color: p.surfaceSoft,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.archive_outlined,
                                size: 26,
                                color: p.textSubtle,
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            '还没有归档的目标',
                            textAlign: TextAlign.center,
                            style: textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '告一段落或长期封存的目标会安静地留在这里。',
                            textAlign: TextAlign.center,
                            style: textTheme.bodySmall?.copyWith(
                              color: p.textMuted,
                              height: 1.55,
                            ),
                          ),
                        ],
                      ],
                    )
                  : ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: EdgeInsets.fromLTRB(16, 4, 16, 24 + bottomInset),
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final item = items[index];
                        return _GoalCard(
                          key: ValueKey('archived-goal-card-${item.id}'),
                          item: item,
                          archived: true,
                          onTap: () => unawaited(_openDetail(item)),
                          onViewDetail: () => unawaited(_openDetail(item)),
                          onArchiveOrRestore: () => unawaited(_restoreGoal(item)),
                          onDelete: () => unawaited(_deleteGoal(item)),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GoalsEmptyState extends StatelessWidget {
  const _GoalsEmptyState({required this.onChatCreate});

  final VoidCallback onChatCreate;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Column(
      children: [
        Container(
          width: 58,
          height: 58,
          decoration: BoxDecoration(
            color: p.surfaceSoft,
            shape: BoxShape.circle,
          ),
          child: Icon(
            Icons.flag_outlined,
            size: 27,
            color: p.textSubtle,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          '还没有进行中的目标',
          textAlign: TextAlign.center,
          style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        Text(
          '不用填表单，和助手自然聊起一个长期想坚持的方向就好。',
          textAlign: TextAlign.center,
          style: textTheme.bodySmall?.copyWith(
            color: p.textMuted,
            height: 1.6,
          ),
        ),
        const SizedBox(height: 22),
        FilledButton.icon(
          key: const ValueKey('goals-empty-chat-button'),
          onPressed: onChatCreate,
          icon: const Icon(Icons.auto_awesome_rounded, size: 17),
          label: const Text('和助手聊着建立新目标'),
        ),
      ],
    );
  }
}

class _GoalCard extends StatelessWidget {
  const _GoalCard({
    super.key,
    required this.item,
    required this.onTap,
    required this.onViewDetail,
    required this.onArchiveOrRestore,
    required this.onDelete,
    this.onToggleMute,
    this.archived = false,
  });

  final GoalItem item;
  final VoidCallback onTap;
  final VoidCallback onViewDetail;
  final VoidCallback? onToggleMute;
  final VoidCallback onArchiveOrRestore;
  final VoidCallback onDelete;
  final bool archived;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final timelineLogs = item.recentLogs.take(2).toList(growable: false);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: p.elevated,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: p.hairline),
        boxShadow: p.cardShadow,
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(22),
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    StatusDot(
                      color: archived ? p.textSubtle : p.accent,
                      size: 7,
                      useBrandGradient: !archived && item.isActive,
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              item.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.titleMedium?.copyWith(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w700,
                                height: 1.3,
                                color: archived ? p.textMuted : p.textPrimary,
                              ),
                            ),
                          ),
                          if (!archived && !item.allowProactive) ...[
                            const SizedBox(width: 6),
                            Tooltip(
                              message: '静音跟进',
                              child: Icon(
                                Icons.notifications_off_outlined,
                                size: 14.5,
                                color: p.textSubtle,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    SizedBox(
                      width: 36,
                      height: 32,
                      child: PopupMenuButton<String>(
                        key: ValueKey('goal-card-menu-${item.id}'),
                        tooltip: '目标操作',
                        padding: EdgeInsets.zero,
                        icon: Icon(
                          Icons.more_horiz_rounded,
                          size: 19,
                          color: p.textSubtle,
                        ),
                        position: PopupMenuPosition.under,
                        onSelected: (value) {
                          switch (value) {
                            case 'detail':
                              onViewDetail();
                            case 'mute':
                              onToggleMute?.call();
                            case 'archive':
                              onArchiveOrRestore();
                            case 'delete':
                              onDelete();
                          }
                        },
                        itemBuilder: (_) => [
                          const PopupMenuItem(
                            value: 'detail',
                            height: 40,
                            child: Text('查看详情'),
                          ),
                          if (!archived && onToggleMute != null)
                            PopupMenuItem(
                              value: 'mute',
                              height: 40,
                              child: Text(
                                item.allowProactive ? '开启静音跟进' : '关闭静音跟进',
                              ),
                            ),
                          PopupMenuItem(
                            value: 'archive',
                            height: 40,
                            child: Text(archived ? '恢复进行中' : '归档目标'),
                          ),
                          const PopupMenuDivider(),
                          PopupMenuItem(
                            value: 'delete',
                            height: 40,
                            child: Text(
                              '删除',
                              style: TextStyle(color: p.danger),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (timelineLogs.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < timelineLogs.length; i++)
                          _MiniTimelineRow(
                            log: timelineLogs[i],
                            isFirst: i == 0,
                            isLast: i == timelineLogs.length - 1,
                          ),
                      ],
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(left: 16, right: 8),
                    child: Text(
                      archived ? '暂无动态记录' : '点击即可与助手聊聊进展',
                      style: textTheme.bodySmall?.copyWith(
                        color: p.textSubtle,
                        fontSize: 13,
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
}

class _MiniTimelineRow extends StatelessWidget {
  const _MiniTimelineRow({
    required this.log,
    required this.isFirst,
    required this.isLast,
  });

  final GoalLog log;
  final bool isFirst;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final dotColor = log.isAgent ? p.accent : p.textSubtle;
    final time = formatGoalRelativeTime(log.createdAt);

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 16,
            child: Stack(
              alignment: Alignment.topCenter,
              children: [
                if (!(isFirst && isLast))
                  Positioned(
                    top: isFirst ? 9 : 0,
                    bottom: isLast ? null : 0,
                    height: isLast ? 9 : null,
                    child: Container(width: 1.4, color: p.hairline),
                  ),
                Positioned(
                  top: 6,
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: dotColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 0 : 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      goalMarkdownPreview(log.contentMd, maxLength: 90),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(
                        color: p.textMuted,
                        fontSize: 13.5,
                        height: 1.42,
                      ),
                    ),
                  ),
                  if (time.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        time,
                        style: textTheme.labelSmall?.copyWith(
                          color: p.textSubtle,
                          fontSize: 11,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
