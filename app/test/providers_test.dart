import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';

class FakeApi extends TalariaApi {
  FakeApi() : super(const AppConfig(serverUrl: 'http://fake.test', token: 't'));

  final List<String> executedCommands = [];

  Map<String, dynamic> _message({
    required int id,
    required String role,
    required String content,
    String sourceType = 'agent',
  }) =>
      {
        'id': id,
        'segment_id': 1,
        'role': role,
        'content_md': content,
        'source_type': sourceType,
        'created_at': '2026-12-26T00:00:00Z',
      };

  @override
  Stream<SseFrame> streamMessage({
    required String text,
    Map<String, dynamic>? quoteRef,
    List<String> attachmentIds = const [],
    String sourceType = 'user',
  }) async* {
    yield SseFrame('message.user', {
      'type': 'message.user',
      'message': _message(id: 10, role: 'user', content: text, sourceType: 'user'),
    });
    yield const SseFrame('message.delta', {'type': 'message.delta', 'delta': 'Hel'});
    yield SseFrame('tool.progress', {
      'type': 'tool.progress',
      'tool': {'id': 'c1', 'name': 'terminal', 'status': 'running', 'arguments': 'ls'},
    });
    yield SseFrame('tool.progress', {
      'type': 'tool.progress',
      'tool': {'id': 'c1', 'name': 'terminal', 'status': 'completed', 'output': 'ok'},
    });
    yield const SseFrame('message.delta', {'type': 'message.delta', 'delta': 'lo'});
    yield SseFrame('message.completed', {
      'type': 'message.completed',
      'message': _message(id: 11, role: 'assistant', content: 'Hello'),
    });
  }

  @override
  Future<bool> stopMessage() async => true;

  @override
  Future<Map<String, dynamic>> executeCommand(String command) async {
    executedCommands.add(command);
    return {'command': command};
  }

  @override
  Future<List<Message>> getMessages({int limit = 40, int? afterId}) async => [
        Message.fromJson(_message(id: 10, role: 'user', content: 'hi', sourceType: 'user')),
        Message.fromJson(_message(id: 11, role: 'assistant', content: 'Hello')),
        Message.fromJson(_message(id: 12, role: 'system', content: '── 新对话段落 ──')),
      ];

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async => FeedPage(
        items: const [
          FeedItem(id: 1, title: '早报', contentMd: '内容', priority: 'important'),
          FeedItem(id: 2, title: '稍后阅读', summary: '摘要'),
        ],
        unreadCount: 2,
      );

  @override
  Future<FeedItem> markFeedRead(int id) async {
    return FeedItem(id: id, title: id == 1 ? '早报' : '稍后阅读', isRead: true);
  }

  @override
  Future<FeedItem> patchFeed(int id, Map<String, dynamic> changes) async {
    return FeedItem(
      id: id,
      title: id == 1 ? '早报' : '稍后阅读',
      isStarred: (changes['is_starred'] as bool?) ?? false,
      isArchived: (changes['is_archived'] as bool?) ?? false,
      isRead: (changes['is_read'] as bool?) ?? false,
      feedback: changes['feedback'] as String?,
    );
  }

  @override
  Future<FeedItem> setFeedFeedback(
    int id,
    String? feedback, {
    int? expectedFeedbackRev,
    String? clientId,
    int? clientSeq,
  }) async {
    return FeedItem(
      id: id,
      title: id == 1 ? '早报' : '稍后阅读',
      feedback: feedback,
      isRead: feedback == 'dislike',
    );
  }

  @override
  void close() {}
}

class TurnApi extends FakeApi {
  final streams = <int, StreamController<SseFrame>>{};
  @override
  Stream<SseFrame> follow(int id, int seq) => streams.putIfAbsent(id, () => StreamController<SseFrame>()).stream;
  @override
  Future<Map<String, dynamic>> startTurn(Map<String, dynamic> body) async => {
    'turn_id': 20,
    'message': _message(id: 20, role: 'user', content: body['text']),
  };
}

class RetryApi extends TurnApi {
  late ChatController chat;
  int sends = 0;
  final stops = <int>[];
  final queries = <int>[];
  final request = <String, dynamic>{'request_id': 'stable', 'turn_id': 20, 'status': 'running'};

  @override
  Future<Map<String, dynamic>> startTurn(Map<String, dynamic> body) async {
    sends++;
    expect(body['client_request_id'], 'stable');
    expect(body['interrupt_turn_id'], 19);
    chat.accept({'turn_id': 19, 'status': 'cancelled'});
    chat.applyRealtimeEvent({'type': 'chat.message', 'payload': request});
    throw TimeoutException('response lost');
  }

  @override
  Future<void> stopTurn(int id) async => stops.add(id);

  @override
  Future<Map<String, dynamic>> turn(int id) async {
    queries.add(id);
    return request;
  }
}

void main() {
  test('direct interrupt reconciles WS acknowledgement before retry after lost response', () async {
    final api = RetryApi()
      ..turns = true
      ..atomicInterrupt = true;
    final c = ProviderContainer(overrides: [apiProvider.overrideWithValue(api)]);
    addTearDown(c.dispose);
    api.chat = c.read(chatControllerProvider.notifier);
    api.chat.accept({'turn_id': 19, 'status': 'running'});
    Future<bool> send() => api.chat.sendMessage(text: 'new', interrupt: true, requestId: 'stable');
    expect(await send(), false);
    expect(c.read(chatControllerProvider).turns, [20]);
    expect(await send(), true);
    expect(api.sends, 1);
    expect(api.queries, [20]);
    expect(api.stops, isEmpty);
    expect(c.read(chatControllerProvider).turns, [20]);
    for (final s in api.streams.values) {
      await s.close();
    }
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  test('ChatController streams SSE deltas, tools and final message without duplicates', () async {
    final api = FakeApi();
    final container = ProviderContainer(overrides: [apiProvider.overrideWithValue(api), cacheEnabledProvider.overrideWithValue(false), databaseProvider.overrideWithValue(null)]);
    addTearDown(container.dispose);

    await container.read(chatControllerProvider.notifier).sendMessage(text: 'hi');
    final state = container.read(chatControllerProvider);
    expect(state.streaming, isFalse);
    expect(state.streamingText, isEmpty);
    expect(state.messages.map((m) => m.id).toList(), [10, 11]);
    expect(state.messages.last.contentMd, 'Hello');
    expect(state.error, isNull);
  });

  test('ChatController delegates slash commands to /commands/exec and refreshes', () async {
    final api = FakeApi();
    final container = ProviderContainer(overrides: [apiProvider.overrideWithValue(api), cacheEnabledProvider.overrideWithValue(false), databaseProvider.overrideWithValue(null)]);
    addTearDown(container.dispose);

    await container.read(chatControllerProvider.notifier).sendMessage(text: '/new');
    expect(api.executedCommands, ['/new']);
    final state = container.read(chatControllerProvider);
    expect(state.messages.last.contentMd, '── 新对话段落 ──');
    expect(state.messages.last.role, 'system');
  });

  test('FeedController loads, marks read, stars and archives items', () async {
    final api = FakeApi();
    final container = ProviderContainer(overrides: [apiProvider.overrideWithValue(api), cacheEnabledProvider.overrideWithValue(false), databaseProvider.overrideWithValue(null)]);
    addTearDown(container.dispose);

    final notifier = container.read(feedControllerProvider.notifier);
    await notifier.refresh();
    var state = container.read(feedControllerProvider);
    expect(state.items.length, 2);
    expect(state.unreadCount, 2);

    await notifier.markRead(state.items.first);
    state = container.read(feedControllerProvider);
    expect(state.items.first.isRead, isTrue);
    expect(state.unreadCount, 1);

    await notifier.toggleStar(state.items.last);
    state = container.read(feedControllerProvider);
    expect(state.items.last.isStarred, isTrue);

    await notifier.archive(state.items.last);
    state = container.read(feedControllerProvider);
    expect(state.items.map((f) => f.id).toList(), [1]);
  });

  test('proactive cards and late terminal frames do not clear the current turn', () async {
    final api = TurnApi()..turns = true;
    final c = ProviderContainer(overrides: [apiProvider.overrideWithValue(api)]);
    addTearDown(c.dispose);
    final chat = c.read(chatControllerProvider.notifier);
    ChatState state() => c.read(chatControllerProvider);
    await chat.sendMessage(text: 'hi');
    chat.applyRealtimeEvent({
      'type': 'chat.proactive',
      'payload': {'message': api._message(id: 21, role: 'assistant', content: 'notice')},
    });
    expect(state().streaming, true);
    chat.accept({'turn_id': 22, 'status': 'queued', 'card_id': 'message-21'});
    expect(state().turns, [20, 22]);
    expect(state().cards.contains('message-21'), true);
    chat.applyRealtimeEvent({
      'type': 'chat.stopped',
      'payload': {'turn_id': 20, 'status': 'cancelled'},
    });
    expect(state().turns, [22]);
    api.streams[20]!.add(const SseFrame('message.completed', {}));
    api.streams[22]!.add(const SseFrame('message.delta', {'delta': 'progress', 'seq': 2}));
    await Future<void>.delayed(Duration.zero);
    expect(state().streamingText, 'progress');
    chat.applyRealtimeEvent({
      'type': 'chat.message',
      'payload': {
        'turn_id': 22,
        'status': 'completed',
        'message': api._message(id: 23, role: 'assistant', content: 'done'),
      },
    });
    chat.accept({'turn_id': 22, 'status': 'queued'});
    expect(state().turns, isEmpty);
    expect(state().streaming, false);
    expect(state().messages.last.contentMd, 'done');
    for (final s in api.streams.values) {
      await s.close();
    }
  });

  test('direct interrupt reconciles previous turn when waiting to recover with WS offline', () async {
    final queries = <int>[];
    final api = _RecoveryInterruptApi(queries)
      ..turns = true
      ..atomicInterrupt = true;
    final c = ProviderContainer(overrides: [apiProvider.overrideWithValue(api)]);
    addTearDown(c.dispose);
    final chat = c.read(chatControllerProvider.notifier);
    chat.accept({
      'turn_id': 19,
      'status': 'running',
      'message': api._message(id: 19, role: 'user', content: 'long', sourceType: 'user'),
    });
    // Simulate SSE failing into 等待恢复 without WS recovery.
    chat.state = chat.state.copyWith(streaming: false, activity: '等待恢复');

    expect(await chat.sendMessage(text: 'interrupt', interrupt: true, requestId: 'req-21'), isTrue);
    expect(queries, [19]);
    final state = c.read(chatControllerProvider);
    expect(state.turns, [21]);
    expect(state.streaming, isTrue);
    expect(state.activity, '');
    expect(state.messages.map((m) => m.id).toList(), [19, 20, 21]);

    api.streams[21]!.add(const SseFrame('message.delta', {'delta': 'fresh', 'seq': 1}));
    await Future<void>.delayed(Duration.zero);
    expect(c.read(chatControllerProvider).streamingText, 'fresh');
    for (final s in api.streams.values) {
      await s.close();
    }
  });

  test('queued turn reply sorts directly after its own user message', () async {
    final api = TurnApi()..turns = true;
    final c = ProviderContainer(overrides: [apiProvider.overrideWithValue(api)]);
    addTearDown(c.dispose);
    final chat = c.read(chatControllerProvider.notifier);
    chat.accept({
      'turn_id': 15,
      'status': 'running',
      'message': api._message(id: 15, role: 'user', content: 'first', sourceType: 'user'),
    });
    chat.accept({
      'turn_id': 16,
      'status': 'queued',
      'message': api._message(id: 16, role: 'user', content: 'queued', sourceType: 'user'),
    });
    chat.applyRealtimeEvent({
      'type': 'chat.message',
      'payload': {
        'turn_id': 15,
        'status': 'completed',
        'message': api._message(id: 17, role: 'assistant', content: 'reply-15'),
      },
    });
    chat.applyRealtimeEvent({
      'type': 'chat.message',
      'payload': {
        'turn_id': 16,
        'status': 'completed',
        'message': api._message(id: 18, role: 'assistant', content: 'reply-16'),
      },
    });
    expect(c.read(chatControllerProvider).messages.map((m) => m.id).toList(), [15, 17, 16, 18]);
    for (final s in api.streams.values) {
      await s.close();
    }
  });

  test('FeedController toggles like feedback and removes disliked items', () async {
    final api = FakeApi();
    final c = ProviderContainer(
      overrides: [
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ],
    );
    addTearDown(c.dispose);
    final feed = c.read(feedControllerProvider.notifier);
    await feed.refresh();
    expect(c.read(feedControllerProvider).items.length, 2);

    await feed.toggleLike(c.read(feedControllerProvider).items.first);
    expect(c.read(feedControllerProvider).items.first.isLiked, isTrue);

    await feed.toggleLike(c.read(feedControllerProvider).items.first);
    expect(c.read(feedControllerProvider).items.first.feedback, isNull);

    final ok = await feed.dislike(c.read(feedControllerProvider).items.last);
    expect(ok, isTrue);
    expect(c.read(feedControllerProvider).items.map((e) => e.id).toList(), [1]);
    expect(c.read(feedControllerProvider).unreadCount, 1);
  });
}

class _RecoveryInterruptApi extends TurnApi {
  _RecoveryInterruptApi(this.queries);
  final List<int> queries;

  @override
  Future<Map<String, dynamic>> startTurn(Map<String, dynamic> body) async {
    expect(body['interrupt_turn_id'], 19);
    return {
      'turn_id': 21,
      'status': 'queued',
      'message': _message(id: 21, role: 'user', content: body['text'], sourceType: 'user'),
    };
  }

  @override
  Future<Map<String, dynamic>> turn(int id) async {
    queries.add(id);
    return {
      'turn_id': 19,
      'status': 'cancelled',
      'result': _message(id: 20, role: 'assistant', content: 'partial\n\n已停止生成。', sourceType: 'stopped'),
    };
  }
}
