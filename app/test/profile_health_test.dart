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
import 'package:talaria/core/brand.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/core/ui_primitives.dart';
import 'package:talaria/features/home_shell.dart';
import 'package:talaria/features/settings/settings_page.dart';
import 'package:talaria/features/settings/settings_subpages.dart';

class _ProfileApi extends TalariaApi {
  _ProfileApi([ProfileInfo? initial])
      : profile = initial ??
            const ProfileInfo(
              assistantName: 'ServerBot',
              avatarUrl: '/api/v1/attachments/old.png',
              model: 'hermes-agent',
              hermesStatus: 'ok',
              hermesReachable: true,
            ),
        super(const AppConfig(serverUrl: 'http://fake.test', token: 'tok'));

  ProfileInfo profile;
  int getProfileCalls = 0;
  Completer<void>? profileGate;
  final List<Map<String, dynamic>> patches = [];
  final List<Map<String, dynamic>> uploads = [];

  @override
  Future<ProfileInfo> getProfile() async {
    getProfileCalls++;
    if (profileGate != null) await profileGate!.future;
    return profile;
  }

  @override
  Future<ProfileInfo> patchProfile({
    String? name,
    String? avatarUrl,
    bool updateAvatar = false,
    String? themeMode,
  }) async {
    patches.add({
      'name': name,
      'avatar_url': avatarUrl,
      'update_avatar': updateAvatar,
      'theme_mode': themeMode,
    });
    final normalizedName = name == null
        ? profile.assistantName
        : (name.trim().isEmpty ? 'Hermes' : name.trim());
    profile = ProfileInfo(
      assistantName: normalizedName,
      avatarUrl: updateAvatar ? avatarUrl : profile.avatarUrl,
      themeMode: themeMode ?? profile.themeMode,
      unreadFeedCount: profile.unreadFeedCount,
      hermesStatus: profile.hermesStatus,
      hermesReachable: profile.hermesReachable,
      hermesError: profile.hermesError,
      model: profile.model,
    );
    return profile;
  }

  @override
  Future<AttachmentInfo> uploadProfileAvatar({
    required String filename,
    required List<int> bytes,
    String? mimeType,
  }) async {
    uploads.add({
      'filename': filename,
      'bytes': bytes,
      'mime_type': mimeType,
    });
    return AttachmentInfo(
      id: 'uploaded-avatar',
      filename: filename,
      mimeType: mimeType ?? 'image/png',
      size: bytes.length,
      kind: 'image',
      url: '/api/v1/attachments/uploaded-avatar',
    );
  }

  @override
  Future<List<SlashCommand>> getCommands() async => const [];

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async =>
      const FeedPage(items: [], unreadCount: 0);

  @override
  Future<List<Message>> getMessages({int limit = 40, int? afterId}) async => const [];

  @override
  void close() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('TalariaApi uploads avatar and clears profile avatar_url via PATCH', () async {
    final requests = <http.Request>[];
    final api = TalariaApi(
      const AppConfig(serverUrl: 'http://fake.test', token: 'tok'),
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.path == '/api/v1/profile/avatar') {
          return http.Response(
            jsonEncode({
              'id': 'a1',
              'filename': 'avatar.png',
              'mime_type': 'image/png',
              'size': 3,
              'kind': 'image',
              'url': '/api/v1/attachments/a1',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.url.path == '/api/v1/profile' && request.method == 'PATCH') {
          return http.Response(
            jsonEncode({
              'assistant': {'name': '飞鞋', 'avatar_url': null},
              'theme': {'mode': 'system'},
              'server': {
                'health': {'status': 'ok', 'reachable': true},
                'model': 'hermes-agent',
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);

    final uploaded = await api.uploadProfileAvatar(
      filename: 'avatar.png',
      bytes: [1, 2, 3],
      mimeType: 'image/png',
    );
    expect(uploaded.url, '/api/v1/attachments/a1');
    expect(requests.last.url.path, '/api/v1/profile/avatar');
    expect(requests.last.method, 'POST');
    expect(requests.last.headers['Authorization'], 'Bearer tok');

    final patched = await api.patchProfile(
      name: '飞鞋',
      avatarUrl: null,
      updateAvatar: true,
    );
    final body = jsonDecode(requests.last.body) as Map<String, dynamic>;
    expect(body['assistant'], {'name': '飞鞋', 'avatar_url': null});
    expect(patched.assistantName, '飞鞋');
    expect(patched.avatarUrl, isNull);
  });

  test('server connection status is tri-state and reacts to health payloads', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final chat = container.read(chatControllerProvider.notifier);

    expect(container.read(serverConnectionStatusProvider), ServerConnectionStatus.offline);
    container.read(serverHealthProvider.notifier).applyEvent({
      'hermes_reachable': true,
      'hermes_status': 'ok',
    });
    expect(container.read(serverConnectionStatusProvider), ServerConnectionStatus.offline);

    chat.setOnline(true);
    expect(container.read(serverConnectionStatusProvider), ServerConnectionStatus.online);

    container.read(serverHealthProvider.notifier).applyEvent({
      'hermes_reachable': false,
      'hermes_status': 'unreachable',
      'error': 'connection refused',
    });
    expect(container.read(serverConnectionStatusProvider), ServerConnectionStatus.degraded);
    final health = container.read(serverHealthProvider);
    expect(health.hermesStatus, 'unreachable');
    expect(health.error, 'connection refused');
    expect(hermesHealthLabel(health), 'Hermes 未连接');

    chat.setOnline(false);
    expect(container.read(serverConnectionStatusProvider), ServerConnectionStatus.offline);
  });

  testWidgets('AssistantAvatar resolves relative server URLs with bearer auth headers',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: const MaterialApp(
          home: Scaffold(
            body: AssistantAvatar(avatarUrl: '/api/v1/attachments/abc'),
          ),
        ),
      ),
    );
    await tester.pump();

    final image = tester.widget<Image>(find.byType(Image));
    final provider = image.image as NetworkImage;
    expect(provider.url, 'http://fake.test/api/v1/attachments/abc');
    expect(provider.headers?['Authorization'], 'Bearer tok');
  });

  testWidgets('legacy absolute avatar uses a local image, not the server URL',
      (tester) async {
    const path = '/data/user/0/app/app_flutter/assistant_avatar_1234567890123.png';
    SharedPreferences.setMockInitialValues({'talaria.assistant_avatar_override': path});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: const MaterialApp(home: Scaffold(body: AssistantAvatar(avatarUrl: path))),
      ),
    );
    final image = tester.widget<Image>(find.byType(Image));
    expect((image.image as FileImage).file.path, path);
  });

  for (final editName in [true, false]) {
    testWidgets('slow profile load preserves the untouched ${editName ? "avatar" : "name"}',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        'talaria.server_url': 'http://fake.test',
        'talaria.token': 'tok',
      });
      final prefs = await SharedPreferences.getInstance();
      final api = _ProfileApi()..profileGate = Completer<void>();
      addTearDown(api.close);
      await tester.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            apiProvider.overrideWithValue(api),
          ],
          child: MaterialApp(
            theme: TalariaTheme.light(),
            home: const AssistantIdentitySettingsPage(),
          ),
        ),
      );
      // Expand advanced section to access manual avatar URL field.
      await tester.tap(find.byKey(const ValueKey('avatar-advanced-toggle')));
      await tester.pump();
      final fields = find.byType(TextField);
      await tester.enterText(editName ? fields.first : fields.last,
          editName ? '新名字' : 'https://example.com/new.png');
      api.profileGate!.complete();
      await tester.pumpAndSettle();
      final untouched = tester.widget<TextField>(editName ? fields.last : fields.first);
      expect(untouched.controller!.text, editName ? '/api/v1/attachments/old.png' : 'ServerBot');
      await tester.ensureVisible(find.text('保存形象设置'));
      await tester.tap(find.text('保存形象设置'));
      await tester.pumpAndSettle();
      expect(api.patches.single['update_avatar'], !editName);
      expect(api.patches.single['name'], editName ? '新名字' : null);
      expect(api.profile.avatarUrl,
          editName ? '/api/v1/attachments/old.png' : 'https://example.com/new.png');
    });
  }

  testWidgets('a server avatar path never triggers migration of a local file',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('talaria-avatar-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/assistant_avatar_1234567890123.png')..writeAsStringSync('fixture');
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _ProfileApi(ProfileInfo(assistantName: 'ServerBot', avatarUrl: file.path));
    addTearDown(api.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          apiProvider.overrideWithValue(api),
        ],
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const AssistantIdentitySettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '新名字');
    await tester.ensureVisible(find.text('保存形象设置'));
    await tester.tap(find.text('保存形象设置'));
    await tester.pumpAndSettle();
    expect(api.uploads, isEmpty);
    expect(api.patches.single['update_avatar'], isFalse);
    expect(file.existsSync(), isTrue);
  });

  testWidgets('AssistantIdentitySettingsPage loads server profile and saves via PATCH',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
      'talaria.assistant_name_override': '旧本地名',
      'talaria.assistant_avatar_override': '/local/old.png',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _ProfileApi(
      const ProfileInfo(
        assistantName: '服务端助手',
        avatarUrl: '/api/v1/attachments/old.png',
        model: 'hermes-agent',
        hermesStatus: 'ok',
        hermesReachable: true,
      ),
    );
    addTearDown(api.close);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
      ],
    );
    addTearDown(container.dispose);

    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const AssistantIdentitySettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('avatar-advanced-toggle')));
    await tester.pumpAndSettle();
    final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields.first.controller!.text, '服务端助手');
    expect(fields.last.controller!.text, '/api/v1/attachments/old.png');
    final avatar = tester.widget<AssistantAvatar>(find.byType(AssistantAvatar).first);
    expect(avatar.avatarUrl, '/api/v1/attachments/old.png');

    await tester.enterText(find.byType(TextField).first, '新名字');
    await tester.tap(find.byType(AssistantAvatar).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复默认头像'));
    await tester.pumpAndSettle();
    await tester.pump();
    await tester.ensureVisible(find.text('保存形象设置'));
    await tester.tap(find.text('保存形象设置'));
    await tester.pumpAndSettle();

    expect(api.patches, hasLength(1));
    expect(api.patches.single['name'], '新名字');
    expect(api.patches.single['avatar_url'], isNull);
    expect(api.patches.single['update_avatar'], isTrue);
    expect(api.getProfileCalls, greaterThanOrEqualTo(2));
    expect(container.read(configProvider).assistantNameOverride, isEmpty);
    expect(container.read(configProvider).assistantAvatarOverride, isEmpty);
    expect(find.text('助手形象已保存'), findsOneWidget);
  });

  testWidgets('SettingsPage shows online, degraded and offline connection states consistently',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _ProfileApi();
    addTearDown(api.close);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
      ],
    );
    addTearDown(container.dispose);
    final chat = container.read(chatControllerProvider.notifier);
    final health = container.read(serverHealthProvider.notifier);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    chat.setOnline(true);
    health.applyEvent({'hermes_reachable': false, 'hermes_status': 'unreachable'});
    await tester.pump();
    final light = TalariaTheme.light().extension<TalariaPalette>()!;
    expect(find.textContaining('Hermes 未连接'), findsOneWidget);
    expect(tester.widget<StatusDot>(find.byType(StatusDot).first).color, light.warning);

    health.applyEvent({'hermes_reachable': true, 'hermes_status': 'ok'});
    await tester.pump();
    expect(find.textContaining('· 正常'), findsOneWidget);
    expect(tester.widget<StatusDot>(find.byType(StatusDot).first).color, light.success);

    chat.setOnline(false);
    await tester.pump();
    expect(find.textContaining('Talaria Server 未连接'), findsOneWidget);
    expect(tester.widget<StatusDot>(find.byType(StatusDot).first).color, light.textSubtle);
  });

  testWidgets('drawer and assistant status sheet stay consistent with degraded and online states',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _ProfileApi();
    addTearDown(api.close);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
        cacheEnabledProvider.overrideWithValue(false),
        databaseProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const HomeShell(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final chat = container.read(chatControllerProvider.notifier);
    final health = container.read(serverHealthProvider.notifier);
    chat.setOnline(true);
    health.applyEvent({'hermes_reachable': false, 'hermes_status': 'unreachable'});
    await tester.pump();

    await tester.tap(find.byTooltip('打开导航'));
    await tester.pumpAndSettle();
    expect(find.text('Hermes 未连接'), findsOneWidget);
    expect(find.text('异常'), findsOneWidget);
    await tester.tap(find.text('异常'));
    await tester.pumpAndSettle();
    expect(find.text('Hermes 未连接'), findsWidgets);

    health.applyEvent({'hermes_reachable': true, 'hermes_status': 'ok'});
    await tester.pump();
    expect(find.text('正常'), findsWidgets);
    expect(find.text('ok'), findsNothing);
    expect(find.text('Hermes 正常'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 12));
  });
}
