import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/config.dart';
import '../../core/error_format.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../design_system/design_system.dart';
import 'settings_scaffold.dart';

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
          TalariaSectionCard(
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
