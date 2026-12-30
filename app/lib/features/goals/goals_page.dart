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

Future<GoalItem?> showGoalCreateSheet(
  BuildContext context, {
  VoidCallback? onOpenChat,
}) {
  return showModalBottomSheet<GoalItem>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.talaria.elevated,
    builder: (_) => GoalCreateSheet(onOpenChat: onOpenChat),
  );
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

  void _createManually() {
    unawaited(
      showGoalCreateSheet(context, onOpenChat: widget.onOpenChat),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(goalsControllerProvider);
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final items = state.items;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final topPad = widget.topContentPadding;

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(16, topPad, 16, 8),
          child: Center(
            child: SegmentedPill<String>(
              options: const [('active', '进行中'), ('completed', '已完成')],
              value: state.filter,
              compact: true,
              onChanged: (value) {
                unawaited(
                  ref.read(goalsControllerProvider.notifier).setFilter(value),
                );
              },
            ),
          ),
        ),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: RefreshIndicator(
                  edgeOffset: topPad,
                  onRefresh: () =>
                      ref.read(goalsControllerProvider.notifier).refresh(),
                  child: items.isEmpty
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: EdgeInsets.fromLTRB(
                            28,
                            40,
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
                                completed: state.filter == 'completed',
                                onCreate: _createManually,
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
                            6,
                            16,
                            24 + bottomInset,
                          ),
                          itemCount: items.length,
                          itemBuilder: (context, index) {
                            final item = items[index];
                            return _GoalCard(
                              key: ValueKey('goal-card-${item.id}'),
                              item: item,
                              onTap: () => unawaited(_openDetail(item)),
                            );
                          },
                        ),
                ),
              ),
              if (state.error != null)
                Positioned(
                  top: 4,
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
          ),
        ),
      ],
    );
  }
}

class _GoalsEmptyState extends StatelessWidget {
  const _GoalsEmptyState({
    required this.completed,
    required this.onCreate,
    required this.onChatCreate,
  });

  final bool completed;
  final VoidCallback onCreate;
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
            completed ? Icons.check_circle_outline_rounded : Icons.flag_outlined,
            size: 27,
            color: p.textSubtle,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          completed ? '还没有完成的目标' : '还没有进行中的目标',
          textAlign: TextAlign.center,
          style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        Text(
          completed
              ? '完成的目标会安静地留在这里，随时回看走过的路。'
              : '按主题长期维护的上下文，不用急着拆成待办。从一个想法开始就好。',
          textAlign: TextAlign.center,
          style: textTheme.bodySmall?.copyWith(
            color: p.textMuted,
            height: 1.6,
          ),
        ),
        if (!completed) ...[
          const SizedBox(height: 22),
          FilledButton.tonalIcon(
            onPressed: onCreate,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('手动创建'),
          ),
          const SizedBox(height: 10),
          TextButton.icon(
            onPressed: onChatCreate,
            icon: const Icon(Icons.auto_awesome_rounded, size: 17),
            label: const Text('和助手聊着建'),
          ),
        ],
      ],
    );
  }
}

class _GoalCard extends StatelessWidget {
  const _GoalCard({super.key, required this.item, required this.onTap});

  final GoalItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final preview = goalMarkdownPreview(item.description, maxLength: 90);
    final latest = item.latestLog;
    final previewStep = item.subgoals.isNotEmpty
        ? item.subgoals
            .map((sub) => '${sub.isCompleted ? '✓ ' : ''}${sub.title}')
            .join(' · ')
        : '';
    final activityTime = latest?.createdAt ?? item.sortedActivityAt;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: p.elevated,
        borderRadius: BorderRadius.circular(24),
        boxShadow: p.cardShadow,
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(24),
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: StatusDot(
                        color: item.isCompleted ? p.success : p.accent,
                        size: 7,
                        useBrandGradient: item.isActive,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          height: 1.3,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      formatGoalRelativeTime(activityTime),
                      style: textTheme.labelSmall?.copyWith(
                        color: p.textSubtle,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                if (!item.allowProactive || item.isCompleted) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (!item.allowProactive)
                        _SmallBadge(
                          icon: Icons.notifications_off_outlined,
                          label: '静音跟进',
                          color: p.textSubtle,
                          background: p.surfaceSoft,
                        ),
                      if (item.isCompleted)
                        _SmallBadge(
                          icon: Icons.check_circle_outline_rounded,
                          label: '已完成',
                          color: p.success,
                          background: p.successSoft,
                        ),
                    ],
                  ),
                ],
                if (preview.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    preview,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(
                      color: p.textMuted,
                      height: 1.5,
                    ),
                  ),
                ],
                if (item.subgoals.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: p.surfaceSoft,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.stairs_outlined,
                          size: 15,
                          color: p.textSubtle,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            previewStep,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.labelSmall?.copyWith(
                              color: p.textMuted,
                              height: 1.4,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${item.completedSubgoalCount}/${item.subgoals.length}',
                          style: textTheme.labelSmall?.copyWith(
                            color: p.textSubtle,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Divider(color: p.hairline, height: 1),
                const SizedBox(height: 10),
                if (latest != null)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        latest.isAgent
                            ? Icons.auto_awesome_rounded
                            : Icons.edit_note_rounded,
                        size: 15,
                        color: latest.isAgent ? p.accent : p.textSubtle,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          '${latest.authorLabel}：${goalMarkdownPreview(latest.contentMd, maxLength: 80)}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(
                            color: p.textMuted,
                            height: 1.45,
                          ),
                        ),
                      ),
                    ],
                  )
                else
                  Row(
                    children: [
                      Icon(
                        Icons.notes_rounded,
                        size: 15,
                        color: p.textSubtle,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          '还没有动态，点进去记一笔',
                          style: textTheme.bodySmall?.copyWith(
                            color: p.textSubtle,
                          ),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SmallBadge extends StatelessWidget {
  const _SmallBadge({
    required this.icon,
    required this.label,
    required this.color,
    required this.background,
  });

  final IconData icon;
  final String label;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                  fontSize: 10.5,
                ),
          ),
        ],
      ),
    );
  }
}

class GoalCreateSheet extends ConsumerStatefulWidget {
  const GoalCreateSheet({super.key, this.onOpenChat});

  final VoidCallback? onOpenChat;

  @override
  ConsumerState<GoalCreateSheet> createState() => _GoalCreateSheetState();
}

class _GoalCreateSheetState extends ConsumerState<GoalCreateSheet> {
  final _title = TextEditingController();
  final _description = TextEditingController();
  bool _allowProactive = true;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  void _chatCreate() {
    final onOpenChat = widget.onOpenChat;
    Navigator.of(context).pop();
    ref.read(draftProvider.notifier).set('我想聊聊一个新目标：');
    onOpenChat?.call();
  }

  Future<void> _submit() async {
    if (_saving) return;
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '先写下目标标题，或者和助手聊聊');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final goal = await ref
          .read(goalsControllerProvider.notifier)
          .createGoal(
            title: title,
            description: _description.text.trim(),
            allowProactive: _allowProactive,
          );
      if (!mounted) return;
      Navigator.of(context).pop(goal);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '创建失败：$e';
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
        6,
        20,
        MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '新建目标',
                    style: textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '取消',
                  onPressed: _saving ? null : () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close_rounded, color: p.textSubtle, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(18),
              child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: _saving ? null : _chatCreate,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: p.accentSoft,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.auto_awesome_rounded, size: 18, color: p.accent),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '和助手聊着建',
                              style: textTheme.labelLarge?.copyWith(
                                color: p.accent,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '说不清也没关系，聊着聊着就成形了',
                              style: textTheme.labelSmall?.copyWith(
                                color: p.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded, size: 18, color: p.accent),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('goal-title-field'),
              controller: _title,
              autofocus: true,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: '目标标题',
                hintText: '比如：长期保持精力稳定',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('goal-description-field'),
              controller: _description,
              minLines: 3,
              maxLines: 6,
              decoration: const InputDecoration(
                labelText: '想法 / 初心与当前路径',
                hintText: '为什么想做、现在打算怎么走，都可以慢慢写…',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('允许助手主动跟进'),
              subtitle: const Text('仅在随机唤醒窗口里，合适时温和问候，不强制打卡'),
              value: _allowProactive,
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _allowProactive = value),
            ),
            if (_error != null) ...[
              const SizedBox(height: 6),
              Text(
                _error!,
                style: textTheme.labelSmall?.copyWith(color: p.danger),
              ),
            ],
            const SizedBox(height: 14),
            FilledButton(
              key: const ValueKey('goal-create-submit'),
              onPressed: _saving ? null : _submit,
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('创建'),
            ),
          ],
        ),
      ),
    );
  }
}
