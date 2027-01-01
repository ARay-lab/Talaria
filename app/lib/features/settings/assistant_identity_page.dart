import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p_path;
import 'package:path_provider/path_provider.dart';

import '../../core/config.dart';
import '../../core/error_format.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../design_system/design_system.dart';
import 'settings_scaffold.dart';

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
          TalariaSectionCard(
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
          TalariaCollapsibleCard(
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
