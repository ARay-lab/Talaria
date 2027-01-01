import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/config.dart';
import '../core/models.dart'
    show
        ProfileInfo,
        ServerConnectionStatus,
        hermesHealthLabel,
        serverConnectionAnomalyDetail,
        serverConnectionTitle;
import '../core/providers.dart';
import '../design_system/design_system.dart';
import '../features/settings/settings_page.dart' show AssistantDiagnostics;

/// Floating top bar hosted inside the main shell.
///
/// Preserves the intentional 82px hero assistant avatar & pill on the Chat tab
/// while adapting cleanly when a persistent wide-screen rail is visible.
class ShellFloatingTopBar extends StatelessWidget {
  const ShellFloatingTopBar({
    super.key,
    required this.index,
    required this.config,
    required this.streaming,
    required this.activity,
    required this.command,
    required this.profile,
    required this.unreadCount,
    required this.archivedGoalCount,
    required this.hasCompact,
    required this.showDrawerButton,
    required this.onOpenDrawer,
    required this.onBackToChat,
    required this.onTapAssistant,
    required this.onChatMenu,
    required this.onRefreshFeed,
    required this.onOpenArchivedGoals,
    required this.onChatNewGoal,
  });

  final int index;
  final AppConfig config;
  final bool streaming;
  final String activity;
  final String command;
  final ProfileInfo? profile;
  final int unreadCount;
  final int archivedGoalCount;
  final bool hasCompact;
  final bool showDrawerButton;
  final VoidCallback onOpenDrawer;
  final VoidCallback onBackToChat;
  final VoidCallback onTapAssistant;
  final ValueChanged<String> onChatMenu;
  final VoidCallback onRefreshFeed;
  final VoidCallback onOpenArchivedGoals;
  final VoidCallback onChatNewGoal;

  static const double _avatarSize = 82.0;
  static const double _chatButtonSize = 46.0;
  static const double _visibleButtonTopInset =
      (TalariaLayout.minTapTarget - _chatButtonSize) / 2;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final isChat = index == 0;

    final Widget leading = isChat
        ? (showDrawerButton
            ? FloatingCircleButton(
                tooltip: '打开导航',
                size: _chatButtonSize,
                showBadge: unreadCount > 0,
                onPressed: onOpenDrawer,
                icon: const MinimalMenuIcon(),
              )
            : const SizedBox(width: TalariaLayout.minTapTarget))
        : (showDrawerButton
            ? FloatingCircleButton(
                tooltip: '返回',
                onPressed: onBackToChat,
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
              )
            : const SizedBox(width: TalariaLayout.minTapTarget));

    final Widget trailing = switch (index) {
      0 => FloatingCircleMenuButton<String>(
          size: _chatButtonSize,
          tooltip: '会话操作',
          onSelected: onChatMenu,
          itemBuilder: (_) => [
            if (hasCompact)
              const PopupMenuItem(
                value: 'compact',
                child: Row(
                  children: [
                    Icon(Icons.compress_rounded, size: 19),
                    SizedBox(width: 10),
                    Text('压缩上下文'),
                  ],
                ),
              ),
            const PopupMenuItem(
              value: 'search',
              child: Row(
                children: [
                  Icon(Icons.manage_search_rounded, size: 19),
                  SizedBox(width: 10),
                  Text('搜索历史消息'),
                ],
              ),
            ),
            const PopupMenuDivider(),
            const PopupMenuItem(
              value: 'settings',
              child: Row(
                children: [
                  Icon(Icons.tune_rounded, size: 19),
                  SizedBox(width: 10),
                  Text('设置'),
                ],
              ),
            ),
          ],
        ),
      1 => FloatingCircleButton(
          tooltip: '刷新动态',
          onPressed: onRefreshFeed,
          icon: const Icon(Icons.refresh_rounded),
        ),
      _ => FloatingCircleMenuButton<String>(
          menuKey: const ValueKey('goals-top-menu'),
          tooltip: '目标操作',
          onSelected: (value) {
            if (value == 'archived') {
              onOpenArchivedGoals();
            } else if (value == 'chat_new') {
              onChatNewGoal();
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(
              value: 'archived',
              child: Row(
                children: [
                  const Icon(Icons.archive_outlined, size: 19),
                  const SizedBox(width: 10),
                  Text('已归档目标 ($archivedGoalCount)'),
                ],
              ),
            ),
            const PopupMenuItem(
              value: 'chat_new',
              child: Row(
                children: [
                  Icon(Icons.auto_awesome_outlined, size: 19),
                  SizedBox(width: 10),
                  Text('和助手聊新目标'),
                ],
              ),
            ),
          ],
        ),
    };

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          TalariaSpacing.pageHorizontal,
          8,
          TalariaSpacing.pageHorizontal,
          isChat ? 4 : 8,
        ),
        child: Row(
          crossAxisAlignment:
              isChat ? CrossAxisAlignment.start : CrossAxisAlignment.center,
          children: [
            leading,
            Expanded(
              child: Center(
                child: switch (index) {
                  0 => AssistantHeroIdentity(
                      config: config,
                      streaming: streaming,
                      activity: activity,
                      command: command,
                      profile: profile,
                      avatarSize: _avatarSize,
                      topInset: _visibleButtonTopInset,
                      onTap: onTapAssistant,
                    ),
                  1 => Text(
                      '动态',
                      style: textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  _ => Text(
                      '目标',
                      style: textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                },
              ),
            ),
            trailing,
          ],
        ),
      ),
    );
  }
}

/// Centered circular assistant avatar with a tucked badge-style name pill below.
class AssistantHeroIdentity extends StatelessWidget {
  const AssistantHeroIdentity({
    super.key,
    required this.config,
    required this.streaming,
    required this.activity,
    required this.command,
    required this.profile,
    required this.avatarSize,
    required this.topInset,
    required this.onTap,
  });

  final AppConfig config;
  final bool streaming;
  final String activity;
  final String command;
  final ProfileInfo? profile;
  final double avatarSize;
  final double topInset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final name = effectiveAssistantName(config, profile);
    final avatar = effectiveAssistantAvatar(config, profile);

    final activeHint = command.isNotEmpty
        ? '执行 $command'
        : activity.isNotEmpty
            ? activity
            : streaming
                ? '思考中…'
                : null;

    return Semantics(
      button: true,
      label: '管理助手 $name',
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(24),
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 216, minHeight: 48),
            child: Padding(
              padding: EdgeInsets.fromLTRB(6, topInset, 6, 2),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    alignment: Alignment.topCenter,
                    children: [
                      AssistantAvatar(
                        avatarUrl: avatar,
                        size: avatarSize,
                        thinking: streaming,
                        elevated: true,
                        circular: true,
                      ),
                      Padding(
                        padding: EdgeInsets.only(top: avatarSize - 10),
                        child: Container(
                          key: const ValueKey('hero-name-pill'),
                          constraints: const BoxConstraints(maxWidth: 200),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 5.5,
                          ),
                          decoration: BoxDecoration(
                            color: p.elevated,
                            border:
                                Theme.of(context).brightness == Brightness.dark
                                    ? Border.all(color: p.hairline)
                                    : null,
                            borderRadius:
                                BorderRadius.circular(TalariaRadii.pill),
                            boxShadow: p.pillShadow,
                          ),
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.titleSmall?.copyWith(
                              fontSize: 14,
                              color: p.textPrimary,
                              fontWeight: FontWeight.w700,
                              height: 1.15,
                              letterSpacing: -0.1,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (activeHint != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        activeHint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelSmall?.copyWith(
                          color: p.accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Bottom sheet displaying live assistant identity, connection health and quick
/// jump to Settings.
class AssistantStatusSheet extends ConsumerWidget {
  const AssistantStatusSheet({super.key, required this.onOpenSettings});

  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final config = ref.watch(configProvider);
    final chatHeader = ref.watch(
      chatControllerProvider.select(
        (s) => (streaming: s.streaming, activity: s.activity),
      ),
    );
    final profile = ref.watch(displayProfileProvider);
    final connection = ref.watch(serverConnectionStatusProvider);
    final health = ref.watch(serverHealthProvider);
    final name = effectiveAssistantName(config, profile);
    final avatar = effectiveAssistantAvatar(config, profile);
    final statusColor = switch (connection) {
      ServerConnectionStatus.online => p.success,
      ServerConnectionStatus.degraded => p.warning,
      ServerConnectionStatus.offline => p.textSubtle,
    };
    final statusText = chatHeader.streaming
        ? (chatHeader.activity.isNotEmpty ? chatHeader.activity : '思考中…')
        : serverConnectionAnomalyDetail(
              connection,
              health,
              configured: config.isConfigured,
            ) ??
            serverConnectionTitle(connection, configured: config.isConfigured);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AssistantAvatar(
                avatarUrl: avatar,
                size: 52,
                thinking: chatHeader.streaming,
                circular: true,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        StatusDot(
                          color: statusColor,
                          pulse: chatHeader.streaming ||
                              connection == ServerConnectionStatus.online,
                          useBrandGradient: chatHeader.streaming,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            statusText,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: p.surfaceSoft,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Column(
              children: [
                _StatusInfoRow(
                  label: '服务地址',
                  value: config.isConfigured ? config.baseUrl : '未配置',
                ),
                const SizedBox(height: 8),
                _StatusInfoRow(
                  label: '连接状态',
                  value: serverConnectionTitle(
                    connection,
                    configured: config.isConfigured,
                  ),
                ),
                if (profile != null ||
                    connection != ServerConnectionStatus.offline) ...[
                  const SizedBox(height: 8),
                  _StatusInfoRow(
                    label: '当前模型',
                    value: profile?.model ?? 'hermes-agent',
                  ),
                  const SizedBox(height: 8),
                  _StatusInfoRow(
                    label: 'Hermes 状态',
                    value: connection == ServerConnectionStatus.offline
                        ? '等待重新连接'
                        : hermesHealthLabel(health),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          const AssistantDiagnostics(),
          FilledButton.icon(
            onPressed: () {
              Navigator.of(context).pop();
              onOpenSettings();
            },
            icon: const Icon(Icons.tune_rounded, size: 18),
            label: const Text('前往设置'),
          ),
        ],
      ),
    );
  }
}

class _StatusInfoRow extends StatelessWidget {
  const _StatusInfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Row(
      children: [
        Text(
          label,
          style: Theme.of(context)
              .textTheme
              .bodySmall
              ?.copyWith(color: p.textMuted),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: p.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
          ),
        ),
      ],
    );
  }
}
