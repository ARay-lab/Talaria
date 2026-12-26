import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/realtime.dart';

void main() {
  test('reports online once websocket handshake completes without any events', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <WebSocket>[];
    server.listen((request) async {
      sockets.add(await WebSocketTransformer.upgrade(request));
    });

    final realtime = TalariaRealtime(
      AppConfig(serverUrl: 'http://127.0.0.1:${server.port}', token: 'test-token'),
    );
    addTearDown(() async {
      await realtime.dispose();
      for (final socket in sockets) {
        await socket.close();
      }
      await server.close(force: true);
    });

    final online = Completer<void>();
    final statuses = <bool>[];
    final sub = realtime.status.listen((status) {
      statuses.add(status);
      if (status && !online.isCompleted) online.complete();
    });
    addTearDown(sub.cancel);

    realtime.connect();
    await online.future.timeout(const Duration(seconds: 5));
    expect(statuses, contains(true));
  });
}
