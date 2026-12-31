import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p_path;
import 'package:path_provider/path_provider.dart';

import '../../core/api_client.dart';
import '../../core/error_format.dart';
import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/models.dart';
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
    this.bottomBar,
    this.dirty = false,
  });

  final String title;
  final Widget body;
  final Widget? bottomBar;
  final bool dirty;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || !dirty) return;
        final discard = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('放弃未保存的更改？'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('继续编辑')),
              TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('放弃更改')),
            ],
          ),
        );
        if (context.mounted && discard == true) Navigator.pop(context);
      },
      child: Scaffold(
        backgroundColor: p.canvas,
        bottomNavigationBar: bottomBar,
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
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    this.title,
    required this.children,
  });

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final eyebrow = title?.trim() ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (eyebrow.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 7),
            child: Text(
              eyebrow,
              style: textTheme.labelSmall?.copyWith(
                fontSize: 12,
                color: p.textSubtle,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.4,
              ),
            ),
          ),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: p.elevated,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: p.hairline),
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

class _CollapsibleSettingsCard extends StatelessWidget {
  const _CollapsibleSettingsCard({
    this.toggleKey,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.expanded,
    required this.onToggle,
    required this.children,
  });

  final Key? toggleKey;
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool expanded;
  final VoidCallback onToggle;
  final List<Widget> children;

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
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              key: toggleKey,
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                child: Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: p.surfaceSoft,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      alignment: Alignment.center,
                      child: Icon(icon, size: 17, color: p.textMuted),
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
                          if (subtitle != null && subtitle!.isNotEmpty) ...[
                            const SizedBox(height: 1),
                            Text(
                              subtitle!,
                              style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
                            ),
                          ],
                        ],
                      ),
                    ),
                    Icon(
                      expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      color: p.textSubtle,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Divider(height: 1, color: p.hairline),
                  const SizedBox(height: 14),
                  ...children,
                ],
              ),
            ),
        ],
      ),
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
  ServerConnectionStatus? _connectionStatus;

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
            config.isConfigured ? '已保存，正在连接…' : '已保存，缺少 Token';
        _connectionStatus =
            config.isConfigured ? null : ServerConnectionStatus.offline;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _connectionMessage = formatUserError(e, prefix: '保存失败');
          _connectionStatus = ServerConnectionStatus.offline;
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
        _connectionMessage = '请填写地址和 Token';
        _connectionStatus = ServerConnectionStatus.offline;
      });
      return;
    }
    setState(() {
      _testing = true;
      _connectionMessage = null;
      _connectionStatus = null;
    });
    final api = TalariaApi(config);
    try {
      await api.testConnection();
      final profile = await api.getProfile();
      if (!mounted) return;
      final health = ServerHealthStatus.fromProfile(profile);
      setState(() {
        if (health.hermesReachable) {
          _connectionStatus = ServerConnectionStatus.online;
          _connectionMessage = '连接成功 · ${profile.assistantName} · ${profile.model}';
        } else {
          _connectionStatus = ServerConnectionStatus.degraded;
          _connectionMessage =
              '服务已连接，但 ${hermesHealthLabel(health)} · ${profile.model}';
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _connectionMessage = formatUserError(e, prefix: '连接失败');
          _connectionStatus = ServerConnectionStatus.offline;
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
    final feedbackFg = switch (_connectionStatus) {
      ServerConnectionStatus.online => p.success,
      ServerConnectionStatus.degraded => p.warning,
      ServerConnectionStatus.offline => p.danger,
      _ => p.textPrimary,
    };
    final feedbackBg = switch (_connectionStatus) {
      ServerConnectionStatus.online => p.successSoft,
      ServerConnectionStatus.degraded => p.warningSoft,
      ServerConnectionStatus.offline => p.dangerSoft,
      _ => p.surfaceSoft,
    };
    return SettingsScaffold(
      title: '连接',
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          _SettingsSection(
            title: '服务器地址与鉴权',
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
              const SizedBox(height: 12),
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
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: feedbackBg,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        switch (_connectionStatus) {
                          ServerConnectionStatus.online => Icons.check_circle_outline_rounded,
                          ServerConnectionStatus.degraded => Icons.warning_amber_rounded,
                          ServerConnectionStatus.offline => Icons.error_outline_rounded,
                          _ => Icons.info_outline_rounded,
                        },
                        size: 17,
                        color: feedbackFg,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _connectionMessage!,
                          style: textTheme.bodySmall?.copyWith(
                            color: feedbackFg,
                            height: 1.38,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 16),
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

/// Subpage 2: Assistant identity (clickable circular avatar + name + collapsed URL advanced option).
class AssistantIdentitySettingsPage extends ConsumerStatefulWidget {
  const AssistantIdentitySettingsPage({super.key});

  @override
  ConsumerState<AssistantIdentitySettingsPage> createState() =>
      _AssistantIdentitySettingsPageState();
}

class _AssistantIdentitySettingsPageState extends ConsumerState<AssistantIdentitySettingsPage> {
  final _nameController = TextEditingController();
  final _avatarController = TextEditingController();
  bool _saving = false;
  bool _picking = false;
  bool _nameEdited = false;
  bool _avatarEdited = false;
  bool _loadingProfile = true;
  bool _migrateName = false;
  bool _migrateAvatar = false;
  bool _advancedExpanded = false;

  @override
  void initState() {
    super.initState();
    final config = ref.read(configProvider);
    _nameController.text = config.assistantNameOverride.trim();
    _avatarController.text = config.assistantAvatarOverride.trim();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_loadServerProfile());
    });
  }

  Future<void> _loadServerProfile() async {
    ProfileInfo? profile = ref.read(profileProvider).value;
    if (profile == null) {
      try {
        profile = await ref.read(profileProvider.future);
      } catch (_) {}
    }
    if (!mounted) return;
    final config = ref.read(configProvider);
    final legacyName = config.assistantNameOverride.trim();
    final legacyAvatar = config.assistantAvatarOverride.trim();
    final serverName = profile?.assistantName.trim() ?? '';
    final serverAvatar = profile?.avatarUrl?.trim() ?? '';
    final String nextName;
    if (profile == null) {
      nextName = legacyName;
    } else if (serverName.isNotEmpty && serverName != 'Hermes') {
      nextName = serverName;
    } else if (legacyName.isNotEmpty) {
      nextName = legacyName;
    } else {
      nextName = serverName;
    }
    final nextAvatar = serverAvatar.isNotEmpty ? serverAvatar : legacyAvatar;
    setState(() {
      _loadingProfile = false;
      _migrateName = profile != null && legacyName.isNotEmpty && nextName != serverName;
      _migrateAvatar = profile != null && serverAvatar.isEmpty && legacyAvatar.isNotEmpty;
      if (!_nameEdited) _nameController.text = nextName;
      if (!_avatarEdited) _avatarController.text = nextAvatar;
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    _avatarController.dispose();
    super.dispose();
  }

  void _showMessage(String message) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _onTapAvatarPreview() async {
    if (_picking || _saving) return;
    final hasCustomAvatar = _avatarController.text.trim().isNotEmpty;
    if (!hasCustomAvatar) {
      await _pickLocalAvatar();
      return;
    }
    final action = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (ctx) {
        final p = ctx.talaria;
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  leading: Icon(Icons.photo_library_outlined, color: p.textPrimary),
                  title: const Text('从相册选择图片'),
                  onTap: () => Navigator.of(ctx).pop('pick'),
                ),
                ListTile(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  leading: Icon(Icons.restart_alt_rounded, color: p.danger),
                  title: Text('恢复默认头像', style: TextStyle(color: p.danger)),
                  onTap: () => Navigator.of(ctx).pop('reset'),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted) return;
    if (action == 'pick') {
      await _pickLocalAvatar();
    } else if (action == 'reset') {
      setState(() {
        _avatarController.clear();
        _avatarEdited = true;
      });
    }
  }

  Future<void> _pickLocalAvatar() async {
    if (_picking) return;
    final api = ref.read(apiProvider);
    if (api == null) {
      _showMessage('请先配置服务器连接');
      return;
    }
    setState(() => _picking = true);
    try {
      final files = await FilePicker.pickFiles(type: FileType.image);
      if (files.isEmpty) return;
      final picked = files.first;
      final bytes = await picked.readAsBytes();
      final uploaded = await api.uploadProfileAvatar(
        filename: picked.name,
        bytes: bytes,
      );
      if (!mounted) return;
      setState(() {
        _avatarController.text = uploaded.url;
        _avatarEdited = true;
      });
    } catch (e) {
      if (mounted) _showMessage(formatUserError(e, prefix: '上传头像失败'));
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<File?> _legacyAvatarFile(AppConfig config) async {
    final path = config.assistantAvatarOverride.trim();
    if (!isLegacyAvatarPath(path, config)) return null;
    final dir = await getApplicationDocumentsDirectory();
    if (path != p_path.join(dir.path, p_path.basename(path))) return null;
    if (await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.file) {
      return null;
    }
    return File(path);
  }

  Future<void> _cleanupOldLocalAvatar(AppConfig config) async {
    try {
      final file = await _legacyAvatarFile(config);
      if (file != null) await file.delete();
    } catch (_) {}
  }

  Future<void> _save() async {
    if (_saving || _picking || _loadingProfile) return;
    final api = ref.read(apiProvider);
    if (api == null) {
      _showMessage('请先配置服务器连接');
      return;
    }
    setState(() => _saving = true);
    try {
      final previous = ref.read(configProvider);
      final updateName = _nameEdited || _migrateName;
      final updateAvatar = _avatarEdited || _migrateAvatar;
      var nextAvatar = _avatarController.text.trim();
      if (_migrateAvatar && !_avatarEdited) {
        nextAvatar = previous.assistantAvatarOverride.trim();
        if (!nextAvatar.startsWith('https://') &&
            !nextAvatar.startsWith('http://') &&
            !nextAvatar.startsWith('/api/')) {
          final localFile = await _legacyAvatarFile(previous);
          if (localFile == null) {
            _showMessage('无法迁移旧头像，请重新选择图片或恢复默认');
            return;
          }
          final uploaded = await api.uploadProfileAvatar(
            filename: p_path.basename(localFile.path),
            bytes: await localFile.readAsBytes(),
          );
          nextAvatar = uploaded.url;
        }
      }
      if (!mounted) return;
      final updated = await api.patchProfile(
        name: updateName ? _nameController.text.trim() : null,
        avatarUrl: updateAvatar && nextAvatar.isNotEmpty ? nextAvatar : null,
        updateAvatar: updateAvatar,
      );
      if (!mounted) return;
      final clearAvatar = updateAvatar || (updated.avatarUrl?.isNotEmpty ?? false);
      final clearName = updateName || updated.assistantName != 'Hermes';
      await ref.read(configProvider.notifier).saveConfig(
            previous.copyWith(
              assistantNameOverride: clearName ? '' : previous.assistantNameOverride,
              assistantAvatarOverride: clearAvatar ? '' : previous.assistantAvatarOverride,
            ),
          );
      if (clearAvatar) unawaited(_cleanupOldLocalAvatar(previous));
      if (!mounted) return;
      ref.invalidate(profileProvider);
      setState(() {
        _nameController.text = updated.assistantName;
        _avatarController.text = updated.avatarUrl?.trim() ?? '';
        _nameEdited = _avatarEdited = false;
        _migrateName = _migrateAvatar = false;
      });
      _showMessage('助手形象已保存');
    } catch (e) {
      if (mounted) _showMessage(formatUserError(e, prefix: '保存失败'));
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
        : null;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return SettingsScaffold(
      title: '助手形象',
      dirty: _nameEdited || _avatarEdited,
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          // Interactive circular avatar preview with camera badge
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Column(
              children: [
                Semantics(
                  button: true,
                  label: '更换头像',
                  child: GestureDetector(
                    key: const ValueKey('avatar-preview-tap'),
                    onTap: _picking || _saving ? null : () => unawaited(_onTapAvatarPreview()),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        AssistantAvatar(
                          avatarUrl: previewAvatar,
                          size: 84,
                          circular: true,
                        ),
                        Positioned(
                          right: -2,
                          bottom: -2,
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: p.elevated,
                              shape: BoxShape.circle,
                              border: Border.all(color: p.hairline, width: 1.2),
                              boxShadow: p.cardShadow,
                            ),
                            alignment: Alignment.center,
                            child: _picking
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : Icon(
                                    Icons.camera_alt_outlined,
                                    size: 15,
                                    color: p.textPrimary,
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  previewName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text('轻点头像更换图片', style: textTheme.labelSmall?.copyWith(color: p.textSubtle)),
              ],
            ),
          ),
          _SettingsSection(
            children: [
              TextField(
                controller: _nameController,
                enabled: !_saving,
                onChanged: (_) => setState(() => _nameEdited = true),
                decoration: const InputDecoration(
                  labelText: '助手名称',
                  hintText: '留空使用默认',
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _saving || _picking || _loadingProfile ? null : _save,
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
          const SizedBox(height: 14),
          _CollapsibleSettingsCard(
            toggleKey: const ValueKey('avatar-advanced-toggle'),
            icon: Icons.link_rounded,
            title: '高级设置',
            subtitle: '手动指定图片 URL',
            expanded: _advancedExpanded,
            onToggle: () => setState(() => _advancedExpanded = !_advancedExpanded),
            children: [
              TextField(
                controller: _avatarController,
                enabled: !_saving && !_picking,
                onChanged: (_) => setState(() => _avatarEdited = true),
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: '头像地址',
                  hintText: '图片 URL 或留空恢复默认',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Merged General & Appearance subpage (Display & Reading + Chat Interaction).
class GeneralAppearanceSettingsPage extends ConsumerWidget {
  const GeneralAppearanceSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final config = ref.watch(configProvider);
    final prefs = ref.watch(displayPrefs);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return SettingsScaffold(
      title: '通用与外观',
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          _SettingsSection(
            title: '显示与阅读',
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
          const SizedBox(height: 18),
          _SettingsSection(
            title: '对话交互',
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
            ],
          ),
        ],
      ),
    );
  }
}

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
          _SettingsSection(
            title: '提醒方式',
            children: [
              _SegmentedSettingRow<String>(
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
          _SettingsSection(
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

final wakeupSettingsProvider = FutureProvider<WakeupSettingsData?>((ref) async {
  final api = ref.watch(apiProvider);
  if (api == null) return null;
  try {
    return await api.getWakeupSettings();
  } on TalariaApiException {
    return null;
  }
});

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
          _SettingsSection(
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
        _SettingsSection(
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
        _SettingsSection(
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
        _CollapsibleSettingsCard(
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
                      _formatIsoTime(runs[i].startedAt),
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

/// Subpage: Randomized autonomous wakeup settings.
class WakeupSettingsPage extends ConsumerStatefulWidget {
  const WakeupSettingsPage({super.key});

  @override
  ConsumerState<WakeupSettingsPage> createState() => _WakeupSettingsPageState();
}

class _WakeupSettingsPageState extends ConsumerState<WakeupSettingsPage> {
  final TextEditingController _customPromptController = TextEditingController();
  WakeupSettingsData? _data;
  WakeupConfig? _config;
  bool _loading = true;
  bool _saving = false;
  bool _triggering = false;
  bool _advancedExpanded = false;
  bool _debugExpanded = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  @override
  void dispose() {
    _customPromptController.dispose();
    super.dispose();
  }

  bool get _hasUnsavedChanges {
    final current = _config;
    final baseline = _data?.config;
    if (current == null || baseline == null) return false;
    final curMap = current.toJson();
    final baseMap = baseline.toJson();
    for (final entry in curMap.entries) {
      if (baseMap[entry.key] != entry.value) return true;
    }
    return false;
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
      final data = await api.getWakeupSettings();
      if (!mounted) return;
      _applyData(data);
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = formatUserError(e, prefix: '加载随机唤醒设置失败');
        });
      }
    }
  }

  void _applyData(WakeupSettingsData data, {bool syncConfig = true}) {
    if (!mounted) return;
    setState(() {
      if (syncConfig) {
        _config = data.config;
        _customPromptController.text = data.config.customPrompt;
        _data = data;
      } else {
        _data = WakeupSettingsData(
          configured: data.configured,
          config: _data?.config ?? data.config,
          state: data.state,
          recentLogs: data.recentLogs,
        );
      }
      _loading = false;
      _error = null;
    });
  }

  void _updateConfig(WakeupConfig Function(WakeupConfig) update) {
    final config = _config;
    if (config == null || _data?.configured != true) return;
    setState(() => _config = update(config));
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _save() async {
    if (_saving || _config == null || _data?.configured != true) return;
    final api = ref.read(apiProvider);
    if (api == null) {
      _toast('尚未配置服务器连接');
      return;
    }
    setState(() => _saving = true);
    try {
      final baseline = _data!.config.toJson();
      final changes = _config!.toJson()
        ..removeWhere((key, value) => baseline[key] == value);
      final updated = await api.patchWakeupSettings(changes);
      if (!mounted) return;
      _applyData(updated);
      ref.invalidate(wakeupSettingsProvider);
      _toast('随机唤醒设置已保存');
    } catch (e) {
      _toast(formatUserError(e, prefix: '保存失败'));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _trigger({required bool dryRun, required bool force}) async {
    if (_triggering) return;
    final api = ref.read(apiProvider);
    if (api == null) {
      _toast('尚未配置服务器连接');
      return;
    }
    setState(() => _triggering = true);
    try {
      final result = await api.triggerWakeup(dryRun: dryRun, force: force);
      if (!mounted) return;
      _applyData(result.data, syncConfig: false);
      ref.invalidate(wakeupSettingsProvider);
      final label = result.log?.outcomeLabel ?? '已执行';
      final reason = result.log?.reason.trim() ?? '';
      final prefix = dryRun ? '试跑预检' : '试唤醒';
      _toast(reason.isEmpty ? '$prefix：$label' : '$prefix：$label · $reason');
    } catch (e) {
      _toast(formatUserError(e, prefix: '执行失败'));
    } finally {
      if (mounted) setState(() => _triggering = false);
    }
  }

  Future<void> _pickTime({required bool start}) async {
    final config = _config;
    if (config == null) return;
    final raw = start ? config.quietStart : config.quietEnd;
    final parts = raw.split(':');
    final initial = TimeOfDay(
      hour: int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? (start ? 23 : 8),
      minute: int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0,
    );
    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
      helpText: start ? '选择静默开始时间' : '选择静默结束时间',
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child ?? const SizedBox.shrink(),
      ),
    );
    if (picked == null || !mounted) return;
    final hour = picked.hour.toString().padLeft(2, '0');
    final minute = picked.minute.toString().padLeft(2, '0');
    final formatted = '$hour:$minute';
    _updateConfig(
      (c) => start ? c.copyWith(quietStart: formatted) : c.copyWith(quietEnd: formatted),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final dirty = _data?.configured == true && _hasUnsavedChanges;

    return SettingsScaffold(
      title: '随机唤醒',
      dirty: dirty,
      body: _buildBody(context, dirty ? 16 : bottomInset),
      bottomBar: dirty
          ? Container(
              key: const ValueKey('wakeup-save-bar'),
              decoration: BoxDecoration(
                color: p.elevated,
                border: Border(top: BorderSide(color: p.hairline)),
                boxShadow: p.cardShadow,
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '有未保存的更改',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: p.textMuted,
                                fontWeight: FontWeight.w500,
                              ),
                        ),
                      ),
                      FilledButton.icon(
                        onPressed: _saving ? null : _save,
                        icon: _saving
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.check_rounded, size: 17),
                        label: Text(_saving ? '保存中…' : '保存设置'),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : null,
    );
  }

  Widget _buildBody(BuildContext context, double bottomInset) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final padding = EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset);
    if (_loading && _config == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final config = _config;
    if (config == null) {
      return ListView(
        padding: padding,
        children: [
          _SettingsSection(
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
    final data = _data ?? const WakeupSettingsData();
    final state = data.state;
    final logs = data.recentLogs;

    return ListView(
      padding: padding,
      children: [
        IgnorePointer(ignoring: !data.configured, child: Opacity(
          opacity: data.configured ? 1 : .6, child: _SettingsSection(
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '启用随机唤醒',
                        style: textTheme.bodyMedium?.copyWith(
                          fontSize: 14.5,
                          color: p.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (!data.configured) ...[
                        const SizedBox(height: 2),
                        Text(
                          '服务端未配置唤醒',
                          style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
                        ),
                      ],
                    ],
                  ),
                ),
                Switch(
                  value: config.enabled,
                  onChanged: !data.configured ? null : (value) => _updateConfig((c) => c.copyWith(enabled: value)),
                ),
              ],
            ),
            Divider(height: 22, color: p.hairline),
            Text(
              '睡眠静默',
              style: textTheme.bodyMedium?.copyWith(
                fontSize: 14.5,
                color: p.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _WakeupTimeChip(
                    label: '开始',
                    time: config.quietStart,
                    onTap: () => _pickTime(start: true),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Icon(Icons.arrow_forward_rounded, size: 18, color: p.textSubtle),
                ),
                Expanded(
                  child: _WakeupTimeChip(
                    label: '结束',
                    time: config.quietEnd,
                    onTap: () => _pickTime(start: false),
                  ),
                ),
              ],
            ),
            Divider(height: 22, color: p.hairline),
            _WakeupStepperRow(
              label: '每日唤醒上限',
              value: config.maxWakeupsPerDay,
              min: 1,
              max: 20,
              onChanged: (value) =>
                  _updateConfig((c) => c.copyWith(maxWakeupsPerDay: value)),
            ),
            Divider(height: 22, color: p.hairline),
            _WakeupStepperRow(
              label: '每日消息条数上限',
              value: config.maxMessagesPerDay,
              min: 1,
              max: 20,
              onChanged: (value) =>
                  _updateConfig((c) => c.copyWith(maxMessagesPerDay: value)),
            ),
          ],
        ))),
        const SizedBox(height: 14),
        if (data.configured) _buildAdvancedCard(context, config),
        const SizedBox(height: 18),
        _SettingsSection(
          title: '今日状态',
          children: [
            Row(
              children: [
                Expanded(
                  child: _WakeupStatusPill(
                    label: '今日已唤醒',
                    value: '${state.dailyWakeups} 次',
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _WakeupStatusPill(
                    label: '今日已发送',
                    value: '${state.dailySent} 条',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _WakeupStatusLine(label: '统计日期', value: state.dayKey.isEmpty ? '—' : state.dayKey),
            _WakeupStatusLine(label: '上次唤醒', value: _formatIsoTime(state.lastWakeupAt)),
            _WakeupStatusLine(label: '上次发送', value: _formatIsoTime(state.lastSentAt)),
            if (state.timezone != null && state.timezone!.isNotEmpty)
              _WakeupStatusLine(label: '时区', value: state.timezone!),
          ],
        ),
        const SizedBox(height: 14),
        _CollapsibleSettingsCard(
          toggleKey: const ValueKey('wakeup-debug-toggle'),
          icon: Icons.bug_report_outlined,
          title: '调试与运行记录',
          subtitle: logs.isEmpty ? '试跑预检与手动试唤醒' : '最近 ${logs.length} 条记录 · 试跑预检',
          expanded: _debugExpanded,
          onToggle: () => setState(() => _debugExpanded = !_debugExpanded),
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                    onPressed: _triggering ? null : () => _trigger(dryRun: true, force: false),
                    icon: _triggering
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.fact_check_outlined, size: 17),
                    label: const Text('试跑预检'),
                  ),
                FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: p.surfaceSoft,
                      foregroundColor: p.textPrimary,
                    ),
                    onPressed: _triggering || !data.configured
                        ? null
                        : () => _trigger(dryRun: false, force: true),
                    icon: const Icon(Icons.bolt_rounded, size: 17),
                    label: const Text('强制试唤醒一次'),
                  ),
              ],
            ),
            Divider(height: 24, color: p.hairline),
            if (logs.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  '暂无执行记录',
                  style: textTheme.bodySmall?.copyWith(color: p.textSubtle),
                ),
              )
            else ...[
              for (var i = 0; i < logs.take(10).length; i++) ...[
                if (i > 0) Divider(height: 16, color: p.hairline),
                _WakeupLogRow(log: logs[i]),
              ],
              if (logs.length > 10)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '仅显示最近 10 条，共 ${logs.length} 条',
                    style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
                  ),
                ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildAdvancedCard(BuildContext context, WakeupConfig config) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return _CollapsibleSettingsCard(
      icon: Icons.tune_rounded,
      title: '高级设置',
      expanded: _advancedExpanded,
      onToggle: () => setState(() => _advancedExpanded = !_advancedExpanded),
      children: [
        _WakeupSliderSetting(
          label: '冷却时长（小时）',
          valueText: '${config.cooldownHours.toStringAsFixed(1)} 小时',
          value: config.cooldownHours.clamp(0.5, 24.0).toDouble(),
          min: 0.5,
          max: 24.0,
          divisions: 47,
          onChanged: (v) {
            final rounded = (v * 2).round() / 2;
            _updateConfig((c) => c.copyWith(cooldownHours: rounded));
          },
        ),
        const SizedBox(height: 12),
        _WakeupSliderSetting(
          label: '放行概率（%）',
          valueText: '${(config.probability * 100).round()}%',
          value: config.probability.clamp(0.05, 1.0).toDouble(),
          min: 0.05,
          max: 1.0,
          divisions: 19,
          onChanged: (v) {
            final rounded = (v * 100).round() / 100;
            _updateConfig((c) => c.copyWith(probability: rounded));
          },
        ),
        const SizedBox(height: 12),
        _WakeupSliderSetting(
          label: '聊天后防打扰（分钟）',
          valueText: '${config.recentChatGraceMinutes} 分钟',
          value: config.recentChatGraceMinutes.clamp(0, 240).toDouble(),
          min: 0,
          max: 240,
          divisions: 24,
          onChanged: (v) {
            final rounded = (v / 10).round() * 10;
            _updateConfig((c) => c.copyWith(recentChatGraceMinutes: rounded));
          },
        ),
        const SizedBox(height: 14),
        Text(
          '补充指引（可选）',
          style: textTheme.bodySmall?.copyWith(
            color: p.textPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _customPromptController,
          minLines: 2,
          maxLines: 4,
          onChanged: (value) =>
              _updateConfig((c) => c.copyWith(customPrompt: value)),
          decoration: const InputDecoration(
            hintText: '留空使用默认',
          ),
        ),
      ],
    );
  }
}

class _WakeupTimeChip extends StatelessWidget {
  const _WakeupTimeChip({
    required this.label,
    required this.time,
    required this.onTap,
  });

  final String label;
  final String time;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Material(
      color: p.surfaceSoft,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      time,
                      style: textTheme.titleMedium?.copyWith(
                        color: p.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.schedule_rounded, size: 18, color: p.textSubtle),
            ],
          ),
        ),
      ),
    );
  }
}

class _WakeupStepperRow extends StatelessWidget {
  const _WakeupStepperRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final int value;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: textTheme.bodyMedium?.copyWith(
              fontSize: 14.5,
              color: p.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 3),
          decoration: BoxDecoration(
            color: p.surfaceSoft,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: p.hairline),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _StepperPillButton(
                tooltip: '减少$label',
                icon: Icons.remove_rounded,
                onTap: value > min ? () => onChanged(value - 1) : null,
              ),
              Container(
                constraints: const BoxConstraints(minWidth: 32),
                alignment: Alignment.center,
                child: Text(
                  '$value',
                  style: textTheme.titleSmall?.copyWith(
                    color: p.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              _StepperPillButton(
                tooltip: '增加$label',
                icon: Icons.add_rounded,
                onTap: value < max ? () => onChanged(value + 1) : null,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StepperPillButton extends StatelessWidget {
  const _StepperPillButton({
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: onTap != null,
        label: tooltip,
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 28,
              height: 28,
              child: Icon(
                icon,
                size: 16,
                color: onTap != null
                    ? p.textPrimary
                    : p.textSubtle.withValues(alpha: 0.4),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FlushSliderTrackShape extends RoundedRectSliderTrackShape {
  const _FlushSliderTrackShape();

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final trackHeight = sliderTheme.trackHeight ?? 4.0;
    final trackTop = offset.dy + (parentBox.size.height - trackHeight) / 2;
    return Rect.fromLTWH(offset.dx, trackTop, parentBox.size.width, trackHeight);
  }
}

class _WakeupSliderSetting extends StatelessWidget {
  const _WakeupSliderSetting({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
  });

  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: textTheme.bodySmall?.copyWith(
                  color: p.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              valueText,
              style: textTheme.labelSmall?.copyWith(
                color: p.accent,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            trackShape: const _FlushSliderTrackShape(),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 15),
          ),
          child: Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}

class _WakeupStatusPill extends StatelessWidget {
  const _WakeupStatusPill({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: p.surfaceSoft,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: textTheme.labelSmall?.copyWith(color: p.textSubtle)),
          const SizedBox(height: 2),
          Text(
            value,
            style: textTheme.titleSmall?.copyWith(
              color: p.textPrimary,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _WakeupStatusLine extends StatelessWidget {
  const _WakeupStatusLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Text(label, style: textTheme.bodySmall?.copyWith(color: p.textMuted)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodySmall?.copyWith(
                color: p.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WakeupLogRow extends StatelessWidget {
  const _WakeupLogRow({required this.log});

  final WakeupLogEntry log;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final (fg, bg) = switch (log.outcome) {
      'woken_sent' => (p.success, p.successSoft),
      'woken_error' => (p.danger, p.dangerSoft),
      'dry_run_ready' => (p.accent, p.accentSoft),
      _ => (p.textMuted, p.surfaceSoft),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: bg,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      log.outcomeLabel,
                      style: textTheme.labelSmall?.copyWith(
                        color: fg,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (log.sentMessageId != null)
                    Text(
                      '消息 #${log.sentMessageId}',
                      style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              _formatIsoTime(log.checkedAt),
              style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
            ),
          ],
        ),
        if (log.reason.trim().isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            log.reason,
            style: textTheme.bodySmall?.copyWith(color: p.textMuted, height: 1.35),
          ),
        ],
      ],
    );
  }
}

String _formatIsoTime(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '暂无';
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return raw;
  final local = parsed.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
}

/// Subpage: About Talaria.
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
            children: [
              Row(
                children: [
                  const TalariaAppBadge(size: 40, elevated: false),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Talaria',
                          style: textTheme.titleSmall?.copyWith(
                            color: p.textPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '自托管个人助手',
                          style: textTheme.bodySmall?.copyWith(color: p.textMuted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: p.surfaceSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  'REST/SSE：${config.isConfigured ? '$url/api/v1' : '未配置'}\n'
                  'MCP：${config.isConfigured ? '$url/mcp' : '未配置'}',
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
