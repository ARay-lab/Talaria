import 'package:flutter/services.dart';

import 'config.dart';

class SharedContent {
  const SharedContent({
    this.text = '',
    this.url = '',
    this.subject = '',
    this.filePaths = const [],
  });

  final String text;
  final String url;
  final String subject;
  final List<String> filePaths;

  bool get isEmpty =>
      text.trim().isEmpty &&
      url.trim().isEmpty &&
      filePaths.isEmpty &&
      subject.trim().isEmpty;

  factory SharedContent.fromMap(Map<dynamic, dynamic> map) {
    final rawPaths = map['filePaths'];
    return SharedContent(
      text: '${map['text'] ?? ''}',
      url: '${map['url'] ?? ''}',
      subject: '${map['subject'] ?? ''}',
      filePaths: rawPaths is List
          ? rawPaths.map((e) => '$e').where((e) => e.isNotEmpty).toList()
          : const [],
    );
  }
}

class NativeBridge {
  static const MethodChannel _channel = MethodChannel('talaria.native');

  static Future<SharedContent?> pendingShare() async {
    try {
      final result = await _channel.invokeMethod<dynamic>('getPendingShare');
      if (result is Map) return SharedContent.fromMap(result);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
    return null;
  }

  static Future<void> consumePendingShare() async {
    try {
      await _channel.invokeMethod<void>('consumePendingShare');
    } on MissingPluginException {
      // Non-Android platforms have no native share inbox.
    } on PlatformException {
      // Ignore a stale share inbox.
    }
  }

  static Future<void> syncConfig(
    AppConfig config, {
    String? assistantName,
    String? assistantAvatarUrl,
    int? initialCursor,
  }) async {
    try {
      await _channel.invokeMethod<void>('syncConfig', {
        if (initialCursor != null) 'initialCursor': initialCursor,
        'baseUrl': config.baseUrl,
        'token': config.token,
        'assistantName': assistantName ?? config.assistantNameOverride,
        'assistantAvatarUrl': assistantAvatarUrl ?? '',
      });
    } on MissingPluginException {
      // Tests/desktop builds do not ship the Android service.
    } on PlatformException {
      // Keep Flutter UI working even if the background service rejects config.
    }
  }

  static Future<bool> startBackgroundService() async {
    try {
      final result = await _channel.invokeMethod<bool>('startService');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> stopBackgroundService() async {
    try {
      final result = await _channel.invokeMethod<bool>('stopService');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<String> serviceStatus() async {
    try {
      final result = await _channel.invokeMethod<String>('serviceStatus');
      return result ?? 'unknown';
    } on MissingPluginException {
      return 'unavailable';
    } on PlatformException {
      return 'error';
    }
  }

  static Future<bool> requestNotificationPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestNotificationPermission') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool?> isNotificationPermissionGranted() async {
    try {
      return await _channel.invokeMethod<bool>('isNotificationPermissionGranted');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> requestBatteryOptimizationExemption() async {
    try {
      return await _channel.invokeMethod<bool>('requestBatteryOptimization') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool?> isBatteryOptimizationIgnored() async {
    try {
      return await _channel.invokeMethod<bool>('isBatteryOptimizationIgnored');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> canOpenConnectionSettings() async {
    try {
      return await _channel.invokeMethod<bool>('canOpenConnectionSettings') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> openConnectionNotificationSettings() async {
    try {
      return await _channel.invokeMethod<bool>('openConnectionNotificationSettings') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> setNotificationMode(String? value) async {
    try {
      await _channel.invokeMethod<void>('notificationMode', switch (value) {
        '每条' => 'always',
        '关闭' => 'off',
        _ => 'background',
      });
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  static Future<Map?> takeNotification() async {
    try {
      return await _channel.invokeMapMethod('takeNotification');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static void setShareHandler(void Function(SharedContent content)? handler, {void Function()? onNotification}) {
    _channel.setMethodCallHandler(
      handler == null
          ? null
          : (call) async {
              if (call.method == 'notificationOpened') onNotification?.call();
              if (call.method == 'onShareReceived' && call.arguments is Map) {
                handler(SharedContent.fromMap(call.arguments as Map));
              }
              return null;
            },
    );
  }
}
