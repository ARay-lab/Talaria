import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p_path;
import 'package:path_provider/path_provider.dart';

import '../../core/api_client.dart';
import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/native_bridge.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/ui_primitives.dart';

/// Shared Muse-style scaffold for Settings home and its detail subpages.
class SettingsScaffold extends StatelessWidget {
  const SettingsScaffold({
    super.key,
    required this.title,
    required this.body,
  });

  final String title;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      backgroundColor: p.canvas,
      body: Column(
        children: [
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
              child: Row(
                children: [
                  FloatingCircleButton(
                    tooltip: '返回',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                  ),
                  Expanded(
                    child: Center(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const SizedBox(width: 48),
                ],
              ),
            ),
          ),
          Expanded(child: body),
        ],
      ),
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
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: textTheme.labelSmall?.copyWith(color: p.textSubtle, height: 1.4),
                ),
              ],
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

/// Subpage 1: Server connection settings.
class ConnectionSettingsPage extends ConsumerStatefulWidget {
  const ConnectionSettingsPage({super.key});

  @override
  ConsumerState<ConnectionSettingsPage> createState() => _ConnectionSettingsPageState();
}

class _ConnectionSettingsPageState extends ConsumerState<ConnectionSettingsPage> {
  late final TextEditingController _urlController;
  late final TextEditingController _tokenController;
  bool _obscureToken = true;
  bool _testing = false;
  bool _saving = false;
  String? _connectionMessage;
  bool _connectionOk = false;

  @override
  void initState() {
    super.initState();
    final config = ref.read(configProvider);
    _urlController = TextEditingController(text: config.serverUrl);
    _tokenController = TextEditingController(text: config.token);
  }

  @override
  void dispose() {
    _urlController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  AppConfig _collect() {
    return ref.read(configProvider).copyWith(
          serverUrl: _urlController.text.trim(),
          token: _tokenController.text.trim(),
        );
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
        _connectionMessage =
            config.isConfigured ? '配置已保存，正在后台刷新连接与时间线…' : '配置已保存（尚未填写 Token）';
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
        _connectionMessage =
            '连接成功 · ${profile.assistantName} · ${profile.model} · ${profile.hermesStatus}';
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

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    return SettingsScaffold(
      title: '连接',
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          _SettingsSection(
            title: '服务器配置',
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
                    icon: Icon(
                      _obscureToken ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                    ),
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
                        _connectionOk
                            ? Icons.check_circle_outline_rounded
                            : Icons.info_outline_rounded,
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
                          ? const SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.wifi_tethering_rounded, size: 17),
                      label: const Text('测试连接'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _saving ? null : _save,
                      icon: _saving
                          ? const SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.check_rounded, size: 17),
                      label: const Text('保存并连接'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Subpage 2: Assistant identity (name + local/URL avatar).
class AssistantIdentitySettingsPage extends ConsumerStatefulWidget {
  const AssistantIdentitySettingsPage({super.key});

  @override
  ConsumerState<AssistantIdentitySettingsPage> createState() =>
      _AssistantIdentitySettingsPageState();
}

class _AssistantIdentitySettingsPageState extends ConsumerState<AssistantIdentitySettingsPage> {
  late final TextEditingController _nameController;
  late final TextEditingController _avatarController;
  bool _saving = false;
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    final config = ref.read(configProvider);
    _nameController = TextEditingController(text: config.assistantNameOverride);
    _avatarController = TextEditingController(text: config.assistantAvatarOverride);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _avatarController.dispose();
    super.dispose();
  }

  Future<void> _pickLocalAvatar() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final files = await FilePicker.pickFiles(type: FileType.image);
      if (files.isEmpty) return;
      final picked = files.first;
      final bytes = await picked.readAsBytes();
      final dir = await getApplicationDocumentsDirectory();
      final ext = p_path.extension(picked.name).isNotEmpty ? p_path.extension(picked.name) : '.png';
      final target = File(
        p_path.join(dir.path, 'assistant_avatar_${DateTime.now().millisecondsSinceEpoch}$ext'),
      );
      await target.writeAsBytes(bytes, flush: true);
      if (!mounted) return;
      setState(() {
        _avatarController.text = target.path;
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('选择头像失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _cleanupOldLocalAvatar(String oldPath, String newPath) async {
    if (oldPath.isEmpty || oldPath == newPath) return;
    if (oldPath.startsWith('http://') || oldPath.startsWith('https://')) return;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final baseName = p_path.basename(oldPath);
      if (p_path.isWithin(dir.path, oldPath) && baseName.startsWith('assistant_avatar_')) {
        final file = File(oldPath);
        if (await file.exists()) await file.delete();
      }
    } catch (_) {}
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final previous = ref.read(configProvider);
      final nextAvatar = _avatarController.text.trim();
      final next = previous.copyWith(
        assistantNameOverride: _nameController.text.trim(),
        assistantAvatarOverride: nextAvatar,
      );
      await ref.read(configProvider.notifier).saveConfig(next);
      await _cleanupOldLocalAvatar(previous.assistantAvatarOverride.trim(), nextAvatar);
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('助手形象已保存')),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('保存失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final profile = ref.watch(profileProvider).value;
    final previewName = _nameController.text.trim().isNotEmpty
        ? _nameController.text.trim()
        : (profile?.assistantName ?? 'Hermes');
    final previewAvatar = _avatarController.text.trim().isNotEmpty
        ? _avatarController.text.trim()
        : profile?.avatarUrl;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return SettingsScaffold(
      title: '助手形象',
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          // Live preview
          Container(
            padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
            decoration: BoxDecoration(
              color: p.elevated,
              borderRadius: BorderRadius.circular(24),
              boxShadow: p.cardShadow,
            ),
            child: Column(
              children: [
                AssistantAvatar(avatarUrl: previewAvatar, size: 64),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: p.surfaceSoft,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: p.hairline),
                  ),
                  child: Text(
                    previewName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelMedium?.copyWith(
                      color: p.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _SettingsSection(
            title: '名称与头像',
            subtitle: '留空时自动使用服务端名称与默认 Talaria 图标',
            children: [
              TextField(
                controller: _nameController,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: '助手名称（可选）',
                  hintText: '留空则使用服务器返回的名称',
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        backgroundColor: p.surfaceSoft,
                        foregroundColor: p.textPrimary,
                      ),
                      onPressed: _picking ? null : _pickLocalAvatar,
                      icon: _picking
                          ? const SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.photo_library_outlined, size: 17),
                      label: const Text('选择本地图片'),
                    ),
                  ),
                  if (_avatarController.text.trim().isNotEmpty) ...[
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: () => setState(() => _avatarController.clear()),
                      child: const Text('恢复默认'),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _avatarController,
                onChanged: (_) => setState(() {}),
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: '头像 URL 或本地路径（可选）',
                  hintText: 'https://example.com/avatar.png',
                ),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check_rounded, size: 17),
                label: const Text('保存形象设置'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Subpage 3: Appearance & reading font size.
class AppearanceSettingsPage extends ConsumerWidget {
  const AppearanceSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final config = ref.watch(configProvider);
    final prefs = ref.watch(displayPrefs);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return SettingsScaffold(
      title: '外观',
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          _SettingsSection(
            title: '显示与阅读',
            subtitle: '调整此设备上的浅深色外观与正文字号',
            children: [
              _SegmentedSettingRow<String>(
                label: '主题',
                value: config.themeMode,
                options: const [('system', '自动'), ('light', '浅色'), ('dark', '深色')],
                onChanged: (mode) => ref.read(configProvider.notifier).setThemeMode(mode),
              ),
              Divider(height: 22, color: p.hairline),
              _SegmentedSettingRow<String>(
                label: '字号',
                value: prefs['font'] ?? '标准',
                options: const [('标准', '标准'), ('大', '大'), ('特大', '特大')],
                onChanged: (v) => ref.read(displayPrefs.notifier).set('font', v),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Subpage 4: Chat interaction preferences.
class ChatSettingsPage extends ConsumerWidget {
  const ChatSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final prefs = ref.watch(displayPrefs);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return SettingsScaffold(
      title: '对话',
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          _SettingsSection(
            title: '对话偏好',
            subtitle: '控制工具调用展示与助手回复期间的发送行为',
            children: [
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
              const SizedBox(height: 12),
              Text(
                '排队会依次发送，等待中的消息仅显示在输入框顶部；直接插嘴会先停止当前回复。',
                style: textTheme.labelSmall?.copyWith(color: p.textSubtle, height: 1.45),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Subpage 5: Notifications & system permissions (keep-alive runs silently by default).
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
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(ok ? '通知权限已允许' : '请在系统设置中允许 Talaria 通知权限')),
      );
    }
  }

  Future<void> _requestBattery() async {
    final ok = await NativeBridge.requestBatteryOptimizationExemption();
    await _refreshPermissions();
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(ok ? '已引导加入电池优化白名单' : '请在系统电池设置中将 Talaria 设为不限制')),
      );
    }
  }

  Future<void> _openConnectionNotificationSettings() async {
    final ok = await NativeBridge.openConnectionNotificationSettings();
    if (!ok && mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('暂时无法打开保活通知设置，请在保活通知出现后重试')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final prefs = ref.watch(displayPrefs);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return SettingsScaffold(
      title: '通知',
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          _SettingsSection(
            title: '提醒方式',
            subtitle: '控制何时在系统通知栏推送新消息提醒',
            children: [
              _SegmentedSettingRow<String>(
                label: '消息通知',
                value: prefs['notify'] ?? '仅后台',
                options: const [('仅后台', '仅后台'), ('每条', '每条'), ('关闭', '关闭')],
                onChanged: (v) => ref.read(displayPrefs.notifier).set('notify', v),
              ),
            ],
          ),
          const SizedBox(height: 18),
          _SettingsSection(
            title: '系统权限',
            subtitle: '按需授权以保证后台实时接收主动消息与系统通知',
            children: [
              _PermissionRow(
                icon: Icons.notifications_active_outlined,
                title: '通知权限',
                subtitle: 'Android 13+ 需要授予通知权限',
                granted: _notificationGranted,
                onTap: _requestNotification,
              ),
              Divider(height: 20, color: p.hairline),
              _PermissionRow(
                icon: Icons.battery_saver_outlined,
                title: '电池白名单',
                subtitle: '将 Talaria 设为不限制电量，避免后台断连',
                granted: _batteryIgnored,
                onTap: _requestBattery,
              ),
              if (_canOpenConnectionSettings) ...[
                Divider(height: 20, color: p.hairline),
                _PermissionRow(
                  icon: Icons.notifications_paused_outlined,
                  title: '后台保活通知',
                  subtitle: '在系统设置中单独管理「后台保活连接」通知',
                  granted: null,
                  onTap: _openConnectionNotificationSettings,
                ),
              ],
              const SizedBox(height: 12),
              Text(
                '配置服务器后，后台连接会自动启动并请求低优先级静默通知。'
                'Android 8 及以上系统首次显示保活通知后，可返回本页单独管理该渠道。'
                '关闭该渠道不会影响重要提醒与助手主动消息通知，系统仍可能显示前台服务状态。',
                style: textTheme.labelSmall?.copyWith(color: p.textSubtle, height: 1.45),
              ),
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
    required this.subtitle,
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
      true => '已授权',
      false => '去授权',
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
              Icon(icon, size: 20, color: p.textPrimary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: textTheme.bodyMedium?.copyWith(
                        color: p.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
                    ),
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

/// Subpage 6: About Talaria.
class AboutSettingsPage extends ConsumerWidget {
  const AboutSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final config = ref.watch(configProvider);
    final url = config.baseUrl;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return SettingsScaffold(
      title: '关于 Talaria',
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          _SettingsSection(
            title: 'Talaria',
            subtitle: 'Phase 1 · 独立自托管 Hermes 个人助手客户端',
            children: [
              Row(
                children: [
                  const TalariaAppBadge(size: 38, elevated: false),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '单一连续时间线 · OpenUI 原生卡片 · 动态 Feed · MCP 主动触达',
                      style: textTheme.bodySmall?.copyWith(color: p.textMuted, height: 1.45),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: p.surfaceSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  'REST/SSE：${url.isEmpty ? '—' : url}/api/v1\n'
                  'MCP：${url.isEmpty ? '—' : url}/mcp',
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
      ),
    );
  }
}
