part of 'settings_page.dart';

TalariaMenuEntry _moduleEntry(
  BuildContext context,
  String path,
  String label,
  IconData icon,
) {
  return TalariaMenuEntry(
    icon: icon,
    iconColor: context.talaria.accent,
    iconBackground: context.talaria.accentSoft,
    title: label,
    onTap: () => AppRoutes.push<void>(context, _ModulePage(path, label)),
  );
}

Map<String, dynamic>? _moduleValue(
  WidgetRef ref,
  AsyncValue<Map<String, dynamic>> state,
) {
  final data = _currentData(ref, state);
  final instance = _currentData(ref, ref.watch(_models))?['instance'];
  return instance == null || data?['instance'] == instance ? data : null;
}

final _moduleData = FutureProvider.autoDispose
    .family<Map<String, dynamic>, String>((ref, path) async {
      String? loadedInstance;
      ref.listen(_models.select((s) => s.value?['instance']), (previous, next) {
        if (next != null && loadedInstance != null && loadedInstance != next) {
          ref.invalidateSelf();
        }
      });
      final result = await _load(ref, path);
      if (!ref.mounted) throw StateError('disposed');
      loadedInstance = result['instance'];
      final model = ref.read(_models).value;
      if (model?['_owner'] == result['_owner'] &&
          model?['instance'] != null &&
          model?['instance'] != loadedInstance) {
        throw StateError('instance changed');
      }
      return result;
    });

class _ModulePage extends ConsumerStatefulWidget {
  const _ModulePage(this.path, this.title);
  final String path, title;
  @override
  ConsumerState<_ModulePage> createState() => _ModuleState();
}

class _ModuleState extends ConsumerState<_ModulePage> {
  final busy = <String>{};
  String filter = '';
  _SkillFilterMode _skillFilter = _SkillFilterMode.all;

  String get path => widget.path;
  void reload() => ref.invalidate(_moduleData(path));
  void notice(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<Map?> perform(
    Map data,
    Map? row,
    String op, {
    Map<String, dynamic> fields = const {},
    String? confirm,
  }) async {
    final id = row?['id'] as String? ?? 'new';
    if (busy.contains(id)) return null;
    if (confirm != null &&
        await showTalariaConfirmDialog(
              context,
              title: '${row?['name'] ?? widget.title}',
              content: confirm,
              confirmLabel: '确认',
              destructive: op == 'delete',
            ) !=
            true) {
      return null;
    }
    if (!mounted || busy.contains(id)) return null;
    final api = ref.read(apiProvider);
    final latest = ref.read(_moduleData(path));
    if (api == null ||
        latest.hasError ||
        latest.value == null ||
        data['_owner'] != api ||
        latest.value?['instance'] != data['instance'] ||
        ref.read(serverConnectionStatusProvider) ==
            ServerConnectionStatus.offline ||
        (row != null &&
            !(latest.value!['items'] as List).any(
              (r) => r['id'] == id && r['version'] == row['version'],
            ))) {
      notice('连接已变化，请重新加载');
      return null;
    }
    setState(() => busy.add(id));
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      String? pending;
      if (op == 'create' && path == 'jobs') {
        final canonical = {
          for (final k in fields.keys.toList()..sort()) k: fields[k],
        };
        final identity = jsonEncode([
          api.config.baseUrl,
          data['instance'],
          canonical,
        ]);
        pending = 'assistant.pending.${sha256.convert(utf8.encode(identity))}';
        final random = Random.secure();
        final reqId =
            prefs.getString(pending) ??
            base64UrlEncode(List.generate(24, (_) => random.nextInt(256)));
        if (!await prefs.setString(pending, reqId)) throw StateError('storage');
        fields = {...fields, 'request_id': reqId};
      }
      final response = await api.assistant(
        path,
        change: {
          'instance': data['instance'],
          'action': op,
          if (row != null) ...{'id': row['id'], 'version': row['version']},
          ...fields,
        },
      );
      if (pending != null) await prefs.remove(pending);
      if (!mounted || api != ref.read(apiProvider)) return null;
      if (op == 'test') reload();
      if (!['runs', 'detail', 'test', 'preview'].contains(op)) {
        reload();
        notice(
          op == 'trigger'
              ? '已提交，等待调度执行'
              : op == 'cancel'
                  ? '已请求停止，请核对运行记录'
                  : '已保存',
        );
      }
      return response;
    } catch (e) {
      if (mounted && api == ref.read(apiProvider)) {
        notice(
          e is TalariaApiException && e.body?['detail'] is String
              ? e.body!['detail']
              : '结果待确认，请刷新核对，避免重复提交',
        );
        reload();
      }
      return null;
    } finally {
      if (mounted) setState(() => busy.remove(id));
    }
  }

  Future<void> editJob(Map data, [Map? row]) async {
    final fields = await AppRoutes.push<Map<String, dynamic>>(
      context,
      _JobForm(row, (schedule) async {
        final result = await perform(
          data,
          row,
          'preview',
          fields: {'schedule': schedule},
        );
        return result?['next_run_at'] as String?;
      }),
    );
    if (mounted && fields != null) {
      await perform(
        data,
        row,
        row == null ? 'create' : 'update',
        fields: fields,
      );
    }
  }

  Future<void> showJob(Map data, Map row) async {
    final enabled = row['enabled'] == true;
    final allowed = data['readonly'] != true && row['editable'] == true;
    final actions = {
      'runs': '运行记录',
      if (allowed) ...{
        'update': '编辑任务',
        if (enabled) 'pause': '暂停后续调度' else 'resume': '恢复调度',
        if (row['running'] != true && row['manual_run_at'] == null)
          'trigger': '立即运行',
        if (row['running'] == true) 'cancel': '停止本次执行',
        'delete': '删除任务',
      },
    };
    final op = await _showJobDetailSheet(
      context,
      row: row,
      allowed: allowed,
      actions: actions,
    );
    if (!mounted || op == null) return;
    if (op == 'update') return editJob(data, row);
    if (op == 'runs') {
      final response = await perform(data, row, op);
      if (mounted && response != null) {
        await _showJobRunsSheet(context, response['items'] as List);
      }
      return;
    }
    await perform(
      data,
      row,
      op,
      confirm: op == 'trigger'
          ? '立即提交任务？结果将投递至${row["delivery"]}。提交成功后仍需等待调度器执行。'
          : '${actions[op]}？',
    );
  }

  Future<void> openSkill(Map data, Map row) async {
    final response = await perform(data, row, 'detail');
    if (!mounted || response == null) return;
    final change = await AppRoutes.push<bool>(
      context,
      _SkillDetailPage(
        row: row,
        content: '${response['content'] ?? ''}',
        readonly: data['readonly'] == true,
      ),
    );
    if (mounted && change != null) {
      await perform(
        data,
        row,
        'toggle',
        fields: {'enabled': change},
        confirm:
            '${change ? "启用" : "停用"}此技能？影响同一 Hermes Profile，当前会话可能需要重新建立。',
      );
    }
  }

  Future<void> openConnector(Map data, [Map? row]) async {
    await AppRoutes.push<void>(
      context,
      _ConnectorPage(
        row: row ?? {},
        readonly: data['readonly'] == true ||
            row?['readonly'] == true ||
            row?['kind'] == 'system',
        run: (op, fields) => perform(
          data,
          row,
          op,
          fields: fields,
          confirm: op == 'delete'
              ? '确认删除此服务及其配置？此操作无法撤销。'
              : op == 'test' && row?['transport'] == 'stdio'
                  ? '测试将启动已配置的本地服务，是否继续？'
                  : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(_moduleData(path));
    final data = _moduleValue(ref, state);
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final errorText = state.hasError
        ? (state.error is TalariaApiException &&
                (state.error as TalariaApiException).statusCode == 409
            ? '无法确认本机 Hermes 实例或管理能力，请重新检测'
            : _failure(state.error))
        : null;

    return SettingsScaffold(
      title: widget.title,
      trailing: FloatingCircleButton(
        tooltip: '重新检测',
        onPressed: state.isLoading ? null : reload,
        icon: const Icon(Icons.refresh_rounded, size: 19),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          reload();
          await ref
              .read(_moduleData(path).future)
              .catchError((_) => <String, dynamic>{});
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
          children: [
            if (data == null && state.isLoading)
              const Padding(
                padding: EdgeInsets.only(top: 72),
                child: Column(
                  children: [
                    TalariaWingMark(size: 36, animated: true),
                    SizedBox(height: 12),
                    Text('读取中…'),
                  ],
                ),
              ),
            if (errorText != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: TalariaFloatingBanner(
                  message: errorText,
                  onRetry: state.isLoading ? null : reload,
                ),
              ),
            if (data != null)
              switch (path) {
                'skills' => _SkillsSection(
                    data: data,
                    busy: busy,
                    query: filter,
                    filterMode: _skillFilter,
                    onQueryChanged: (v) => setState(() => filter = v),
                    onFilterModeChanged: (v) =>
                        setState(() => _skillFilter = v),
                    onOpenSkill: (row) => openSkill(data, row),
                  ),
                'connectors' => _ConnectorsSection(
                    data: data,
                    busy: busy,
                    onCreate: () => openConnector(data),
                    onOpen: (row) => openConnector(data, row),
                    onToggle: (row, v) =>
                        perform(data, row, 'toggle', fields: {'enabled': v}),
                  ),
                _ => _JobsSection(
                    data: data,
                    busy: busy,
                    onCreate: () => editJob(data),
                    onOpenJob: (row) => showJob(data, row),
                  ),
              },
          ],
        ),
      ),
    );
  }
}

class _AssistantBadge extends StatelessWidget {
  const _AssistantBadge({
    required this.label,
    required this.color,
    required this.background,
    this.pulseDot = false,
  });

  final String label;
  final Color color;
  final Color background;
  final bool pulseDot;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(TalariaRadii.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (pulseDot) ...[
            StatusDot(color: color, size: 6, pulse: true),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
          ),
        ],
      ),
    );
  }
}

class _DetailMetaRow extends StatelessWidget {
  const _DetailMetaRow(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: textTheme.bodySmall?.copyWith(color: p.textMuted),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: textTheme.bodySmall?.copyWith(
                color: p.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
