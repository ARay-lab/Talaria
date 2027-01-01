part of 'settings_page.dart';

class _JobsSection extends StatelessWidget {
  const _JobsSection({
    required this.data,
    required this.busy,
    required this.onCreate,
    required this.onOpenJob,
  });

  final Map data;
  final Set<String> busy;
  final VoidCallback onCreate;
  final ValueChanged<Map> onOpenJob;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final items = (data['items'] as List).cast<Map>();
    final canCreate = data['readonly'] == false;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (data['scheduler'] != true)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: TalariaFloatingBanner(
              info: true,
              message: data['scheduler'] == false
                  ? '调度器未就绪，任务暂时无法执行'
                  : '调度器状态未知',
            ),
          ),
        if (canCreate)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                onPressed: busy.contains('new') ? null : onCreate,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(busy.contains('new') ? '正在保存…' : '新建定时任务'),
              ),
            ),
          ),
        if (items.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 32, bottom: 16),
            child: TalariaEmptyState(
              icon: Icons.schedule_rounded,
              title: '暂无定时任务',
              subtitle: '点击上方按钮创建周期提醒或自动巡检任务',
            ),
          )
        else
          TalariaSurfaceCard(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      indent: 16,
                      endIndent: 16,
                      color: p.hairline,
                    ),
                  _JobListRow(
                    row: items[i],
                    busy: busy.contains(items[i]['id']),
                    onTap: () => onOpenJob(items[i]),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _JobListRow extends StatelessWidget {
  const _JobListRow({
    required this.row,
    required this.busy,
    required this.onTap,
  });

  final Map row;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final running = row['running'] == true;
    final queued = row['manual_run_at'] != null;
    final enabled = row['enabled'] == true;
    final schedule = '${row['schedule_display'] ?? ''}'.trim();

    final (statusLabel, statusColor, statusBg) = running
        ? ('运行中', p.accent, p.accentSoft)
        : queued
            ? ('已提交', p.accent, p.accentSoft)
            : enabled
                ? ('已启用', p.success, p.successSoft)
                : ('已暂停', p.textSubtle, p.surfaceSoft);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: busy ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${row['name'] ?? row['id']}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodyMedium?.copyWith(
                        fontSize: 15,
                        color: p.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (schedule.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        schedule,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(
                          color: p.textSubtle,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (busy)
                const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                _AssistantBadge(
                  label: statusLabel,
                  color: statusColor,
                  background: statusBg,
                  pulseDot: running,
                ),
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, size: 18, color: p.textSubtle),
            ],
          ),
        ),
      ),
    );
  }
}

Future<String?> _showJobDetailSheet(
  BuildContext context, {
  required Map row,
  required bool allowed,
  required Map<String, String> actions,
}) {
  return showModalBottomSheet<String>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (ctx) {
      final p = ctx.talaria;
      final textTheme = Theme.of(ctx).textTheme;
      final enabled = row['enabled'] == true;
      final running = row['running'] == true;
      IconData iconFor(String key) => switch (key) {
            'runs' => Icons.history_rounded,
            'update' => Icons.edit_outlined,
            'pause' => Icons.pause_circle_outline_rounded,
            'resume' => Icons.play_circle_outline_rounded,
            'trigger' => Icons.bolt_rounded,
            'cancel' => Icons.stop_circle_outlined,
            'delete' => Icons.delete_outline_rounded,
            _ => Icons.chevron_right_rounded,
          };

      return FractionallySizedBox(
        heightFactor: 0.82,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${row['name'] ?? row['id']}',
                    style: textTheme.titleLarge,
                  ),
                ),
                const SizedBox(width: 8),
                _AssistantBadge(
                  label: running
                      ? '运行中'
                      : enabled
                          ? '已启用'
                          : '已暂停',
                  color: running
                      ? p.accent
                      : enabled
                          ? p.success
                          : p.textSubtle,
                  background: running
                      ? p.accentSoft
                      : enabled
                          ? p.successSoft
                          : p.surfaceSoft,
                  pulseDot: running,
                ),
              ],
            ),
            if (row['prompt'] != null && '${row['prompt']}'.trim().isNotEmpty) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: p.surfaceSoft,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  '${row['prompt']}',
                  style: textTheme.bodySmall?.copyWith(
                    color: p.textPrimary,
                    height: 1.5,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: p.surfaceSoft,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                children: [
                  if (row['schedule_display'] != null)
                    _DetailMetaRow('周期', '${row['schedule_display']}'),
                  _DetailMetaRow('时区', '${row['timezone'] ?? 'Hermes 本地'}'),
                  if (row['delivery'] != null)
                    _DetailMetaRow('投递', '${row['delivery']}'),
                  _DetailMetaRow('下次', '${row['next_run_at'] ?? '未安排'}'),
                  _DetailMetaRow(
                    '上次',
                    '${row['last_run_at'] ?? '暂无'} ${row['last_status'] ?? ''}'
                        .trim(),
                  ),
                  if (row['manual_run_at'] != null)
                    const _DetailMetaRow('手动执行', '已提交，等待执行'),
                  if (!allowed)
                    const _DetailMetaRow('权限', '只读 · 受限任务或服务端只读'),
                ],
              ),
            ),
            const SizedBox(height: 16),
            TalariaSurfaceCard(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < actions.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        indent: 52,
                        endIndent: 16,
                        color: p.hairline,
                      ),
                    () {
                      final entry = actions.entries.elementAt(i);
                      final danger = entry.key == 'delete' || entry.key == 'cancel';
                      final fg = danger ? p.danger : p.textPrimary;
                      return Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => Navigator.pop(ctx, entry.key),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 13,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  iconFor(entry.key),
                                  size: 19,
                                  color: danger ? p.danger : p.accent,
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Text(
                                    entry.value,
                                    style: textTheme.bodyMedium?.copyWith(
                                      fontSize: 15,
                                      color: fg,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 18,
                                  color: p.textSubtle,
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    }(),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

Future<void> _showJobRunsSheet(BuildContext context, List runs) {
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (ctx) {
      final p = ctx.talaria;
      final textTheme = Theme.of(ctx).textTheme;
      return FractionallySizedBox(
        heightFactor: 0.72,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text('运行记录', style: textTheme.titleLarge),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(ctx),
                    icon: Icon(Icons.close_rounded, color: p.textSubtle),
                  ),
                ],
              ),
            ),
            Expanded(
              child: runs.isEmpty
                  ? const Center(
                      child: TalariaEmptyState(
                        icon: Icons.history_rounded,
                        title: '暂无运行记录',
                        subtitle: '任务执行后会在这里记录每次结果',
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                      itemCount: runs.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (_, index) {
                        final r = runs[index] as Map;
                        final status = '${r['status'] ?? ''}'.trim();
                        final failed = status.contains('fail') ||
                            status.contains('error') ||
                            status.contains('失败');
                        return Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: p.surfaceSoft,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '${r['title'] ?? '执行记录'}',
                                      style: textTheme.titleSmall?.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  if (status.isNotEmpty)
                                    _AssistantBadge(
                                      label: status,
                                      color: failed ? p.danger : p.success,
                                      background:
                                          failed ? p.dangerSoft : p.successSoft,
                                    ),
                                ],
                              ),
                              if (r['started_at'] != null) ...[
                                const SizedBox(height: 4),
                                Text(
                                  '${r['started_at']}',
                                  style: textTheme.labelSmall?.copyWith(
                                    color: p.textSubtle,
                                  ),
                                ),
                              ],
                              if (r['preview'] != null &&
                                  '${r['preview']}'.trim().isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Text(
                                  '${r['preview']}',
                                  style: textTheme.bodySmall?.copyWith(
                                    color: p.textPrimary,
                                    height: 1.45,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      );
    },
  );
}

class _JobForm extends StatefulWidget {
  const _JobForm(this.row, this.preview);
  final Future<String?> Function(String) preview;
  final Map? row;
  @override
  State<_JobForm> createState() => _JobFormState();
}

class _JobFormState extends State<_JobForm> {
  final key = GlobalKey<FormState>();
  final changes = <String, dynamic>{};
  final TextEditingController _scheduleController = TextEditingController();
  String mode = 'Cron';
  int day = 1;
  bool checking = false;

  @override
  void dispose() {
    _scheduleController.dispose();
    super.dispose();
  }

  Future<void> _pickClockTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.now(),
    );
    if (picked == null || !mounted) return;
    final formatted =
        '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    _scheduleController.text = formatted;
    setState(() => changes['schedule'] = formatted);
  }

  Future<void> submit() async {
    if (!key.currentState!.validate()) return;
    final payload = Map<String, dynamic>.of(changes);
    final time = payload['schedule'];
    if (time != null) {
      if (mode == '每天' || mode == '每周') {
        final parts = time.split(':');
        payload['schedule'] =
            '${int.parse(parts[1])} ${int.parse(parts[0])} * * ${mode == "每天" ? "*" : day % 7}';
      }
      setState(() => checking = true);
      final next = await widget.preview(payload['schedule']);
      if (!mounted) return;
      setState(() => checking = false);
      if (next == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未能预览下次执行时间，请检查周期或连接')),
        );
        return;
      }
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('确认执行时间'),
          content: Text(
            '下次执行 · $next\n调度时区 · ${widget.row?["timezone"] ?? "Hermes 本地"}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('继续编辑'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认'),
            ),
          ],
        ),
      );
      if (!mounted || ok != true) return;
    }
    Navigator.pop(context, payload);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final row = widget.row;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final scheduleLabel = switch (mode) {
      '每天' || '每周' => '时间 HH:mm',
      '一次' => '日期时间 YYYY-MM-DDTHH:mm',
      _ => 'Cron（分 时 日 月 星期）',
    };

    return SettingsScaffold(
      title: row == null ? '新建定时任务' : '编辑任务',
      dirty: changes.isNotEmpty,
      bottomBar: changes.isEmpty
          ? null
          : Container(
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
                    child: FilledButton(
                      onPressed: checking ? null : submit,
                      child: Text(checking ? '正在核对…' : '保存'),
                    ),
                  ),
                ),
              ),
            ),
      body: AbsorbPointer(
        absorbing: checking,
        child: Form(
          key: key,
          child: ListView(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
            children: [
              TalariaSectionCard(
                title: '任务信息',
                children: [
                  TextFormField(
                    key: const ValueKey('name'),
                    initialValue: row?['name'] as String?,
                    decoration: const InputDecoration(labelText: '名称'),
                    onChanged: (v) => setState(() {
                      if (v.trim() == (row?['name'] ?? '')) {
                        changes.remove('name');
                      } else {
                        changes['name'] = v.trim();
                      }
                    }),
                    validator: (v) =>
                        v == null || v.trim().isEmpty ? '请填写' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const ValueKey('prompt'),
                    maxLines: 5,
                    initialValue: row?['prompt'] as String?,
                    decoration: const InputDecoration(labelText: '任务内容'),
                    onChanged: (v) => setState(() {
                      if (v.trim() == (row?['prompt'] ?? '')) {
                        changes.remove('prompt');
                      } else {
                        changes['prompt'] = v.trim();
                      }
                    }),
                    validator: (v) =>
                        v == null || v.trim().isEmpty ? '请填写' : null,
                  ),
                ],
              ),
              const SizedBox(height: 18),
              TalariaSectionCard(
                title: '执行计划',
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SegmentedPill<String>(
                      compact: true,
                      value: mode,
                      options: const [
                        ('一次', '一次'),
                        ('每天', '每天'),
                        ('每周', '每周'),
                        ('Cron', 'Cron'),
                      ],
                      onChanged: (v) => setState(() {
                        mode = v;
                        _scheduleController.clear();
                        changes['schedule'] = '';
                      }),
                    ),
                  ),
                  if (mode == '每周') ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (var i = 1; i <= 7; i++)
                          ChoiceChip(
                            label: Text('周${"一二三四五六日"[i - 1]}'),
                            selected: day == i,
                            showCheckmark: false,
                            selectedColor: p.accentSoft,
                            backgroundColor: p.surfaceSoft,
                            side: BorderSide(
                              color: day == i ? p.accent : Colors.transparent,
                            ),
                            labelStyle: textTheme.labelMedium?.copyWith(
                              color: day == i ? p.accent : p.textMuted,
                              fontWeight: day == i
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                            onSelected: (_) => setState(() => day = i),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextFormField(
                    key: ValueKey(mode),
                    controller: _scheduleController,
                    decoration: InputDecoration(
                      labelText: scheduleLabel,
                      hintText: row?['schedule_display'] as String?,
                      suffixIcon: (mode == '每天' || mode == '每周')
                          ? IconButton(
                              tooltip: '选择时间',
                              icon: Icon(
                                Icons.schedule_rounded,
                                color: p.accent,
                              ),
                              onPressed: _pickClockTime,
                            )
                          : null,
                    ),
                    onChanged: (v) => setState(() {
                      if (v.trim() == (row?['schedule'] ?? '')) {
                        changes.remove('schedule');
                      } else {
                        changes['schedule'] = v.trim();
                      }
                    }),
                    validator: (v) {
                      if (row != null && !changes.containsKey('schedule')) {
                        return null;
                      }
                      if (v == null || v.trim().isEmpty) return '请填写';
                      if ((mode == '每天' || mode == '每周') &&
                          !RegExp(r'^([01]\d|2[0-3]):[0-5]\d$')
                              .hasMatch(v.trim())) {
                        return '请输入有效时间';
                      }
                      return null;
                    },
                  ),
                ],
              ),
              if (row == null) ...[
                const SizedBox(height: 18),
                TalariaSectionCard(
                  title: '投递方式',
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 6,
                  ),
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '投递至 Talaria 主对话',
                        style: textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        '关闭时仅在 Hermes 本地保存',
                        style: textTheme.bodySmall?.copyWith(
                          color: p.textSubtle,
                        ),
                      ),
                      value: changes['chat'] == true,
                      onChanged: (v) => setState(() => changes['chat'] = v),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
