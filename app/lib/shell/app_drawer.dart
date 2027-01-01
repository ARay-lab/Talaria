import 'package:material_ui/material_ui.dart';

import '../core/config.dart';
import '../core/models.dart'
    show
        ServerConnectionStatus,
        ServerHealthStatus,
        serverConnectionAnomalyDetail,
        serverConnectionTitle;
import '../design_system/design_system.dart';

/// Navigation panel shared between the mobile [Drawer] and wide-screen
/// persistent left rail.
class AppNavigationContent extends StatelessWidget {
  const AppNavigationContent({
    super.key,
    required this.selectedIndex,
    required this.config,
    required this.unreadFeedCount,
    required this.activeGoalCount,
    required this.connectionStatus,
    required this.health,
    required this.onSelectTab,
    required this.onOpenLibrary,
    required this.onOpenAssistantStatus,
    required this.onOpenSettings,
  });

  final int selectedIndex;
  final AppConfig config;
  final int unreadFeedCount;
  final int activeGoalCount;
  final ServerConnectionStatus connectionStatus;
  final ServerHealthStatus health;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onOpenLibrary;
  final VoidCallback onOpenAssistantStatus;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final statusColor = switch (connectionStatus) {
      ServerConnectionStatus.online => p.success,
      ServerConnectionStatus.degraded => p.warning,
      ServerConnectionStatus.offline => p.textSubtle,
    };
    final statusTitle =
        serverConnectionTitle(connectionStatus, configured: config.isConfigured);
    final statusDetail = serverConnectionAnomalyDetail(
      connectionStatus,
      health,
      configured: config.isConfigured,
    );

    return SafeArea(
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 18, 14, 12),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 2, 8, 20),
                  child: Row(
                    children: [
                      const TalariaAppBadge(size: 44),
                      const SizedBox(width: 13),
                      Expanded(
                        child: Text(
                          'Talaria',
                          style: textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                _NavItem(
                  icon: Icons.chat_bubble_rounded,
                  inactiveIcon: Icons.chat_bubble_outline_rounded,
                  label: '对话',
                  selected: selectedIndex == 0,
                  onTap: () => onSelectTab(0),
                ),
                _NavItem(
                  icon: Icons.dynamic_feed_rounded,
                  inactiveIcon: Icons.dynamic_feed_outlined,
                  label: '动态',
                  badge: unreadFeedCount,
                  selected: selectedIndex == 1,
                  onTap: () => onSelectTab(1),
                ),
                _NavItem(
                  icon: Icons.flag_rounded,
                  inactiveIcon: Icons.flag_outlined,
                  label: '目标',
                  badge: activeGoalCount,
                  selected: selectedIndex == 2,
                  onTap: () => onSelectTab(2),
                ),
                _NavItem(
                  icon: Icons.folder_rounded,
                  inactiveIcon: Icons.folder_outlined,
                  label: '资源库',
                  enabled: config.isConfigured,
                  onTap: onOpenLibrary,
                ),
              ],
            ),
          ),
          InkWell(
            onTap: onOpenAssistantStatus,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        StatusDot(
                          color: statusColor,
                          size: 8,
                          pulse:
                              connectionStatus == ServerConnectionStatus.online,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                statusTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: textTheme.labelMedium?.copyWith(
                                  color: p.textPrimary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (statusDetail != null)
                                Text(
                                  statusDetail,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.labelSmall?.copyWith(
                                    color: p.textSubtle,
                                    fontSize: 10.5,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FloatingCircleButton(
                    tooltip: '设置',
                    size: 44,
                    icon: const Icon(Icons.settings_outlined),
                    onPressed: onOpenSettings,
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

/// Mobile slide-out drawer wrapping [AppNavigationContent].
class AppDrawer extends StatelessWidget {
  const AppDrawer({
    super.key,
    required this.selectedIndex,
    required this.config,
    required this.unreadFeedCount,
    required this.activeGoalCount,
    required this.connectionStatus,
    required this.health,
    required this.onSelectTab,
    required this.onOpenLibrary,
    required this.onOpenAssistantStatus,
    required this.onOpenSettings,
  });

  final int selectedIndex;
  final AppConfig config;
  final int unreadFeedCount;
  final int activeGoalCount;
  final ServerConnectionStatus connectionStatus;
  final ServerHealthStatus health;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onOpenLibrary;
  final VoidCallback onOpenAssistantStatus;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Drawer(
      width: TalariaLayout.drawerWidth,
      backgroundColor: p.elevated,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(
          right: Radius.circular(TalariaRadii.sheet),
        ),
      ),
      child: AppNavigationContent(
        selectedIndex: selectedIndex,
        config: config,
        unreadFeedCount: unreadFeedCount,
        activeGoalCount: activeGoalCount,
        connectionStatus: connectionStatus,
        health: health,
        onSelectTab: (idx) {
          Navigator.of(context).pop();
          onSelectTab(idx);
        },
        onOpenLibrary: () {
          Navigator.of(context).pop();
          onOpenLibrary();
        },
        onOpenAssistantStatus: () {
          Navigator.of(context).pop();
          onOpenAssistantStatus();
        },
        onOpenSettings: () {
          Navigator.of(context).pop();
          onOpenSettings();
        },
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.inactiveIcon,
    required this.label,
    this.badge = 0,
    this.selected = false,
    this.enabled = true,
    this.onTap,
  });

  final IconData icon;
  final IconData inactiveIcon;
  final String label;
  final int badge;
  final bool selected;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final fg = !enabled
        ? p.textSubtle.withValues(alpha: 0.72)
        : selected
            ? p.accent
            : p.textPrimary;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: selected ? p.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(TalariaRadii.md),
        child: InkWell(
          borderRadius: BorderRadius.circular(TalariaRadii.md),
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: [
                Icon(selected ? icon : inactiveIcon, size: 20, color: fg),
                const SizedBox(width: 13),
                Expanded(
                  child: Text(
                    label,
                    style: textTheme.labelLarge?.copyWith(
                      color: fg,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    ),
                  ),
                ),
                if (badge > 0)
                  Container(
                    constraints: const BoxConstraints(minWidth: 22),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      gradient: TalariaBrandColors.wingActionGradient,
                      borderRadius: BorderRadius.circular(TalariaRadii.pill),
                    ),
                    child: Text(
                      badge > 99 ? '99+' : '$badge',
                      textAlign: TextAlign.center,
                      style: textTheme.labelSmall?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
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
