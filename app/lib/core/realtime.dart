import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'config.dart';

class TalariaRealtime {
  TalariaRealtime(
    this.config, {
    this.since = 0,
    this.resumeProbeTimeout = const Duration(seconds: 3),
  });

  final Duration resumeProbeTimeout;

  final AppConfig config;
  int since;
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  final _status = StreamController<bool>.broadcast();
  WebSocketChannel? _channel;
  StreamSubscription? _subscription;
  Timer? _reconnectTimer;
  Timer? _pingTimer;
  Timer? _resumeProbe;
  int _attempt = 0;
  bool _disposed = false;

  Stream<Map<String, dynamic>> get events => _events.stream;
  Stream<bool> get status => _status.stream;

  void connect() {
    if (_disposed) return;
    _open();
  }

  void resume() {
    if (_disposed || _resumeProbe != null) return;
    final channel = _channel;
    if (channel == null) {
      _open();
      return;
    }
    void reconnect() {
      if (_disposed || channel != _channel) return;
      _status.add(false);
      _open(); // Preserve the last delivered event ID across network changes.
    }

    try {
      _resumeProbe = Timer(resumeProbeTimeout, reconnect);
      channel.sink.add(jsonEncode({'type': 'ping'}));
    } catch (_) {
      reconnect();
    }
  }

  void _open() {
    _reconnectTimer?.cancel();
    _cancelSocket();
    final uri = config.wsUri(since: since, includeHealth: true);
    try {
      final channel = IOWebSocketChannel.connect(
        uri,
        headers: {'Authorization': 'Bearer ${config.token}'},
        pingInterval: const Duration(seconds: 45),
        connectTimeout: const Duration(seconds: 10),
      );
      _channel = channel;
      _pingTimer?.cancel();
      _pingTimer = Timer.periodic(const Duration(seconds: 45), (_) {
        try {
          channel.sink.add(jsonEncode({'type': 'ping'}));
        } catch (_) {}
      });
      unawaited(
        channel.ready
            .then((_) {
              if (_disposed || _channel != channel) return;
              _attempt = 0;
              _status.add(true);
            })
            .catchError((_) {
              _scheduleReconnect(channel);
            }),
      );
      _subscription = channel.stream.listen(
        (raw) {
          if (_disposed || channel != _channel) return;
          try {
            final decoded = jsonDecode('$raw');
            if (decoded is! Map) return;
            final map = decoded.cast<String, dynamic>();
            _resumeProbe?.cancel();
            _resumeProbe = null;
            if (map['type'] == 'pong') {
              if (_channel == channel) {
                _attempt = 0;
                _status.add(true);
              }
              return;
            }
            final id = map['event_id'];
            if (id is num && id.toInt() > since) since = id.toInt();
            _attempt = 0;
            _status.add(true);
            _events.add(map);
          } catch (_) {}
        },
        onDone: () => _scheduleReconnect(channel),
        onError: (_) => _scheduleReconnect(channel),
        cancelOnError: true,
      );
    } catch (_) {
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect([WebSocketChannel? channel]) {
    if (_disposed) return;
    if (channel != null && channel != _channel) return;
    _status.add(false);
    _cancelSocket();
    _reconnectTimer?.cancel();
    final delaySeconds = [1, 2, 4, 8, 15, 30][_attempt.clamp(0, 5)];
    _attempt++;
    _reconnectTimer = Timer(Duration(seconds: delaySeconds), _open);
  }

  void _cancelSocket() {
    _resumeProbe?.cancel();
    _resumeProbe = null;
    _pingTimer?.cancel();
    _pingTimer = null;
    _subscription?.cancel();
    _subscription = null;
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
  }

  Future<void> dispose() async {
    _disposed = true;
    _reconnectTimer?.cancel();
    _cancelSocket();
    await _events.close();
    await _status.close();
  }
}
