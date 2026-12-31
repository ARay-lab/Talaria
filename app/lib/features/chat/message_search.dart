import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/brand.dart';
import '../../core/error_format.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import 'message_bubble.dart';

class MessageSearchSheet extends ConsumerWidget {
  const MessageSearchSheet({super.key, required this.assistantName});
  final String assistantName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.watch(apiProvider);
    return _SearchResults(
      key: ObjectKey(api),
      api: api,
      assistantName: assistantName,
    );
  }
}

class _SearchResults extends ConsumerStatefulWidget {
  const _SearchResults({
    super.key,
    required this.api,
    required this.assistantName,
  });
  final TalariaApi? api;
  final String assistantName;

  @override
  ConsumerState<_SearchResults> createState() => _SearchResultsState();
}

class _SearchResultsState extends ConsumerState<_SearchResults> {
  final _controller = TextEditingController();
  Timer? _debounce;
  int _revision = 0;
  String _query = '';
  List<HistoryHit> _hits = [];
  bool _more = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _change(String value) {
    _debounce?.cancel();
    _revision++;
    setState(() {
      _query = value.trim();
      _hits = [];
      _more = false;
      _busy = _query.isNotEmpty;
      _error = null;
    });
    if (_busy) {
      _debounce = Timer(const Duration(milliseconds: 300), _load);
    }
  }

  Future<void> _load() async {
    final revision = _revision;
    final append = _more;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final api = widget.api;
      if (api == null) throw TalariaApiException('请先连接服务器');
      final page = await api.searchMessages(
        _query,
        beforeId: append ? _hits.last.id : null,
      );
      if (!mounted || revision != _revision) return;
      setState(() {
        _hits = [if (append) ..._hits, ...page.matches];
        _more = page.more && page.matches.isNotEmpty;
        _busy = false;
      });
    } catch (e) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _busy = false;
        if (append) {
          _error = formatUserError(e, prefix: '加载更多失败');
        } else {
          final query = _query.toLowerCase();
          _hits = [
            for (final m in ref.read(chatControllerProvider).messages.reversed)
              if (m.id > 0 && m.contentMd.toLowerCase().contains(query))
                (
                  id: m.id,
                  role: m.role,
                  createdAt: m.createdAt,
                  snippet: m.contentMd,
                ),
          ];
          _error = '全量搜索暂不可用，仅搜索了已加载的消息';
        }
      });
    }
  }

  void _open(HistoryHit hit) {
    FocusScope.of(context).unfocus();
    if (ref.read(chatControllerProvider).messages.any((m) => m.id == hit.id)) {
      ref.read(focusMessageProvider.notifier).focus(hit.id);
      Navigator.pop(context);
      return;
    }
    final api = widget.api;
    if (api == null) return;
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => HistoryContext(api: api, id: hit.id),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        18,
        12,
        18,
        MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: FractionallySizedBox(
        heightFactor: .86,
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '搜索历史消息',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (_hits.isNotEmpty)
                  Text('${_hits.length}${_more ? '+' : ''} 条'),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            TextField(
              controller: _controller,
              autofocus: true,
              maxLength: 200,
              onChanged: _change,
              decoration: InputDecoration(
                counterText: '',
                suffixIcon: _controller.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空',
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _controller.clear();
                          _change('');
                        },
                      ),
                hintText: '输入关键词…',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
              ),
            ),
            const SizedBox(height: 12),
            if (_busy) const LinearProgressIndicator(),
            if (_error != null)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _error!,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  TextButton(onPressed: _load, child: const Text('重试')),
                ],
              ),
            Expanded(
              child: _hits.isEmpty
                  ? Center(
                      child: Text(
                        _query.isEmpty
                            ? '输入关键词搜索'
                            : _busy
                            ? '正在搜索全部历史…'
                            : _error == null
                            ? '没有匹配「$_query」的消息'
                            : '已加载的消息中没有匹配结果',
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: p.textSubtle),
                      ),
                    )
                  : ListView.separated(
                      key: ValueKey(_revision),
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount:
                          _hits.length + (_more && _error == null ? 1 : 0),
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: p.hairline),
                      itemBuilder: (context, index) {
                        if (index == _hits.length) {
                          return TextButton(
                            onPressed: _busy ? null : _load,
                            child: const Text('加载更多结果'),
                          );
                        }
                        final hit = _hits[index];
                        return ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                          ),
                          leading: hit.role == 'user'
                              ? Icon(
                                  Icons.person_outline_rounded,
                                  size: 19,
                                  color: p.textMuted,
                                )
                              : const TalariaWingMark(size: 18),
                          title: Text(
                            hit.snippet.replaceAll(RegExp(r'\s+'), ' ').trim(),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              switch (hit.role) {
                                'user' => '你',
                                'system' => '系统',
                                _ => widget.assistantName,
                              },
                              if (DateTime.tryParse(hit.createdAt)
                                  case final time?)
                                time.toLocal().toString().substring(0, 16),
                            ].join(' · '),
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                          onTap: () => _open(hit),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

// The center sliver starts at the match even when preceding messages contain
// large images or code blocks. Back returns to the unchanged result list.
class HistoryContext extends ConsumerStatefulWidget {
  const HistoryContext({super.key, required this.api, required this.id});
  final TalariaApi api;
  final int id;

  @override
  ConsumerState<HistoryContext> createState() => HistoryContextState();
}

class HistoryContextState extends ConsumerState<HistoryContext> {
  late Future<List<Message>> _messages = widget.api.messageContext(widget.id);
  final _center = GlobalKey();

  @override
  Widget build(BuildContext context) {
    if (widget.api != ref.watch(apiProvider)) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('连接已更改，请重新搜索')),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('消息上下文')),
      body: SafeArea(
        child: FutureBuilder<List<Message>>(
          future: _messages,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final rows = snapshot.data ?? const <Message>[];
            final match = rows.indexWhere((m) => m.id == widget.id);
            if (match < 0) {
              return Center(
                child: TextButton(
                  onPressed: () => setState(
                    () => _messages = widget.api.messageContext(widget.id),
                  ),
                  child: const Text('无法读取原消息，点此重试'),
                ),
              );
            }
            Widget row(int index) {
              final message = rows[index];
              return Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: Column(
                  children: [
                    if (DateTime.tryParse(message.createdAt) case final time?)
                      Text(
                        time.toLocal().toString().substring(0, 16),
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    MessageBubble(
                      message: message,
                      highlighted: index == match,
                    ),
                  ],
                ),
              );
            }

            return CustomScrollView(
              center: _center,
              slivers: [
                SliverList.builder(
                  itemCount: match,
                  itemBuilder: (_, i) => row(match - i - 1),
                ),
                SliverList.builder(
                  key: _center,
                  itemCount: rows.length - match,
                  itemBuilder: (_, i) => row(match + i),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
