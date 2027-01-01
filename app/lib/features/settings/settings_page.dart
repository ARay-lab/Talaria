import 'dart:async';
import 'dart:convert';
import 'dart:math' show Random;

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/ui_primitives.dart';
import '../chat/markdown_view.dart';
import 'settings_subpages.dart';

part 'assistant_models.dart';
part 'settings_menu.dart';
part 'management.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key, this.onStatus}) : management = false;
  const SettingsPage.assistant({super.key, required this.onStatus})
    : management = true;
  final bool management;
  final VoidCallback? onStatus;

  String _themeLabel(String mode) => switch (mode) {
    'light' => '浅色',
    'dark' => '深色',
    _ => '自动',
  };

  void _open(BuildContext context, Widget page) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final config = ref.watch(configProvider);
    final chat = ref.watch(chatControllerProvider);
    final prefs = ref.watch(displayPrefs);
    final profile = ref.watch(profileProvider).value;
    final wakeup = ref.watch(wakeupSettingsProvider).value;
    final feedAutonomy = ref.watch(feedAutonomyProvider).value;
    final connectionStatus = ref.watch(serverConnectionStatusProvider);
    final health = ref.watch(serverHealthProvider);

    final displayName = effectiveAssistantName(config, profile);
    final displayAvatar = effectiveAssistantAvatar(config, profile);
    final hostLabel = config.isConfigured
        ? config.baseUrl.replaceFirst(RegExp(r'^https?://'), '')
        : '未配置';
    final statusColor = switch (connectionStatus) {
      ServerConnectionStatus.online => p.success,
      ServerConnectionStatus.degraded => p.warning,
      ServerConnectionStatus.offline => p.textSubtle,
    };
    final model = profile?.model ?? 'hermes-agent';
    final status =
        serverConnectionAnomalyDetail(
          connectionStatus,
          health,
          configured: config.isConfigured,
        ) ??
        serverConnectionTitle(
          connectionStatus,
          configured: config.isConfigured,
        );

    final capabilities = management
        ? _currentData(ref, ref.watch(_capabilities))
        : null;
    final statusLine = !management
        ? '$model · $status'
        : connectionStatus == ServerConnectionStatus.online && chat.streaming
        ? (chat.activity.isEmpty ? '思考中…' : chat.activity)
        : status;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return SettingsScaffold(
      title: management ? '助手配置' : '设置',
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          Container(
            decoration: BoxDecoration(
              color: p.elevated,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: p.hairline),
              boxShadow: p.cardShadow,
            ),
            clipBehavior: Clip.antiAlias,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: const ValueKey('settings-assistant-card'),
                onTap: () => _open(
                  context,
                  management
                      ? const AssistantIdentitySettingsPage()
                      : SettingsPage.assistant(
                          onStatus:
                              onStatus ??
                              () => showModalBottomSheet<void>(
                                context: context,
                                builder: (_) => const AssistantDiagnostics(),
                              ),
                        ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 15,
                  ),
                  child: Row(
                    children: [
                      AssistantAvatar(
                        avatarUrl: displayAvatar,
                        size: 54,
                        thinking: chat.streaming,
                        circular: true,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    displayName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: textTheme.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                StatusDot(
                                  color: statusColor,
                                  size: 7.5,
                                  pulse:
                                      connectionStatus ==
                                      ServerConnectionStatus.online,
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              statusLine,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.bodySmall?.copyWith(
                                color: p.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: p.textSubtle,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 20),

          if (management) ...[
            const _SettingsGroupEyebrow('助手能力'),
            _SettingsMenuCard(
              items: [
                _SettingsMenuEntry(
                  icon: Icons.tune_rounded,
                  iconColor: p.accent,
                  iconBackground: p.accentSoft,
                  title: '模型与推理',
                  value:
                      capabilities?['actions']?['model']?['current'] ??
                      profile?.model,
                  onTap: () => _open(context, const _ModelsPage()),
                ),
                _moduleEntry(
                  ref,
                  context,
                  'skills',
                  '技能',
                  Icons.auto_awesome_outlined,
                ),
                _moduleEntry(
                  ref,
                  context,
                  'connectors',
                  '连接器',
                  Icons.hub_outlined,
                ),
              ],
            ),
          ] else ...[
            _SettingsGroupEyebrow('常规'),
            _SettingsMenuCard(
              items: [
                _SettingsMenuEntry(
                  icon: Icons.hub_outlined,
                  iconColor: p.accent,
                  iconBackground: p.accentSoft,
                  title: '连接',
                  value: hostLabel,
                  onTap: () => _open(context, const ConnectionSettingsPage()),
                ),
                _SettingsMenuEntry(
                  icon: Icons.tune_rounded,
                  iconColor: p.accent,
                  iconBackground: p.accentSoft,
                  title: '通用与外观',
                  value:
                      '${_themeLabel(config.themeMode)} · ${prefs['font'] ?? '标准'}',
                  onTap: () =>
                      _open(context, const GeneralAppearanceSettingsPage()),
                ),
                _SettingsMenuEntry(
                  icon: Icons.notifications_none_rounded,
                  iconColor: p.warning,
                  iconBackground: p.warningSoft,
                  title: '通知与后台',
                  value: prefs['notify'] ?? '仅后台',
                  onTap: () => _open(context, const NotificationSettingsPage()),
                ),
              ],
            ),
          ],
          const SizedBox(height: 18),

          if (management) ...[
            const _SettingsGroupEyebrow('自动化'),
            _SettingsMenuCard(
              items: [
                _moduleEntry(
                  ref,
                  context,
                  'jobs',
                  '定时任务',
                  Icons.schedule_rounded,
                ),
                _SettingsMenuEntry(
                  icon: Icons.wb_twilight_rounded,
                  iconColor: p.accent,
                  iconBackground: p.accentSoft,
                  title: '随机唤醒',
                  value: wakeup?.configured == false
                      ? '服务端未配置'
                      : wakeup?.config.summaryLabel ?? '—',
                  onTap: () => _open(context, const WakeupSettingsPage()),
                ),
                _SettingsMenuEntry(
                  icon: Icons.auto_awesome_outlined,
                  iconColor: p.success,
                  iconBackground: p.successSoft,
                  title: '动态自主生成',
                  value: feedAutonomy?.summaryLabel ?? '—',
                  onTap: () => _open(context, const FeedAutonomySettingsPage()),
                ),
              ],
            ),
            const SizedBox(height: 18),

            const _SettingsGroupEyebrow('系统'),
            _SettingsMenuCard(
              items: [
                _SettingsMenuEntry(
                  icon: Icons.info_outline_rounded,
                  iconColor: statusColor,
                  iconBackground: p.surfaceSoft,
                  title: '运行状态',
                  value: status,
                  onTap: onStatus!,
                ),
              ],
            ),
          ] else
            _SettingsMenuCard(
              items: [
                _SettingsMenuEntry(
                  icon: Icons.info_outline_rounded,
                  iconColor: p.textMuted,
                  iconBackground: p.surfaceSoft,
                  title: '关于 Talaria',
                  onTap: () => _open(context, const AboutSettingsPage()),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
