import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/ui_primitives.dart';
import 'settings_subpages.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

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
    final statusLine = switch (connectionStatus) {
      ServerConnectionStatus.online => '$model · 在线 · ${hermesHealthLabel(health)}',
      ServerConnectionStatus.degraded => '$model · ${hermesHealthLabel(health)}',
      ServerConnectionStatus.offline =>
        config.isConfigured ? 'Talaria Server 未连接' : '未配置',
    };
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return SettingsScaffold(
      title: '设置',
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          // Unified clickable circular assistant header card -> AssistantIdentitySettingsPage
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
                onTap: () => _open(context, const AssistantIdentitySettingsPage()),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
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
                                  pulse: connectionStatus == ServerConnectionStatus.online,
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              statusLine,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.bodySmall?.copyWith(color: p.textMuted),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(Icons.chevron_right_rounded, size: 20, color: p.textSubtle),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 20),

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
                value: '${_themeLabel(config.themeMode)} · ${prefs['font'] ?? '标准'}',
                onTap: () => _open(context, const GeneralAppearanceSettingsPage()),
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
          const SizedBox(height: 18),

          _SettingsGroupEyebrow('主动与智能'),
          _SettingsMenuCard(
            items: [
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

class _SettingsGroupEyebrow extends StatelessWidget {
  const _SettingsGroupEyebrow(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 7),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              fontSize: 12,
              color: p.textSubtle,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.4,
            ),
      ),
    );
  }
}

class _SettingsMenuEntry {
  const _SettingsMenuEntry({
    required this.icon,
    required this.iconColor,
    required this.iconBackground,
    required this.title,
    required this.onTap,
    this.value,
  });

  final IconData icon;
  final Color iconColor;
  final Color iconBackground;
  final String title;
  final String? value;
  final VoidCallback onTap;
}

class _SettingsMenuCard extends StatelessWidget {
  const _SettingsMenuCard({required this.items});

  final List<_SettingsMenuEntry> items;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      decoration: BoxDecoration(
        color: p.elevated,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: p.hairline),
        boxShadow: p.cardShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1,
                indent: 62,
                endIndent: 16,
                color: p.hairline,
              ),
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: items[i].onTap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                  child: Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: items[i].iconBackground,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        alignment: Alignment.center,
                        child: Icon(items[i].icon, size: 18, color: items[i].iconColor),
                      ),
                      const SizedBox(width: 14),
                      Text(
                        items[i].title,
                        style: textTheme.bodyMedium?.copyWith(
                          fontSize: 15,
                          color: p.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: items[i].value != null && items[i].value!.isNotEmpty
                            ? Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: Text(
                                  items[i].value!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.right,
                                  style: textTheme.bodySmall?.copyWith(color: p.textSubtle),
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                      Icon(Icons.chevron_right_rounded, size: 19, color: p.textSubtle),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
