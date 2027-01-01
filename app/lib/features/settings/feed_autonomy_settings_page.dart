import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/error_format.dart';
import '../../core/formatting/formatters.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../design_system/design_system.dart';
import 'settings_scaffold.dart';

final feedAutonomyProvider = FutureProvider<FeedAutonomyData?>((ref) async {
  final api = ref.watch(apiProvider);
  if (api == null) return null;
  try {
    return await api.getFeedAutonomy();
  } on TalariaApiException {
    return null;
  }
});

/// Subpage: zero-maintenance Feed autonomy switch, run history and taste memory.
class FeedAutonomySettingsPage extends ConsumerStatefulWidget {
  const FeedAutonomySettingsPage({super.key});

  @override
  ConsumerState<FeedAutonomySettingsPage> createState() =>
      _FeedAutonomySettingsPageState();
}

class _FeedAutonomySettingsPageState
    extends ConsumerState<FeedAutonomySettingsPage> {
  FeedAutonomyData? _data;
  bool _loading = true;
  bool _saving = false;
  bool _clearing = false;
  bool _runsExpanded = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _load() async {
    final api = ref.read(apiProvider);
    if (api == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '尚未配置服务器连接';
        });
      }
      return;
    }
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final data = await api.getFeedAutonomy();
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = formatUserError(e, prefix: '加载动态自主生成设置失败');
        });
      }
    }
  }

  Future<void> _setEnabled(bool value) async {
    if (_saving || _data == null) return;
    final api = ref.read(apiProvider);
    if (api == null) {
      _toast('尚未配置服务器连接');
      return;
    }
    final previous = _data!;
    setState(() {
      _saving = true;
      _data = previous.copyWith(enabled: value);
    });
    try {
      final updated = await api.patchFeedAutonomy(enabled: value);
      if (!mounted) return;
      setState(() => _data = updated);
      ref.invalidate(feedAutonomyProvider);
    } catch (e) {
      if (!mounted) return;
      setState(() => _data = previous);
      _toast(formatUserError(e, prefix: '保存失败'));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _clearPreferences() async {
    if (_clearing) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空动态口味偏好？'),
        content: const Text('将清除偏好主题、屏蔽主题和风格说明，之后会重新从日常反馈中学习。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final api = ref.read(apiProvider);
    if (api == null) {
      _toast('尚未配置服务器连接');
      return;
    }
    setState(() => _clearing = true);
    try {
      final cleared = await api.deleteFeedPreferences();
      if (!mounted) return;
      setState(() {
        _data = (_data ?? const FeedAutonomyData()).copyWith(preferences: cleared);
      });
      ref.invalidate(feedAutonomyProvider);
      _toast('已清空动态口味偏好');
    } catch (e) {
      _toast(formatUserError(e, prefix: '清空失败'));
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  Widget _buildBody(BuildContext context, double bottomInset) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final padding = EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset);
    if (_loading && _data == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final data = _data;
    if (data == null) {
      return ListView(
        padding: padding,
        children: [
          TalariaSectionCard(
            title: '无法加载',
            children: [
              if (_error != null)
                Text(
                  _error!,
                  style: textTheme.bodySmall?.copyWith(color: p.danger, height: 1.4),
                ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _loading ? null : _load,
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('重试'),
              ),
            ],
          ),
        ],
      );
    }
    final prefs = data.preferences;
    final runs = data.recentRuns;
    return ListView(
      padding: padding,
      children: [
        TalariaSectionCard(
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '自动生成动态',
                        style: textTheme.bodyMedium?.copyWith(
                          fontSize: 14.5,
                          color: p.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '静默生成，永不弹通知；无需手动调参或维护口味',
                        style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
                      ),
                    ],
                  ),
                ),
                Switch(
                  key: const ValueKey('feed-autonomy-switch'),
                  value: data.enabled,
                  onChanged: _saving ? null : _setEnabled,
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 18),
        TalariaSectionCard(
          title: '当前助手记住的动态口味',
          children: [
            if (prefs.isEmpty)
              Text(
                '通过日常点赞、不感兴趣或在对话中告诉助手即可自动调整',
                style: textTheme.bodySmall?.copyWith(
                  color: p.textMuted,
                  height: 1.5,
                ),
              )
            else ...[
              if (prefs.boostTopics.isNotEmpty) ...[
                _AutonomyPreferenceSection(
                  label: '偏好主题',
                  topics: prefs.boostTopics,
                  color: p.accent,
                  background: p.accentSoft,
                ),
                const SizedBox(height: 12),
              ],
              if (prefs.mutedTopics.isNotEmpty) ...[
                _AutonomyPreferenceSection(
                  label: '屏蔽主题',
                  topics: prefs.mutedTopics,
                  color: p.textMuted,
                  background: p.surfaceSoft,
                ),
                const SizedBox(height: 12),
              ],
              if (prefs.styleNotes.trim().isNotEmpty) ...[
                Text(
                  '风格说明',
                  style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
                ),
                const SizedBox(height: 4),
                Text(
                  prefs.styleNotes,
                  style: textTheme.bodySmall?.copyWith(
                    color: p.textPrimary,
                    height: 1.45,
                  ),
                ),
              ],
            ],
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: const ValueKey('feed-autonomy-clear-preferences'),
                style: TextButton.styleFrom(
                  foregroundColor: prefs.isEmpty ? p.textSubtle : p.textMuted,
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: prefs.isEmpty || _clearing ? null : _clearPreferences,
                icon: _clearing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.delete_outline_rounded, size: 16),
                label: const Text('清空偏好'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        TalariaCollapsibleCard(
          toggleKey: const ValueKey('feed-autonomy-runs-toggle'),
          icon: Icons.history_rounded,
          title: '最近运行记录',
          expanded: _runsExpanded,
          onToggle: () => setState(() => _runsExpanded = !_runsExpanded),
          children: [
            if (runs.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  '暂无运行记录',
                  style: textTheme.bodySmall?.copyWith(color: p.textSubtle),
                ),
              )
            else
              for (var i = 0; i < runs.take(12).length; i++) ...[
                if (i > 0) Divider(height: 18, color: p.hairline),
                Row(
                  key: ValueKey('feed-autonomy-run-${runs[i].runId}'),
                  children: [
                    Expanded(
                      child: Text(
                        runs[i].outcomeLabel,
                        style: textTheme.bodySmall?.copyWith(
                          color: p.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      formatShortIsoTime(runs[i].startedAt),
                      style: textTheme.labelSmall?.copyWith(
                        color: p.textSubtle,
                      ),
                    ),
                  ],
                ),
              ],
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    return SettingsScaffold(
      title: '动态自主生成',
      body: _buildBody(context, bottomInset),
    );
  }
}

class _AutonomyPreferenceSection extends StatelessWidget {
  const _AutonomyPreferenceSection({
    required this.label,
    required this.topics,
    required this.color,
    required this.background,
  });

  final String label;
  final List<String> topics;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: textTheme.labelSmall?.copyWith(color: color)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final topic in topics)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: background,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  topic,
                  style: textTheme.labelSmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
