import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api_client.dart';
import '../config.dart';
import '../db/app_database.dart';
import '../models.dart';

final apiProvider = Provider<TalariaApi?>((ref) {
  ref.watch(configProvider.select((c) => (c.baseUrl, c.token)));
  final config = ref.read(configProvider);
  if (!config.isConfigured) return null;
  final api = TalariaApi(config);
  ref.onDispose(api.close);
  return api;
});

final deletedResourcesProvider = FutureProvider<Set<String>>((ref) async {
  final api = ref.watch(apiProvider);
  if (api == null) return {};
  final prefs = ref.watch(sharedPreferencesProvider);
  final key = 'deleted_resources::${api.config.cacheKey}';
  final previous = (prefs.getStringList(key) ?? []).toSet();
  try {
    final data = await api.resources(path: '/deleted');
    final ids = (data['ids'] as List).cast<String>().toSet();
    for (final id in ids.difference(previous)) {
      await api.evictResource(id);
    }
    await prefs.setStringList(key, ids.toList());
    return ids;
  } catch (_) {
    return previous;
  }
}, retry: (_, _) => null);

final cacheEnabledProvider = Provider<bool>((ref) => true);

final databaseProvider = Provider<AppDatabase?>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

final commandsProvider = FutureProvider<List<SlashCommand>>((ref) async {
  final api = ref.watch(apiProvider);
  if (api == null) return const [];
  try {
    return await api.getCommands();
  } on TalariaApiException {
    return const [];
  }
});

class ServerHealthNotifier extends Notifier<ServerHealthStatus> {
  @override
  ServerHealthStatus build() => const ServerHealthStatus();

  void syncFromProfile(ProfileInfo? profile) {
    if (profile == null) return;
    state = ServerHealthStatus.fromProfile(profile);
  }

  void applyEvent(Map<String, dynamic> payload) {
    state = ServerHealthStatus.fromJson(payload);
  }

  void reset() => state = const ServerHealthStatus();
}

final serverHealthProvider =
    NotifierProvider<ServerHealthNotifier, ServerHealthStatus>(ServerHealthNotifier.new);

final profileProvider = FutureProvider<ProfileInfo?>((ref) async {
  final api = ref.watch(apiProvider);
  if (api == null) return null;
  try {
    final profile = await api.getProfile();
    if (!ref.mounted) return null;
    ref.read(serverHealthProvider.notifier).syncFromProfile(profile);
    if (ref.read(cacheEnabledProvider)) {
      try {
        await ref.read(sharedPreferencesProvider).setStringList(
          'assistant::${api.config.cacheKey}',
          [profile.assistantName, profile.avatarUrl ?? ''],
        );
      } catch (_) {
        // A cache write must not invalidate a successful profile request.
      }
    }
    return profile;
  } on TalariaApiException {
    return null;
  }
});

// Keep the avatar address available while offline. Settings and health
// continue to read the live profile so stale data is never submitted.
final displayProfileProvider = Provider<ProfileInfo?>((ref) {
  final profile = ref.watch(profileProvider);
  if (!profile.isLoading && profile.hasValue) return profile.value;
  final api = ref.watch(apiProvider);
  if (api == null || !ref.watch(cacheEnabledProvider)) return null;
  final cached = ref.watch(sharedPreferencesProvider)
      .getStringList('assistant::${api.config.cacheKey}');
  if (cached == null || cached.length != 2) return null;
  return ProfileInfo(
    assistantName: cached.first,
    avatarUrl: cached.last.isEmpty ? null : cached.last,
  );
});

class PendingQuote {
  const PendingQuote({
    required this.title,
    this.content = '',
    this.feedItemId,
    this.messageId,
    this.goalId,
    this.chatGeneration,
  });

  final String title;
  final String content;
  final int? feedItemId;
  final int? messageId;
  final int? goalId;
  final int? chatGeneration;

  Map<String, dynamic> toRef() => {
        'title': title,
        'content_md': content,
        if (feedItemId != null) 'feed_item_id': feedItemId,
        if (messageId != null) 'message_id': messageId,
        if (goalId != null) 'goal_id': goalId,
      };
}

class PendingQuoteNotifier extends Notifier<PendingQuote?> {
  @override
  PendingQuote? build() => null;

  void set(PendingQuote? quote) => state = quote;
  void clear() => state = null;
}

final pendingQuoteProvider =
    NotifierProvider<PendingQuoteNotifier, PendingQuote?>(PendingQuoteNotifier.new);

class DraftNotifier extends Notifier<String> {
  @override
  String build() => '';

  void set(String value) => state = value;
  void clear() => state = '';
}

final draftProvider = NotifierProvider<DraftNotifier, String>(DraftNotifier.new);

class FocusMessageRequest {
  const FocusMessageRequest({required this.messageId, required this.nonce});

  final int messageId;
  final int nonce;
}

class FocusMessageNotifier extends Notifier<FocusMessageRequest?> {
  int _nonce = 0;

  @override
  FocusMessageRequest? build() => null;

  void focus(int messageId) {
    if (messageId <= 0) return;
    state = FocusMessageRequest(messageId: messageId, nonce: ++_nonce);
  }

  void clear() => state = null;
}

final focusMessageProvider =
    NotifierProvider<FocusMessageNotifier, FocusMessageRequest?>(FocusMessageNotifier.new);

class ActiveTextSelectionNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void setActive(bool value) {
    if (state != value) state = value;
  }
}

final activeTextSelectionProvider =
    NotifierProvider<ActiveTextSelectionNotifier, bool>(ActiveTextSelectionNotifier.new);

enum FeedFilter { all, unread, liked }

class FeedFilterNotifier extends Notifier<FeedFilter> {
  @override
  FeedFilter build() => FeedFilter.all;

  void set(FeedFilter filter) => state = filter;
  void reset() => state = FeedFilter.all;
}

final feedFilterProvider = NotifierProvider<FeedFilterNotifier, FeedFilter>(FeedFilterNotifier.new);


String connectionCacheKey(String baseUrl, String token) {
  final normalizedUrl = baseUrl.trim();
  if (normalizedUrl.isEmpty) return '';
  var hash = 0x811c9dc5;
  for (final code in token.codeUnits) {
    hash ^= code;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return '$normalizedUrl#${hash.toRadixString(16).padLeft(8, '0')}';
}
