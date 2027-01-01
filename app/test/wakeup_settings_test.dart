import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/core/theme.dart';
import 'package:talaria/features/settings/settings_page.dart';
import 'package:talaria/features/settings/settings_subpages.dart';

Map<String, dynamic> _samplePayload({
  bool enabled = true,
  String quietStart = '23:00',
  String quietEnd = '08:30',
  int dailyWakeups = 3,
  int sent = 3,
  String? lastWakeupAt = '2026-12-29T04:00:00.000+00:00',
  String? lastSentAt = '2026-12-29T04:05:00.000+00:00',
  List<Map<String, dynamic>>? logs,
}) {
  return {
    'config': {
      'enabled': enabled,
      'timezone': 'Asia/Shanghai',
      'quiet_start': quietStart,
      'quiet_end': quietEnd,
      'max_wakeups_per_day': 4,
      'max_messages_per_day': 4,
      'cooldown_hours': 3.0,
      'probability': 0.2,
      'recent_chat_grace_minutes': 30,
      'custom_prompt': '',
    },
    'state': {
      'day_key': '2026-12-29',
      'daily_wakeups': dailyWakeups,
      'daily_sent': sent,
      'last_wakeup_at': lastWakeupAt,
      'last_sent_at': lastSentAt,
      'last_check_at': '2026-12-29T04:10:00.000+00:00',
      'updated_at': '2026-12-29T04:10:00.000+00:00',
      'timezone': 'Asia/Shanghai',
    },
    'recent_logs': logs ??
        [
          {
            'id': 2,
            'checked_at': '2026-12-29T04:00:00.000+00:00',
            'triggered': true,
            'outcome': 'woken_sent',
            'reason': '已主动发送消息',
            'sent_message_id': 77,
            'details': {'day_key': '2026-12-29'},
          },
          {
            'id': 1,
            'checked_at': '2026-12-29T03:00:00.000+00:00',
            'triggered': false,
            'outcome': 'skipped_quiet_hours',
            'reason': '当前处于静默时段 23:00–08:30',
            'sent_message_id': null,
            'details': {'day_key': '2026-12-29'},
          },
        ],
  };
}

class _WakeupTestApi extends TalariaApi {
  _WakeupTestApi(this.data) : super(const AppConfig(serverUrl: 'http://fake.test', token: 'tok'));

  WakeupSettingsData data;
  final List<Map<String, dynamic>> patches = [];
  final List<(bool, bool)> triggers = [];
  int getCount = 0;

  @override
  Future<WakeupSettingsData> getWakeupSettings() async {
    getCount++;
    return data;
  }

  @override
  Future<WakeupSettingsData> patchWakeupSettings(Map<String, dynamic> changes) async {
    patches.add(Map<String, dynamic>.from(changes));
    data = WakeupSettingsData(
      config: WakeupConfig.fromJson({...data.config.toJson(), ...changes}),
      state: data.state,
      recentLogs: data.recentLogs,
    );
    return data;
  }

  @override
  Future<WakeupTriggerResult> triggerWakeup({bool dryRun = false, bool force = false}) async {
    triggers.add((dryRun, force));
    final log = WakeupLogEntry(
      id: 100 + triggers.length,
      checkedAt: '2026-12-29T04:20:00.000+00:00',
      triggered: !dryRun,
      outcome: dryRun ? 'dry_run_ready' : 'woken_sent',
      reason: dryRun ? '预检通过（试跑，未调用 Hermes）' : '已主动发送消息',
      sentMessageId: dryRun ? null : 88,
    );
    data = WakeupSettingsData(
      config: data.config,
      state: WakeupState(
        dayKey: data.state.dayKey,
        dailyWakeups: data.state.dailyWakeups,
        dailySent: dryRun ? data.state.dailySent : data.state.dailySent + 1,
        lastWakeupAt: data.state.lastWakeupAt,
        lastSentAt: dryRun ? data.state.lastSentAt : '2026-12-29T04:20:00.000+00:00',
        lastCheckAt: data.state.lastCheckAt,
        updatedAt: data.state.updatedAt,
        timezone: data.state.timezone,
      ),
      recentLogs: [log, ...data.recentLogs],
    );
    return WakeupTriggerResult(data: data, log: log);
  }

  @override
  Future<ProfileInfo> getProfile() async =>
      const ProfileInfo(assistantName: 'ServerBot', model: 'm', hermesStatus: 'ok');

  @override
  Future<List<SlashCommand>> getCommands() async => const [];

  @override
  Future<FeedPage> getFeed({bool includeArchived = false}) async =>
      const FeedPage(items: [], unreadCount: 0);

  @override
  Future<List<Message>> getMessages({int limit = 40, int? afterId}) async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Wakeup models parse config, state, logs and labels', () {
    final data = WakeupSettingsData.fromJson(_samplePayload(enabled: false));
    expect(data.config.enabled, isFalse);
    expect(data.config.summaryLabel, '已关闭');
    expect(data.config.quietStart, '23:00');
    expect(data.config.cooldownHours, 3.0);
    expect(data.config.probability, 0.2);
    expect(data.state.dayKey, '2026-12-29');
    expect(data.state.dailyWakeups, 3);
    expect(data.state.dailySent, 3);
    expect(data.recentLogs, hasLength(2));
    expect(data.recentLogs.first.outcome, 'woken_sent');
    expect(data.recentLogs.first.outcomeLabel, '已发送');
    expect(data.recentLogs.first.sentMessageId, 77);
    expect(data.recentLogs.first.triggered, isTrue);
    expect(data.recentLogs.last.outcomeLabel, '静默时段');
    expect(data.recentLogs.last.triggered, isFalse);

    final enabled = WakeupConfig.fromJson(
      _samplePayload()['config'] as Map<String, dynamic>,
    );
    expect(enabled.summaryLabel, '已开启 · 23:00–08:30 静默');
    expect(enabled.toJson()['timezone'], 'Asia/Shanghai');

    final defaults = WakeupConfig.fromJson({});
    expect(defaults.enabled, isTrue);
    expect(defaults.quietEnd, '08:30');
    expect(defaults.maxWakeupsPerDay, 4);
    expect(defaults.probability, 0.2);
  });

  test('Wakeup models migrate legacy half-day fields and label both limit outcomes', () {
    final legacyConfig = WakeupConfig.fromJson({'max_wakeups_per_half_day': 7});
    expect(legacyConfig.maxWakeupsPerDay, 14);
    expect(legacyConfig.toJson()['max_wakeups_per_day'], 14);
    expect(legacyConfig.toJson().containsKey('max_wakeups_per_half_day'), isFalse);

    final capped = WakeupConfig.fromJson({'max_wakeups_per_half_day': 15});
    expect(capped.maxWakeupsPerDay, 20);

    final legacyState = WakeupState.fromJson({
      'day_key': '2026-12-29',
      'am_wakeups': 1,
      'pm_wakeups': 2,
      'daily_sent': 1,
    });
    expect(legacyState.dailyWakeups, 3);
    expect(
      WakeupState.fromJson({'daily_wakeups': 4}).dailyWakeups,
      4,
    );

    expect(
      const WakeupLogEntry(id: 1, outcome: 'skipped_daily_wakeup_limit').outcomeLabel,
      '每日唤醒上限',
    );
    expect(
      const WakeupLogEntry(id: 2, outcome: 'skipped_half_day_limit').outcomeLabel,
      '半天上限',
    );
  });

  test('TalariaApi wakeup GET/PATCH/trigger requests and parsing', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.method == 'GET') {
        return http.Response(jsonEncode(_samplePayload()), 200,
            headers: {'content-type': 'application/json'});
      }
      if (request.method == 'PATCH') {
        final patch = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            ..._samplePayload(enabled: patch['enabled'] == true),
            'config': {
              ...(_samplePayload()['config'] as Map<String, dynamic>),
              ...patch,
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.method == 'POST' && request.url.path.endsWith('/trigger')) {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            ..._samplePayload(),
            'log': {
              'id': 9,
              'checked_at': '2026-12-29T04:20:00.000+00:00',
              'triggered': body['dry_run'] != true,
              'outcome': body['dry_run'] == true ? 'dry_run_ready' : 'woken_sent',
              'reason': body['dry_run'] == true ? '预检通过（试跑，未调用 Hermes）' : '已主动发送消息',
              'sent_message_id': body['dry_run'] == true ? null : 99,
              'details': {},
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 404);
    });
    final api = TalariaApi(
      const AppConfig(serverUrl: 'https://test.invalid', token: 'token'),
      client: client,
    );
    addTearDown(api.close);

    final fetched = await api.getWakeupSettings();
    expect(requests.last.method, 'GET');
    expect(requests.last.url.path, '/api/v1/settings/wakeup');
    expect(requests.last.headers['Authorization'], 'Bearer token');
    expect(fetched.config.quietStart, '23:00');
    expect(fetched.state.dailySent, 3);
    expect(fetched.recentLogs.first.sentMessageId, 77);

    final patched = await api.patchWakeupSettings({'enabled': false, 'quiet_start': '22:00'});
    expect(requests.last.method, 'PATCH');
    expect(requests.last.url.path, '/api/v1/settings/wakeup');
    final patchBody = jsonDecode(requests.last.body) as Map<String, dynamic>;
    expect(patchBody['enabled'], isFalse);
    expect(patchBody['quiet_start'], '22:00');
    expect(patched.config.enabled, isFalse);
    expect(patched.config.quietStart, '22:00');

    final dry = await api.triggerWakeup(dryRun: true);
    expect(requests.last.method, 'POST');
    expect(requests.last.url.path, '/api/v1/settings/wakeup/trigger');
    final dryBody = jsonDecode(requests.last.body) as Map<String, dynamic>;
    expect(dryBody['dry_run'], isTrue);
    expect(dryBody['force'], isFalse);
    expect(dry.log?.outcome, 'dry_run_ready');
    expect(dry.log?.triggered, isFalse);
    expect(dry.data.state.dailySent, 3);

    final forced = await api.triggerWakeup(force: true);
    final forceBody = jsonDecode(requests.last.body) as Map<String, dynamic>;
    expect(forceBody['dry_run'], isFalse);
    expect(forceBody['force'], isTrue);
    expect(forced.log?.outcome, 'woken_sent');
    expect(forced.log?.sentMessageId, 99);
  });

  testWidgets('SettingsPage shows wakeup summary entry and opens subpage', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _WakeupTestApi(WakeupSettingsData.fromJson(_samplePayload()));
    addTearDown(api.close);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
      ],
    );
    addTearDown(container.dispose);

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

    await tester.tap(find.byKey(const ValueKey('settings-assistant-card')));
    await tester.pumpAndSettle();
    expect(find.text('随机唤醒'), findsOneWidget);
    expect(find.text('已开启 · 23:00–08:30 静默'), findsOneWidget);

    await tester.drag(find.text('模型与推理'), const Offset(0,-350));
    await tester.pumpAndSettle();
    await tester.tap(find.text('随机唤醒'));
    await tester.pumpAndSettle();
    expect(find.text('启用随机唤醒'), findsOneWidget);
    expect(find.byKey(const ValueKey('wakeup-save-bar')), findsNothing);
    expect(find.text('今日状态'), findsOneWidget);
    expect(find.text('调试与运行记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('manual retry reuses the request ID only until success', () async {
    final ids = <String>[];
    final api = TalariaApi(
      const AppConfig(serverUrl: 'http://fake.test', token: 'tok'),
      client: MockClient((request) async {
        ids.add(jsonDecode(request.body)['client_request_id'] as String);
        if (ids.length == 1) throw TimeoutException('response lost');
        return http.Response.bytes(utf8.encode(jsonEncode(_samplePayload())), 200);
      }),
    );
    addTearDown(api.close);
    await expectLater(api.triggerWakeup(force: true), throwsA(isA<TimeoutException>()));
    await api.triggerWakeup(force: true);
    await api.triggerWakeup(force: true);
    expect(ids[0], ids[1]);
    expect(ids[2], isNot(ids[1]));
  });

  Future<_WakeupTestApi> openWakeupSettings(WidgetTester tester, {bool configured = true}) async {
    await tester.binding.setSurfaceSize(const Size(420, 1900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({
      'talaria.server_url': 'http://fake.test',
      'talaria.token': 'tok',
    });
    final prefs = await SharedPreferences.getInstance();
    final api = _WakeupTestApi(WakeupSettingsData.fromJson({
      ..._samplePayload(),
      'configured': configured,
    }));
    addTearDown(api.close);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(api),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: TalariaTheme.light(),
          home: const WakeupSettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return api;
  }

  testWidgets('missing wakeup profile allows preflight but disables force', (tester) async {
    final api = await openWakeupSettings(tester, configured: false);
    expect(find.text('服务端未配置唤醒'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('wakeup-debug-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('强制试唤醒一次'));
    await tester.pumpAndSettle();
    expect(api.triggers, isEmpty);
    await tester.tap(find.text('试跑预检'));
    await tester.pumpAndSettle();
    expect(api.triggers, [(true, false)]);
  });

  testWidgets('stale settings page saves only edited fields', (tester) async {
    final api = await openWakeupSettings(tester);

    // Another client changes the shared config after this page loaded.
    await api.patchWakeupSettings({'enabled': false, 'quiet_start': '22:15'});
    await tester.tap(find.byTooltip('增加每日消息条数上限'));
    await tester.pump();
    expect(find.byKey(const ValueKey('wakeup-save-bar')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('wakeup-debug-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('试跑预检'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存设置'));
    await tester.pumpAndSettle();
    expect(api.patches.last, {'max_messages_per_day': 5});
    expect(api.data.config.enabled, isFalse);
    expect(api.data.config.quietStart, '22:15');
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
  });

  testWidgets('WakeupSettingsPage edits, saves, expands advanced settings and triggers', (tester) async {
    final api = await openWakeupSettings(tester);

    // Main controls
    expect(find.text('睡眠静默'), findsOneWidget);
    expect(find.text('23:00'), findsOneWidget);
    expect(find.text('08:30'), findsOneWidget);
    expect(find.text('每日唤醒上限'), findsOneWidget);
    expect(find.text('每日消息条数上限'), findsOneWidget);
    expect(find.byKey(const ValueKey('wakeup-save-bar')), findsNothing);
    final switchFinder = find.byType(Switch);
    expect(tester.widget<Switch>(switchFinder).value, isTrue);
    await tester.tap(switchFinder);
    await tester.pump();
    expect(tester.widget<Switch>(switchFinder).value, isFalse);
    expect(find.byKey(const ValueKey('wakeup-save-bar')), findsOneWidget);

    await tester.tap(find.byTooltip('增加每日唤醒上限'));
    await tester.pump();
    await tester.tap(find.byTooltip('增加每日消息条数上限'));
    await tester.pump();

    // Status summary visible; debug/logs folded initially.
    expect(find.text('今日状态'), findsOneWidget);
    expect(find.text('今日已唤醒'), findsOneWidget);
    expect(find.text('3 次'), findsOneWidget);
    expect(find.text('今日已发送'), findsOneWidget);
    expect(find.text('3 条'), findsOneWidget);
    expect(find.text('试跑预检'), findsNothing);

    // Advanced settings are collapsed initially.
    expect(find.text('冷却时长（小时）'), findsNothing);
    await tester.tap(find.text('高级设置'));
    await tester.pumpAndSettle();
    expect(find.text('冷却时长（小时）'), findsOneWidget);
    expect(find.text('放行概率（%）'), findsOneWidget);
    expect(find.text('聊天后防打扰（分钟）'), findsOneWidget);
    expect(find.text('补充指引（可选）'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '每天提醒喝水');
    await tester.pump();

    await tester.tap(find.text('保存设置'));
    await tester.pumpAndSettle();
    expect(api.patches, hasLength(1));
    final saved = api.patches.single;
    expect(saved['enabled'], isFalse);
    expect(saved['max_wakeups_per_day'], 5);
    expect(saved['max_messages_per_day'], 5);
    expect(saved['custom_prompt'], '每天提醒喝水');
    expect(find.text('随机唤醒设置已保存'), findsOneWidget);
    expect(find.byKey(const ValueKey('wakeup-save-bar')), findsNothing);

    // Expand debug & logs section
    await tester.tap(find.byKey(const ValueKey('wakeup-debug-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('已发送'), findsOneWidget);
    expect(find.text('静默时段'), findsOneWidget);
    expect(find.text('当前处于静默时段 23:00–08:30'), findsOneWidget);
    expect(find.text('消息 #77'), findsOneWidget);

    // Trigger buttons
    await tester.tap(find.text('试跑预检'));
    await tester.pumpAndSettle();
    expect(api.triggers, contains((true, false)));
    expect(find.textContaining('预检通过'), findsWidgets);
    expect(find.text('预检通过'), findsOneWidget);

    await tester.tap(find.text('强制试唤醒一次'));
    await tester.pumpAndSettle();
    expect(api.triggers, contains((false, true)));
    expect(find.text('4 条'), findsOneWidget);
    expect(find.textContaining('已主动发送消息'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
