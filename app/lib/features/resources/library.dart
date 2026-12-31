import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../chat/message_search.dart';
import 'preview.dart';

class ResourceDraft extends Notifier<List<AttachmentInfo>> {
  @override
  List<AttachmentInfo> build() => [];
  void select(List<AttachmentInfo> files) => state = files;
}

final resourceDraftProvider =
    NotifierProvider<ResourceDraft, List<AttachmentInfo>>(ResourceDraft.new);
final _thumbnail = FutureProvider.autoDispose.family<Uint8List, String>(
  (ref, id) => ref.watch(apiProvider)!.thumbnail(id),
  retry: (_, _) => null,
);

Future<List<AttachmentInfo>> openLibrary(
  BuildContext context, {
  bool picking = false,
}) async =>
    await Navigator.push<List<AttachmentInfo>>(
      context,
      MaterialPageRoute(builder: (_) => LibraryPage(picking: picking)),
    ) ??
    [];

class Resource {
  Resource(Map row)
    : id = row['id'],
      attachment = AttachmentInfo.fromJson(row['attachment']),
      sender = row['sender'] == 'user' ? '我' : '助手',
      message = row['message_id'],
      date = DateTime.parse(row['sent_at']).toLocal(),
      description = row['description'] ?? '',
      trashed = DateTime.tryParse(row['trashed_at'] ?? '')?.toLocal();
  final String id, sender, description;
  final AttachmentInfo attachment;
  final int message;
  final DateTime date;
  final DateTime? trashed;
  String get summary =>
      '$sender · ${_stamp(date)} · ${_fileSize(attachment.size)}';
}

String _stamp(DateTime d) => d.toString().substring(0, 16);
String _fileSize(int n) => n < 1024
    ? '$n B'
    : n < 1048576
    ? '${(n / 1024).toStringAsFixed(1)} KB'
    : '${(n / 1048576).toStringAsFixed(1)} MB';

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key, this.picking = false, this.trash = false});
  final bool picking, trash;
  @override
  ConsumerState<LibraryPage> createState() => _LibraryState();
}

class _LibraryState extends ConsumerState<LibraryPage> {
  late final TalariaApi api;
  final rows = <Resource>[];
  final selected = <String, AttachmentInfo>{};
  String? kind, sender, cursor, error;
  String query = '';
  DateTimeRange? range;
  bool grid = false, loading = false;
  int epoch = 0;
  Timer? debounce;
  @override
  void initState() {
    super.initState();
    api = ref.read(apiProvider)!;
    load();
  }

  @override
  void dispose() {
    debounce?.cancel();
    super.dispose();
  }

  Future<void> load({bool more = false}) async {
    if (more && (loading || cursor == null)) return;
    final request = ++epoch;
    setState(() {
      if (!more) {
        rows.clear();
        cursor = null;
      }
      loading = true;
      error = null;
    });
    try {
      final data = await api.resources(
        query: {
          if (query.isNotEmpty) 'q': query,
          if (kind != null) 'kind': kind!,
          if (sender != null) 'sender': sender!,
          if (widget.trash) 'trash': 'true',
          if (more) 'before': cursor!,
          if (range != null) ...{
            'since': range!.start.toUtc().toIso8601String(),
            'until': DateTime(
              range!.end.year,
              range!.end.month,
              range!.end.day + 1,
            ).toUtc().toIso8601String(),
          },
        },
      );
      if (!mounted || request != epoch) return;
      final seen = rows.map((r) => r.id).toSet();
      rows.addAll(
        (data['items'] as List)
            .cast<Map>()
            .map(Resource.new)
            .where((r) => seen.add(r.id)),
      );
      cursor = data['next_cursor'];
    } catch (e) {
      if (mounted && request == epoch) error = '加载失败 · $e';
    } finally {
      if (mounted && request == epoch) setState(() => loading = false);
    }
  }

  Future<void> guard(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('操作失败 · $e')));
      }
    }
  }

  Future<void> stats() async {
    final data = await api.resources(path: '/stats');
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('存储空间'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in const {
              'count': '资源总数',
              'total': '实际占用',
              'image': '图片',
              'file': '文件',
              'saved': '去重节省',
              'trash': '回收站',
            }.entries)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(e.value),
                trailing: Text(
                  e.key == 'count'
                      ? '${data[e.key]} 项'
                      : _fileSize(data[e.key]),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> mutate(Resource r, String action) async {
    final purge = action == 'purge';
    if (action != 'restore') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(purge ? '彻底删除？' : '移入回收站？'),
          content: Text(
            '「${r.attachment.filename}」\n${purge ? "文件将无法恢复，所有关联消息将显示删除占位。" : "30 天内可恢复，之后将自动彻底删除。"}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(purge ? '彻底删除' : '移入回收站'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    await api.resources(path: '/${r.id}/$action', post: true);
    if (!mounted) return;
    if (purge) ref.invalidate(deletedResourcesProvider);
    await load();
  }

  Future<void> references(Resource r) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _References(api: api, resource: r),
      ),
    );
  }

  Future<void> menu(Resource r) async {
    final a = r.attachment;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(a.filename),
                subtitle: Text(
                  [
                    r.summary,
                    a.mimeType,
                    if (r.description.isNotEmpty) r.description,
                    if (r.trashed != null)
                      '将于 ${_stamp(r.trashed!.add(const Duration(days: 30)))} 清理',
                  ].join('\n'),
                ),
              ),
              const Divider(),
              for (final entry
                  in (widget.trash
                          ? const {'restore': '恢复', 'purge': '彻底删除'}
                          : const {
                              'preview': '预览',
                              'send': '引用到对话',
                              'links': '查看关联消息',
                              'save': '保存到本地',
                              'share': '系统分享',
                              'trash': '移入回收站',
                            })
                      .entries)
                ListTile(
                  title: Text(entry.value),
                  onTap: () => Navigator.pop(ctx, entry.key),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'links':
        await references(r);
      case 'send':
        Navigator.pop(context, [a]);
      case 'save':
      case 'share':
        await exportResource(api, a, share: action == 'share');
      case 'preview':
        await preview(r);
      default:
        await mutate(r, action);
    }
  }

  Future<void> preview(Resource r) async {
    await showResource(
      context,
      api,
      r.attachment,
      rows.map((e) => e.attachment).where((a) => a.isImage).toList(),
    );
  }

  Widget tile(Resource r) {
    final a = r.attachment;
    final chosen = selected.containsKey(r.id);
    final placeholder = Icon(
      a.isImage ? Icons.image_outlined : Icons.description_outlined,
      size: grid ? 42 : 25,
    );
    final cover = ColoredBox(
      color: context.talaria.surfaceSoft,
      child: Center(
        child: a.isImage
            ? Consumer(
                builder: (_, ref, _) => ref
                    .watch(_thumbnail(a.id))
                    .when(
                      data: (bytes) => Image.memory(
                        bytes,
                        fit: BoxFit.cover,
                        width: double.infinity,
                        height: double.infinity,
                        errorBuilder: (_, _, _) => placeholder,
                      ),
                      loading: () => placeholder,
                      error: (_, _) => placeholder,
                    ),
              )
            : placeholder,
      ),
    );
    void tap() {
      if (widget.picking) {
        setState(() {
          if (chosen) {
            selected.remove(r.id);
          } else {
            selected[r.id] = a;
          }
        });
      } else {
        guard(() => widget.trash ? menu(r) : preview(r));
      }
    }

    final trailing = widget.picking
        ? Checkbox(value: chosen, onChanged: (_) => tap())
        : IconButton(
            tooltip: '更多操作',
            icon: const Icon(Icons.more_horiz),
            onPressed: () => guard(() => menu(r)),
          );
    final name = Text(a.filename, maxLines: 1, overflow: TextOverflow.ellipsis);
    if (!grid) {
      return ListTile(
        onTap: tap,
        onLongPress: widget.picking
            ? () => guard(() => preview(r))
            : () => guard(() => menu(r)),
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox.square(dimension: 48, child: cover),
        ),
        title: name,
        subtitle: Text(r.summary, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: trailing,
      );
    }
    return InkWell(
      onTap: tap,
      onLongPress: widget.picking
          ? () => guard(() => preview(r))
          : () => guard(() => menu(r)),
      child: Column(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: cover,
            ),
          ),
          Row(
            children: [
              Expanded(child: name),
              trailing,
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(apiProvider, (_, next) {
      if (!identical(api, next)) {
        Navigator.of(context).popUntil((r) => r.isFirst);
      }
    });
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.trash
              ? '回收站'
              : widget.picking
              ? '选择资源'
              : '资源库',
        ),
        actions: [
          IconButton(
            tooltip: grid ? '列表' : '网格',
            icon: Icon(grid ? Icons.view_list_outlined : Icons.grid_view),
            onPressed: () => setState(() => grid = !grid),
          ),
          if (!widget.trash && !widget.picking)
            PopupMenuButton<String>(
              tooltip: "资源库选项",
              onSelected: (v) => guard(() async {
                if (v == 'stats') return stats();
                await Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const LibraryPage(trash: true),
                  ),
                );
                if (mounted) await load();
              }),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'stats', child: Text('存储空间')),
                PopupMenuItem(value: 'trash', child: Text('回收站')),
              ],
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: TextField(
                decoration: InputDecoration(
                  hintText: '搜索文件名、描述或聊天内容',
                  prefixIcon: const Icon(Icons.search),
                  filled: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(20),
                    borderSide: BorderSide.none,
                  ),
                ),
                onChanged: (v) {
                  query = v.trim();
                  debounce?.cancel();
                  debounce = Timer(const Duration(milliseconds: 300), load);
                },
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  for (final entry in const <String?, String>{
                    null: '全部',
                    'image': '图片',
                    'file': '文件',
                  }.entries)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        showCheckmark: false,
                        label: Text(entry.value),
                        selected: kind == entry.key,
                        onSelected: (_) {
                          kind = entry.key;
                          grid = kind == 'image';
                          load();
                        },
                      ),
                    ),
                  PopupMenuButton<String>(
                    onSelected: (v) {
                      sender = v == 'all' ? null : v;
                      load();
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'all', child: Text('全部来源')),
                      PopupMenuItem(value: 'user', child: Text('我')),
                      PopupMenuItem(value: 'assistant', child: Text('助手')),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Text(
                        sender == null
                            ? '来源 ▾'
                            : sender == 'user'
                            ? '我 ▾'
                            : '助手 ▾',
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: range == null ? '按日期筛选' : '清除日期',
                    icon: Icon(
                      range == null ? Icons.date_range : Icons.event_busy,
                    ),
                    onPressed: () async {
                      if (range != null) {
                        range = null;
                        load();
                        return;
                      }
                      final value = await showDateRangePicker(
                        context: context,
                        firstDate: DateTime(2000),
                        lastDate: DateTime.now(),
                      );
                      if (mounted && value != null) {
                        range = value;
                        load();
                      }
                    },
                  ),
                ],
              ),
            ),
            if (range != null)
              Text(
                '${_stamp(range!.start).substring(0, 10)} — ${_stamp(range!.end).substring(0, 10)}',
              ),
            if (widget.trash) const Text('移入回收站 30 天后自动清理'),
            Expanded(
              child: RefreshIndicator(
                onRefresh: load,
                child: NotificationListener<ScrollNotification>(
                  onNotification: (n) {
                    if (n.metrics.extentAfter < 300 && error == null) {
                      load(more: true);
                    }
                    return false;
                  },
                  child: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      if (grid)
                        SliverPadding(
                          padding: const EdgeInsets.all(16),
                          sliver: SliverGrid.builder(
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                                  maxCrossAxisExtent: 200,
                                  crossAxisSpacing: 10,
                                  mainAxisSpacing: 8,
                                  childAspectRatio: .82,
                                ),
                            itemCount: rows.length,
                            itemBuilder: (_, i) => tile(rows[i]),
                          ),
                        )
                      else
                        SliverList.builder(
                          itemCount: rows.length,
                          itemBuilder: (_, i) => tile(rows[i]),
                        ),
                      SliverToBoxAdapter(
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: loading
                                ? const CircularProgressIndicator()
                                : error != null
                                ? TextButton(
                                    onPressed: () => load(more: cursor != null),
                                    child: Text('$error · 重试'),
                                  )
                                : rows.isEmpty
                                ? const Text('暂无匹配的资源')
                                : cursor != null
                                ? TextButton(
                                    onPressed: () => load(more: true),
                                    child: const Text('加载更多'),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (widget.picking)
              Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton(
                  onPressed: selected.isEmpty
                      ? null
                      : () => Navigator.pop(context, selected.values.toList()),
                  child: Text('添加到对话（${selected.length}）'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _References extends StatefulWidget {
  const _References({required this.api, required this.resource});
  final TalariaApi api;
  final Resource resource;
  @override
  State<_References> createState() => _ReferencesState();
}

class _ReferencesState extends State<_References> {
  final rows = <Resource>[];
  String? cursor;
  bool loading = false, failed = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      final data = await widget.api.resources(
        path: '/${widget.resource.id}',
        query: {if (cursor != null) 'before': cursor!},
      );
      rows.addAll((data['items'] as List).cast<Map>().map(Resource.new));
      cursor = data['next_cursor'];
    } catch (_) {
      failed = true;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('关联消息')),
    body: ListView(
      children: [
        for (final r in rows)
          ListTile(
            title: Text(r.attachment.filename),
            subtitle: Text(r.summary),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => HistoryContext(api: widget.api, id: r.message),
              ),
            ),
          ),
        if (loading)
          const Center(child: CircularProgressIndicator())
        else if (failed || cursor != null)
          TextButton(onPressed: load, child: Text(failed ? '重试' : '加载更多')),
      ],
    ),
  );
}
