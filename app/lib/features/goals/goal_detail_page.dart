import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/error_format.dart';
import '../../core/brand.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/ui_primitives.dart';
import '../chat/markdown_view.dart';
import 'goals_page.dart'
    show confirmDeleteGoalDialog, formatGoalRelativeTime, quoteGoalToChat;

String _logDateKey(String raw) {
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return '';
  final local = parsed.toLocal();
  return '${local.year}-${local.month}-${local.day}';
}

String _logDateLabel(String raw) {
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return '';
  final local = parsed.toLocal();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(local.year, local.month, local.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return '今天';
  if (diff == 1) return '昨天';
  if (local.year == now.year) return '${local.month}月${local.day}日';
  return '${local.year}年${local.month}月${local.day}日';
}

String _logTimeLabel(String raw) {
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return '';
  final local = parsed.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(local.hour)}:${two(local.minute)}';
}

List<(String, List<GoalLog>)> _groupLogsByDate(List<GoalLog> logs) {
  final groups = <(String, List<GoalLog>)>[];
  for (final log in logs) {
    final key = _logDateKey(log.createdAt);
    if (groups.isEmpty || groups.last.$1 != key) {
      groups.add((key, <GoalLog>[log]));
    } else {
      groups.last.$2.add(log);
    }
  }
  return groups;
}

class GoalDetailPage extends ConsumerStatefulWidget {
  const GoalDetailPage({
    super.key,
    required this.goalId,
    this.initial,
    this.onOpenChat,
  });

  final int goalId;
  final GoalItem? initial;
  final VoidCallback? onOpenChat;

  @override
  ConsumerState<GoalDetailPage> createState() => _GoalDetailPageState();
}

class _GoalDetailPageState extends ConsumerState<GoalDetailPage> {
  bool _initial = true;
  bool _loading = false;
  bool _more = false;
  String? _error;
  String? _errorDetail;
  bool _retryMore = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load({bool more = false}) async {
    if (_loading || _more) return;
    setState(() {
      _loading = !more;
      _more = more;
      _error = null;
    });
    try {
      if (more) {
        await _controller.loadMoreLogs(widget.goalId);
      } else {
        await _controller.loadDetail(widget.goalId, reportFailure: true);
      }
    } catch (e) {
      if (mounted) {
        _errorDetail = e.toString();
        _error = formatUserError(e, prefix: more ? '加载更早记录失败' : '加载目标失败');
        _retryMore = more;
      }
    } finally {
      if (mounted) setState(() => _initial = _loading = _more = false);
    }
  }

  Widget _failure() => TalariaFloatingBanner(
    message: _error!,
    detail: _errorDetail,
    onRetry: () => _load(more: _retryMore),
    onClose: _retryMore ? () => setState(() => _error = null) : null,
  );

  GoalsController get _controller =>
      ref.read(goalsControllerProvider.notifier);

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _returnToChat() {
    Navigator.of(context).popUntil((route) => route.isFirst);
    widget.onOpenChat?.call();
  }

  void _talkAboutGoal(GoalItem goal, GoalDetail? detail) {
    final latest = detail?.logs.isNotEmpty == true
        ? detail!.logs.first
        : (goal.recentLogs.firstOrNull ?? goal.latestLog);
    final enriched = latest == null ? goal : goal.copyWith(latestLog: latest);
    quoteGoalToChat(ref, enriched, _returnToChat);
  }

  Future<void> _toggleProactive(GoalItem goal) async {
    try {
      await _controller.updateGoal(goal.id, {
        'allow_proactive': !goal.allowProactive,
      });
      _showMessage(goal.allowProactive ? '已开启静音跟进' : '已关闭静音跟进');
    } catch (e) {
      _showMessage(formatUserError(e, prefix: '更新失败'));
    }
  }

  Future<void> _toggleArchive(GoalItem goal) async {
    final next = goal.isArchived ? 'active' : 'archived';
    try {
      await _controller.updateGoal(goal.id, {'status': next});
      _showMessage(next == 'archived' ? '已归档目标' : '已恢复进行中');
    } catch (e) {
      _showMessage(formatUserError(e, prefix: '更新失败'));
    }
  }

  Future<void> _deleteGoal(GoalItem goal) async {
    final confirmed = await confirmDeleteGoalDialog(context, title: goal.title);
    if (!confirmed || !mounted) return;
    try {
      await _controller.deleteGoal(goal.id);
      if (!mounted) return;
      if (Navigator.of(context).canPop()) Navigator.of(context).pop();
    } catch (e) {
      _showMessage(formatUserError(e, prefix: '删除失败'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final state = ref.watch(goalsControllerProvider);
    final detail = state.details[widget.goalId];
    final goal = detail?.goal ?? widget.initial;
    final logs = detail?.logs ?? const <GoalLog>[];

    if (goal == null) {
      return Scaffold(
        backgroundColor: p.canvas,
        body: SafeArea(
          child: Column(
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: FloatingCircleButton(
                    tooltip: '返回',
                    onPressed: () => Navigator.maybePop(context),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                  ),
                ),
              ),
              Expanded(
                child: Center(
                  child: _error != null
                      ? _failure()
                      : _initial || _loading
                      ? const TalariaWingMark(size: 36, animated: true)
                      : Text(
                          '目标不存在或已删除',
                          style: textTheme.bodyMedium?.copyWith(
                            color: p.textMuted,
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final groups = _groupLogsByDate(logs);

    return Scaffold(
      backgroundColor: p.canvas,
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: p.canvas,
          border: Border(top: BorderSide(color: p.hairline)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('goal-talk-button'),
                onPressed: () => _talkAboutGoal(goal, detail),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 13),
                ),
                icon: const Icon(
                  Icons.chat_bubble_outline_rounded,
                  size: 18,
                ),
                label: const Text(
                  '围绕此目标和助手聊聊',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ),
        ),
      ),
      body: Column(
        children: [
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(
                children: [
                  FloatingCircleButton(
                    tooltip: '返回',
                    onPressed: () => Navigator.maybePop(context),
                    icon: const Icon(
                      Icons.arrow_back_ios_new_rounded,
                      size: 18,
                    ),
                  ),
                  const Spacer(),
                  _GoalMoreMenu(
                    goal: goal,
                    onSelected: (action) {
                      switch (action) {
                        case 'proactive':
                          unawaited(_toggleProactive(goal));
                        case 'status':
                          unawaited(_toggleArchive(goal));
                        case 'delete':
                          unawaited(_deleteGoal(goal));
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: RefreshIndicator(onRefresh: _load, child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              key: const ValueKey('goal-detail-list'),
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 28),
              children: [
                Text(
                  goal.title,
                  key: const ValueKey('goal-detail-title'),
                  style: textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    height: 1.28,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _MetaChip(
                      label: goal.isArchived ? '已归档' : '进行中',
                      color: goal.isArchived ? p.textMuted : p.accent,
                      background:
                          goal.isArchived ? p.surfaceSoft : p.accentSoft,
                      icon: goal.isArchived
                          ? Icons.archive_outlined
                          : Icons.flag_outlined,
                    ),
                    if (!goal.allowProactive)
                      _MetaChip(
                        label: '静音跟进',
                        color: p.textSubtle,
                        background: p.surfaceSoft,
                        icon: Icons.notifications_off_outlined,
                      ),
                    if ((goal.sortedActivityAt ?? '').isNotEmpty)
                      Text(
                        '更新于 ${formatGoalRelativeTime(goal.sortedActivityAt)}',
                        style: textTheme.labelSmall?.copyWith(
                          color: p.textSubtle,
                        ),
                      ),
                  ],
                ),
                if (goal.description.trim().isNotEmpty) ...[
                  const SizedBox(height: 18),
                  MarkdownView(
                    goal.description,
                    baseStyle: textTheme.bodyMedium?.copyWith(
                      color: p.textMuted,
                      height: 1.6,
                    ),
                  ),
                ],
                if (goal.subgoals.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  Divider(height: 1, color: p.hairline),
                  const SizedBox(height: 14),
                  Text(
                    '阶段小步',
                    style: textTheme.labelSmall?.copyWith(
                      color: p.textSubtle,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final sub in goal.subgoals)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Icon(
                            sub.isArchived
                                ? Icons.check_circle_rounded
                                : Icons.radio_button_unchecked_rounded,
                            size: 16,
                            color: sub.isArchived ? p.success : p.textSubtle,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              sub.title,
                              style: textTheme.bodySmall?.copyWith(
                                color: sub.isArchived
                                    ? p.textSubtle
                                    : p.textPrimary,
                                decoration: sub.isArchived
                                    ? TextDecoration.lineThrough
                                    : null,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
                const SizedBox(height: 18),
                Divider(height: 1, color: p.hairline),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Text(
                      '时间线动态',
                      style: textTheme.labelSmall?.copyWith(
                        color: p.textSubtle,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (logs.isNotEmpty)
                      Text(
                        '${detail?.goal.logCount ?? logs.length}',
                        style: textTheme.labelSmall?.copyWith(
                          color: p.textSubtle,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                if (_error != null && !_retryMore) _failure(),
                if ((_initial || _loading) && logs.isEmpty)
                  const Center(child: CircularProgressIndicator())
                else if (logs.isEmpty && _error == null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      '还没有动态记录，和助手聊聊这个目标就会自动沉淀在这里。',
                      style: textTheme.bodySmall?.copyWith(
                        color: p.textSubtle,
                        height: 1.55,
                      ),
                    ),
                  )
                else
                  for (final (index, group) in groups.indexed) ...[
                    if (index > 0) const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(22, 2, 0, 8),
                      child: Text(
                        _logDateLabel(group.$2.first.createdAt),
                        style: textTheme.labelSmall?.copyWith(
                          color: p.textSubtle,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ),
                    for (var i = 0; i < group.$2.length; i++)
                      _FramelessTimelineLogRow(
                        key: ValueKey('goal-log-${group.$2[i].id}'),
                        log: group.$2[i],
                        isLastInGroup: i == group.$2.length - 1,
                      ),
                  ],
                if (_error != null && _retryMore) _failure(),
                if (detail?.hasMore == true) ...[
                  const SizedBox(height: 12),
                  Center(
                    child: TextButton(
                      key: const ValueKey('goal-load-more'),
                      onPressed: _loading || _more ? null : () => _load(more: true),
                      child: Text(_more ? '正在加载…' : '加载更早记录'),
                    ),
                  ),
                ],
              ],
            )),
          ),
        ],
      ),
    );
  }
}

class _GoalMoreMenu extends StatelessWidget {
  const _GoalMoreMenu({required this.goal, required this.onSelected});

  final GoalItem goal;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final menu = GlobalKey<PopupMenuButtonState<String>>();
    return SizedBox(
      width: 48,
      height: 48,
      child: PopupMenuButton<String>(
        key: menu,
        tooltip: '目标操作',
        padding: EdgeInsets.zero,
        onSelected: onSelected,
        child: FloatingCircleButton(
          key: const ValueKey('goal-more-menu'),
          icon: const Icon(Icons.more_horiz_rounded),
          onPressed: () => menu.currentState?.showButtonMenu(),
        ),
        itemBuilder: (_) => [
          if (!goal.isArchived)
          PopupMenuItem(
            value: 'proactive',
            child: Row(
              children: [
                Icon(
                  goal.allowProactive
                      ? Icons.notifications_off_outlined
                      : Icons.notifications_active_outlined,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Text(goal.allowProactive ? '开启静音跟进' : '关闭静音跟进'),
              ],
            ),
          ),
          PopupMenuItem(
            value: 'status',
            child: Row(
              children: [
                Icon(
                  goal.isArchived
                      ? Icons.unarchive_outlined
                      : Icons.archive_outlined,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Text(goal.isArchived ? '恢复进行中' : '归档目标'),
              ],
            ),
          ),
          const PopupMenuDivider(),
          PopupMenuItem(
            value: 'delete',
            child: Row(
              children: [
                Icon(Icons.delete_outline_rounded, size: 18, color: p.danger),
                const SizedBox(width: 10),
                Text('删除', style: TextStyle(color: p.danger)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({
    required this.label,
    required this.color,
    required this.background,
    required this.icon,
  });

  final String label;
  final Color color;
  final Color background;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w700,
                ),
          ),
        ],
      ),
    );
  }
}

class _FramelessTimelineLogRow extends StatelessWidget {
  const _FramelessTimelineLogRow({
    super.key,
    required this.log,
    required this.isLastInGroup,
  });

  final GoalLog log;
  final bool isLastInGroup;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final agent = log.isAgent;
    final nodeColor = agent ? p.accent : p.textSubtle;
    final typeLabel = log.entryTypeLabel;
    final (typeColor, typeBg) = switch (log.entryType) {
      'milestone' => (p.success, p.successSoft),
      'adjustment' => (p.warning, p.warningSoft),
      'review' => (p.accent, p.accentSoft),
      _ => (p.textSubtle, p.surfaceSoft),
    };

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 18,
            child: Stack(
              alignment: Alignment.topCenter,
              children: [
                Positioned(
                  top: 0,
                  bottom: isLastInGroup ? null : 0,
                  height: isLastInGroup ? 10 : null,
                  child: Container(width: 1.4, color: p.hairline),
                ),
                Positioned(
                  top: 5,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: nodeColor,
                      shape: BoxShape.circle,
                      border: Border.all(color: p.canvas, width: 1.5),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLastInGroup ? 10 : 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        log.authorLabel,
                        style: textTheme.labelSmall?.copyWith(
                          color: agent ? p.accent : p.textMuted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (log.subgoalTitle != null &&
                          log.subgoalTitle!.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '· ${log.subgoalTitle}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.labelSmall?.copyWith(
                              color: p.textSubtle,
                            ),
                          ),
                        ),
                      ],
                      if (typeLabel.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: typeBg,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            typeLabel,
                            style: textTheme.labelSmall?.copyWith(
                              color: typeColor,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                      if (log.subgoalTitle?.isNotEmpty != true) const Spacer(),
                      Text(
                        _logTimeLabel(log.createdAt),
                        style: textTheme.labelSmall?.copyWith(
                          color: p.textSubtle,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  MarkdownView(
                    log.contentMd,
                    compact: true,
                    baseStyle: textTheme.bodyMedium?.copyWith(
                      color: p.textPrimary,
                      fontSize: 14.5,
                      height: 1.54,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
