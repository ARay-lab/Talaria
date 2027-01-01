import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/error_format.dart';
import '../../core/formatting/formatters.dart';
import '../../core/models.dart';
import '../../core/navigation/app_routes.dart';
import '../../core/providers.dart';
import '../../design_system/design_system.dart';

String formatGoalRelativeTime(String? raw) =>
    formatRelativeTimestamp(raw, spaced: true);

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
}) =>
    showTalariaConfirmDialog(
      context,
      title: '删除「$title」？',
      content: '目标下的所有时间线动态都会一并删除，无法恢复。',
      confirmLabel: '删除',
      destructive: true,
    );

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
    await AppRoutes.openGoalDetail(
      context,
      goalId: item.id,
      initial: item,
      onOpenChat: widget.onOpenChat,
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
      _showSnack(formatUserError(e, prefix: '更新失败'));
    }
  }

  Future<void> _archiveGoal(GoalItem item) async {
    try {
      await ref.read(goalsControllerProvider.notifier).updateGoal(item.id, {
        'status': 'archived',
      });
      _showSnack('已归档目标');
    } catch (e) {
      _showSnack(formatUserError(e, prefix: '归档失败'));
    }
  }

  Future<void> _deleteGoal(GoalItem item) async {
    final confirmed = await confirmDeleteGoalDialog(context, title: item.title);
    if (!confirmed || !mounted) return;
    try {
      await ref.read(goalsControllerProvider.notifier).deleteGoal(item.id);
      _showSnack('已删除目标');
    } catch (e) {
      _showSnack(formatUserError(e, prefix: '删除失败'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(goalsControllerProvider);
    final items = state.items;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final topPad = state.error == null ? widget.topContentPadding : 0.0;
    final controller = ref.read(goalsControllerProvider.notifier);
    return Column(
      children: [
        if (state.error != null)
          Padding(
            padding: EdgeInsets.only(top: widget.topContentPadding),
            child: TalariaFloatingBanner(
              message: state.error!,
              detail: state.errorDetail,
              onRetry: controller.refresh,
              onClose: controller.clearError,
            ),
          ),
        Expanded(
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
                      if (state.error != null)
                        const SizedBox.shrink()
                      else if (state.loading)
                        const Center(child: TalariaWingMark(size: 36, animated: true))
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
                    padding: EdgeInsets.fromLTRB(16, topPad + 8, 16, 24 + bottomInset),
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      return _GoalCard(
                        key: ValueKey('goal-card-${item.id}'),
                        item: item,
                        onTap: () => unawaited(_openDetail(item)),
                        onChat: () => quoteGoalToChat(ref, item, widget.onOpenChat),
                        onViewDetail: () => unawaited(_openDetail(item)),
                        onToggleMute: () => unawaited(_toggleMute(item)),
                        onArchiveOrRestore: () => unawaited(_archiveGoal(item)),
                        onDelete: () => unawaited(_deleteGoal(item)),
                      );
                    },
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
    await AppRoutes.openGoalDetail(
      context,
      goalId: item.id,
      initial: item,
      onOpenChat: widget.onOpenChat,
    );
  }

  Future<void> _restoreGoal(GoalItem item) async {
    try {
      await ref.read(goalsControllerProvider.notifier).updateGoal(item.id, {
        'status': 'active',
      });
      _showSnack('已恢复进行中');
    } catch (e) {
      _showSnack(formatUserError(e, prefix: '恢复失败'));
    }
  }

  Future<void> _deleteGoal(GoalItem item) async {
    final confirmed = await confirmDeleteGoalDialog(context, title: item.title);
    if (!confirmed || !mounted) return;
    try {
      await ref.read(goalsControllerProvider.notifier).deleteGoal(item.id);
      _showSnack('已删除目标');
    } catch (e) {
      _showSnack(formatUserError(e, prefix: '删除失败'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(goalsControllerProvider);
    final items = state.archivedItems;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return TalariaSubpageScaffold(
      title: '已归档目标',
      body: Column(
        children: [
          if (state.archivedError != null)
            TalariaFloatingBanner(
              message: '归档加载失败：${state.archivedError}',
              onRetry: () => ref.read(goalsControllerProvider.notifier).loadArchived(),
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
                        else if (state.archivedError == null)
                          const TalariaEmptyState(
                            icon: Icons.archive_outlined,
                            title: '还没有归档的目标',
                            subtitle: '告一段落或长期封存的目标会安静地留在这里。',
                          ),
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
    return TalariaEmptyState(
      icon: Icons.flag_outlined,
      title: '还没有进行中的目标',
      subtitle: '不用填表单，和助手自然聊起一个长期想坚持的方向就好。',
      action: FilledButton.icon(
        key: const ValueKey('goals-empty-chat-button'),
        onPressed: onChatCreate,
        icon: const Icon(Icons.auto_awesome_rounded, size: 17),
        label: const Text('和助手聊着建立新目标'),
      ),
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
    this.onChat,
    this.onToggleMute,
    this.archived = false,
  });

  final GoalItem item;
  final VoidCallback onTap;
  final VoidCallback? onChat;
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

    return TalariaSurfaceCard(
      margin: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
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
                    if (!archived && onChat != null)
                      SizedBox(
                        width: 34,
                        height: 32,
                        child: IconButton(
                          key: ValueKey('goal-card-chat-${item.id}'),
                          tooltip: '和助手聊聊',
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                          onPressed: onChat,
                          icon: Icon(
                            Icons.chat_bubble_outline_rounded,
                            size: 17,
                            color: p.accent,
                          ),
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
                      archived ? '暂无动态记录' : '点按查看进展，或右上角与助手聊聊',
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
