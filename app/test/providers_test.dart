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
  Future<List<Message>> getMessages({int limit = 300}) async => [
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
  Future<FeedItem> patchFeed(int id, Map<String, bool> changes) async {
    return FeedItem(
      id: id,
      title: id == 1 ? '早报' : '稍后阅读',
      isStarred: changes['is_starred'] ?? false,
      isArchived: changes['is_archived'] ?? false,
      isRead: changes['is_read'] ?? false,
    );
  }

  @override
  void close() {}
}

void main() {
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
}
