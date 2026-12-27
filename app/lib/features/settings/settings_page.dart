import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/native_bridge.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/ui_primitives.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  late final TextEditingController _urlController;
  late final TextEditingController _tokenController;
  late final TextEditingController _nameController;
  late final TextEditingController _avatarController;
  String _themeMode = 'system';
  bool _obscureToken = true;
  bool _testing = false;
  bool _saving = false;
  String? _connectionMessage;
  bool _connectionOk = false;
  String _serviceStatus = 'checking';

  @override
  void initState() {
    super.initState();
    final config = ref.read(configProvider);
    _urlController = TextEditingController(text: config.serverUrl);
    _tokenController = TextEditingController(text: config.token);
    _nameController = TextEditingController(text: config.assistantNameOverride);
    _avatarController = TextEditingController(text: config.assistantAvatarOverride);
    _themeMode = config.themeMode;
    Future.microtask(_refreshServiceStatus);
  }

  @override
  void dispose() {
    _urlController.dispose();
    _tokenController.dispose();
    _nameController.dispose();
    _avatarController.dispose();
    super.dispose();
  }

  AppConfig _collect() {
    return AppConfig(
      serverUrl: _urlController.text.trim(),
      token: _tokenController.text.trim(),
      assistantNameOverride: _nameController.text.trim(),
      assistantAvatarOverride: _avatarController.text.trim(),
      themeMode: _themeMode,
    );
  }

  Future<void> _refreshServiceStatus() async {
    final status = await NativeBridge.serviceStatus();
    if (mounted) setState(() => _serviceStatus = status);
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _connectionMessage = null;
    });
    try {
      final config = _collect();
      await ref.read(configProvider.notifier).saveConfig(config);
      ref.invalidate(profileProvider);
      ref.invalidate(commandsProvider);
      if (!mounted) return;
      setState(() {
        _connectionMessage = config.isConfigured ? '配置已保存，正在后台刷新连接与时间线…' : '配置已保存（尚未填写 Token）';
        _connectionOk = config.isConfigured;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _connectionMessage = '保存失败：$e';
          _connectionOk = false;
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _testConnection() async {
    if (_testing) return;
    final config = _collect();
    if (!config.isConfigured) {
      setState(() {
        _connectionMessage = '请先填写服务器地址和 Bearer Token';
        _connectionOk = false;
      });
      return;
    }
    setState(() {
      _testing = true;
      _connectionMessage = null;
    });
    final api = TalariaApi(config);
    try {
      await api.testConnection();
      final profile = await api.getProfile();
      if (!mounted) return;
      setState(() {
        _connectionMessage = '连接成功 · ${profile.assistantName} · ${profile.model} · Hermes ${profile.hermesStatus}';
        _connectionOk = true;
      });
    } on TalariaApiException catch (e) {
      if (mounted) {
        setState(() {
          _connectionMessage = '连接失败：${e.message}';
          _connectionOk = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _connectionMessage = '连接失败：$e';
          _connectionOk = false;
        });
      }
    } finally {
      api.close();
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _setTheme(String mode) async {
    setState(() => _themeMode = mode);
    await ref.read(configProvider.notifier).setThemeMode(mode);
  }

  Future<void> _startService() async {
    final config = _collect();
    await ref.read(configProvider.notifier).saveConfig(config);
    await NativeBridge.syncConfig(config);
    final ok = await NativeBridge.startBackgroundService();
    await _refreshServiceStatus();
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(ok ? '后台保活长连接已启动（前台服务）' : '无法启动原生后台服务（仅 Android 真机支持）')),
      );
    }
  }

  Future<void> _stopService() async {
    await NativeBridge.stopBackgroundService();
    await _refreshServiceStatus();
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('后台保活服务已停止')),
      );
    }
  }

  Future<void> _requestNotification() async {
    final ok = await NativeBridge.requestNotificationPermission();
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(ok ? '通知权限已允许' : '请在系统设置中允许 Talaria 通知权限')),
      );
    }
  }

  Future<void> _requestBattery() async {
    final ok = await NativeBridge.requestBatteryOptimizationExemption();
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(ok ? '已加入电池优化白名单（或已引导设置）' : '请在系统电池设置中将 Talaria 设为不限制')),
      );
    }
  }

  String _serviceStatusLabel(String status) {
    return switch (status) {
      'running' => '运行中 · WSS 长连接保活',
      'stopped' => '已停止',
      'unavailable' => '当前平台不支持原生后台服务',
      'error' => '状态读取失败',
      _ => '检测中…',
    };
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final config = ref.watch(configProvider);
    final chat = ref.watch(chatControllerProvider);
    final prefs = ref.watch(displayPrefs);
    final profile = ref.watch(profileProvider).value;

    final displayName = _nameController.text.trim().isNotEmpty
        ? _nameController.text.trim()
        : (profile?.assistantName ?? 'Hermes');
    final displayAvatar = _avatarController.text.trim().isNotEmpty
        ? _avatarController.text.trim()
        : profile?.avatarUrl;

    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    return ListView(
      padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
      children: [
        // Live Brand & Assistant Summary Card
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: p.elevated,
            borderRadius: BorderRadius.circular(24),
            boxShadow: p.cardShadow,
          ),
          child: Row(
            children: [
              AssistantAvatar(avatarUrl: displayAvatar, size: 50, thinking: chat.streaming),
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
                            style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 8),
                        StatusDot(
                          color: chat.online ? p.success : p.textSubtle,
                          size: 7.5,
                          pulse: chat.online,
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      profile != null
                          ? '${profile.model} · Hermes ${profile.hermesStatus}'
                          : (config.isConfigured ? '等待服务端响应…' : '尚未配置服务器连接'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(color: p.textMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),

        // Section 1: Server Connection
        _SettingsSection(
          title: '连接',
          subtitle: '填写 HomeLab / Tailscale 地址与 Talaria Server 的 Bearer Token',
          children: [
            TextField(
              controller: _urlController,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: '服务器地址',
                hintText: 'http://192.168.1.10:8765',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _tokenController,
              obscureText: _obscureToken,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Bearer Token',
                hintText: 'TALARIA_TOKEN',
                suffixIcon: IconButton(
                  tooltip: _obscureToken ? '显示 Token' : '隐藏 Token',
                  onPressed: () => setState(() => _obscureToken = !_obscureToken),
                  icon: Icon(_obscureToken ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                ),
              ),
            ),
            if (_connectionMessage != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: _connectionOk ? p.successSoft : p.dangerSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      _connectionOk ? Icons.check_circle_outline_rounded : Icons.info_outline_rounded,
                      size: 17,
                      color: _connectionOk ? p.success : p.danger,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _connectionMessage!,
                        style: textTheme.bodySmall?.copyWith(
                          color: _connectionOk ? p.success : p.danger,
                          height: 1.38,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: p.surfaceSoft,
                      foregroundColor: p.textPrimary,
                    ),
                    onPressed: _testing ? null : _testConnection,
                    icon: _testing
                        ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.wifi_tethering_rounded, size: 17),
                    label: const Text('测试连接'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    icon: _saving
                        ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.check_rounded, size: 17),
                    label: const Text('保存并连接'),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 18),

        // Section 2: Appearance & Reading
        _SettingsSection(
          title: '对话与阅读',
          subtitle: '调整此设备上的主题、字号与交互偏好',
          children: [
            _SegmentedSettingRow<String>(
              label: '外观',
              value: _themeMode,
              options: const [('system', '自动'), ('light', '浅色'), ('dark', '深色')],
              onChanged: _setTheme,
            ),
            Divider(height: 22, color: p.hairline),
            _SegmentedSettingRow<String>(
              label: '字号',
              value: prefs['font'] ?? '标准',
              options: const [('标准', '标准'), ('大', '大'), ('特大', '特大')],
              onChanged: (v) => ref.read(displayPrefs.notifier).set('font', v),
            ),
            Divider(height: 22, color: p.hairline),
            _SegmentedSettingRow<String>(
              label: '工具调用',
              value: prefs['tools'] ?? '显示',
              options: const [('显示', '显示'), ('折叠', '折叠'), ('隐藏', '隐藏')],
              onChanged: (v) => ref.read(displayPrefs.notifier).set('tools', v),
            ),
            Divider(height: 22, color: p.hairline),
            _SegmentedSettingRow<String>(
              label: '生成时发送',
              value: prefs['interrupt'] ?? '排队',
              options: const [('排队', '排队'), ('直接插嘴', '直接插嘴')],
              onChanged: (v) => ref.read(displayPrefs.notifier).set('interrupt', v),
            ),
            Divider(height: 22, color: p.hairline),
            _SegmentedSettingRow<String>(
              label: '消息通知',
              value: prefs['notify'] ?? '仅后台',
              options: const [('仅后台', '仅后台'), ('每条', '每条'), ('关闭', '关闭')],
              onChanged: (v) => ref.read(displayPrefs.notifier).set('notify', v),
            ),
            const SizedBox(height: 12),
            Text(
              '排队会依次发送；直接插嘴会先停止当前回复。关闭保活后，后台消息可能延迟。',
              style: textTheme.labelSmall?.copyWith(color: p.textSubtle, height: 1.45),
            ),
          ],
        ),
        const SizedBox(height: 18),

        // Section 3: Assistant Identity
        _SettingsSection(
          title: '助手形象',
          subtitle: '留空时自动使用服务端名称与 Talaria 官方飞翼徽章',
          children: [
            TextField(
              controller: _nameController,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: '助手名称（可选）',
                hintText: '留空则使用服务器返回的名称',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _avatarController,
              onChanged: (_) => setState(() {}),
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: '助手头像 URL（可选）',
                hintText: 'https://example.com/hermes.png',
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),

        // Section 4: Android Background Service & Notifications
        _SettingsSection(
          title: '后台保活与原生通知',
          subtitle: 'Android 前台服务维持 WSS 长连接，实现零第三方推送实时触达',
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                color: p.surfaceSoft,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                children: [
                  StatusDot(
                    color: _serviceStatus == 'running' ? p.success : p.textSubtle,
                    size: 8.5,
                    pulse: _serviceStatus == 'running',
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _serviceStatusLabel(_serviceStatus),
                      style: textTheme.bodySmall?.copyWith(
                        color: p.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '刷新状态',
                    visualDensity: VisualDensity.compact,
                    onPressed: _refreshServiceStatus,
                    icon: Icon(Icons.refresh_rounded, size: 18, color: p.textMuted),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: p.accentSoft,
                      foregroundColor: p.accent,
                    ),
                    onPressed: _startService,
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: const Text('开启保活'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: p.surfaceSoft,
                      foregroundColor: p.textPrimary,
                    ),
                    onPressed: _stopService,
                    icon: const Icon(Icons.stop_rounded, size: 18),
                    label: const Text('停止服务'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _requestNotification,
                    icon: const Icon(Icons.notifications_active_outlined, size: 16),
                    label: const Text('通知权限'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _requestBattery,
                    icon: const Icon(Icons.battery_saver_outlined, size: 16),
                    label: const Text('电池白名单'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              '提示：Android 13+ 需要通知权限；部分厂商系统还需将 Talaria 电池策略设为“不限制”以稳定接收主动消息。',
              style: textTheme.labelSmall?.copyWith(color: p.textSubtle, height: 1.45),
            ),
          ],
        ),
        const SizedBox(height: 18),

        // Section 5: About
        _SettingsSection(
          title: '关于 Talaria',
          subtitle: 'Phase 1 · 独立自托管 Hermes 个人助手客户端',
          children: [
            Row(
              children: [
                const TalariaAppBadge(size: 36, elevated: false),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '单一连续时间线 · OpenUI 原生卡片 · 动态 Feed · MCP 主动触达',
                    style: textTheme.bodySmall?.copyWith(color: p.textMuted, height: 1.45),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: p.surfaceSoft,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                'REST/SSE：${_urlController.text.trim().isEmpty ? '—' : _urlController.text.trim()}/api/v1\n'
                'MCP：${_urlController.text.trim().isEmpty ? '—' : _urlController.text.trim()}/mcp',
                style: textTheme.labelSmall?.copyWith(
                  color: p.textMuted,
                  fontFamily: 'monospace',
                  height: 1.55,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.title,
    required this.subtitle,
    required this.children,
  });

  final String title;
  final String subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: textTheme.titleSmall?.copyWith(
                  color: p.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: textTheme.labelSmall?.copyWith(color: p.textSubtle, height: 1.4),
              ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: p.elevated,
            borderRadius: BorderRadius.circular(24),
            boxShadow: p.cardShadow,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ],
    );
  }
}

class _SegmentedSettingRow<T> extends StatelessWidget {
  const _SegmentedSettingRow({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final String label;
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: 8,
      spacing: 10,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontSize: 14.5,
                color: p.textPrimary,
                fontWeight: FontWeight.w600,
              ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SegmentedPill<T>(
            options: options,
            value: value,
            onChanged: onChanged,
            compact: true,
          ),
        ),
      ],
    );
  }
}
