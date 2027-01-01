part of 'settings_page.dart';

Future<Map<String, dynamic>> _load(Ref ref, String path) async {
  final api = ref.watch(apiProvider);
  final status = ref.watch(serverConnectionStatusProvider);
  if (api == null || status == ServerConnectionStatus.offline) {
    throw StateError('offline');
  }
  final link = ref.keepAlive();
  Timer? expiry;
  ref.onCancel(() => expiry = Timer(const Duration(seconds: 30), link.close));
  ref.onResume(() {
    expiry?.cancel();
    scheduleMicrotask(() {
      if (ref.mounted) ref.invalidateSelf();
    });
  });
  ref.onDispose(() => expiry?.cancel());
  final result = await api.assistant(path);
  return {...result, '_owner': api};
}

Map<String, dynamic>? _currentData(
  WidgetRef ref,
  AsyncValue<Map<String, dynamic>> state,
) {
  final value = state.value;
  return value?['_owner'] == ref.watch(apiProvider) ? value : null;
}

final _models = FutureProvider.autoDispose((ref) {
  ref.watch(chatControllerProvider.select((chat) => chat.streaming));
  return _load(ref, 'models');
});

final _capabilities = _models;

String _failure(Object? e) => e is TalariaApiException && e.statusCode == 404
    ? '请升级 Talaria 服务端以使用助手配置'
    : '管理信息不可用，已有信息可能过期，请检查连接后重试';

class AssistantDiagnostics extends ConsumerWidget {
  const AssistantDiagnostics({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(_capabilities);
    final actions = _currentData(ref, state)?['actions'];
    return Column(
      children: [
        if (state.hasError)
          Text(_failure(state.error))
        else if (actions != null)
          for (final item in _labels.entries)
            Text('${item.value} · ${actions[item.key]['reason'] ?? "可用"}'),
        TextButton(
          onPressed: () {
            ref.invalidate(profileProvider);
            ref.invalidate(_capabilities);
          },
          child: Text(state.isLoading ? '检测中…' : '重新检测'),
        ),
      ],
    );
  }
}

const _labels = {
  'model': '模型',
  'reasoning_effort': '推理强度',
  'default': '新会话默认模型',
};

class _ModelsPage extends ConsumerStatefulWidget {
  const _ModelsPage();
  @override
  ConsumerState<_ModelsPage> createState() => _ModelsState();
}

class _ModelsState extends ConsumerState<_ModelsPage> {
  bool saving = false;

  Future<void> choose(String key, Map data) async {
    final api = ref.read(apiProvider);
    final action = data['actions'][key];
    final local = key == 'default';
    final groups = <String, List<String>>{};
    for (final id in (action['choices'] as List).cast<String>()) {
      final provider = id.contains(':') ? id.split(':').first : '';
      (groups[provider] ??= []).add(id);
    }
    final value = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => FractionallySizedBox(
        heightFactor: .75,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(_labels[key]!, style: Theme.of(ctx).textTheme.titleLarge),
            if (action['reason'] != null) Text(action['reason']),
            for (final group in groups.entries) ...[
              if (group.key.isNotEmpty) _SettingsGroupEyebrow(group.key),
              for (final id in group.value)
                ListTile(
                  title: Text(id),
                  selected: id == action['current'],
                  enabled: action['writable'] && id != action['current'],
                  onTap: () => Navigator.pop(ctx, id),
                ),
            ],
          ],
        ),
      ),
    );
    if (value == null || !mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(local ? '更改新会话默认模型' : '仅当前对话'),
        content: SingleChildScrollView(
          child: Text(
            '$value\n\n${local ? "同一 Hermes Profile 的后续会话将使用此模型。当前对话保持不变。" : "下一条消息生效，不会新建对话。"}',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || api == null) return;
    setState(() => saving = true);
    String message;
    try {
      final latest = ref.read(_models);
      if (latest.isLoading ||
          latest.hasError ||
          data['_owner'] != api ||
          !identical(latest.value, data) ||
          api != ref.read(apiProvider) ||
          ref.read(serverConnectionStatusProvider) ==
              ServerConnectionStatus.offline) {
        throw TalariaApiException('状态已变化', body: {'detail': '连接或会话已变化，请重新选择'});
      }
      final result = await api.assistant(
        local ? 'models/default' : 'models/session',
        change: {
          'session': data['session'],
          'version': data['version'],
          'key': local ? 'model' : key,
          'value': value,
          'previous': action['current'],
        },
      );
      message = '${local ? "新会话生效" : "已切换"} · ${result["current"]}';
    } catch (e) {
      message = e is TalariaApiException && e.body?['detail'] is String
          ? e.body!['detail']
          : '未确认更改结果，请刷新后核对';
    }
    if (!mounted) return;
    setState(() => saving = false);
    ref.invalidate(_models);
    ref.invalidate(profileProvider);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final state = ref.watch(_models);
    final data = _currentData(ref, state);
    final actions = data?['actions'];
    return SettingsScaffold(
      title: '模型与推理',
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          4,
          16,
          36 + MediaQuery.viewPaddingOf(context).bottom,
        ),
        children: [
          if (saving) const Text('正在保存…'),
          if (state.hasError) Text(_failure(state.error)),
          if (data != null || state.isLoading) ...[
            const _SettingsGroupEyebrow('当前对话'),
            for (final item in _labels.entries) ...[
              if (item.key == 'default') const _SettingsGroupEyebrow('新会话'),
              _SettingsMenuCard(
                items: [
                  _SettingsMenuEntry(
                    icon: item.key == 'reasoning_effort'
                        ? Icons.tune_rounded
                        : Icons.auto_awesome_outlined,
                    iconColor: p.accent,
                    iconBackground: p.accentSoft,
                    title: item.value,
                    onTap: () {
                      if (!saving &&
                          data != null &&
                          !state.hasError &&
                          actions[item.key]['choices'].isNotEmpty) {
                        choose(item.key, data);
                      }
                    },
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 18),
                child: Text(
                  [
                    if (actions == null) '读取中…',
                    if (actions?[item.key]['current'] != null)
                      actions[item.key]['current'],
                    if (actions?[item.key]['reason'] != null)
                      actions[item.key]['reason'],
                  ].join('\n'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ],
          TextButton(
            onPressed: saving ? null : () => ref.invalidate(_models),
            child: const Text('重新检测'),
          ),
        ],
      ),
    );
  }
}
