import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/config.dart';
import '../../core/native_bridge.dart';
import '../../design_system/design_system.dart';
import 'settings_scaffold.dart';

/// Subpage: Notifications & system permissions.
class NotificationSettingsPage extends ConsumerStatefulWidget {
  const NotificationSettingsPage({super.key});

  @override
  ConsumerState<NotificationSettingsPage> createState() => _NotificationSettingsPageState();
}

class _NotificationSettingsPageState extends ConsumerState<NotificationSettingsPage>
    with WidgetsBindingObserver {
  bool? _notificationGranted;
  bool? _batteryIgnored;
  bool _canOpenConnectionSettings = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(_refreshPermissions);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshPermissions();
    }
  }

  Future<void> _refreshPermissions() async {
    final results = await Future.wait([
      NativeBridge.isNotificationPermissionGranted(),
      NativeBridge.isBatteryOptimizationIgnored(),
      NativeBridge.canOpenConnectionSettings(),
    ]);
    if (!mounted) return;
    setState(() {
      _notificationGranted = results[0];
      _batteryIgnored = results[1];
      _canOpenConnectionSettings = results[2] == true;
    });
  }

  Future<void> _requestNotification() async {
    final ok = await NativeBridge.requestNotificationPermission();
    await _refreshPermissions();
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(ok ? '已允许通知' : '请在系统设置中开启通知')));
    }
  }

  Future<void> _requestBattery() async {
    final ok = await NativeBridge.requestBatteryOptimizationExemption();
    await _refreshPermissions();
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(ok ? '已开启后台不受限运行' : '请在系统设置中允许后台不受限运行')));
    }
  }

  Future<void> _openConnectionNotificationSettings() async {
    final ok = await NativeBridge.openConnectionNotificationSettings();
    if (!ok && mounted) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('「后台运行」状态通知出现后可管理')));
    }
  }

  String _notifyModeHint(String mode) => switch (mode) {
        '每条' => '应用在前台时也弹出系统提醒',
        '关闭' => '不弹出系统消息提醒',
        _ => '离开应用或锁屏时提醒，打开应用后自动清除',
      };

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final prefs = ref.watch(displayPrefs);
    final notifyMode = prefs['notify'] ?? '仅后台';
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return SettingsScaffold(
      title: '通知与后台',
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          TalariaSectionCard(
            title: '提醒方式',
            children: [
              TalariaSegmentedRow<String>(
                label: '消息通知',
                value: notifyMode,
                options: const [('仅后台', '仅后台'), ('每条', '每条'), ('关闭', '关闭')],
                onChanged: (v) => ref.read(displayPrefs.notifier).set('notify', v),
              ),
              const SizedBox(height: 8),
              Text(
                _notifyModeHint(notifyMode),
                key: const ValueKey('notify-mode-hint'),
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      fontSize: 12.5,
                      color: p.textSubtle,
                      height: 1.4,
                    ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          TalariaSectionCard(
            title: '后台与系统权限',
            children: [
              _PermissionRow(
                icon: Icons.notifications_active_outlined,
                title: '通知权限',
                granted: _notificationGranted,
                onTap: _requestNotification,
              ),
              Divider(height: 20, color: p.hairline),
              _PermissionRow(
                icon: Icons.battery_saver_outlined,
                title: '后台运行权限',
                subtitle: '允许后台不受限运行，避免漏收消息',
                granted: _batteryIgnored,
                onTap: _requestBattery,
              ),
              if (_canOpenConnectionSettings) ...[
                Divider(height: 20, color: p.hairline),
                _PermissionRow(
                  icon: Icons.notifications_paused_outlined,
                  title: '「后台运行」状态通知',
                  subtitle: '可在系统设置中隐藏状态栏常驻提示',
                  granted: null,
                  onTap: _openConnectionNotificationSettings,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.icon,
    required this.title,
    this.subtitle = '',
    required this.granted,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool? granted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final badgeText = switch (granted) {
      true => '已开启',
      false => '去开启',
      null => '设置',
    };
    final badgeColor = granted == true ? p.success : p.accent;
    final badgeBg = granted == true ? p.successSoft : p.accentSoft;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: p.surfaceSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 18, color: p.textPrimary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: textTheme.bodyMedium?.copyWith(
                        fontSize: 14.5,
                        color: p.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  badgeText,
                  style: textTheme.labelSmall?.copyWith(
                    color: badgeColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
