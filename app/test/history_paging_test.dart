import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/db/app_database.dart';
import 'package:talaria/core/media_cache.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/features/chat/chat_page.dart';

const config = AppConfig(serverUrl: 'https://example.test', token: 'token-a');

Message message(int id) =>
    Message(id: id, role: 'user', contentMd: 'row $id', segmentId: 1);

class History {
  int total = 85;
  Object? failure;
  final calls = <Map<String, String>>[];

  Future<http.Response> handle(http.Request request) async {
    if (request.url.path != '/api/v1/messages') return http.Response('{}', 200);
    final args = request.url.queryParameters;
    calls.add(args);
    if (failure != null) throw failure!;
    final limit = int.parse(args['limit']!);
    final after = int.tryParse(args['after_id'] ?? '');
    final before = int.tryParse(args['before_id'] ?? '');
    final ids = List.generate(
      total,
      (i) => i + 1,
    ).where((id) => id > (after ?? 0) && id < (before ?? total + 1)).toList();
    final page = after != null
        ? ids.take(limit)
        : ids.reversed.take(limit).toList().reversed;
    return http.Response(
      jsonEncode({
        'messages': [for (final id in page) message(id).toJson()],
        'has_more': ids.length > limit,
        if (before == null) ...{
          'latest_event_id': total * 2,
          'turn_protocol': 1,
          'submitted_cards': ['card-1'],
        },
      }),
      200,
    );
  }

  Future<ProviderContainer> open({AppDatabase? db}) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': config.baseUrl,
      'talaria.token': config.token,
    });
    final prefs = await SharedPreferences.getInstance();
    final api = TalariaApi(config, client: MockClient(handle));
    addTearDown(api.close);
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(db != null),
        databaseProvider.overrideWithValue(db),
        profileProvider.overrideWith((ref) async => null),
        commandsProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(c.dispose);
    await c.read(chatControllerProvider.notifier).initialize();
    return c;
  }
}

void main() {
  test(
    'upgrade replaces unscoped v1 rows and preserves other metadata',
    () async {
      final db = AppDatabase(
        NativeDatabase.memory(
          setup: (sqlite) {
            sqlite.execute("""
        CREATE TABLE cached_messages (id INTEGER PRIMARY KEY, content_md TEXT);
        INSERT INTO cached_messages VALUES (12, 'legacy');
        CREATE TABLE cached_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        INSERT INTO cached_meta VALUES ('cached_messages_server', 'legacy'),
                                       ('goal', 'preserved');
        PRAGMA user_version = 1;
      """);
          },
        ),
      );
      addTearDown(db.close);
      expect(await db.readCachedMessages(), isEmpty);
      expect(await db.getMeta('cached_messages_server'), isNull);
      expect(await db.getMeta('goal'), 'preserved');
      await db.cacheMessages([message(8)], serverKey: config.cacheKey);
      expect(
        (await db.readCachedMessages(serverKey: config.cacheKey)).single.id,
        8,
      );
    },
  );

  test(
    'first live message is durable even if the initial page was empty',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final h = History()..total = 0;
      final c = await h.open(db: db);
      final chat = c.read(chatControllerProvider.notifier);
      chat.addIncomingMessage(message(1));
      expect(
        (await db.readCachedMessages(serverKey: config.cacheKey)).single.id,
        1,
      );
      h.total = 1;
      await chat.refreshOnResume();
      final rows = c.read(chatControllerProvider).messages;
      await chat.refreshOnResume();
      expect(h.calls.last['after_id'], '1');
      expect(c.read(chatControllerProvider).messages, same(rows));
    },
  );

  test('backward pages preserve the snapshot and resume follows confirmed IDs only', () async {
    final h = History();
    final c = await h.open();
    final chat = c.read(chatControllerProvider.notifier);
    ChatState read() => c.read(chatControllerProvider);
    expect(h.calls.single, {'limit': '40'});
    expect(read().messages.first.id, 46);
    await Future.wait([chat.loadOlder(), chat.loadOlder()]);
    expect(h.calls.length, 2);
    expect(h.calls.last['before_id'], '46');
    expect(c.read(apiProvider)!.cursor, 170);
    expect(c.read(apiProvider)!.submitted, {'card-1'});
    expect(read().messages.length, 80);
    await chat.loadOlder();
    expect(read().hasOlder, false);
    chat.addIncomingMessage(message(88));
    h.total = 88;
    await chat.refreshOnResume();
    expect(h.calls.last['after_id'], '85');
    expect(read().messages.map((m) => m.id), List.generate(88, (i) => i + 1));
    h.total = 200;
    await chat.refreshOnResume();
    expect(h.calls.last, {'limit': '40'});
    expect(read().messages.first.id, 161);
    expect(read().messages.length, 40);
    await chat.loadOlder();
    expect(h.calls.last['before_id'], '161');
  });

  test(
    'cold start reads one page offline, earlier cached pages remain available',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final h = History();
      final c = await h.open(db: db);
      await c.read(chatControllerProvider.notifier).loadOlder();
      expect(await db.messageCursor(config.cacheKey), 85);
      h.failure = TimeoutException('offline');
      final offline = await h.open(db: db);
      expect(h.calls.last['after_id'], '85');
      expect(offline.read(chatControllerProvider).messages.length, 40);
      expect(offline.read(chatControllerProvider).error, isNull);
      final count = h.calls.length;
      await offline.read(chatControllerProvider.notifier).loadOlder();
      expect(h.calls.length, count);
      expect(offline.read(chatControllerProvider).messages.length, 80);
      await offline.read(chatControllerProvider.notifier).loadOlder();
      expect(offline.read(chatControllerProvider).olderFailed, true);
      h.failure = null;
      await offline.read(chatControllerProvider.notifier).loadOlder();
      expect(offline.read(chatControllerProvider).messages.length, 85);
      expect(offline.read(chatControllerProvider).olderFailed, false);
      expect(
        await db.readCachedMessages(
          serverKey: config.copyWith(token: 'token-b').cacheKey,
        ),
        isEmpty,
      );
      expect(config.cacheKey, isNot(contains('token-a')));
    },
  );

  test(
    'cache keeps original reply ordering metadata and structured content',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const reply = Message(
        id: 60,
        segmentId: 2,
        segmentExternalId: 'segment',
        role: 'assistant',
        replyToTurnId: 55,
        contentMd: 'text',
        interaction: {'card_id': 'c'},
        quoteRef: {'message_id': 2},
      );
      await db.cacheMessages(
        [reply],
        serverKey: config.cacheKey,
        syncedThrough: 60,
      );
      await db.cacheMessages([message(66)], serverKey: config.cacheKey);
      expect(await db.messageCursor(config.cacheKey), 60);
      final cached = await db.readCachedMessages(
        serverKey: config.cacheKey,
        beforeId: 66,
      );
      expect(cached.single.toJson(), reply.toJson());
    },
  );

  test(
    'avatar identity survives offline startup without caching health',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      ProviderContainer open(AppConfig cfg, {bool offline = false}) {
        final api = TalariaApi(
          cfg,
          client: MockClient((request) async {
            if (offline) throw const SocketException('offline');
            return http.Response(
              jsonEncode({
                'assistant': {'name': 'Sky', 'avatar_url': '/img'},
                'server': {
                  'health': {'reachable': true},
                },
              }),
              200,
            );
          }),
        );
        addTearDown(api.close);
        final c = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            apiProvider.overrideWithValue(api),
          ],
        );
        addTearDown(c.dispose);
        return c;
      }

      final online = open(config);
      expect(
        (await online.read(profileProvider.future))?.hermesReachable,
        true,
      );
      final offline = open(config, offline: true);
      expect(offline.read(displayProfileProvider)?.avatarUrl, '/img');
      await expectLater(
        offline.read(profileProvider.future),
        throwsA(isA<SocketException>()),
      );
      expect(offline.read(displayProfileProvider)?.assistantName, 'Sky');
      expect(offline.read(displayProfileProvider)?.hermesReachable, false);
      final other = open(config.copyWith(token: 'other'), offline: true);
      expect(other.read(displayProfileProvider), isNull);
      await expectLater(
        other.read(profileProvider.future),
        throwsA(isA<SocketException>()),
      );
    },
  );

  test('transient banner clears on incoming messages and successful sync, auth stays visible', () async {
    final h = History()..failure = TimeoutException('offline');
    final c = await h.open();
    final chat = c.read(chatControllerProvider.notifier);
    ChatState read() => c.read(chatControllerProvider);
    expect(read().error, contains('请求超时'));
    chat.addIncomingMessage(message(85));
    expect(read().error, isNull);
    await chat.refresh();
    expect(read().error, isNull);
    h.failure = TalariaApiException('unauthorized', statusCode: 401);
    await chat.refresh();
    expect(read().error, contains('访问令牌'));
    chat.addIncomingMessage(message(85));
    expect(read().error, contains('访问令牌'));
    h.failure = null;
    await chat.refresh();
    expect(read().error, isNull);
    expect(read().messages.length, 40);
  });

  test(
    'media cache coalesces loads, survives recreation and isolates credentials',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'talaria-media-test',
      );
      addTearDown(() => directory.delete(recursive: true));
      const url = 'https://example.test/api/v1/attachments/img';
      const auth = {'Authorization': 'Bearer private'};
      var calls = 0;
      Future<Uint8List> fetch() async => Uint8List.fromList([++calls, 2, 3]);
      final cache = MediaCache(directory: directory, budget: 5);
      await Future.wait([
        cache.get(url, auth, fetch),
        cache.get(url, auth, fetch),
      ]);
      final cold = MediaCache(directory: directory, budget: 5);
      expect(await cold.get(url, auth, fetch), [1, 2, 3]);
      expect(await cold.get(url, null, fetch), [2, 2, 3]);
      expect(calls, 2);
      expect(directory.listSync().single.path, isNot(contains('private')));
      expect(
        DiskNetworkImage(url, headers: auth),
        isNot(DiskNetworkImage(url)),
      );
    },
  );

  testWidgets('prepending history keeps the previous top message anchored', (
    tester,
  ) async {
    final h = History();
    final c = await h.open();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const Scaffold(body: ChatPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('row 46'), findsOneWidget);
    final y = tester.getTopLeft(find.text('row 46')).dy;
    await c.read(chatControllerProvider.notifier).loadOlder();
    await tester.pumpAndSettle();
    expect(scroll.position.minScrollExtent, lessThan(-1000));
    expect(tester.getTopLeft(find.text('row 46')).dy, closeTo(y, 1));
  });
}
