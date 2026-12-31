import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/realtime.dart';

void main() {
  test(
    'reports online once websocket handshake completes without any events',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final sockets = <WebSocket>[];
      server.listen((request) async {
        sockets.add(await WebSocketTransformer.upgrade(request));
      });

      final realtime = TalariaRealtime(
        AppConfig(
          serverUrl: 'http://127.0.0.1:${server.port}',
          token: 'test-token',
        ),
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
    },
  );

  test(
    'resume retires keep-alive sockets but leaves a live SSE request intact',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final api = TalariaApi(
        AppConfig(serverUrl: 'http://127.0.0.1:${server.port}', token: 't'),
      );
      final ports = <int>[];
      final finish = Completer<void>();
      final first = Completer<void>();
      addTearDown(() async {
        if (!finish.isCompleted) finish.complete();
        api.close();
        await server.close(force: true);
      });
      server.listen((req) async {
        final res = req.response;
        if (req.uri.path.endsWith('/stream')) {
          res.headers.contentType = ContentType('text', 'event-stream');
          res.bufferOutput = false;
          res.write('event: message.delta\ndata: {"seq":1}\n\n');
          await res.flush();
          await finish.future;
          res.write('event: message.completed\ndata: {"seq":2}\n\n');
        } else {
          ports.add(req.connectionInfo!.remotePort);
          res.write('{"messages":[]}');
        }
        await res.close();
      });
      final events = api.follow(1, 0).map((frame) {
        if (!first.isCompleted) first.complete();
        return frame.event;
      }).toList();
      await first.future.timeout(const Duration(seconds: 3));
      await api.getMessages();
      api.resumeConnections();
      await api.getMessages();
      expect(ports.toSet().length, 2);
      finish.complete();
      expect(await events, ['message.delta', 'message.completed']);
    },
  );

  test('resume probes websocket and reopens only a silent socket with its live cursor', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final cursors = <String?>[];
    final sockets = <WebSocket>[];
    final rt = TalariaRealtime(
      AppConfig(serverUrl: 'http://127.0.0.1:${server.port}', token: 't'),
      since: 12,
      resumeProbeTimeout: const Duration(milliseconds: 150),
    );
    addTearDown(() async {
      await rt.dispose();
      for (final s in sockets) {
        await s.close();
      }
      await server.close(force: true);
    });
    server.listen((req) async {
      cursors.add(req.uri.queryParameters['since']);
      final s = await WebSocketTransformer.upgrade(req);
      sockets.add(s);
      final healthy = sockets.length > 1;
      s.listen((data) {
        if (healthy) s.add('{"type":"pong"}');
      });
      s.add(jsonEncode({'type': 'seed', 'event_id': healthy ? 99 : 91}));
    });
    final first = rt.events.first;
    rt.connect();
    await first.timeout(const Duration(seconds: 3));
    final next = rt.events.first;
    rt.resume();
    rt.resume();
    await next.timeout(const Duration(seconds: 3));
    expect(rt.since, 99);
    rt.resume();
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(cursors, ['12', '91']);
  });
}
