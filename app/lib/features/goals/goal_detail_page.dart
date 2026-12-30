import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/brand.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/ui_primitives.dart';
import '../chat/markdown_view.dart';
import 'goals_page.dart' show formatGoalRelativeTime;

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

Future<bool> _confirmDelete(
  BuildContext context, {
  required String title,
  required String message,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final p = ctx.talaria;
      return AlertDialog(
        backgroundColor: p.elevated,
        title: Text(title),
        content: Text(message),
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
  final _quick = TextEditingController();
  final _quickFocus = FocusNode();
  bool _sendingQuick = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref.read(goalsControllerProvider.notifier).loadDetail(widget.goalId),
      );
    });
  }

  @override
  void dispose() {
    _quick.dispose();
    _quickFocus.dispose();
    super.dispose();
  }

  GoalsController get _controller =>
      ref.read(goalsControllerProvider.notifier);

  void _showError(Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('$error')));
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _returnToChat() {
    if (Navigator.of(context).canPop()) Navigator.of(context).pop();
    widget.onOpenChat?.call();
  }

  void _talkAboutGoal(GoalItem goal, GoalDetail? detail) {
    final latest = detail?.logs.isNotEmpty == true
        ? detail!.logs.first
        : goal.latestLog;
    final content = goal.description.trim().isNotEmpty
        ? goal.description.trim()
        : (latest?.contentMd ?? '');
    ref.read(pendingQuoteProvider.notifier).set(
          PendingQuote(
            title: goal.title,
            content: content,
            goalId: goal.id,
            chatGeneration: ref.read(chatControllerProvider).generation,
          ),
        );
    _returnToChat();
  }

  void _quoteLog(GoalItem goal, GoalLog log) {
    final title = log.subgoalTitle == null || log.subgoalTitle!.isEmpty
        ? goal.title
        : '${goal.title} · ${log.subgoalTitle}';
    ref.read(pendingQuoteProvider.notifier).set(
          PendingQuote(
            title: title,
            content: log.contentMd,
            goalId: goal.id,
            chatGeneration: ref.read(chatControllerProvider).generation,
          ),
        );
    _returnToChat();
  }

  Future<void> _editGoal(GoalItem goal) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.talaria.elevated,
      builder: (_) => _GoalEditSheet(goal: goal),
    );
  }

  Future<void> _toggleProactive(GoalItem goal) async {
    try {
      await _controller.updateGoal(goal.id, {
        'allow_proactive': !goal.allowProactive,
      });
      if (!mounted) return;
      _showMessage(goal.allowProactive ? '已关闭主动跟进' : '已开启主动跟进');
    } catch (e) {
      _showError('更新失败：$e');
    }
  }

  Future<void> _toggleStatus(GoalItem goal) async {
    final next = goal.isActive ? 'completed' : 'active';
    try {
      await _controller.updateGoal(goal.id, {'status': next});
      if (!mounted) return;
      _showMessage(next == 'completed' ? '已标记为已完成' : '已恢复进行中');
    } catch (e) {
      _showError('更新失败：$e');
    }
  }

  Future<void> _deleteGoal(GoalItem goal) async {
    final confirmed = await _confirmDelete(
      context,
      title: '删除「${goal.title}」？',
      message: '目标下的小步子和所有时间线动态都会一并删除，无法恢复。',
    );
    if (!confirmed || !mounted) return;
    try {
      await _controller.deleteGoal(goal.id);
      if (!mounted) return;
      if (Navigator.of(context).canPop()) Navigator.of(context).pop();
    } catch (e) {
      _showError('删除失败：$e');
    }
  }

  Future<void> _addSubgoal(GoalItem goal) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.talaria.elevated,
      builder: (_) => _SubgoalSheet(parent: goal),
    );
  }

  Future<void> _editSubgoal(GoalItem sub) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.talaria.elevated,
      builder: (_) => _SubgoalSheet(parent: null, existing: sub),
    );
  }

  Future<void> _toggleSubgoal(GoalItem sub) async {
    try {
      await _controller.updateGoal(sub.id, {
        'status': sub.isCompleted ? 'active' : 'completed',
      });
    } catch (e) {
      _showError('更新失败：$e');
    }
  }

  Future<void> _deleteSubgoal(GoalItem sub) async {
    final confirmed = await _confirmDelete(
      context,
      title: '删除小步子「${sub.title}」？',
      message: '这个小步子的时间线动态也会一并删除。',
    );
    if (!confirmed || !mounted) return;
    try {
      await _controller.deleteGoal(sub.id);
    } catch (e) {
      _showError('删除失败：$e');
    }
  }

  Future<void> _editLog(GoalItem goal, GoalLog log) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.talaria.elevated,
      builder: (_) => _LogEditSheet(log: log),
    );
  }

  Future<void> _deleteLog(GoalItem goal, GoalLog log) async {
    final confirmed = await _confirmDelete(
      context,
      title: '删除这条动态？',
      message: '删除后无法恢复。',
    );
    if (!confirmed || !mounted) return;
    try {
      await _controller.deleteGoalLog(log.goalId, log.id);
    } catch (e) {
      _showError('删除失败：$e');
    }
  }

  Future<void> _submitQuick(GoalItem goal) async {
    final text = _quick.text.trim();
    if (text.isEmpty || _sendingQuick) return;
    setState(() => _sendingQuick = true);
    try {
      await _controller.addGoalLog(goal.id, contentMd: text);
      if (!mounted) return;
      _quick.clear();
      _quickFocus.unfocus();
    } catch (e) {
      _showError('记录失败：$e');
    } finally {
      if (mounted) setState(() => _sendingQuick = false);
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
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;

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
                  child: state.loading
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
      body: Stack(
        children: [
          Positioned.fill(
            child: ListView(
              key: const ValueKey('goal-detail-list'),
              padding: EdgeInsets.fromLTRB(
                18,
                0,
                18,
                132 + keyboardInset,
              ),
              children: [
                SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8, bottom: 8),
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
                              case 'edit':
                                unawaited(_editGoal(goal));
                                break;
                              case 'proactive':
                                unawaited(_toggleProactive(goal));
                                break;
                              case 'status':
                                unawaited(_toggleStatus(goal));
                                break;
                              case 'delete':
                                unawaited(_deleteGoal(goal));
                                break;
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ),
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
                      label: goal.isCompleted ? '已完成' : '进行中',
                      color: goal.isCompleted ? p.success : p.accent,
                      background: goal.isCompleted
                          ? p.successSoft
                          : p.accentSoft,
                      icon: goal.isCompleted
                          ? Icons.check_circle_outline_rounded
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
                  Text(
                    '初心与当前路径',
                    style: textTheme.labelMedium?.copyWith(
                      color: p.accent,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: p.surfaceSoft,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: MarkdownView(
                      goal.description,
                      baseStyle: textTheme.bodyMedium?.copyWith(
                        color: p.textPrimary,
                        height: 1.62,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.tonalIcon(
                    key: const ValueKey('goal-talk-button'),
                    onPressed: () => _talkAboutGoal(goal, detail),
                    style: FilledButton.styleFrom(
                      backgroundColor: p.accentSoft,
                      foregroundColor: p.accent,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(999),
                      ),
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
                if (goal.parentId == null) ...[
                  const SizedBox(height: 22),
                  _buildSubgoals(context, goal, p, textTheme),
                ],
                const SizedBox(height: 22),
                Row(
                  children: [
                    Text(
                      '时间线动态',
                      style: textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (logs.isNotEmpty)
                      Text(
                        '${detail?.goal.logCount ?? logs.length}',
                        style: textTheme.labelSmall?.copyWith(
                          color: p.textSubtle,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                if (logs.isEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 24,
                    ),
                    decoration: BoxDecoration(
                      color: p.surfaceSoft,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Column(
                      children: [
                        Icon(
                          Icons.timeline_rounded,
                          size: 24,
                          color: p.textSubtle,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '还没有动态，随手记下此刻的想法或进展吧',
                          textAlign: TextAlign.center,
                          style: textTheme.bodySmall?.copyWith(
                            color: p.textMuted,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  for (final (index, group) in groups.indexed) ...[
                    if (index > 0) const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(30, 4, 0, 8),
                      child: Text(
                        _logDateLabel(group.$2.first.createdAt),
                        style: textTheme.labelSmall?.copyWith(
                          color: p.textSubtle,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ),
                    for (final log in group.$2)
                      _TimelineLogRow(
                        key: ValueKey('goal-log-${log.id}'),
                        log: log,
                        onEdit: () => unawaited(_editLog(goal, log)),
                        onDelete: () => unawaited(_deleteLog(goal, log)),
                        onQuote: () => _quoteLog(goal, log),
                      ),
                  ],
                if (detail?.hasMore == true) ...[
                  const SizedBox(height: 12),
                  Center(
                    child: OutlinedButton(
                      key: const ValueKey('goal-load-more'),
                      onPressed: () => unawaited(
                        _controller.loadMoreLogs(widget.goalId),
                      ),
                      child: const Text('加载更多'),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: 12 + keyboardInset,
            child: Container(
              key: const ValueKey('goal-quick-bar'),
              decoration: BoxDecoration(
                color: p.elevated,
                borderRadius: BorderRadius.circular(26),
                border: Border.all(color: p.hairline),
                boxShadow: p.pillShadow,
              ),
              padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('goal-quick-input'),
                      controller: _quick,
                      focusNode: _quickFocus,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => unawaited(_submitQuick(goal)),
                      decoration: const InputDecoration(
                        hintText: '随手记一笔…',
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(vertical: 12),
                      ),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('goal-quick-send'),
                    tooltip: '记一笔',
                    onPressed:
                        _sendingQuick ? null : () => unawaited(_submitQuick(goal)),
                    icon: _sendingQuick
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            Icons.arrow_upward_rounded,
                            color: p.accent,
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

  Widget _buildSubgoals(
    BuildContext context,
    GoalItem goal,
    TalariaPalette p,
    TextTheme textTheme,
  ) {
    final subgoals = goal.subgoals;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
      decoration: BoxDecoration(
        color: p.elevated,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: p.hairline),
        boxShadow: p.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '当前小步子',
                  style: textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton.icon(
                key: const ValueKey('goal-add-subgoal'),
                onPressed: () => unawaited(_addSubgoal(goal)),
                icon: const Icon(Icons.add_rounded, size: 17),
                label: const Text('新增'),
              ),
            ],
          ),
          if (subgoals.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 2, 6, 6),
              child: Text(
                '把下一步拆小一点，做起来更容易。',
                style: textTheme.bodySmall?.copyWith(color: p.textMuted),
              ),
            )
          else
            for (final sub in subgoals)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Row(
                  children: [
                    InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: () => unawaited(_toggleSubgoal(sub)),
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Icon(
                          sub.isCompleted
                              ? Icons.check_circle_rounded
                              : Icons.radio_button_unchecked_rounded,
                          size: 21,
                          color: sub.isCompleted ? p.success : p.textSubtle,
                        ),
                      ),
                    ),
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => unawaited(_editSubgoal(sub)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                sub.title,
                                style: textTheme.bodyMedium?.copyWith(
                                  color: sub.isCompleted
                                      ? p.textSubtle
                                      : p.textPrimary,
                                  decoration: sub.isCompleted
                                      ? TextDecoration.lineThrough
                                      : null,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (!sub.allowProactive)
                                Text(
                                  '静音跟进',
                                  style: textTheme.labelSmall?.copyWith(
                                    color: p.textSubtle,
                                    fontSize: 10.5,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    PopupMenuButton<String>(
                      tooltip: '小步子操作',
                      onSelected: (action) {
                        if (action == 'edit') {
                          unawaited(_editSubgoal(sub));
                        } else if (action == 'delete') {
                          unawaited(_deleteSubgoal(sub));
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'edit', child: Text('编辑')),
                        PopupMenuItem(value: 'delete', child: Text('删除')),
                      ],
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: 19,
                        color: p.textSubtle,
                      ),
                    ),
                  ],
                ),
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
    return SizedBox(
      width: 48,
      height: 48,
      child: PopupMenuButton<String>(
        key: const ValueKey('goal-more-menu'),
        tooltip: '目标操作',
        padding: EdgeInsets.zero,
        onSelected: onSelected,
        child: Center(
          child: Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: p.elevated,
              shape: BoxShape.circle,
              border: Border.all(color: p.hairline),
              boxShadow: p.cardShadow,
            ),
            child: Icon(
              Icons.more_horiz_rounded,
              color: p.textPrimary,
              size: 20,
            ),
          ),
        ),
        itemBuilder: (_) => [
          const PopupMenuItem(
            value: 'edit',
            child: Row(
              children: [
                Icon(Icons.edit_outlined, size: 18),
                SizedBox(width: 10),
                Text('编辑'),
              ],
            ),
          ),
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
                Text(goal.allowProactive ? '关闭主动跟进' : '开启主动跟进'),
              ],
            ),
          ),
          PopupMenuItem(
            value: 'status',
            child: Row(
              children: [
                Icon(
                  goal.isCompleted
                      ? Icons.undo_rounded
                      : Icons.check_circle_outline_rounded,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Text(goal.isCompleted ? '恢复进行中' : '标为已完成'),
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
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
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

class _TimelineLogRow extends StatelessWidget {
  const _TimelineLogRow({
    super.key,
    required this.log,
    required this.onEdit,
    required this.onDelete,
    required this.onQuote,
  });

  final GoalLog log;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onQuote;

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
            width: 26,
            child: Stack(
              alignment: Alignment.topCenter,
              children: [
                Positioned(
                  top: 0,
                  bottom: 0,
                  child: Container(width: 1.5, color: p.hairline),
                ),
                Positioned(
                  top: 22,
                  child: Container(
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      color: p.canvas,
                      shape: BoxShape.circle,
                      border: Border.all(color: nodeColor, width: 2),
                    ),
                    child: Center(
                      child: Container(
                        width: 5,
                        height: 5,
                        decoration: BoxDecoration(
                          color: nodeColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.fromLTRB(14, 10, 6, 12),
              decoration: BoxDecoration(
                color: p.elevated,
                borderRadius: BorderRadius.circular(20),
                boxShadow: p.cardShadow,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(
                        agent
                            ? Icons.auto_awesome_rounded
                            : Icons.edit_note_rounded,
                        size: 14,
                        color: agent ? p.accent : p.textSubtle,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        log.authorLabel,
                        style: textTheme.labelSmall?.copyWith(
                          color: agent ? p.accent : p.textMuted,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (log.subgoalTitle != null &&
                          log.subgoalTitle!.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Flexible(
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
                            vertical: 2.5,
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
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                      const Spacer(),
                      Text(
                        _logTimeLabel(log.createdAt),
                        style: textTheme.labelSmall?.copyWith(
                          color: p.textSubtle,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      PopupMenuButton<String>(
                        key: ValueKey('goal-log-menu-${log.id}'),
                        tooltip: '动态操作',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onSelected: (action) {
                          if (action == 'edit') {
                            onEdit();
                          } else if (action == 'delete') {
                            onDelete();
                          } else if (action == 'quote') {
                            onQuote();
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'quote', child: Text('引用到聊天')),
                          PopupMenuItem(value: 'edit', child: Text('编辑')),
                          PopupMenuItem(value: 'delete', child: Text('删除')),
                        ],
                        icon: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Icon(
                            Icons.more_horiz_rounded,
                            size: 18,
                            color: p.textSubtle,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 10, top: 4),
                    child: MarkdownView(
                      log.contentMd,
                      baseStyle: textTheme.bodyMedium?.copyWith(
                        color: p.textPrimary,
                        height: 1.55,
                      ),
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

class _GoalEditSheet extends ConsumerStatefulWidget {
  const _GoalEditSheet({required this.goal});

  final GoalItem goal;

  @override
  ConsumerState<_GoalEditSheet> createState() => _GoalEditSheetState();
}

class _GoalEditSheetState extends ConsumerState<_GoalEditSheet> {
  late final TextEditingController _title;
  late final TextEditingController _description;
  late bool _allowProactive;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _title = TextEditingController(text: widget.goal.title);
    _description = TextEditingController(text: widget.goal.description);
    _allowProactive = widget.goal.allowProactive;
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '标题不能为空');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(goalsControllerProvider.notifier).updateGoal(
        widget.goal.id,
        {
          'title': title,
          'description': _description.text.trim(),
          'allow_proactive': _allowProactive,
        },
      );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '保存失败：$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '编辑目标',
              style: textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('goal-edit-title-field'),
              controller: _title,
              decoration: const InputDecoration(labelText: '标题'),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('goal-edit-description-field'),
              controller: _description,
              minLines: 3,
              maxLines: 8,
              decoration: const InputDecoration(
                labelText: '初心与当前路径',
                alignLabelWithHint: true,
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('允许助手主动跟进'),
              value: _allowProactive,
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _allowProactive = value),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  _error!,
                  style: textTheme.labelSmall?.copyWith(color: p.danger),
                ),
              ),
            FilledButton(
              key: const ValueKey('goal-edit-save'),
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }
}

class _SubgoalSheet extends ConsumerStatefulWidget {
  const _SubgoalSheet({this.parent, this.existing});

  final GoalItem? parent;
  final GoalItem? existing;

  @override
  ConsumerState<_SubgoalSheet> createState() => _SubgoalSheetState();
}

class _SubgoalSheetState extends ConsumerState<_SubgoalSheet> {
  late final TextEditingController _title;
  late final TextEditingController _description;
  late bool _allowProactive;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _title = TextEditingController(text: widget.existing?.title ?? '');
    _description = TextEditingController(
      text: widget.existing?.description ?? '',
    );
    _allowProactive = widget.existing?.allowProactive ?? true;
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '小步子标题不能为空');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final controller = ref.read(goalsControllerProvider.notifier);
    try {
      final existing = widget.existing;
      if (existing != null) {
        await controller.updateGoal(existing.id, {
          'title': title,
          'description': _description.text.trim(),
          'allow_proactive': _allowProactive,
        });
      } else {
        await controller.createGoal(
          title: title,
          description: _description.text.trim(),
          parentId: widget.parent?.id,
          allowProactive: _allowProactive,
        );
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '保存失败：$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final editing = widget.existing != null;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              editing ? '编辑小步子' : '新增小步子',
              style: textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('goal-subgoal-title-field'),
              controller: _title,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '小步子',
                hintText: '现在就能做的一小步',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('goal-subgoal-description-field'),
              controller: _description,
              minLines: 2,
              maxLines: 5,
              decoration: const InputDecoration(
                labelText: '补充说明（可选）',
                alignLabelWithHint: true,
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('允许助手主动跟进'),
              value: _allowProactive,
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _allowProactive = value),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  _error!,
                  style: textTheme.labelSmall?.copyWith(color: p.danger),
                ),
              ),
            FilledButton(
              key: const ValueKey('goal-subgoal-save'),
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(editing ? '保存' : '添加'),
            ),
          ],
        ),
      ),
    );
  }
}

class _LogEditSheet extends ConsumerStatefulWidget {
  const _LogEditSheet({required this.log});

  final GoalLog log;

  @override
  ConsumerState<_LogEditSheet> createState() => _LogEditSheetState();
}

class _LogEditSheetState extends ConsumerState<_LogEditSheet> {
  late final TextEditingController _content;
  late String _entryType;
  bool _saving = false;
  String? _error;

  static const _types = [
    ('note', '记录'),
    ('milestone', '小步达成'),
    ('adjustment', '路径调整'),
    ('review', '阶段复盘'),
  ];

  @override
  void initState() {
    super.initState();
    _content = TextEditingController(text: widget.log.contentMd);
    _entryType = widget.log.entryType;
  }

  @override
  void dispose() {
    _content.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final content = _content.text.trim();
    if (content.isEmpty) {
      setState(() => _error = '内容不能为空');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(goalsControllerProvider.notifier).updateGoalLog(
            widget.log.goalId,
            widget.log.id,
            contentMd: content,
            entryType: _entryType,
          );
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '保存失败：$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '编辑动态',
              style: textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('goal-log-edit-field'),
              controller: _content,
              minLines: 3,
              maxLines: 10,
              decoration: const InputDecoration(
                labelText: '内容',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (value, label) in _types)
                  ChoiceChip(
                    label: Text(label),
                    selected: _entryType == value,
                    onSelected: _saving
                        ? null
                        : (_) => setState(() => _entryType = value),
                  ),
              ],
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  _error!,
                  style: textTheme.labelSmall?.copyWith(color: p.danger),
                ),
              ),
            const SizedBox(height: 14),
            FilledButton(
              key: const ValueKey('goal-log-edit-save'),
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }
}
