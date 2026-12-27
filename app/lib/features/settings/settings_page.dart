import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/config.dart';
import '../../core/native_bridge.dart';
import '../../core/providers.dart';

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
      _ => '未知状态',
    };
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final profile = ref.watch(profileProvider).value;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
      children: [
        _SectionCard(
          title: '对话与阅读',
          subtitle: '调整此设备上的显示与提醒方式',
          children: [
            for (final (key, label, options) in const [
              ('font', '字号', ['标准', '大', '特大']),
              ('tools', '工具调用', ['显示', '折叠', '隐藏']),
              ('interrupt', '生成时发送', ['排队', '直接插嘴']),
              ('notify', '消息通知', ['仅后台', '每条', '关闭']),
            ])
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(label),
                trailing: DropdownButton<String>(
                  value: ref.watch(displayPrefs)[key],
                  items: [for (final name in options) DropdownMenuItem(value: name, child: Text(name))],
                  onChanged: (value) {
                    if (value != null) ref.read(displayPrefs.notifier).set(key, value);
                  },
                ),
              ),
            Text('排队会依次发送。直接插嘴会先停止当前回复。关闭保活后，后台消息可能延迟。', style: textTheme.bodySmall),
          ],
        ),
        const SizedBox(height: 12),
        _SectionCard(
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
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                decoration: BoxDecoration(
                  color: (_connectionOk ? const Color(0xFFDFF1E5) : scheme.errorContainer.withValues(alpha: 0.55)),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      _connectionOk ? Icons.check_circle_outline_rounded : Icons.info_outline_rounded,
                      size: 17,
                      color: _connectionOk ? const Color(0xFF236B48) : scheme.error,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        _connectionMessage!,
                        style: textTheme.bodySmall?.copyWith(
                          color: _connectionOk ? const Color(0xFF236B48) : scheme.error,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _testing ? null : _testConnection,
                    icon: _testing
                        ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.wifi_tethering_rounded, size: 18),
                    label: const Text('测试连接'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    icon: _saving
                        ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.check_rounded, size: 18),
                    label: const Text('保存并连接'),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),
        _SectionCard(
          title: '助手形象与主题',
          subtitle: '自定义本地显示；头像支持 HTTPS 图片地址',
          children: [
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: '助手名称（可选）',
                hintText: '留空则使用服务器返回的名称',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _avatarController,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: '助手头像 URL（可选）',
                hintText: 'https://example.com/hermes.png',
              ),
            ),
            const SizedBox(height: 12),
            Text('外观', style: textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final (mode, label, icon) in [
                  ('system', '跟随系统', Icons.brightness_auto_rounded),
                  ('light', '浅色', Icons.light_mode_outlined),
                  ('dark', '深色', Icons.dark_mode_outlined),
                ])
                  ChoiceChip(
                    avatar: Icon(icon, size: 17),
                    label: Text(label),
                    selected: _themeMode == mode,
                    onSelected: (_) => _setTheme(mode),
                  ),
              ],
            ),
            if (profile != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: scheme.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Row(
                  children: [
                    Icon(
                      profile.hermesReachable ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
                      size: 19,
                      color: profile.hermesReachable ? const Color(0xFF2E7D5B) : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '服务端：${profile.assistantName} · 模型 ${profile.model} · Hermes ${profile.hermesStatus}',
                        style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        _SectionCard(
          title: '后台保活与原生通知',
          subtitle: 'Android 前台服务维持 WSS 长连接、原生通知与桌面实时更新（零第三方推送）',
          children: [
            Row(
              children: [
                Icon(
                  _serviceStatus == 'running' ? Icons.sensors_rounded : Icons.sensors_off_outlined,
                  size: 19,
                  color: _serviceStatus == 'running' ? const Color(0xFF2E7D5B) : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '后台服务：${_serviceStatusLabel(_serviceStatus)}',
                    style: textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  tooltip: '刷新状态',
                  visualDensity: VisualDensity.compact,
                  onPressed: _refreshServiceStatus,
                  icon: const Icon(Icons.refresh_rounded, size: 19),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: _startService,
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: const Text('开启保活'),
                ),
                OutlinedButton.icon(
                  onPressed: _stopService,
                  icon: const Icon(Icons.stop_rounded, size: 18),
                  label: const Text('停止服务'),
                ),
                OutlinedButton.icon(
                  onPressed: _requestNotification,
                  icon: const Icon(Icons.notifications_active_outlined, size: 17),
                  label: const Text('通知权限'),
                ),
                OutlinedButton.icon(
                  onPressed: _requestBattery,
                  icon: const Icon(Icons.battery_saver_outlined, size: 17),
                  label: const Text('电池白名单'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '提示：Android 13+ 需要通知权限；部分厂商系统还需在电池设置中将 Talaria 设为“不限制”，并允许自启动/后台运行，才能稳定接收主动消息。',
              style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.45),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _SectionCard(
          title: '关于 Talaria',
          subtitle: 'Phase 1 · 独立自托管 Hermes 个人助手客户端',
          children: [
            Text(
              '单一连续时间线 · OpenUI 原生渲染 v1 · 动态 Feed · MCP 主动触达\n'
              'REST/SSE：${_urlController.text.trim().isEmpty ? '—' : _urlController.text.trim()}/api/v1\n'
              'MCP：${_urlController.text.trim().isEmpty ? '—' : _urlController.text.trim()}/mcp',
              style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.55),
            ),
          ],
        ),
      ],
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, required this.subtitle, required this.children});

  final String title;
  final String subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.65)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 3),
          Text(subtitle, style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.4)),
          const SizedBox(height: 14),
          ...children,
        ],
      ),
    );
  }
}
