import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/config.dart';
import '../core/models.dart' show Message, ProfileInfo, AttachmentInfo;
import '../core/native_bridge.dart';
import '../core/providers.dart';
import '../core/realtime.dart';
import 'chat/chat_page.dart';
import 'chat/message_bubble.dart';
import 'feed/feed_page.dart' as feed_page;
import 'settings/settings_page.dart';
import 'share/share_intake_sheet.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _index = 0;
  TalariaRealtime? _realtime;
  StreamSubscription<Map<String, dynamic>>? _eventSub;
  StreamSubscription<bool>? _statusSub;
  bool _openingShare = false;

  @override
  void initState() {
    super.initState();
    NativeBridge.setShareHandler(_handleNativeShare, onNotification: _notification);
    unawaited(NativeBridge.setNotificationMode(ref.read(displayPrefs)['notify']));
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final chat = ref.read(chatControllerProvider.notifier);
      final feed = ref.read(feedControllerProvider.notifier);
      await Future.wait([chat.initialize(), feed.initialize()]);
      if (!mounted) return;
      _connectRealtime(ref.read(configProvider));
      await _checkPendingShare();
      if (mounted) await _notification();
    });
  }

  @override
  void dispose() {
    NativeBridge.setShareHandler(null);
    _disposeRealtime();
    super.dispose();
  }

  void _disposeRealtime() {
    _eventSub?.cancel();
    _statusSub?.cancel();
    _eventSub = null;
    _statusSub = null;
    final old = _realtime;
    _realtime = null;
    if (old != null) {
      unawaited(old.dispose());
    }
  }

  void _connectRealtime(AppConfig config) {
    _disposeRealtime();
    final profile = ref.read(profileProvider).value;
    unawaited(
      NativeBridge.syncConfig(
        config,
        initialCursor: ref.read(apiProvider)?.cursor,
        assistantName: config.assistantNameOverride.trim().isNotEmpty
            ? config.assistantNameOverride.trim()
            : profile?.assistantName,
      ),
    );
    if (!config.isConfigured) {
      ref.read(chatControllerProvider.notifier).setOnline(false);
      return;
    }
    final realtime = TalariaRealtime(config, since: ref.read(apiProvider)?.cursor ?? 0);
    _realtime = realtime;
    _eventSub = realtime.events.listen(_onRealtimeEvent);
    _statusSub = realtime.status.listen((online) {
      if (mounted) ref.read(chatControllerProvider.notifier).setOnline(online);
    });
    realtime.connect();
  }

  void _onRealtimeEvent(Map<String, dynamic> envelope) {
    if (!mounted) return;
    final type = '${envelope['type'] ?? ''}';
    if (type.startsWith('chat.')) {
      ref.read(chatControllerProvider.notifier).applyRealtimeEvent(envelope);
    } else if (type.startsWith('feed.')) {
      unawaited(ref.read(feedControllerProvider.notifier).refresh());
    } else if (type == 'profile.updated') {
      ref.invalidate(profileProvider);
    }
  }

  void _handleNativeShare(SharedContent content) {
    if (!mounted || content.isEmpty) return;
    // The native side also persisted this payload to the inbox for cold-start
    // replay; the live channel event already opened the sheet, so clear it.
    unawaited(NativeBridge.consumePendingShare());
    unawaited(_openShareSheet(content));
  }

  Future<void> _checkPendingShare() async {
    final content = await NativeBridge.pendingShare();
    if (content == null || content.isEmpty) return;
    await NativeBridge.consumePendingShare();
    if (!mounted) return;
    await _openShareSheet(content);
  }

  Future<void> _openShareSheet(SharedContent content) async {
    if (_openingShare || !mounted) return;
    _openingShare = true;
    try {
      final result = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Theme.of(context).colorScheme.surface,
        builder: (_) => ShareIntakeSheet(content: content),
      );
      if (!mounted || result == null) return;
      if (result == 'chat') {
        setState(() => _index = 0);
        if (!ref.read(chatControllerProvider).supportsTurns) {
          unawaited(ref.read(chatControllerProvider.notifier).refresh());
        }
      } else if (result == 'feed') {
        setState(() => _index = 1);
        unawaited(ref.read(feedControllerProvider.notifier).refresh());
      } else if (result == 'settings') {
        setState(() => _index = 2);
      }
    } finally {
      _openingShare = false;
    }
  }

  Future<void> _notification() async {
    final target = await NativeBridge.takeNotification();
    if (!mounted || target == null) return;
    final feed = target['feed'] == true;
    final id = target['id'];
    setState(() => _index = feed ? 1 : 0);
    final api = ref.read(apiProvider);
    Message? message;
    try {
      if (feed) {
        await ref.read(feedControllerProvider.notifier).refresh();
      } else if (id is int) {
        message = await ref.read(chatControllerProvider.notifier).notificationMessage(id);
      }
    } catch (_) {
      if (mounted && identical(api, ref.read(apiProvider))) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('无法打开通知内容，请检查连接或消息是否仍存在')));
      }
      return;
    }
    if (!mounted || !identical(api, ref.read(apiProvider))) return;
    final item = ref.read(feedControllerProvider).items.where((m) => m.id == id).firstOrNull;
    if (feed ? item == null : message == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('这条通知对应的内容已不可用')));
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: feed
              ? feed_page.FeedCard(
                  item: item!,
                  onTalk: () {
                    Navigator.pop(context);
                    ref.read(chatControllerProvider.notifier).toggleQuoteFromFeed(item);
                    setState(() => _index = 0);
                  },
                )
              : MessageBubble(message: message!),
        ),
      ),
    );
  }

  void _openInbox() {
    final api = ref.read(apiProvider);
    Navigator.pop(context);
    if (api == null) return;
    final data = api.inbox();
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => FutureBuilder(
        future: data,
        builder: (context, snapshot) {
          if (snapshot.hasError) return const Center(child: Text('无法读取收件箱，请检查服务端版本与连接'));
          if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
          final rows = (snapshot.data!['entries'] as List).reversed;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text('空间收件箱', style: Theme.of(context).textTheme.titleLarge),
              if (rows.isEmpty) const Text('还没有分享内容'),
              for (final row in rows)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final key in ['note', 'text', 'url'])
                          if ((row[key] ?? '').toString().isNotEmpty) SelectableText(row[key].toString()),
                        for (final file in row['attachments'] ?? [])
                          if (file is String) Text('$file · 旧记录缺少附件关联'),
                        AttachmentList(
                          attachments: (row['attachments'] as List? ?? [])
                              .whereType<Map<String, dynamic>>()
                              .map(AttachmentInfo.fromJson)
                              .toList(),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  void _openSearch() {
    showDialog<void>(
      context: context,
      builder: (_) => _MessageSearchDialog(
        messages: ref.read(chatControllerProvider).messages,
      ),
    );
  }

  void _onChatMenu(String value) {
    switch (value) {
      case 'compact':
        unawaited(ref.read(chatControllerProvider.notifier).executeCommand('/compact'));
      case 'new':
        unawaited(ref.read(chatControllerProvider.notifier).executeCommand('/new'));
      case 'search':
        _openSearch();
      case 'settings':
        setState(() => _index = 2);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(displayPrefs.select((v) => v['notify']), (_, value) {
      unawaited(NativeBridge.setNotificationMode(value));
    });
    final config = ref.watch(configProvider);
    final chat = ref.watch(chatControllerProvider);
    final feed = ref.watch(feedControllerProvider);
    final profile = ref.watch(profileProvider).value;
    final scheme = Theme.of(context).colorScheme;

    ref.listen<AppConfig>(configProvider, (previous, next) {
      if (previous == null) return;
      final connectionChanged =
          previous.baseUrl != next.baseUrl || previous.token != next.token;
      if (connectionChanged) {
        _disposeRealtime();
        unawaited(
          ref.read(chatControllerProvider.notifier).resetAndLoad().then((_) {
            if (!mounted) return;
            final current = ref.read(configProvider);
            if (current.baseUrl == next.baseUrl && current.token == next.token) {
              _connectRealtime(current);
            }
          }),
        );
        unawaited(ref.read(feedControllerProvider.notifier).resetAndLoad());
      } else {
        unawaited(NativeBridge.syncConfig(
          next,
          assistantName: next.assistantNameOverride.trim().isNotEmpty
              ? next.assistantNameOverride.trim()
              : profile?.assistantName,
        ));
      }
    });

    final unread = feed.unreadCount;

    return Scaffold(
      drawer: _buildDrawer(context, config, chat, unread),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        titleSpacing: 0,
        leadingWidth: 58,
        leading: Padding(
          padding: const EdgeInsets.only(left: 12),
          child: Builder(
            builder: (context) => Stack(
              clipBehavior: Clip.none,
              children: [
                IconButton(
                  tooltip: '打开导航',
                  onPressed: () => Scaffold.of(context).openDrawer(),
                  style: IconButton.styleFrom(
                    backgroundColor: scheme.surfaceContainerLow,
                    foregroundColor: scheme.onSurface,
                  ),
                  icon: const Icon(Icons.menu_rounded),
                ),
                if (unread > 0)
                  Positioned(
                    right: 1,
                    top: 1,
                    child: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: const Color(0xFFD9534F),
                        shape: BoxShape.circle,
                        border: Border.all(color: scheme.surfaceContainerLow, width: 1.5),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        title: switch (_index) {
          0 => _AssistantPill(config: config, chat: chat, profile: profile),
          1 => Text('动态', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          _ => Text('设置', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        },
        actions: [
          if (_index == 0)
            PopupMenuButton<String>(
              tooltip: '会话操作',
              icon: Icon(Icons.more_horiz_rounded, color: scheme.onSurfaceVariant),
              onSelected: _onChatMenu,
              itemBuilder: (_) => [
                if (ref.read(commandsProvider).value?.any((c) => c.name == 'compact') ?? false)
                  const PopupMenuItem(
                    value: 'compact',
                    child: Row(
                      children: [Icon(Icons.compress_rounded, size: 19), SizedBox(width: 10), Text('压缩上下文')],
                    ),
                  ),
                const PopupMenuItem(
                  value: 'new',
                  child: Row(
                    children: [
                      Icon(Icons.auto_awesome_motion_rounded, size: 19),
                      SizedBox(width: 10),
                      Text('开启新段落'),
                    ],
                  ),
                ),
                const PopupMenuItem(
                  value: 'search',
                  child: Row(
                    children: [Icon(Icons.manage_search_rounded, size: 19), SizedBox(width: 10), Text('搜索历史消息')],
                  ),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem(
                  value: 'settings',
                  child: Row(children: [Icon(Icons.tune_rounded, size: 19), SizedBox(width: 10), Text('设置')]),
                ),
              ],
            )
          else if (_index == 1)
            IconButton(
              tooltip: '刷新动态',
              onPressed: () => ref.read(feedControllerProvider.notifier).refresh(),
              icon: const Icon(Icons.refresh_rounded),
            )
          else
            const SizedBox(width: 12),
        ],
      ),
      body: IndexedStack(
        index: _index,
        children: [
          ChatPage(onOpenSettings: () => setState(() => _index = 2)),
          feed_page.FeedPage(
            onOpenChat: () => setState(() => _index = 0),
            onOpenSettings: () => setState(() => _index = 2),
          ),
          const SettingsPage(),
        ],
      ),
    );
  }

  Widget _buildDrawer(BuildContext context, AppConfig config, ChatState chat, int unread) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    void go(int index) {
      Navigator.of(context).pop();
      setState(() => _index = index);
    }

    return Drawer(
      width: 306,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(right: Radius.circular(26)),
      ),
      child: SafeArea(
        bottom: false,
        child: ListView(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 20, 20, 14),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(15)),
                    child: Icon(Icons.auto_awesome_rounded, color: scheme.onPrimaryContainer, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Talaria', style: textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                        Text('Hermes 的飞鞋', style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            _DrawerItem(
              icon: Icons.chat_bubble_outline_rounded,
              label: '对话',
              selected: _index == 0,
              onTap: () => go(0),
            ),
            _DrawerItem(
              icon: Icons.dynamic_feed_outlined,
              label: '动态',
              badge: unread,
              selected: _index == 1,
              onTap: () => go(1),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.7)),
            ),
            const _DrawerItem(
              icon: Icons.lightbulb_outline_rounded,
              label: '点子',
              subtitle: '灵感沉淀与助手提案 · Phase 2',
              enabled: false,
            ),
            const _DrawerItem(
              icon: Icons.flag_outlined,
              label: '目标',
              subtitle: '长期目标追踪 · Phase 2',
              enabled: false,
            ),
            _DrawerItem(
              icon: Icons.inbox_outlined,
              label: '空间收件箱',
              enabled: config.isConfigured,
              onTap: _openInbox,
            ),
            Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.7)),
            _DrawerItem(
              icon: Icons.settings_outlined,
              label: '设置',
              selected: _index == 2,
              onTap: () => go(2),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 18, 16),
              child: Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: chat.online ? const Color(0xFF2E9D68) : scheme.onSurfaceVariant.withValues(alpha: 0.5),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    chat.online ? '实时连接已建立' : '实时连接离线',
                    style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600),
                  ),
                  const Spacer(),
                  Flexible(
                    child: Text(
                      config.isConfigured
                          ? config.baseUrl.replaceFirst(RegExp(r'^https?://'), '')
                          : '未配置',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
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

class _AssistantPill extends StatelessWidget {
  const _AssistantPill({required this.config, required this.chat, required this.profile});

  final AppConfig config;
  final ChatState chat;
  final ProfileInfo? profile;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final name = config.assistantNameOverride.trim().isNotEmpty
        ? config.assistantNameOverride.trim()
        : (profile?.assistantName ?? 'Hermes');
    final avatar = config.assistantAvatarOverride.trim().isNotEmpty
        ? config.assistantAvatarOverride.trim()
        : profile?.avatarUrl;
    final status = chat.command.isNotEmpty
        ? '执行 ' + chat.command
        : chat.activity.isNotEmpty
        ? chat.activity
        : chat.streaming
        ? '思考中…'
        : (chat.online ? '在线' : '离线');
    final dotColor = chat.streaming
        ? const Color(0xFFD49B2A)
        : chat.online
            ? const Color(0xFF2E9D68)
            : scheme.onSurfaceVariant.withValues(alpha: 0.5);
    return Container(
      padding: const EdgeInsets.fromLTRB(5, 4, 12, 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.8)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(
            radius: 15,
            backgroundColor: scheme.primaryContainer,
            foregroundImage: (avatar != null && avatar.isNotEmpty) ? NetworkImage(avatar) : null,
            onForegroundImageError: (avatar != null && avatar.isNotEmpty) ? (_, __) {} : null,
            child: Icon(Icons.auto_awesome_rounded, size: 15, color: scheme.onPrimaryContainer),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700, height: 1.15),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(width: 6, height: 6, decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle)),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.15),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DrawerItem extends StatelessWidget {
  const _DrawerItem({
    required this.icon,
    required this.label,
    this.subtitle,
    this.badge = 0,
    this.selected = false,
    this.enabled = true,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final int badge;
  final bool selected;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final fg = !enabled
        ? scheme.onSurfaceVariant.withValues(alpha: 0.55)
        : selected
            ? scheme.onPrimaryContainer
            : scheme.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: Material(
        color: selected ? scheme.primaryContainer.withValues(alpha: 0.75) : Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
            child: Row(
              children: [
                Icon(icon, size: 21, color: fg),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        style: textTheme.labelLarge?.copyWith(
                          color: fg,
                          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                        ),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant.withValues(alpha: 0.8)),
                        ),
                    ],
                  ),
                ),
                if (badge > 0)
                  Container(
                    constraints: const BoxConstraints(minWidth: 22),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFFD9534F),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      badge > 99 ? '99+' : '$badge',
                      textAlign: TextAlign.center,
                      style: textTheme.labelSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w700),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MessageSearchDialog extends StatefulWidget {
  const _MessageSearchDialog({required this.messages});

  final List<Message> messages;

  @override
  State<_MessageSearchDialog> createState() => _MessageSearchDialogState();
}

class _MessageSearchDialogState extends State<_MessageSearchDialog> {
  final _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final query = _query.trim().toLowerCase();
    final results = query.isEmpty
        ? const <Message>[]
        : widget.messages
            .where((m) => m.contentMd.toLowerCase().contains(query))
            .toList()
            .reversed
            .toList();
    return AlertDialog(
      backgroundColor: scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Row(
        children: [
          Icon(Icons.manage_search_rounded, color: scheme.primary),
          const SizedBox(width: 8),
          const Text('搜索历史消息'),
        ],
      ),
      content: SizedBox(
        width: double.maxFinite,
        height: 420,
        child: Column(
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              onChanged: (value) => setState(() => _query = value),
              decoration: const InputDecoration(
                hintText: '输入关键词…',
                prefixIcon: Icon(Icons.search_rounded, size: 20),
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: query.isEmpty
                  ? Center(
                      child: Text(
                        '在主对话的连续时间线里查找内容',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    )
                  : results.isEmpty
                  ? Center(
                      child: Text(
                        '没有匹配「${_controller.text.trim()}」的消息',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    )
                  : ListView.separated(
                      itemCount: results.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.6)),
                      itemBuilder: (context, index) {
                        final message = results[index];
                        final snippet = message.contentMd.replaceAll(RegExp(r'\s+'), ' ').trim();
                        return ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                          leading: Icon(
                            message.isUser ? Icons.person_outline_rounded : Icons.auto_awesome_rounded,
                            size: 19,
                            color: scheme.onSurfaceVariant,
                          ),
                          title: Text(snippet, maxLines: 2, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            message.isUser ? '你' : 'Hermes',
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                          onTap: () => Navigator.of(context).pop(),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('关闭')),
      ],
    );
  }
}
