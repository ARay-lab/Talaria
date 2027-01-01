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
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final state = ref.watch(_capabilities);
    final actions = _currentData(ref, state)?['actions'];

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        decoration: BoxDecoration(
          color: p.surfaceSoft,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  '管理能力',
                  style: textTheme.labelMedium?.copyWith(
                    color: p.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: state.isLoading
                      ? null
                      : () {
                          ref.invalidate(profileProvider);
                          ref.invalidate(_capabilities);
                        },
                  icon: Icon(
                    Icons.refresh_rounded,
                    size: 15,
                    color: state.isLoading ? p.textSubtle : p.accent,
                  ),
                  label: Text(state.isLoading ? '检测中…' : '重新检测'),
                ),
              ],
            ),
            if (state.hasError)
              Padding(
                padding: const EdgeInsets.only(top: 6, right: 4),
                child: Text(
                  _failure(state.error),
                  style: textTheme.bodySmall?.copyWith(color: p.danger),
                ),
              )
            else if (actions != null) ...[
              const SizedBox(height: 6),
              for (final item in _labels.entries) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Text(
                        item.value,
                        style: textTheme.bodySmall?.copyWith(color: p.textMuted),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          '${actions[item.key]['reason'] ?? "可用"}',
                          textAlign: TextAlign.right,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(
                            color: actions[item.key]['reason'] == null
                                ? p.success
                                : p.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ] else if (state.isLoading)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '正在检测管理能力…',
                  style: textTheme.bodySmall?.copyWith(color: p.textSubtle),
                ),
              ),
          ],
        ),
      ),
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
    final choices = (action['choices'] as List).cast<String>();

    final value = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => _ModelChoiceSheet(
        title: _labels[key]!,
        current: action['current'] as String?,
        reason: action['reason'] as String?,
        writable: action['writable'] == true,
        choices: choices,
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
        throw TalariaApiException(
          '状态已变化',
          body: {'detail': '连接或会话已变化，请重新选择'},
        );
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

  Widget _buildOptionTile(
    BuildContext context, {
    required String keyName,
    required IconData icon,
    required Map? data,
    required Map? actions,
    required bool hasError,
  }) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final action = actions?[keyName];
    final current = action?['current'] as String?;
    final reason = action?['reason'] as String?;
    final choices = (action?['choices'] as List?) ?? const [];
    final canTap = !saving && data != null && !hasError && choices.isNotEmpty;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: canTap ? () => choose(keyName, data) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: p.accentSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 18, color: p.accent),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _labels[keyName]!,
                      style: textTheme.bodyMedium?.copyWith(
                        fontSize: 15,
                        color: p.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    if (actions == null)
                      Text(
                        '读取中…',
                        style: textTheme.bodySmall?.copyWith(color: p.textSubtle),
                      )
                    else ...[
                      if (current != null && current.isNotEmpty)
                        Text(
                          current,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(
                            color: p.textMuted,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      if (reason != null && reason.isNotEmpty)
                        Padding(
                          padding: EdgeInsets.only(
                            top: current != null && current.isNotEmpty ? 3 : 0,
                          ),
                          child: Text(
                            reason,
                            style: textTheme.labelSmall?.copyWith(
                              color: p.textSubtle,
                              height: 1.35,
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.chevron_right_rounded,
                size: 19,
                color: canTap ? p.textSubtle : p.hairline,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final state = ref.watch(_models);
    final data = _currentData(ref, state);
    final actions = data?['actions'] as Map?;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return SettingsScaffold(
      title: '模型与推理',
      trailing: FloatingCircleButton(
        tooltip: '刷新模型状态',
        onPressed: saving ? null : () => ref.invalidate(_models),
        icon: const Icon(Icons.refresh_rounded, size: 19),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(_models);
          await ref.read(_models.future).catchError((_) => <String, dynamic>{});
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
          children: [
            if (saving)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: const LinearProgressIndicator(minHeight: 3),
                ),
              ),
            if (state.hasError)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: TalariaFloatingBanner(
                  message: _failure(state.error),
                  onRetry: saving ? null : () => ref.invalidate(_models),
                ),
              ),
            if (data != null || state.isLoading) ...[
              const TalariaSectionEyebrow('当前对话'),
              TalariaSurfaceCard(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildOptionTile(
                      context,
                      keyName: 'model',
                      icon: Icons.auto_awesome_outlined,
                      data: data,
                      actions: actions,
                      hasError: state.hasError,
                    ),
                    Divider(
                      height: 1,
                      thickness: 1,
                      indent: 64,
                      endIndent: 16,
                      color: p.hairline,
                    ),
                    _buildOptionTile(
                      context,
                      keyName: 'reasoning_effort',
                      icon: Icons.tune_rounded,
                      data: data,
                      actions: actions,
                      hasError: state.hasError,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              const TalariaSectionEyebrow('新会话'),
              TalariaSurfaceCard(
                child: _buildOptionTile(
                  context,
                  keyName: 'default',
                  icon: Icons.flag_outlined,
                  data: data,
                  actions: actions,
                  hasError: state.hasError,
                ),
              ),
            ],
            const SizedBox(height: 14),
            Center(
              child: TextButton.icon(
                onPressed: saving ? null : () => ref.invalidate(_models),
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('重新检测'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModelChoiceSheet extends StatefulWidget {
  const _ModelChoiceSheet({
    required this.title,
    required this.current,
    required this.reason,
    required this.writable,
    required this.choices,
  });

  final String title;
  final String? current;
  final String? reason;
  final bool writable;
  final List<String> choices;

  @override
  State<_ModelChoiceSheet> createState() => _ModelChoiceSheetState();
}

class _ModelChoiceSheetState extends State<_ModelChoiceSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final showSearch = widget.choices.length > 8;
    final filtered = _query.isEmpty
        ? widget.choices
        : widget.choices
            .where((id) => id.toLowerCase().contains(_query))
            .toList(growable: false);
    final groups = <String, List<String>>{};
    for (final id in filtered) {
      final provider = id.contains(':') ? id.split(':').first : '';
      (groups[provider] ??= []).add(id);
    }

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: 0.78,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      style: textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close_rounded, color: p.textSubtle),
                  ),
                ],
              ),
            ),
            if (widget.reason != null && widget.reason!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: p.warningSoft,
                    borderRadius: BorderRadius.circular(TalariaRadii.sm),
                  ),
                  child: Text(
                    widget.reason!,
                    style: textTheme.bodySmall?.copyWith(color: p.warning),
                  ),
                ),
              ),
            if (showSearch)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: TextField(
                  decoration: const InputDecoration(
                    hintText: '搜索模型名称或提供商…',
                    prefixIcon: Icon(Icons.search_rounded, size: 20),
                  ),
                  onChanged: (v) =>
                      setState(() => _query = v.trim().toLowerCase()),
                ),
              ),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(
                      child: TalariaEmptyState(
                        icon: Icons.search_off_rounded,
                        title: '未找到匹配项',
                        subtitle: '试试其他关键词',
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                      children: [
                        for (final group in groups.entries) ...[
                          if (group.key.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: TalariaSectionEyebrow(group.key),
                            ),
                          TalariaSurfaceCard(
                            margin: const EdgeInsets.only(bottom: 12),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (var i = 0; i < group.value.length; i++) ...[
                                  if (i > 0)
                                    Divider(
                                      height: 1,
                                      indent: 16,
                                      endIndent: 16,
                                      color: p.hairline,
                                    ),
                                  _buildChoiceItem(
                                    context,
                                    id: group.value[i],
                                    selected: group.value[i] == widget.current,
                                    enabled: widget.writable &&
                                        group.value[i] != widget.current,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChoiceItem(
    BuildContext context, {
    required String id,
    required bool selected,
    required bool enabled,
  }) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Material(
      color: selected ? p.accentSoft : Colors.transparent,
      child: InkWell(
        onTap: enabled ? () => Navigator.pop(context, id) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  id,
                  style: textTheme.bodyMedium?.copyWith(
                    fontSize: 14.5,
                    color: selected
                        ? p.accent
                        : enabled
                            ? p.textPrimary
                            : p.textSubtle,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
              if (selected)
                Icon(Icons.check_circle_rounded, size: 19, color: p.accent),
            ],
          ),
        ),
      ),
    );
  }
}
