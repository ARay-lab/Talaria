import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';

void main() {
  test('notification lookup does not advance the snapshot or overwrite active turns', () async {
    final api = TalariaApi(
      const AppConfig(serverUrl: 'https://test.invalid', token: 'token'),
      client: MockClient((request) async {
        expect(request.headers['Authorization'], 'Bearer token');
        if (request.url.path == '/api/v1/messages/4') {
          return http.Response(jsonEncode({'id': 4, 'content_md': 'old', 'role': 'assistant'}), 200);
        }
        expect(request.url.path, '/api/v1/messages');
        return http.Response(jsonEncode({
          'turn_protocol': 1,
          'atomic_interrupt': true,
          'latest_event_id': 0,
          'pending': [{'turn_id': 405}],
          'messages': [],
        }), 200);
      }),
    );
    addTearDown(api.close);
    expect(api.cursor, isNull);
    await api.getMessages();
    expect(api.atomicInterrupt, isTrue);
    expect((await api.getMessage(4)).contentMd, 'old');
    expect(api.cursor, 0);
    expect(api.pending.single['turn_id'], 405);
  });

  test('parseSseLines skips keepalives, joins multi-line data and parses named events', () async {
    final lines = Stream<String>.fromIterable([
      ': keepalive',
      '',
      'event: message.delta',
      'data: {"type":"message.delta","delta":"Hel"}',
      '',
      'event: message.delta',
      'data: {"type":"message.delta","delta":"lo"}',
      '',
      'event: message.completed',
      'data: {"type":"message.completed",',
      'data: "message":{"id":3}}',
      '',
      'data: {"type":"tool.progress","tool":{"id":"t1"}}',
      '',
    ]);
    final frames = await parseSseLines(lines).toList();
    expect(frames.map((f) => f.event).toList(), [
      'message.delta',
      'message.delta',
      'message.completed',
      'tool.progress',
    ]);
    expect(frames[0].data['delta'], 'Hel');
    expect(frames[2].data['message']['id'], 3);
    expect(frames[3].data['tool']['id'], 't1');
  });

  test('TalariaApi adds bearer auth and encodes requests with AppConfig', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      final path = request.url.path;
      if (path == '/api/v1/messages') {
        return http.Response(
          jsonEncode({
            'messages': [
              {'id': 1, 'segment_id': 2, 'role': 'user', 'content_md': '你好', 'source_type': 'user', 'created_at': ''}
            ]
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (path == '/api/v1/feed') {
        return http.Response(jsonEncode({'items': [], 'unread_count': 0}), 200);
      }
      if (path == '/api/v1/messages/stop') {
        return http.Response(jsonEncode({'stopped': true}), 200);
      }
      if (path == '/api/v1/interactions') {
        return http.Response(jsonEncode({'id': 9, 'card_id': 'feed-1'}), 200);
      }
      if (path == '/api/v1/share') {
        return http.Response(jsonEncode({'target': 'chat', 'message': {'id': 4}}), 202);
      }
      return http.Response('{}', 200);
    });

    final config = AppConfig(serverUrl: 'http://server:8765/', token: 'tok');
    final api = TalariaApi(config, client: client);
    final messages = await api.getMessages();
    expect(messages.single.contentMd, '你好');
    expect(requests.last.url.toString(), 'http://server:8765/api/v1/messages?limit=300');
    expect(requests.last.headers['Authorization'], 'Bearer tok');

    final feed = await api.getFeed();
    expect(feed.items, isEmpty);
    expect(await api.stopMessage(), isTrue);

    await api.postInteraction(cardId: 'feed-1', actionId: 'choice:tags', payload: {'values': ['a'], 'card_id': 'feed-1'});
    final interactionBody = jsonDecode(requests.last.body) as Map<String, dynamic>;
    expect(interactionBody['card_id'], 'feed-1');
    expect(interactionBody['action_id'], 'choice:tags');
    expect(interactionBody['payload']['values'], ['a']);

    final result = await api.share(target: 'chat', text: '看这个', url: 'https://example.com', note: '稍后读', attachmentIds: ['a1']);
    expect(result['target'], 'chat');
    final shareBody = jsonDecode(requests.last.body) as Map<String, dynamic>;
    expect(shareBody['target'], 'chat');
    expect(shareBody['url'], 'https://example.com');
    expect(shareBody['note'], '稍后读');
    expect(shareBody['attachment_ids'], ['a1']);
    api.close();
  });

  test('AppConfig derives ws endpoint and trims base url', () {
    const config = AppConfig(serverUrl: 'https://lab.example.com:8765///', token: 't');
    expect(config.baseUrl, 'https://lab.example.com:8765');
    expect(config.endpoint('/api/v1/messages', {'limit': '10'}).toString(), 'https://lab.example.com:8765/api/v1/messages?limit=10');
    expect(config.wsUri(since: 12).toString(), 'wss://lab.example.com:8765/api/v1/ws?since=12');
    final healthUri = config.wsUri(since: 12, includeHealth: true);
    expect(healthUri.queryParameters['since'], '12');
    expect(healthUri.queryParameters['health'], '1');
  });
}
