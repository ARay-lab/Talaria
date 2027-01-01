part of 'settings_page.dart';

String _probeText(Map row) => switch (row['probe']?['ok']) {
      true => '测试通过',
      false => '测试失败',
      _ => '未测试',
    };

class _ConnectorsSection extends StatelessWidget {
  const _ConnectorsSection({
    required this.data,
    required this.busy,
    required this.onCreate,
    required this.onOpen,
    required this.onToggle,
  });

  final Map data;
  final Set<String> busy;
  final VoidCallback onCreate;
  final ValueChanged<Map> onOpen;
  final void Function(Map row, bool enabled) onToggle;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final items = (data['items'] as List).cast<Map>();
    final externalRows =
        items.where((r) => r['kind'] == 'external').toList(growable: false);
    final systemRows =
        items.where((r) => r['kind'] == 'system').toList(growable: false);
    final canCreate = data['readonly'] == false;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (canCreate)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                onPressed: onCreate,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('新增 HTTP 服务'),
              ),
            ),
          ),
        if (items.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 32, bottom: 16),
            child: TalariaEmptyState(
              icon: Icons.hub_outlined,
              title: '暂无连接器',
              subtitle: '点击上方按钮添加 HTTP MCP 服务',
            ),
          )
        else ...[
          if (externalRows.isNotEmpty) ...[
            const TalariaSectionEyebrow('外部服务'),
            TalariaSurfaceCard(
              margin: const EdgeInsets.only(bottom: 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < externalRows.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        indent: 16,
                        endIndent: 16,
                        color: p.hairline,
                      ),
                    _ConnectorListRow(
                      row: externalRows[i],
                      readonly: data['readonly'] == true,
                      busy: busy.contains(externalRows[i]['id']),
                      onTap: () => onOpen(externalRows[i]),
                      onToggle: (v) => onToggle(externalRows[i], v),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (systemRows.isNotEmpty) ...[
            const TalariaSectionEyebrow('系统'),
            TalariaSurfaceCard(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < systemRows.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        indent: 16,
                        endIndent: 16,
                        color: p.hairline,
                      ),
                    _ConnectorListRow(
                      row: systemRows[i],
                      readonly: true,
                      busy: busy.contains(systemRows[i]['id']),
                      onTap: () => onOpen(systemRows[i]),
                      onToggle: (_) {},
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ],
    );
  }
}

class _ConnectorListRow extends StatelessWidget {
  const _ConnectorListRow({
    required this.row,
    required this.readonly,
    required this.busy,
    required this.onTap,
    required this.onToggle,
  });

  final Map row;
  final bool readonly;
  final bool busy;
  final VoidCallback onTap;
  final ValueChanged<bool> onToggle;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final system = row['kind'] == 'system';
    final locked = system || row['readonly'] == true || readonly;
    final probeOk = row['probe']?['ok'];
    final probeColor = probeOk == true
        ? p.success
        : probeOk == false
            ? p.danger
            : p.textSubtle;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: busy ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            '${row['name'] ?? row['id']}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodyMedium?.copyWith(
                              fontSize: 15,
                              color: p.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _AssistantBadge(
                          label: system
                              ? '系统'
                              : '${row['transport'] ?? 'MCP'}',
                          color: system ? p.textMuted : p.accent,
                          background: system ? p.surfaceSoft : p.accentSoft,
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        if (!system) ...[
                          StatusDot(color: probeColor, size: 6.5),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: Text(
                            system
                                ? 'Talaria 系统连接器 · 只读'
                                : '${_probeText(row)}${row['address'] != null ? ' · ${row['address']}' : ''}${locked ? ' · 只读' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodySmall?.copyWith(
                              color: p.textSubtle,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (busy)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10),
                  child: SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (locked)
                Icon(Icons.chevron_right_rounded, size: 19, color: p.textSubtle)
              else
                Switch(
                  value: row['enabled'] == true,
                  onChanged: onToggle,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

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

  Widget _field(
    String label,
    ValueChanged<String> change, {
    bool secret = false,
  }) =>
      TextField(
        enabled: working == null,
        obscureText: secret,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(labelText: label),
        onChanged: (v) => setState(() {
          change(v);
          result = '';
        }),
      );

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final isSuccess = result == '测试通过';
    final isError = result.isNotEmpty && !isSuccess && result != '未测试';

    return SettingsScaffold(
      title: create ? '新增 HTTP 服务' : '${row['name']}',
      dirty: dirty,
      bottomBar: dirty
          ? Container(
              decoration: BoxDecoration(
                color: p.canvas,
                border: Border(top: BorderSide(color: p.hairline)),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: working == null
                          ? () => submit(create ? 'create' : 'update')
                          : null,
                      child: Text(
                        working == 'create' || working == 'update'
                            ? '保存中…'
                            : '保存',
                      ),
                    ),
                  ),
                ),
              ),
            )
          : null,
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 36 + bottomInset),
        children: [
          if (!create) ...[
            TalariaSurfaceCard(
              padding: const EdgeInsets.all(16),
              margin: const EdgeInsets.only(bottom: 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _AssistantBadge(
                        label: '${row['transport'] ?? 'Talaria 系统连接器'}',
                        color: p.accent,
                        background: p.accentSoft,
                      ),
                      const SizedBox(width: 8),
                      _AssistantBadge(
                        label: row['enabled'] == true ? '已启用' : '已停用',
                        color: row['enabled'] == true ? p.success : p.textSubtle,
                        background:
                            row['enabled'] == true ? p.successSoft : p.surfaceSoft,
                      ),
                      if (widget.readonly) ...[
                        const SizedBox(width: 8),
                        _AssistantBadge(
                          label: '只读',
                          color: p.textMuted,
                          background: p.surfaceSoft,
                        ),
                      ],
                    ],
                  ),
                  if ((row['address'] ?? row['host']) != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      '${row['address'] ?? row['host']}',
                      style: textTheme.bodySmall?.copyWith(
                        color: p.textPrimary,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                  if (row['authenticated'] == true) ...[
                    const SizedBox(height: 6),
                    Text(
                      '已配置认证或请求头，内容不会回显',
                      style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (!widget.readonly) ...[
            if (http) ...[
              TalariaSectionCard(
                title: '基本信息',
                children: [
                  if (create) ...[
                    _field('服务名称', (v) => name = v),
                    const SizedBox(height: 12),
                  ],
                  _field(
                    create ? '服务地址' : '新地址（留空保留）',
                    (v) => url = v,
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: p.surfaceSoft,
                      borderRadius: BorderRadius.circular(TalariaRadii.sm),
                    ),
                    child: Text(
                      create
                          ? '新服务默认停用，保存后可在列表启用。仅支持公网直连地址，认证需 HTTPS，保存时会发送初始化请求。'
                          : '仅支持公网直连地址。更改地址将移除旧凭证。认证需 HTTPS。保存时会发送初始化请求。',
                      style: textTheme.labelSmall?.copyWith(
                        color: p.textMuted,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              TalariaSectionCard(
                title: '认证与请求头',
                children: [
                  if (!create) ...[
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '清除原认证和请求头',
                        style: textTheme.bodyMedium?.copyWith(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      value: clear,
                      onChanged:
                          working == null ? (v) => setState(() => clear = v) : null,
                    ),
                    const SizedBox(height: 8),
                  ],
                  _field('Bearer 令牌（可选）', (v) => token = v, secret: true),
                  if (!clear &&
                      url.isEmpty &&
                      existing.any((k) => !removed.contains(k))) ...[
                    const SizedBox(height: 12),
                    for (final key
                        in existing.where((key) => !removed.contains(key)))
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                        decoration: BoxDecoration(
                          color: p.surfaceSoft,
                          borderRadius: BorderRadius.circular(TalariaRadii.sm),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    key,
                                    style: textTheme.labelMedium?.copyWith(
                                      color: p.textPrimary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    '值已隐藏，添加同名请求头可替换',
                                    style: textTheme.labelSmall?.copyWith(
                                      color: p.textSubtle,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: '删除请求头',
                              icon: Icon(
                                Icons.delete_outline_rounded,
                                size: 18,
                                color: p.danger,
                              ),
                              onPressed: working == null
                                  ? () => setState(() => removed.add(key))
                                  : null,
                            ),
                          ],
                        ),
                      ),
                  ],
                  if (headers.isNotEmpty) const SizedBox(height: 12),
                  for (final entry in headers)
                    Padding(
                      key: ObjectKey(entry),
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: _field('名称 X-', (v) => entry['key'] = v),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _field(
                              '请求头值',
                              (v) => entry['value'] = v,
                              secret: true,
                            ),
                          ),
                          IconButton(
                            tooltip: '移除行',
                            icon: Icon(
                              Icons.remove_circle_outline_rounded,
                              size: 20,
                              color: p.textSubtle,
                            ),
                            onPressed: working == null
                                ? () => setState(() => headers.remove(entry))
                                : null,
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: working == null
                          ? () => setState(
                                () => headers.add({'key': '', 'value': ''}),
                              )
                          : null,
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('添加请求头'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
            ],
            TalariaSectionCard(
              title: http ? '超时与连通性测试' : '连通性测试',
              children: [
                if (http) ...[
                  _field(
                    '超时秒数（${row["timeout"] ?? "默认"}）',
                    (v) => timeout = v,
                  ),
                  const SizedBox(height: 12),
                ],
                if (result.isNotEmpty) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: isSuccess
                          ? p.successSoft
                          : isError
                              ? p.dangerSoft
                              : p.surfaceSoft,
                      borderRadius: BorderRadius.circular(TalariaRadii.sm),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          isSuccess
                              ? Icons.check_circle_outline_rounded
                              : isError
                                  ? Icons.error_outline_rounded
                                  : Icons.info_outline_rounded,
                          size: 16,
                          color: isSuccess
                              ? p.success
                              : isError
                                  ? p.danger
                                  : p.textMuted,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            result,
                            style: textTheme.bodySmall?.copyWith(
                              color: isSuccess
                                  ? p.success
                                  : isError
                                      ? p.danger
                                      : p.textMuted,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: working == null ? () => submit('test') : null,
                    icon: working == 'test'
                        ? const SizedBox.square(
                            dimension: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.bolt_rounded, size: 18),
                    label: Text(working == 'test' ? '测试中…' : '测试连接'),
                  ),
                ),
              ],
            ),
            if (!create) ...[
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: p.danger,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: working == null ? () => submit('delete') : null,
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: Text(working == 'delete' ? '删除中…' : '删除服务'),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
