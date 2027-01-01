part of 'settings_page.dart';

enum _SkillFilterMode { all, enabled, disabled }

class _SkillsSection extends StatelessWidget {
  const _SkillsSection({
    required this.data,
    required this.busy,
    required this.query,
    required this.filterMode,
    required this.onQueryChanged,
    required this.onFilterModeChanged,
    required this.onOpenSkill,
  });

  final Map data;
  final Set<String> busy;
  final String query;
  final _SkillFilterMode filterMode;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<_SkillFilterMode> onFilterModeChanged;
  final ValueChanged<Map> onOpenSkill;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final allRows = (data['items'] as List).cast<Map>();
    final enabledCount = allRows.where((r) => r['enabled'] == true).length;
    final filtered = allRows.where((row) {
      if (filterMode == _SkillFilterMode.enabled && row['enabled'] != true) {
        return false;
      }
      if (filterMode == _SkillFilterMode.disabled && row['enabled'] == true) {
        return false;
      }
      if (query.isEmpty) return true;
      return '${row["name"]} ${row["description"] ?? ""}'
          .toLowerCase()
          .contains(query);
    }).toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          decoration: const InputDecoration(
            hintText: '搜索技能名称或说明',
            prefixIcon: Icon(Icons.search_rounded, size: 20),
          ),
          onChanged: (v) => onQueryChanged(v.trim().toLowerCase()),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Flexible(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SegmentedPill<_SkillFilterMode>(
                  compact: true,
                  value: filterMode,
                  options: [
                    (_SkillFilterMode.all, '全部 (${allRows.length})'),
                    (_SkillFilterMode.enabled, '已启用 ($enabledCount)'),
                    (
                      _SkillFilterMode.disabled,
                      '已停用 (${allRows.length - enabledCount})',
                    ),
                  ],
                  onChanged: onFilterModeChanged,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 32, bottom: 16),
            child: TalariaEmptyState(
              icon: query.isNotEmpty
                  ? Icons.search_off_rounded
                  : Icons.auto_awesome_outlined,
              title: query.isNotEmpty ? '没有匹配的技能' : '暂无技能',
              subtitle: query.isNotEmpty ? '试试其他关键词或切换筛选状态' : '当前实例暂无可用技能',
            ),
          )
        else
          TalariaSurfaceCard(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < filtered.length; i++) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      thickness: 1,
                      indent: 16,
                      endIndent: 16,
                      color: p.hairline,
                    ),
                  _SkillListRow(
                    row: filtered[i],
                    busy: busy.contains(filtered[i]['id']),
                    onTap: () => onOpenSkill(filtered[i]),
                    textTheme: textTheme,
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _SkillListRow extends StatelessWidget {
  const _SkillListRow({
    required this.row,
    required this.busy,
    required this.onTap,
    required this.textTheme,
  });

  final Map row;
  final bool busy;
  final VoidCallback onTap;
  final TextTheme textTheme;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final enabled = row['enabled'] == true;
    final desc = '${row['description'] ?? ''}'.trim();

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: busy ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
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
                    if (desc.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        desc,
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
                  label: enabled ? '已启用' : '已停用',
                  color: enabled ? p.success : p.textSubtle,
                  background: enabled ? p.successSoft : p.surfaceSoft,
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

class _SkillDetailPage extends StatelessWidget {
  const _SkillDetailPage({
    required this.row,
    required this.content,
    required this.readonly,
  });

  final Map row;
  final String content;
  final bool readonly;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final enabled = row['enabled'] == true;
    final desc = '${row['description'] ?? ''}'.trim();
    final reason = row['reason'] as String?;

    return SettingsScaffold(
      title: '${row['name'] ?? '技能详情'}',
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          4,
          16,
          36 + MediaQuery.viewPaddingOf(context).bottom,
        ),
        children: [
          TalariaSurfaceCard(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _AssistantBadge(
                      label: '来源 · ${row["source"] ?? "未知"}',
                      color: p.accent,
                      background: p.accentSoft,
                    ),
                    const Spacer(),
                    _AssistantBadge(
                      label: enabled ? '已启用' : '已停用',
                      color: enabled ? p.success : p.textSubtle,
                      background: enabled ? p.successSoft : p.surfaceSoft,
                    ),
                  ],
                ),
                if (desc.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    desc,
                    style: textTheme.bodySmall?.copyWith(
                      color: p.textMuted,
                      height: 1.5,
                    ),
                  ),
                ],
                if (reason != null && reason.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: p.warningSoft,
                      borderRadius: BorderRadius.circular(TalariaRadii.sm),
                    ),
                    child: Text(
                      reason,
                      style: textTheme.bodySmall?.copyWith(color: p.warning),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Divider(height: 1, color: p.hairline),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '启用技能',
                    style: textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  value: enabled,
                  onChanged: readonly || reason != null
                      ? null
                      : (v) => Navigator.pop(context, v),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          TalariaSectionCard(
            title: '技能文档',
            children: [
              MarkdownView(content, selectable: true),
            ],
          ),
        ],
      ),
    );
  }
}
