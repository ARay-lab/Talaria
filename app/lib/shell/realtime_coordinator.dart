import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/config.dart';
import '../core/models.dart';
import '../core/native_bridge.dart';
import '../core/providers.dart';
import '../core/realtime.dart';

/// Coordinates WebSocket realtime subscriptions, event fan-out to feature
/// controllers, and native background-service config synchronization.
class RealtimeCoordinator {
  RealtimeCoordinator(this._ref);

  final WidgetRef _ref;
  TalariaRealtime? _realtime;
  StreamSubscription<Map<String, dynamic>>? _eventSub;
  StreamSubscription<bool>? _statusSub;
  bool _disposed = false;

  void syncNativeConfig(
    AppConfig config,
    ProfileInfo? profile, {
    int? initialCursor,
  }) {
    final rawAvatar = effectiveAssistantAvatar(config, profile);
    final resolvedAvatar = config.resolveUrl(rawAvatar) ?? rawAvatar ?? '';
    unawaited(
      NativeBridge.syncConfig(
        config,
        initialCursor: initialCursor,
        assistantName: effectiveAssistantName(config, profile),
        assistantAvatarUrl: resolvedAvatar,
      ),
    );
  }

  void connect(AppConfig config) {
    if (_disposed) return;
    disconnect();
    final profile = _ref.read(displayProfileProvider);
    syncNativeConfig(
      config,
      profile,
      initialCursor: _ref.read(apiProvider)?.cursor,
    );
    if (!config.isConfigured) {
      _ref.read(serverHealthProvider.notifier).reset();
      _ref.read(chatControllerProvider.notifier).setOnline(false);
      return;
    }
    final realtime = TalariaRealtime(
      config,
      since: _ref.read(apiProvider)?.cursor ?? -1,
    );
    _realtime = realtime;
    _eventSub = realtime.events.listen(_onRealtimeEvent);
    _statusSub = realtime.status.listen((online) {
      if (_disposed) return;
      _ref.read(chatControllerProvider.notifier).setOnline(online);
      if (online) {
        _ref.read(feedControllerProvider.notifier).clearError();
        _ref.read(goalsControllerProvider.notifier).clearError();
      }
    });
    realtime.connect();
  }

  void resume() {
    if (_disposed) return;
    _realtime?.resume();
    _ref.invalidate(deletedResourcesProvider);
    unawaited(_ref.read(chatControllerProvider.notifier).refreshOnResume());
  }

  void disconnect() {
    _eventSub?.cancel();
    _statusSub?.cancel();
    _eventSub = null;
    _statusSub = null;
    final old = _realtime;
    _realtime = null;
    if (old != null) {
      unawaited(old.dispose());
    }
  }

  void dispose() {
    _disposed = true;
    disconnect();
  }

  void _onRealtimeEvent(Map<String, dynamic> envelope) {
    if (_disposed) return;
    final type = '${envelope['type'] ?? ''}';
    if (type == 'resource.purged') {
      _ref.invalidate(deletedResourcesProvider);
    } else if (type.startsWith('chat.') || type.startsWith('turn.')) {
      _ref.read(chatControllerProvider.notifier).applyRealtimeEvent(envelope);
    } else if (type.startsWith('feed.')) {
      unawaited(_ref.read(feedControllerProvider.notifier).refresh());
    } else if (type.startsWith('goal.')) {
      _ref.read(goalsControllerProvider.notifier).applyRealtimeEvent(envelope);
    } else if (type == 'profile.updated') {
      _ref.invalidate(profileProvider);
    } else if (type == 'server.health') {
      final payload = envelope['payload'];
      if (payload is Map) {
        _ref
            .read(serverHealthProvider.notifier)
            .applyEvent(payload.cast<String, dynamic>());
      }
    }
  }
}
