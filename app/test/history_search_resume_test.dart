import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/features/chat/message_bubble.dart';
import 'package:talaria/features/chat/message_search.dart';

const cfg = AppConfig(serverUrl: 'http://example.test', token: 'test');

Map<String, dynamic> row(int id) => {
  'id': id,
  'segment_id': 1,
  'content_md': 'message $id',
  'role': 'user',
  'created_at': '2026-12-30T12:34:00Z',
};

http.Response jsonBody(Map<String, dynamic> value) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), 200);

http.Response snapshot(int id) => jsonBody({
  'messages': [row(id)],
  'latest_event_id': id * 2,
  'has_more': false,
  'turn_protocol': 1,
  'submitted_cards': ['card-$id'],
});

Future<ProviderContainer> open(TalariaApi api) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final c = ProviderContainer(
    overrides: [
      apiProvider.overrideWithValue(api),
      sharedPreferencesProvider.overrideWithValue(prefs),
      cacheEnabledProvider.overrideWithValue(false),
      profileProvider.overrideWith((_) async => null),
    ],
  );
  addTearDown(api.close);
  addTearDown(c.dispose);
  await c.read(chatControllerProvider.notifier).refresh();
  return c;
}

void main() {
  testWidgets(
    'debounced global search, next page, distant context and local jump',
    (tester) async {
      final calls = <Map>[];
      final delayed = Completer<http.Response>();
      final api = TalariaApi(
        cfg,
        client: MockClient((req) async {
          if (req.url.path == '/api/v1/messages') return snapshot(900);
          if (req.url.path == '/api/v1/messages/7/context') {
            return jsonBody({
              'messages': [row(6), row(7), row(8)],
            });
          }
          expect(req.method, 'POST');
          expect(req.url.path, '/api/v1/messages/search');
          final body = jsonDecode(utf8.decode(req.bodyBytes)) as Map;
          calls.add(body);
          if (body['query'] == 'slow') return delayed.future;
          if (body['query'] == 'message') {
            throw const SocketException('offline');
          }
          final id = body['before_id'] == null ? 900 : 7;
          return jsonBody({
            'matches': [
              {...row(id), 'snippet': 'match $id'},
            ],
            'has_more': id == 900,
          });
        }),
      );
      final c = await open(api);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: TalariaTheme.light(),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) =>
                        const MessageSearchSheet(assistantName: 'Sky'),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      Future<void> query(String text) async {
        await tester.enterText(find.byType(TextField), text);
        await tester.pump(const Duration(milliseconds: 320));
        await tester.pump();
      }

      await query('slow');
      await tester.enterText(find.byType(TextField), 'cancelled');
      await query('往事');
      delayed.complete(
        jsonBody({
          'matches': [
            {...row(1), 'snippet': 'stale'},
          ],
          'has_more': false,
        }),
      );
      await tester.pumpAndSettle();
      expect(calls.map((e) => e['query']), ['slow', '往事']);
      expect(find.text('stale'), findsNothing);
      await tester.tap(find.text('加载更多结果'));
      await tester.pumpAndSettle();
      expect(calls.last['before_id'], 900);
      await tester.tap(find.text('match 7'));
      await tester.pumpAndSettle();
      expect(find.text('消息上下文'), findsOneWidget);
      final match = tester
          .widgetList<MessageBubble>(find.byType(MessageBubble))
          .singleWhere((b) => b.highlighted);
      expect(match.message.id, 7);
      expect(c.read(chatControllerProvider).messages.single.id, 900);
      expect(api.cursor, 1800);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('match 7'), findsOneWidget);
      await query('message');
      await tester.pumpAndSettle();
      expect(find.textContaining('全量搜索暂不可用'), findsOneWidget);
      await tester.tap(find.text('message 900'));
      await tester.pumpAndSettle();
      expect(c.read(focusMessageProvider)?.messageId, 900);
      expect(find.text('搜索历史消息'), findsNothing);
    },
  );

  test(
    'resume bypasses an in-flight sync and rejects stale data and metadata',
    () async {
      final stale = Completer<http.Response>();
      final started = Completer<void>();
      var count = 0;
      final api = TalariaApi(
        cfg,
        client: MockClient((req) async {
          if (++count == 2) {
            started.complete();
            return stale.future;
          }
          return snapshot(count);
        }),
      );
      final c = await open(api);
      final chat = c.read(chatControllerProvider.notifier);
      final previous = chat.refresh();
      await started.future;
      await chat.refreshOnResume().timeout(const Duration(seconds: 2));
      expect(api.cursor, 6);
      stale.complete(snapshot(2));
      await previous;
      expect(api.cursor, 6);
      expect(api.submitted, {'card-3'});
      expect(c.read(chatControllerProvider).messages.map((m) => m.id), [1, 3]);
      expect(c.read(chatControllerProvider).error, isNull);
    },
  );
}
