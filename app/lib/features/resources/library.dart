import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/brand.dart';
import '../../core/ui_primitives.dart';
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
  final search = TextEditingController();
  @override
  void initState() {
    super.initState();
    api = ref.read(apiProvider)!;
    load();
  }

  @override
  void dispose() {
    debounce?.cancel();
    search.dispose();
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
      if (mounted && request == epoch) {
        error = e is TalariaApiException && e.statusCode == 404
            ? '当前服务端不支持资源库，请升级服务端'
            : '资源库加载失败 · $e';
      }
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
        await exportResource(context, api, a, share: action == 'share');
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

  Future<void> filters() async {
    FocusScope.of(context).unfocus();
    var next = sender;
    var dates = range;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('筛选资源', style: Theme.of(ctx).textTheme.titleMedium),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final e in const <String?, String>{
                      null: '全部来源',
                      'user': '我',
                      'assistant': '助手',
                    }.entries)
                      ChoiceChip(
                        selected: next == e.key,
                        label: Text(e.value),
                        onSelected: (_) => update(() => next = e.key),
                      ),
                  ],
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.date_range_rounded),
                  title: Text(
                    dates == null
                        ? '不限时间'
                        : '${_stamp(dates!.start).substring(0, 10)} — ${_stamp(dates!.end).substring(0, 10)}',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () async {
                    final value = await showDateRangePicker(
                      context: ctx,
                      firstDate: DateTime(2000),
                      lastDate: DateTime.now(),
                      initialDateRange: dates,
                    );
                    if (ctx.mounted && value != null) {
                      update(() => dates = value);
                    }
                  },
                ),
                Row(
                  children: [
                    TextButton(
                      onPressed: () => update(() {
                        next = null;
                        dates = null;
                      }),
                      child: const Text('重置'),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('应用筛选'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (mounted && ok == true) {
      sender = next;
      range = dates;
      load();
    }
  }

  Widget emptyState() {
    final p = context.talaria;
    final text = Theme.of(context).textTheme;
    final filtered =
        query.isNotEmpty || sender != null || range != null || kind != null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: p.surfaceSoft,
              shape: BoxShape.circle,
            ),
            child: Icon(
              filtered
                  ? Icons.search_off_rounded
                  : widget.trash
                  ? Icons.delete_outline
                  : Icons.folder_outlined,
              size: 26,
              color: p.textSubtle,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            filtered
                ? '暂无匹配的资源'
                : widget.trash
                ? '回收站为空'
                : '暂无资源',
            style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            filtered
                ? '试试其他关键词或筛选条件'
                : widget.trash
                ? '删除的资源会在这里保留 30 天'
                : '对话中收发的图片和文件会自动出现在这里',
            textAlign: TextAlign.center,
            style: text.bodySmall?.copyWith(color: p.textMuted, height: 1.5),
          ),
        ],
      ),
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
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: Material(
          color: context.talaria.elevated,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: context.talaria.hairline),
          ),
          child: ListTile(
            contentPadding: const EdgeInsets.only(left: 12, right: 4),
            titleTextStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: context.talaria.textPrimary,
            ),
            subtitleTextStyle: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: context.talaria.textMuted),
            onTap: tap,
            onLongPress: widget.picking
                ? () => guard(() => preview(r))
                : () => guard(() => menu(r)),
            leading: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox.square(dimension: 48, child: cover),
            ),
            title: name,
            subtitle: Text(
              r.summary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: trailing,
          ),
        ),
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
    final p = context.talaria;
    final text = Theme.of(context).textTheme;
    final title = widget.trash
        ? '回收站'
        : widget.picking
        ? '选择资源'
        : '资源库';
    final filtered = sender != null || range != null;
    return Scaffold(
      backgroundColor: p.canvas,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
              child: Row(
                children: [
                  FloatingCircleButton(
                    tooltip: '返回',
                    icon: const Icon(
                      Icons.arrow_back_ios_new_rounded,
                      size: 18,
                    ),
                    onPressed: () => Navigator.maybePop(context),
                  ),
                  Expanded(
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      style: text.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (widget.trash || widget.picking)
                    const SizedBox.square(dimension: 48)
                  else
                    SizedBox.square(
                      dimension: 48,
                      child: PopupMenuButton<String>(
                        tooltip: '资源库选项',
                        padding: EdgeInsets.zero,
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
                          PopupMenuItem(
                            value: 'stats',
                            child: Row(
                              children: [
                                Icon(Icons.storage_rounded, size: 19),
                                SizedBox(width: 10),
                                Text('存储空间'),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'trash',
                            child: Row(
                              children: [
                                Icon(Icons.delete_outline_rounded, size: 19),
                                SizedBox(width: 10),
                                Text('回收站'),
                              ],
                            ),
                          ),
                        ],
                        child: Center(
                          child: Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(
                              color: p.elevated,
                              shape: BoxShape.circle,
                              boxShadow: p.pillShadow,
                              border:
                                  Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? Border.all(color: p.hairline, width: .75)
                                  : null,
                            ),
                            child: Icon(
                              Icons.more_horiz_rounded,
                              color: p.textPrimary,
                              size: 20,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: search,
                textInputAction: TextInputAction.search,
                style: text.bodyMedium,
                decoration: InputDecoration(
                  hintText: '搜索文件名、描述或聊天内容',
                  hintStyle: text.bodyMedium?.copyWith(color: p.textSubtle),
                  prefixIcon: Icon(
                    Icons.search_rounded,
                    color: p.textSubtle,
                    size: 20,
                  ),
                  suffixIcon: query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          icon: const Icon(Icons.cancel_rounded, size: 18),
                          onPressed: () {
                            debounce?.cancel();
                            search.clear();
                            query = '';
                            load();
                          },
                        ),
                  filled: true,
                  fillColor: p.surfaceSoft,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24),
                    borderSide: BorderSide.none,
                  ),
                ),
                onChanged: (v) {
                  setState(() => query = v.trim());
                  debounce?.cancel();
                  debounce = Timer(const Duration(milliseconds: 300), load);
                },
                onSubmitted: (_) {
                  debounce?.cancel();
                  load();
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 6),
              child: Row(
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final e in const <String?, String>{
                            null: '全部',
                            'image': '图片',
                            'file': '文件',
                          }.entries)
                            Semantics(
                              selected: kind == e.key,
                              button: true,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(20),
                                onTap: () {
                                  kind = e.key;
                                  grid = kind == 'image';
                                  load();
                                },
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 13,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: kind == e.key
                                        ? p.accentSoft
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Text(
                                    e.value,
                                    style: text.labelLarge?.copyWith(
                                      fontWeight: kind == e.key
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      color: kind == e.key
                                          ? p.accent
                                          : p.textMuted,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '筛选',
                    icon: Icon(
                      Icons.tune_rounded,
                      color: filtered ? p.accent : p.textMuted,
                      size: 21,
                    ),
                    onPressed: filters,
                  ),
                  IconButton(
                    tooltip: grid ? '列表' : '网格',
                    icon: Icon(
                      grid ? Icons.view_list_rounded : Icons.grid_view_rounded,
                      color: p.textMuted,
                      size: 21,
                    ),
                    onPressed: () => setState(() => grid = !grid),
                  ),
                ],
              ),
            ),
            if (filtered)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.close, size: 15),
                  onPressed: () {
                    sender = null;
                    range = null;
                    load();
                  },
                  label: Text(
                    [
                      if (sender != null) sender == 'user' ? '我' : '助手',
                      if (range != null)
                        '${_stamp(range!.start).substring(0, 10)} — ${_stamp(range!.end).substring(0, 10)}',
                    ].join(' · '),
                  ),
                ),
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
                        child: Padding(
                          padding: EdgeInsets.only(
                            top: rows.isEmpty && error == null ? 64 : 8,
                            bottom: 24,
                          ),
                          child: loading
                              ? const Center(
                                  child: TalariaWingMark(
                                    size: 36,
                                    animated: true,
                                  ),
                                )
                              : error != null
                              ? TalariaFloatingBanner(
                                  message: error!,
                                  onRetry: () => load(more: cursor != null),
                                )
                              : rows.isEmpty
                              ? emptyState()
                              : cursor != null
                              ? TextButton(
                                  onPressed: () => load(more: true),
                                  child: const Text('加载更多'),
                                )
                              : const SizedBox.shrink(),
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
