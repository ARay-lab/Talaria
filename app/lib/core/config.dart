import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart' show ProfileInfo;

class AppConfig {
  const AppConfig({
    this.serverUrl = 'http://10.0.2.2:8765',
    this.token = '',
    this.assistantNameOverride = '',
    this.assistantAvatarOverride = '',
    this.themeMode = 'system',
  });

  final String serverUrl;
  final String token;
  final String assistantNameOverride;
  final String assistantAvatarOverride;
  final String themeMode;

  bool get isConfigured =>
      serverUrl.trim().isNotEmpty && token.trim().isNotEmpty;

  String get baseUrl => serverUrl.trim().replaceAll(RegExp(r'/+$'), '');

  // Scope private cached content to the exact server and credential.
  String get cacheKey => '$baseUrl#${sha256.convert(utf8.encode(token))}';

  Uri endpoint(String path, [Map<String, String>? query]) {
    final base = Uri.parse('$baseUrl$path');
    if (query == null || query.isEmpty) return base;
    return base.replace(queryParameters: {...base.queryParameters, ...query});
  }

  Uri wsUri({int since = 0, String? tokenOverride, bool includeHealth = false}) {
    final base = Uri.parse('$baseUrl/api/v1/ws');
    final scheme = base.scheme == 'https' ? 'wss' : 'ws';
    return base.replace(
      scheme: scheme,
      queryParameters: {
        'since': '$since',
        if (includeHealth) 'health': '1',
        if (tokenOverride != null && tokenOverride.isNotEmpty)
          'token': tokenOverride,
      },
    );
  }

  /// Resolves server-relative paths (e.g. `/api/v1/attachments/...`) against
  /// the configured server URL while leaving external URLs untouched.
  String? resolveUrl(String? raw) {
    final value = raw?.trim() ?? '';
    if (value.isEmpty) return null;
    if (value.startsWith('http://') || value.startsWith('https://')) {
      return value;
    }
    if (value.startsWith('/')) {
      return baseUrl.isEmpty ? value : '$baseUrl$value';
    }
    return value;
  }

  AppConfig copyWith({
    String? serverUrl,
    String? token,
    String? assistantNameOverride,
    String? assistantAvatarOverride,
    String? themeMode,
  }) {
    return AppConfig(
      serverUrl: serverUrl ?? this.serverUrl,
      token: token ?? this.token,
      assistantNameOverride: assistantNameOverride ?? this.assistantNameOverride,
      assistantAvatarOverride:
          assistantAvatarOverride ?? this.assistantAvatarOverride,
      themeMode: themeMode ?? this.themeMode,
    );
  }

  static const _kServer = 'talaria.server_url';
  static const _kToken = 'talaria.token';
  static const _kName = 'talaria.assistant_name_override';
  static const _kAvatar = 'talaria.assistant_avatar_override';
  static const _kTheme = 'talaria.theme_mode';

  static AppConfig fromPrefs(SharedPreferences prefs) {
    return AppConfig(
      serverUrl: prefs.getString(_kServer) ?? 'http://10.0.2.2:8765',
      token: prefs.getString(_kToken) ?? '',
      assistantNameOverride: prefs.getString(_kName) ?? '',
      assistantAvatarOverride: prefs.getString(_kAvatar) ?? '',
      themeMode: prefs.getString(_kTheme) ?? 'system',
    );
  }

  Future<void> save(SharedPreferences prefs) async {
    await prefs.setString(_kServer, serverUrl.trim());
    await prefs.setString(_kToken, token.trim());
    await prefs.setString(_kName, assistantNameOverride.trim());
    await prefs.setString(_kAvatar, assistantAvatarOverride.trim());
    await prefs.setString(_kTheme, themeMode);
  }
}

String effectiveAssistantName(AppConfig config, ProfileInfo? profile) {
  final override = config.assistantNameOverride.trim();
  if (override.isNotEmpty) return override;
  final server = profile?.assistantName.trim() ?? '';
  return server.isNotEmpty ? server : 'Hermes';
}

String? effectiveAssistantAvatar(AppConfig config, ProfileInfo? profile) {
  final override = config.assistantAvatarOverride.trim();
  if (override.isNotEmpty) return override;
  final server = profile?.avatarUrl?.trim() ?? '';
  return server.isEmpty ? null : server;
}

final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError('sharedPreferencesProvider must be overridden');
});

class ConfigNotifier extends Notifier<AppConfig> {
  @override
  AppConfig build() {
    return AppConfig.fromPrefs(ref.watch(sharedPreferencesProvider));
  }

  Future<void> saveConfig(AppConfig next) async {
    await next.save(ref.read(sharedPreferencesProvider));
    state = next;
  }

  Future<void> setThemeMode(String mode) async {
    await saveConfig(state.copyWith(themeMode: mode));
  }
}

final configProvider = NotifierProvider<ConfigNotifier, AppConfig>(ConfigNotifier.new);

class DisplayPrefs extends Notifier<Map<String, String>> {
  @override
  Map<String, String> build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    return {
      for (final entry in const {'tools': '显示', 'font': '标准', 'interrupt': '排队', 'notify': '仅后台'}.entries)
        entry.key: prefs.getString('talaria.' + entry.key) ?? entry.value,
    };
  }

  Future<void> set(String key, String value) async {
    state = {...state, key: value};
    await ref.read(sharedPreferencesProvider).setString('talaria.$key', value);
  }
}

final displayPrefs = NotifierProvider<DisplayPrefs, Map<String, String>>(DisplayPrefs.new);
