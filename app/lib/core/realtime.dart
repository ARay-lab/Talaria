import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'config.dart';

class TalariaRealtime {
  TalariaRealtime(this.config, {this.since = 0});

  final AppConfig config;
  int since;
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  final _status = StreamController<bool>.broadcast();
  WebSocketChannel? _channel;
  StreamSubscription? _subscription;
  Timer? _reconnectTimer;
  Timer? _pingTimer;
  int _attempt = 0;
  bool _disposed = false;

  Stream<Map<String, dynamic>> get events => _events.stream;
  Stream<bool> get status => _status.stream;

  void connect() {
    if (_disposed) return;
    _open();
  }

  void _open() {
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
      unawaited(channel.ready.then((_) {
        if (_disposed || _channel != channel) return;
        _attempt = 0;
        _status.add(true);
      }).catchError((_) {
        _scheduleReconnect(channel);
      }));
      _subscription = channel.stream.listen(
        (raw) {
          try {
            final decoded = jsonDecode('$raw');
            if (decoded is! Map) return;
            final map = decoded.cast<String, dynamic>();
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
