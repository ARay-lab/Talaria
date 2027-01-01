part of 'settings_page.dart';

_SettingsMenuEntry _moduleEntry(
  WidgetRef ref,
  BuildContext context,
  String path,
  String label,
  IconData icon,
) {
  final state = ref.watch(_moduleData(path));
  final rows = _moduleValue(ref, state)?['items'] as List?;
  final count = rows
      ?.where(
        (r) => path == 'connectors'
            ? r['kind'] == 'external'
            : r['enabled'] == true,
      )
      .length;
  return _SettingsMenuEntry(
    value: state.hasError
        ? '点击重试'
        : count == null
        ? '…'
        : path == 'connectors'
        ? '$count 个外部服务'
        : '已启用 $count',
    icon: icon,
    iconColor: context.talaria.accent,
    iconBackground: context.talaria.accentSoft,
    title: label,
    onTap: () {
      if (state.hasError) ref.invalidate(_moduleData(path));
      Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => _ModulePage(path, label)),
      );
    },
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
        await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text(row?['name'] ?? widget.title),
                content: Text(confirm),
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
        final id =
            prefs.getString(pending) ??
            base64UrlEncode(List.generate(24, (_) => random.nextInt(256)));
        if (!await prefs.setString(pending, id)) throw StateError('storage');
        fields = {...fields, 'request_id': id};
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

  Future<void> edit(Map data, [Map? row]) async {
    final fields = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (_) => _JobForm(row, (schedule) async {
          final result = await perform(
            data,
            row,
            'preview',
            fields: {'schedule': schedule},
          );
          return result?['next_run_at'] as String?;
        }),
      ),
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
    final op = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => FractionallySizedBox(
        heightFactor: .8,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              row['name'] ?? row['id'],
              style: Theme.of(ctx).textTheme.titleLarge,
            ),
            for (final text in [
              row['prompt'],
              row['schedule_display'],
              '时区 · ${row["timezone"] ?? "Hermes 本地"}',
              '投递 · ${row["delivery"]}',
              '下次 · ${row["next_run_at"] ?? "未安排"}',
              '上次 · ${row["last_run_at"] ?? "暂无"} ${row["last_status"] ?? ""}',
              if (row['manual_run_at'] != null) '已提交，等待执行',
              if (!allowed) '只读 · 受限任务或服务端只读',
            ])
              if (text != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text('$text'),
                ),
            for (final a in actions.entries)
              ListTile(
                title: Text(a.value),
                onTap: () => Navigator.pop(ctx, a.key),
              ),
          ],
        ),
      ),
    );
    if (!mounted || op == null) return;
    if (op == 'update') return edit(data, row);
    if (op == 'runs') {
      final response = await perform(data, row, op);
      if (mounted && response != null) {
        await showModalBottomSheet<void>(
          context: context,
          builder: (_) => ListView(
            children: [
              if (response['items'].isEmpty)
                const ListTile(title: Text('暂无运行记录')),
              for (final r in response['items'])
                ListTile(
                  title: Text(r['title'] ?? '执行记录'),
                  subtitle: Text(
                    [
                      r['started_at'],
                      r['status'],
                      r['preview'],
                    ].whereType<Object>().join('\n'),
                  ),
                ),
            ],
          ),
        );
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

  Future<void> skill(Map data, Map row) async {
    final response = await perform(data, row, 'detail');
    if (!mounted || response == null) return;
    final enabled = row['enabled'] == true;
    final change = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (ctx) => SettingsScaffold(
          title: row['name'],
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(row['description'] ?? ''),
              Text('来源 · ${row["source"] ?? "未知"}'),
              if (row['reason'] != null) Text(row['reason']),
              SwitchListTile(
                title: const Text('启用技能'),
                value: enabled,
                onChanged: data['readonly'] || row['reason'] != null
                    ? null
                    : (v) => Navigator.pop(ctx, v),
              ),
              MarkdownView(response['content'], selectable: true),
            ],
          ),
        ),
      ),
    );
    if (mounted && change != null) {
      await perform(
        data,
        row,
        'toggle',
        fields: {'enabled': change},
        confirm: '${change ? "启用" : "停用"}此技能？影响同一 Hermes Profile，当前会话可能需要重新建立。',
      );
    }
  }

  Future<void> connector(Map data, [Map? row]) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => _ConnectorPage(
          row: row ?? {},
          readonly:
              data['readonly'] == true ||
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
      ),
    );
  }

  Widget item(Map data, Map row) {
    if (busy.contains(row['id'])) {
      return ListTile(
        title: Text(row['name'] ?? row['id']),
        trailing: const Text('处理中…'),
      );
    }
    if (path == 'connectors') {
      final system = row['kind'] == 'system';
      final locked =
          system || row['readonly'] == true || data['readonly'] == true;
      return Material(
        color: context.talaria.elevated,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          title: Text(row['name']),
          subtitle: Text(
            system
                ? 'Talaria 系统连接器 · 只读'
                : '${row["transport"] ?? "MCP"} · ${_probeText(row)}${locked ? " · 只读" : ""}',
          ),
          trailing: locked
              ? const Icon(Icons.chevron_right_rounded)
              : Switch(
                  value: row['enabled'],
                  onChanged: (v) =>
                      perform(data, row, 'toggle', fields: {'enabled': v}),
                ),
          onTap: () => connector(data, row),
        ),
      );
    }
    if (path == 'skills') {
      final p = context.talaria;
      return _SettingsMenuCard(
        items: [
          _SettingsMenuEntry(
            icon: Icons.auto_awesome_outlined,
            iconColor: p.accent,
            iconBackground: p.accentSoft,
            title: row['name'],
            value: row['enabled'] ? '已启用' : '已停用',
            onTap: () => skill(data, row),
          ),
        ],
      );
    }
    final p = context.talaria;
    return _SettingsMenuCard(
      items: [
        _SettingsMenuEntry(
          icon: Icons.schedule_rounded,
          iconColor: p.accent,
          iconBackground: p.accentSoft,
          title: row['name'] ?? row['id'],
          value: row['running'] == true
              ? '运行中'
              : row['manual_run_at'] != null
              ? '已提交'
              : row['enabled'] == true
              ? row['schedule_display']
              : '已暂停',
          onTap: () => showJob(data, row),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(_moduleData(path));
    final data = _moduleValue(ref, state);
    return SettingsScaffold(
      title: widget.title,
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          4,
          16,
          36 + MediaQuery.viewPaddingOf(context).bottom,
        ),
        children: [
          if (data == null && state.isLoading) const Text('读取中…'),
          if (state.hasError)
            Text(
              state.error is TalariaApiException &&
                      (state.error as TalariaApiException).statusCode == 409
                  ? '无法确认本机 Hermes 实例或管理能力，请重新检测'
                  : _failure(state.error),
            ),
          if (data != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (path == 'jobs') ...[
                  if (data['scheduler'] != true)
                    Text(
                      data['scheduler'] == false
                          ? '调度器未就绪，任务暂时无法执行'
                          : '调度器状态未知',
                    ),
                  if (data['readonly'] == false)
                    TextButton.icon(
                      onPressed: busy.contains('new') ? null : () => edit(data),
                      icon: const Icon(Icons.add),
                      label: Text(busy.contains('new') ? '正在保存…' : '新建定时任务'),
                    ),
                ],
                if (data['items'].isEmpty) const Center(child: Text('暂无记录')),
                if (path == 'skills')
                  TextField(
                    decoration: const InputDecoration(hintText: '搜索技能名称或说明'),
                    onChanged: (v) =>
                        setState(() => filter = v.trim().toLowerCase()),
                  ),
                if (path == 'connectors') ...[
                  if (data['readonly'] == false)
                    TextButton.icon(
                      onPressed: () => connector(data),
                      icon: const Icon(Icons.add),
                      label: const Text('新增 HTTP 服务'),
                    ),
                  for (final system in [false, true]) ...[
                    if ((data['items'] as List).any(
                      (r) => r['kind'] == (system ? 'system' : 'external'),
                    ))
                      _SettingsGroupEyebrow(system ? '系统' : '外部服务'),
                    for (final row in data['items'])
                      if (row['kind'] == (system ? 'system' : 'external'))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: item(data, row),
                        ),
                  ],
                ] else
                  for (final row in data['items'])
                    if (filter.isEmpty ||
                        '${row["name"]} ${row["description"]}'
                            .toLowerCase()
                            .contains(filter))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: item(data, row),
                      ),
              ],
            ),
          TextButton(
            onPressed: state.isLoading ? null : reload,
            child: const Text('重新检测'),
          ),
        ],
      ),
    );
  }
}

class _JobForm extends StatefulWidget {
  const _JobForm(this.row, this.preview);
  final Future<String?> Function(String) preview;
  final Map? row;
  @override
  State<_JobForm> createState() => _JobFormState();
}

class _JobFormState extends State<_JobForm> {
  final key = GlobalKey<FormState>();
  final changes = <String, dynamic>{};
  String mode = 'Cron';
  int day = 1;
  bool checking = false;
  Future<void> submit() async {
    if (!key.currentState!.validate()) return;
    final payload = Map<String, dynamic>.of(changes);
    final time = payload['schedule'];
    if (time != null) {
      if (mode == '每天' || mode == '每周') {
        final parts = time.split(':');
        payload['schedule'] =
            '${int.parse(parts[1])} ${int.parse(parts[0])} * * ${mode == "每天" ? "*" : day % 7}';
      }
      setState(() => checking = true);
      final next = await widget.preview(payload['schedule']);
      if (!mounted) return;
      setState(() => checking = false);
      if (next == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('未能预览下次执行时间，请检查周期或连接')));
        return;
      }
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('确认执行时间'),
          content: Text(
            '下次执行 · $next\n调度时区 · ${widget.row?["timezone"] ?? "Hermes 本地"}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('继续编辑'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认'),
            ),
          ],
        ),
      );
      if (!mounted || ok != true) return;
    }
    Navigator.pop(context, payload);
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final labels = {
      'name': '名称',
      'prompt': '任务内容',
      'schedule': switch (mode) {
        '每天' || '每周' => '时间 HH:mm',
        '一次' => '日期时间 YYYY-MM-DDTHH:mm',
        _ => 'Cron（分 时 日 月 星期）',
      },
    };
    return SettingsScaffold(
      title: row == null ? '新建定时任务' : '编辑任务',
      dirty: changes.isNotEmpty,
      bottomBar: changes.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: FilledButton(
                  onPressed: checking ? null : submit,
                  child: Text(checking ? '正在核对…' : '保存'),
                ),
              ),
            ),
      body: AbsorbPointer(
        absorbing: checking,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Form(
              key: key,
              child: Column(
                children: [
                  for (final entry in labels.entries) ...[
                    if (entry.key == 'schedule') ...[
                      DropdownButton<String>(
                        isExpanded: true,
                        value: mode,
                        items: [
                          for (final m in ['一次', '每天', '每周', 'Cron'])
                            DropdownMenuItem(value: m, child: Text(m)),
                        ],
                        onChanged: (v) => setState(() {
                          mode = v!;
                          changes['schedule'] = '';
                        }),
                      ),
                      if (mode == '每周')
                        DropdownButton<int>(
                          value: day,
                          items: [
                            for (var i = 1; i <= 7; i++)
                              DropdownMenuItem(
                                value: i,
                                child: Text('周${"一二三四五六日"[i - 1]}'),
                              ),
                          ],
                          onChanged: (v) => setState(() => day = v!),
                        ),
                    ],
                    TextFormField(
                      key: ValueKey(entry.key == 'schedule' ? mode : entry.key),
                      maxLines: entry.key == 'prompt' ? 5 : 1,
                      initialValue: entry.key == 'schedule'
                          ? null
                          : row?[entry.key],
                      decoration: InputDecoration(
                        labelText: entry.value,
                        hintText: entry.key == 'schedule'
                            ? (row?['schedule_display'])
                            : null,
                      ),
                      onChanged: (v) => setState(() {
                        if (v.trim() == (row?[entry.key] ?? '')) {
                          changes.remove(entry.key);
                        } else {
                          changes[entry.key] = v.trim();
                        }
                      }),
                      validator: (v) {
                        if (entry.key == 'schedule' &&
                            row != null &&
                            !changes.containsKey('schedule')) {
                          return null;
                        }
                        if (v == null || v.trim().isEmpty) return '请填写';
                        if (entry.key == 'schedule' &&
                            (mode == '每天' || mode == '每周') &&
                            !RegExp(r'^([01]\d|2[0-3]):[0-5]\d$')
                                .hasMatch(v.trim())) {
                          return '请输入有效时间';
                        }
                        return null;
                      },
                    ),
                  ],
                  if (row == null)
                    SwitchListTile(
                      title: const Text('投递至 Talaria 主对话'),
                      subtitle: const Text('关闭时仅在 Hermes 本地保存'),
                      value: changes['chat'] == true,
                      onChanged: (v) => setState(() => changes['chat'] = v),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _probeText(Map row) => switch (row['probe']?['ok']) {
  true => '测试通过',
  false => '测试失败',
  _ => '未测试',
};

class _ConnectorPage extends StatefulWidget {
  const _ConnectorPage({
    required this.row,
    required this.readonly,
    required this.run,
  });
  final Map row;
  final bool readonly;
  final Future<Map?> Function(String, Map<String, dynamic>) run;
  @override
  State<_ConnectorPage> createState() => _ConnectorState();
}

class _ConnectorState extends State<_ConnectorPage> {
  Map get row => widget.row;
  bool get create => row.isEmpty;
  bool get http => create || row['transport'] == 'HTTP';
  String? working;
  String name = '', url = '', token = '', timeout = '';
  final headers = <Map<String, String>>[];
  final removed = <String>{};
  late final existing = List<String>.from(row['headerNames'] ?? []);
  bool clear = false;
  bool get dirty =>
      clear ||
      headers.isNotEmpty ||
      removed.isNotEmpty ||
      [name, url, token, timeout].any((s) => s.isNotEmpty);
  late String result = create ? '' : _probeText(row);
  Future<void> submit(String op) async {
    if (working != null) return;
    final fields = <String, dynamic>{};
    if (http && op != 'delete') {
      if (create &&
          (!RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(name) || url.isEmpty)) {
        setState(() => result = '请填写英文、数字、短横线或下划线组成的名称及服务地址');
        return;
      }
      if (create) fields['name'] = name;
      if (url.isNotEmpty) fields['url'] = url.trim();
      if (clear) fields['clear_auth'] = true;
      if (token.isNotEmpty) fields['bearer'] = token.trim();
      if (timeout.isNotEmpty) {
        final seconds = int.tryParse(timeout);
        if (seconds == null || seconds < 1 || seconds > 300) {
          setState(() => result = '超时应为 1 至 300 秒');
          return;
        }
        fields['timeout'] = seconds;
      }
      if (removed.isNotEmpty) fields['remove_headers'] = removed.toList();
      final updates = <String, String>{};
      final names = <String>{};
      for (final entry in headers) {
        final key = entry['key']!.trim();
        if (!RegExp(r'^[Xx]-[A-Za-z0-9-]{1,60}$').hasMatch(key) ||
            entry['value']!.isEmpty ||
            !names.add(key.toLowerCase())) {
          setState(() => result = '请填写不重复的 X- 请求头名称和值');
          return;
        }
        updates[key] = entry['value']!;
      }
      if (updates.isNotEmpty) fields['headers'] = updates;
    }
    setState(() => working = op);
    final response = await widget.run(op, fields);
    if (!mounted) return;
    if (response != null && op != 'test') {
      Navigator.pop(context);
      return;
    }
    setState(() {
      working = null;
      result = response == null
          ? '未完成，请检查配置或刷新后重试'
          : response['ok'] == true
          ? '测试通过'
          : '测试失败，请检查服务配置';
    });
  }

  Widget field(
    String label,
    ValueChanged<String> change, {
    bool secret = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      enabled: working == null,
      obscureText: secret,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(labelText: label),
      onChanged: (v) => setState(() {
        change(v);
        result = '';
      }),
    ),
  );
  @override
  Widget build(BuildContext context) => SettingsScaffold(
    title: create ? '新增 HTTP 服务' : row['name'],
    dirty: dirty,
    body: ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 36),
      children: [
        if (!create) ...[
          Text(
            [
              row['transport'] ?? 'Talaria 系统连接器',
              ?row['address'] ?? row['host'],
              row['enabled'] ? '已启用' : '已停用',
            ].join(' · '),
          ),
          if (row['authenticated'] == true) const Text('已配置认证或请求头，内容不会回显'),
        ] else
          const Text('新服务默认停用，保存后可在列表启用。'),
        if (widget.readonly)
          const Text('只读')
        else ...[
          if (http) ...[
            if (create) field('服务名称', (v) => name = v),
            field(create ? '服务地址' : '新地址（留空保留）', (v) => url = v),
            const Text('仅支持公网直连地址。更改地址将移除旧凭证。认证需 HTTPS。保存时会发送初始化请求。'),
            if (!create)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('清除原认证和请求头'),
                value: clear,
                onChanged: working == null
                    ? (v) => setState(() => clear = v!)
                    : null,
              ),
            field('Bearer 令牌（可选）', (v) => token = v, secret: true),
            if (!clear && url.isEmpty)
              for (final key in existing.where((key) => !removed.contains(key)))
                ListTile(
                  title: Text(key),
                  subtitle: const Text('值已隐藏，添加同名请求头可替换'),
                  trailing: IconButton(
                    tooltip: '删除请求头',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: working == null
                        ? () => setState(() => removed.add(key))
                        : null,
                  ),
                ),
            for (final entry in headers)
              Row(
                key: ObjectKey(entry),
                children: [
                  Expanded(child: field('名称 X-', (v) => entry['key'] = v)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: field(
                      '请求头值',
                      (v) => entry['value'] = v,
                      secret: true,
                    ),
                  ),
                  IconButton(
                    tooltip: '移除行',
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: working == null
                        ? () => setState(() => headers.remove(entry))
                        : null,
                  ),
                ],
              ),
            TextButton.icon(
              onPressed: working == null
                  ? () => setState(() => headers.add({'key': '', 'value': ''}))
                  : null,
              icon: const Icon(Icons.add),
              label: const Text('添加请求头'),
            ),
            field('超时秒数（${row["timeout"] ?? "默认"}）', (v) => timeout = v),
          ],
          if (result.isNotEmpty) Text(result),
          OutlinedButton(
            onPressed: working == null ? () => submit('test') : null,
            child: Text(working == 'test' ? '测试中…' : '测试连接'),
          ),
          if (!create)
            TextButton(
              onPressed: working == null ? () => submit('delete') : null,
              child: Text(working == 'delete' ? '删除中…' : '删除服务'),
            ),
        ],
      ],
    ),
    bottomBar: dirty
        ? SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton(
                onPressed: working == null
                    ? () => submit(create ? 'create' : 'update')
                    : null,
                child: Text(
                  working == 'create' || working == 'update' ? '保存中…' : '保存',
                ),
              ),
            ),
          )
        : null,
  );
}
