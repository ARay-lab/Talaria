import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/brand.dart';
import '../core/config.dart';
import '../core/models.dart'
    show
        Message,
        ProfileInfo,
        AttachmentInfo,
        ServerConnectionStatus,
        ServerHealthStatus,
        hermesHealthLabel,
        serverConnectionTitle,
        serverConnectionAnomalyDetail;
import '../core/links.dart';
import '../core/error_format.dart';
import '../core/native_bridge.dart';
import '../core/providers.dart';
import '../core/realtime.dart';
import '../core/theme.dart';
import '../core/ui_primitives.dart';
import 'chat/chat_page.dart';
import 'chat/message_bubble.dart';
import 'feed/feed_page.dart' as feed_page;
import 'goals/goals_page.dart';
import 'settings/settings_page.dart';
import 'share/share_intake_sheet.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> with WidgetsBindingObserver {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  int _index = 0;
  TalariaRealtime? _realtime;
  StreamSubscription<Map<String, dynamic>>? _eventSub;
  StreamSubscription<bool>? _statusSub;
  bool _openingShare = false;
  bool _drawerOpen = false;

  double _drawerSwipeDx = 0.0;
  bool _drawerOpenedInSwipe = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NativeBridge.setShareHandler(_handleNativeShare, onNotification: _notification);
    unawaited(NativeBridge.setNotificationMode(ref.read(displayPrefs)['notify']));
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final chat = ref.read(chatControllerProvider.notifier);
      final feed = ref.read(feedControllerProvider.notifier);
      final goals = ref.read(goalsControllerProvider.notifier);
      await Future.wait([chat.initialize(), feed.initialize(), goals.initialize()]);
      if (!mounted) return;
      _connectRealtime(ref.read(configProvider));
      await _checkPendingShare();
      if (mounted) await _notification();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    NativeBridge.setShareHandler(null);
    _disposeRealtime();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        mounted &&
        ref.read(configProvider).isConfigured) {
      unawaited(ref.read(chatControllerProvider.notifier).refreshOnResume());
    }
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

  void _syncNativeConfig(AppConfig config, ProfileInfo? profile, {int? initialCursor}) {
    final rawAvatar = effectiveAssistantAvatar(config, profile);
    final resolvedAvatar = config.resolveUrl(rawAvatar) ?? rawAvatar ?? '';
    unawaited(
      NativeBridge.syncConfig(
        config,
        initialCursor: initialCursor,
        assistantName: effectiveAssistantName(config, profile),
        assistantAvatarUrl: resolvedAvatar,
      ),
    );
  }

  void _connectRealtime(AppConfig config) {
    _disposeRealtime();
    final profile = ref.read(profileProvider).value;
    _syncNativeConfig(
      config,
      profile,
      initialCursor: ref.read(apiProvider)?.cursor,
    );
    if (!config.isConfigured) {
      ref.read(serverHealthProvider.notifier).reset();
      ref.read(chatControllerProvider.notifier).setOnline(false);
      return;
    }
    final realtime = TalariaRealtime(config, since: ref.read(apiProvider)?.cursor ?? 0);
    _realtime = realtime;
    _eventSub = realtime.events.listen(_onRealtimeEvent);
    _statusSub = realtime.status.listen((online) {
      if (!mounted) return;
      ref.read(chatControllerProvider.notifier).setOnline(online);
      if (online) {
        ref.read(feedControllerProvider.notifier).clearError();
        ref.read(goalsControllerProvider.notifier).clearError();
      }
    });
    realtime.connect();
  }

  void _onRealtimeEvent(Map<String, dynamic> envelope) {
    if (!mounted) return;
    final type = '${envelope['type'] ?? ''}';
    if (type.startsWith('chat.') || type.startsWith('turn.')) {
      ref.read(chatControllerProvider.notifier).applyRealtimeEvent(envelope);
    } else if (type.startsWith('feed.')) {
      unawaited(ref.read(feedControllerProvider.notifier).refresh());
    } else if (type.startsWith('goal.')) {
      ref.read(goalsControllerProvider.notifier).applyRealtimeEvent(envelope);
    } else if (type == 'profile.updated') {
      ref.invalidate(profileProvider);
    } else if (type == 'server.health') {
      final payload = envelope['payload'];
      if (payload is Map) {
        ref
            .read(serverHealthProvider.notifier)
            .applyEvent(payload.cast<String, dynamic>());
      }
    }
  }

  void _handleNativeShare(SharedContent content) {
    if (!mounted || content.isEmpty || _openingShare) return;
    unawaited(NativeBridge.consumePendingShare());
    unawaited(_openShareSheet(content));
  }

  Future<void> _checkPendingShare() async {
    if (_openingShare) return;
    final content = await NativeBridge.pendingShare();
    if (content == null || content.isEmpty) return;
    await NativeBridge.consumePendingShare();
    if (!mounted) return;
    await _openShareSheet(content);
  }

  void _dismissKeyboard() {
    FocusManager.instance.primaryFocus?.unfocus();
  }

  void _openDrawer() {
    _dismissKeyboard();
    _scaffoldKey.currentState?.openDrawer();
  }

  Future<void> _openShareSheet(SharedContent content) async {
    if (_openingShare || !mounted) return;
    _dismissKeyboard();
    _openingShare = true;
    String? result;
    try {
      result = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: context.talaria.elevated,
        isDismissible: false,
        enableDrag: false,
        builder: (_) => ShareIntakeSheet(content: content, onSettings: _openSettings),
      );
    } finally {
      _openingShare = false;
    }
    if (!mounted) return;
    if (result == 'chat') {
      setState(() => _index = 0);
      if (!ref.read(chatControllerProvider).supportsTurns) {
        unawaited(ref.read(chatControllerProvider.notifier).refresh());
      }
    }
    if (mounted) unawaited(_checkPendingShare());
  }

  Future<void> _notification() async {
    final target = await NativeBridge.takeNotification();
    if (!mounted || target == null) return;
    final feed = target['feed'] == true;
    final id = target['id'];
    Navigator.of(context).popUntil((route) => route.isFirst);
    setState(() => _index = feed ? 1 : 0);
    final api = ref.read(apiProvider);
    if (feed) {
      ref.read(feedFilterProvider.notifier).reset();
      unawaited(ref.read(feedControllerProvider.notifier).refresh());
      return;
    }
    if (id is! int || id <= 0) return;
    final chat = ref.read(chatControllerProvider.notifier);
    final alreadyLoaded = ref.read(chatControllerProvider).messages.any((m) => m.id == id);
    if (!alreadyLoaded) {
      try {
        await chat.refresh();
      } catch (_) {
        if (mounted && identical(api, ref.read(apiProvider))) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('无法打开通知内容')),
          );
        }
        return;
      }
      if (!mounted || !identical(api, ref.read(apiProvider))) return;
      if (!ref.read(chatControllerProvider).messages.any((m) => m.id == id)) {
        try {
          final fetched = await chat.notificationMessage(id);
          if (fetched != null) {
            chat.addIncomingMessage(fetched);
          }
        } catch (_) {}
      }
    }
    if (!mounted || !identical(api, ref.read(apiProvider))) return;
    if (!ref.read(chatControllerProvider).messages.any((m) => m.id == id)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('这条通知对应的内容已不可用')),
      );
      return;
    }
    ref.read(focusMessageProvider.notifier).focus(id);
  }

  Future<void> _openSettings() async {
    if (!mounted) return;
    _dismissKeyboard();
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
  }

  void _openInbox() {
    _dismissKeyboard();
    final api = ref.read(apiProvider);
    Navigator.pop(context);
    if (api == null) return;
    var data = api.inbox();
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetCtx) {
        final p = sheetCtx.talaria;
        return StatefulBuilder(
          builder: (context, update) => FractionallySizedBox(
            heightFactor: .78,
            child: FutureBuilder(
              future: data,
              builder: (context, snapshot) {
                final entries = snapshot.data?['entries'];
                final rows = entries is List
                    ? entries.reversed.whereType<Map>().toList()
                    : const <Map>[];
                return ListView(
                  padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
                  children: [
                    Text('空间收件箱', style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 12),
                    if (snapshot.hasError)
                      TalariaFloatingBanner(
                        message: formatUserError(snapshot.error!, prefix: '无法读取收件箱'),
                        detail: snapshot.error.toString(),
                        onRetry: () => update(() => data = api.inbox()),
                      )
                    else if (!snapshot.hasData)
                      const Center(child: CircularProgressIndicator(strokeWidth: 2.2))
                    else if (rows.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Center(
                          child: Text(
                            '还没有分享内容',
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.textSubtle),
                          ),
                        ),
                      ),
                    for (final row in rows)
                      Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: p.surfaceSoft,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final key in ['note', 'text', 'url'])
                              if ((row[key] ?? '').toString().isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: SelectableText(
                                    row[key].toString(),
                                    onTap: key == 'url'
                                        ? () => openWebLink(context, row[key].toString())
                                        : null,
                                    style: key == 'url'
                                        ? Theme.of(context).textTheme.bodySmall
                                              ?.copyWith(color: p.accent)
                                        : Theme.of(context).textTheme.bodyMedium,
                                  ),
                                ),
                            for (final file in row['attachments'] ?? [])
                              if (file is String)
                                Text('$file · 旧记录缺少附件关联', style: Theme.of(context).textTheme.labelSmall),
                            AttachmentList(
                              attachments: (row['attachments'] as List? ?? [])
                                  .whereType<Map<String, dynamic>>()
                                  .map(AttachmentInfo.fromJson)
                                  .toList(),
                            ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  void _openAssistantStatusSheet() {
    _dismissKeyboard();
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => Consumer(
        builder: (ctx, sheetRef, _) {
          final p = ctx.talaria;
          final config = sheetRef.watch(configProvider);
          final chat = sheetRef.watch(chatControllerProvider);
          final profile = sheetRef.watch(profileProvider).value;
          final connection = sheetRef.watch(serverConnectionStatusProvider);
          final health = sheetRef.watch(serverHealthProvider);
          final name = effectiveAssistantName(config, profile);
          final avatar = effectiveAssistantAvatar(config, profile);
          final statusColor = switch (connection) {
            ServerConnectionStatus.online => p.success,
            ServerConnectionStatus.degraded => p.warning,
            ServerConnectionStatus.offline => p.textSubtle,
          };
          final statusText = chat.streaming
              ? (chat.activity.isNotEmpty ? chat.activity : '思考中…')
              : serverConnectionAnomalyDetail(connection, health, configured: config.isConfigured) ??
                    serverConnectionTitle(connection, configured: config.isConfigured);
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    AssistantAvatar(
                      avatarUrl: avatar,
                      size: 52,
                      thinking: chat.streaming,
                      circular: true,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(name, style: Theme.of(ctx).textTheme.titleLarge),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              StatusDot(
                                color: statusColor,
                                pulse: chat.streaming ||
                                    connection == ServerConnectionStatus.online,
                                useBrandGradient: chat.streaming,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  statusText,
                                  style: Theme.of(ctx).textTheme.bodySmall,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: p.surfaceSoft,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Column(
                    children: [
                      _InfoRow(
                        label: '服务地址',
                        value: config.isConfigured ? config.baseUrl : '未配置',
                      ),
                      const SizedBox(height: 8),
                      _InfoRow(
                        label: '连接状态',
                        value: serverConnectionTitle(connection, configured: config.isConfigured),
                      ),
                      if (profile != null || connection != ServerConnectionStatus.offline) ...[
                        const SizedBox(height: 8),
                        _InfoRow(label: '当前模型', value: profile?.model ?? 'hermes-agent'),
                        const SizedBox(height: 8),
                        _InfoRow(
                          label: 'Hermes 状态',
                          value: connection == ServerConnectionStatus.offline
                              ? '等待重新连接'
                              : hermesHealthLabel(health),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    unawaited(_openSettings());
                  },
                  icon: const Icon(Icons.tune_rounded, size: 18),
                  label: const Text('前往设置'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _openSearch() {
    _dismissKeyboard();
    final config = ref.read(configProvider);
    final profile = ref.read(profileProvider).value;
    final assistantName = effectiveAssistantName(config, profile);
    showModalBottomSheet<void>(
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      context: context,
      builder: (_) => _MessageSearchSheet(
        messages: ref.read(chatControllerProvider).messages,
        assistantName: assistantName,
        onSelect: (id) {
          if (id > 0) ref.read(focusMessageProvider.notifier).focus(id);
        },
      ),
    );
  }

  void _onChatMenu(String value) {
    switch (value) {
      case 'compact':
        unawaited(ref.read(chatControllerProvider.notifier).executeCommand('/compact'));
      case 'search':
        _openSearch();
      case 'settings':
        unawaited(_openSettings());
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
    final activeGoalCount = ref.watch(
      goalsControllerProvider.select((state) => state.activeCount),
    );
    final archivedGoalCount = ref.watch(
      goalsControllerProvider.select((state) => state.archivedCount),
    );
    final profile = ref.watch(profileProvider).value;
    final p = context.talaria;

    ref.listen<AsyncValue<ProfileInfo?>>(profileProvider, (previous, next) {
      final nextProfile = next.value;
      final prevProfile = previous?.value;
      if (nextProfile != null &&
          (prevProfile?.assistantName != nextProfile.assistantName ||
              prevProfile?.avatarUrl != nextProfile.avatarUrl)) {
        _syncNativeConfig(ref.read(configProvider), nextProfile);
      }
    });

    ref.listen<AppConfig>(configProvider, (previous, next) {
      if (previous == null) return;
      final connectionChanged =
          previous.baseUrl != next.baseUrl || previous.token != next.token;
      if (connectionChanged) {
        _disposeRealtime();
        ref.read(serverHealthProvider.notifier).reset();
        ref.read(pendingQuoteProvider.notifier).clear();
        ref.read(draftProvider.notifier).clear();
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
        unawaited(ref.read(goalsControllerProvider.notifier).resetAndLoad());
      } else {
        _syncNativeConfig(next, profile);
      }
    });

    final unread = feed.unreadCount;
    final hasCompact = ref.watch(commandsProvider).value?.any((c) => c.name == 'compact') ?? false;
    final hasActiveSelection = ref.watch(activeTextSelectionProvider);
    final statusBarHeight = MediaQuery.paddingOf(context).top;
    final hasActiveHint = chat.command.isNotEmpty || chat.activity.isNotEmpty || chat.streaming;
    final chatTopPadding = statusBarHeight + (hasActiveHint ? 140.0 : 122.0);
    final feedTopPadding = statusBarHeight + 66.0;
    final goalsTopPadding = statusBarHeight + 66.0;
    final statusBarScrimHeight = _index == 0
        ? statusBarHeight + (hasActiveHint ? 132.0 : 114.0)
        : statusBarHeight + 70.0;
    final solidEnd = _index == 0
        ? ((statusBarHeight + 22.0) / statusBarScrimHeight).clamp(0.28, 0.52)
        : ((statusBarHeight + 28.0) / statusBarScrimHeight).clamp(0.36, 0.68);
    double fadeStop(double t) => solidEnd + (1.0 - solidEnd) * t;
    final connectionStatus = ref.watch(serverConnectionStatusProvider);
    final health = ref.watch(serverHealthProvider);

    return PopScope(
      canPop: _index == 0 || _drawerOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _index != 0) {
          _dismissKeyboard();
          setState(() => _index = 0);
        }
      },
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: p.canvas,
        drawerEnableOpenDragGesture: !hasActiveSelection,
        drawerEdgeDragWidth: 64,
        onDrawerChanged: (opened) {
          if (opened) _dismissKeyboard();
          if (mounted && _drawerOpen != opened) {
            setState(() => _drawerOpen = opened);
          }
        },
        drawer: _buildDrawer(
          context,
          config,
          unread,
          activeGoalCount,
          connectionStatus,
          health,
        ),
        body: Stack(
          children: [
            Positioned.fill(
              child: RawGestureDetector(
                behavior: HitTestBehavior.translucent,
                gestures: hasActiveSelection
                    ? const <Type, GestureRecognizerFactory>{}
                    : <Type, GestureRecognizerFactory>{
                        _RightOnlyHorizontalDragGestureRecognizer:
                            GestureRecognizerFactoryWithHandlers<
                                _RightOnlyHorizontalDragGestureRecognizer>(
                          () => _RightOnlyHorizontalDragGestureRecognizer(debugOwner: this),
                          (_RightOnlyHorizontalDragGestureRecognizer instance) {
                            instance
                              ..dragStartBehavior = DragStartBehavior.down
                              ..onlyAcceptDragOnThreshold = true
                              ..onStart = (_) {
                                _drawerSwipeDx = 0.0;
                                _drawerOpenedInSwipe = false;
                              }
                              ..onUpdate = (details) {
                                _drawerSwipeDx += details.delta.dx;
                                if (!_drawerOpenedInSwipe && _drawerSwipeDx >= 48.0) {
                                  _drawerOpenedInSwipe = true;
                                  _openDrawer();
                                }
                              }
                              ..onEnd = (details) {
                                final velocity = details.primaryVelocity ?? 0.0;
                                if (!_drawerOpenedInSwipe &&
                                    _drawerSwipeDx > 16.0 &&
                                    velocity > 260.0) {
                                  _drawerOpenedInSwipe = true;
                                  _openDrawer();
                                }
                                _drawerSwipeDx = 0.0;
                                _drawerOpenedInSwipe = false;
                              }
                              ..onCancel = () {
                                _drawerSwipeDx = 0.0;
                                _drawerOpenedInSwipe = false;
                              };
                          },
                        ),
                      },
                child: IndexedStack(
                  index: _index,
                  children: [
                    ChatPage(
                      topContentPadding: chatTopPadding,
                      onOpenSettings: () => unawaited(_openSettings()),
                      onOpenDrawer: _openDrawer,
                    ),
                    feed_page.FeedPage(
                      active: _index == 1 && !_drawerOpen,
                      topContentPadding: feedTopPadding,
                      onOpenChat: () {
                        _dismissKeyboard();
                        setState(() => _index = 0);
                      },
                      onOpenSettings: () => unawaited(_openSettings()),
                    ),
                    GoalsPage(
                      topContentPadding: goalsTopPadding,
                      onOpenChat: () {
                        _dismissKeyboard();
                        setState(() => _index = 0);
                      },
                    ),
                  ],
                ),
              ),
            ),
            // Tight solid top band with a multi-stop eased feather below the header.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: statusBarScrimHeight,
              child: IgnorePointer(
                child: DecoratedBox(
                  key: const ValueKey('top-status-bar-fade'),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        p.canvas,
                        p.canvas,
                        p.canvas.withValues(alpha: 0.88),
                        p.canvas.withValues(alpha: 0.52),
                        p.canvas.withValues(alpha: 0.18),
                        p.canvas.withValues(alpha: 0.0),
                      ],
                      stops: [
                        0.0,
                        solidEnd,
                        fadeStop(0.30),
                        fadeStop(0.60),
                        fadeStop(0.83),
                        1.0,
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _FloatingTopBar(
                index: _index,
                config: config,
                chat: chat,
                profile: profile,
                unreadCount: unread,
                archivedGoalCount: archivedGoalCount,
                hasCompact: hasCompact,
                onOpenDrawer: _openDrawer,
                onBackToChat: () {
                  _dismissKeyboard();
                  setState(() => _index = 0);
                },
                onTapAssistant: _openAssistantStatusSheet,
                onChatMenu: _onChatMenu,
                onRefreshFeed: () => ref.read(feedControllerProvider.notifier).refresh(),
                onOpenArchivedGoals: () {
                  _dismissKeyboard();
                  unawaited(
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ArchivedGoalsPage(
                          onOpenChat: () {
                            _dismissKeyboard();
                            setState(() => _index = 0);
                          },
                        ),
                      ),
                    ),
                  );
                },
                onChatNewGoal: () {
                  startGoalChatCreation(ref, () {
                    _dismissKeyboard();
                    setState(() => _index = 0);
                  });
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDrawer(
    BuildContext context,
    AppConfig config,
    int unread,
    int activeGoalCount,
    ServerConnectionStatus connectionStatus,
    ServerHealthStatus health,
  ) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final statusColor = switch (connectionStatus) {
      ServerConnectionStatus.online => p.success,
      ServerConnectionStatus.degraded => p.warning,
      ServerConnectionStatus.offline => p.textSubtle,
    };
    final statusTitle = serverConnectionTitle(connectionStatus, configured: config.isConfigured);
    final statusDetail = serverConnectionAnomalyDetail(
      connectionStatus,
      health,
      configured: config.isConfigured,
    );
    void go(int index) {
      _dismissKeyboard();
      Navigator.of(context).pop();
      setState(() => _index = index);
    }

    return Drawer(
      width: 300,
      backgroundColor: p.elevated,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(right: Radius.circular(30)),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(14, 18, 14, 12),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 2, 8, 20),
                    child: Row(
                      children: [
                        const TalariaAppBadge(size: 44),
                        const SizedBox(width: 13),
                        Expanded(
                          child: Text(
                            'Talaria',
                            style: textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  _DrawerItem(
                    icon: Icons.chat_bubble_rounded,
                    inactiveIcon: Icons.chat_bubble_outline_rounded,
                    label: '对话',
                    selected: _index == 0,
                    onTap: () => go(0),
                  ),
                  _DrawerItem(
                    icon: Icons.dynamic_feed_rounded,
                    inactiveIcon: Icons.dynamic_feed_outlined,
                    label: '动态',
                    badge: unread,
                    selected: _index == 1,
                    onTap: () => go(1),
                  ),
                  _DrawerItem(
                    icon: Icons.flag_rounded,
                    inactiveIcon: Icons.flag_outlined,
                    label: '目标',
                    badge: activeGoalCount,
                    selected: _index == 2,
                    onTap: () => go(2),
                  ),
                  _DrawerItem(
                    icon: Icons.inbox_rounded,
                    inactiveIcon: Icons.inbox_outlined,
                    label: '空间收件箱',
                    enabled: config.isConfigured,
                    onTap: _openInbox,
                  ),
                ],
              ),
            ),
            InkWell(onTap: () {
              Navigator.pop(context);
              _openAssistantStatusSheet();
            }, child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        StatusDot(
                          color: statusColor,
                          size: 8,
                          pulse: connectionStatus == ServerConnectionStatus.online,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                statusTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: textTheme.labelMedium?.copyWith(
                                  color: p.textPrimary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (statusDetail != null) Text(statusDetail,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: textTheme.labelSmall?.copyWith(
                                  color: p.textSubtle,
                                  fontSize: 10.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FloatingCircleButton(
                    tooltip: '设置',
                    size: 44,
                    icon: const Icon(Icons.settings_outlined),
                    onPressed: () {
                      Navigator.of(context).pop();
                      unawaited(_openSettings());
                    },
                  ),
                ],
              ),
            )),
          ],
        ),
      ),
    );
  }
}

class _FloatingTopBar extends StatelessWidget {
  const _FloatingTopBar({
    required this.index,
    required this.config,
    required this.chat,
    required this.profile,
    required this.unreadCount,
    required this.archivedGoalCount,
    required this.hasCompact,
    required this.onOpenDrawer,
    required this.onBackToChat,
    required this.onTapAssistant,
    required this.onChatMenu,
    required this.onRefreshFeed,
    required this.onOpenArchivedGoals,
    required this.onChatNewGoal,
  });

  final int index;
  final AppConfig config;
  final ChatState chat;
  final ProfileInfo? profile;
  final int unreadCount;
  final int archivedGoalCount;
  final bool hasCompact;
  final VoidCallback onOpenDrawer;
  final VoidCallback onBackToChat;
  final VoidCallback onTapAssistant;
  final ValueChanged<String> onChatMenu;
  final VoidCallback onRefreshFeed;
  final VoidCallback onOpenArchivedGoals;
  final VoidCallback onChatNewGoal;

  static const double _avatarSize = 82.0;
  static const double _chatButtonSize = 46.0;
  // FloatingCircleButton has a 48px hit box centered around a 46px visible circle,
  // leaving a 1px vertical inset above the visible circle edge.
  static const double _visibleButtonTopInset = (48.0 - _chatButtonSize) / 2;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final isChat = index == 0;

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, isChat ? 4 : 8),
        child: Row(
          crossAxisAlignment: isChat ? CrossAxisAlignment.start : CrossAxisAlignment.center,
          children: [
            isChat
                ? FloatingCircleButton(
                    tooltip: '打开导航',
                    size: _chatButtonSize,
                    showBadge: unreadCount > 0,
                    onPressed: onOpenDrawer,
                    icon: const MinimalMenuIcon(),
                  )
                : FloatingCircleButton(
                    tooltip: '返回',
                    onPressed: onBackToChat,
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                  ),
            Expanded(
              child: Center(
                child: switch (index) {
                  0 => _AssistantHeroIdentity(
                      config: config,
                      chat: chat,
                      profile: profile,
                      avatarSize: _avatarSize,
                      topInset: _visibleButtonTopInset,
                      onTap: onTapAssistant,
                    ),
                  1 => Text(
                      '动态',
                      style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  _ => Text(
                      '目标',
                      style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                    ),
                },
              ),
            ),
            isChat
                ? _FloatingMenuButton(
                    size: _chatButtonSize,
                    hasCompact: hasCompact,
                    onSelected: onChatMenu,
                  )
                : index == 1
                    ? FloatingCircleButton(
                        tooltip: '刷新动态',
                        onPressed: onRefreshFeed,
                        icon: const Icon(Icons.refresh_rounded),
                      )
                    : _GoalsTopMenuButton(
                        archivedCount: archivedGoalCount,
                        onOpenArchived: onOpenArchivedGoals,
                        onChatNewGoal: onChatNewGoal,
                      ),
          ],
        ),
      ),
    );
  }
}

class _GoalsTopMenuButton extends StatelessWidget {
  const _GoalsTopMenuButton({
    required this.archivedCount,
    required this.onOpenArchived,
    required this.onChatNewGoal,
  });

  final int archivedCount;
  final VoidCallback onOpenArchived;
  final VoidCallback onChatNewGoal;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox(
      width: 48,
      height: 48,
      child: PopupMenuButton<String>(
        key: const ValueKey('goals-top-menu'),
        tooltip: '目标操作',
        padding: EdgeInsets.zero,
        onSelected: (value) {
          if (value == 'archived') {
            onOpenArchived();
          } else if (value == 'chat_new') {
            onChatNewGoal();
          }
        },
        child: Center(
          child: Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: p.elevated,
              shape: BoxShape.circle,
              border: dark
                  ? Border.all(
                      color: Colors.white.withValues(alpha: 0.09),
                      width: 0.75,
                    )
                  : null,
              boxShadow: p.pillShadow,
            ),
            child: Icon(Icons.more_horiz_rounded, color: p.textPrimary, size: 20),
          ),
        ),
        itemBuilder: (_) => [
          PopupMenuItem(
            value: 'archived',
            child: Row(
              children: [
                const Icon(Icons.archive_outlined, size: 19),
                const SizedBox(width: 10),
                Text('已归档目标 ($archivedCount)'),
              ],
            ),
          ),
          const PopupMenuItem(
            value: 'chat_new',
            child: Row(
              children: [
                Icon(Icons.auto_awesome_outlined, size: 19),
                SizedBox(width: 10),
                Text('和助手聊新目标'),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FloatingMenuButton extends StatelessWidget {
  const _FloatingMenuButton({
    required this.hasCompact,
    required this.onSelected,
    this.size = 46.0,
  });

  final bool hasCompact;
  final ValueChanged<String> onSelected;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final hitSize = size < 48 ? 48.0 : size;
    return SizedBox(
      width: hitSize,
      height: hitSize,
      child: PopupMenuButton<String>(
        tooltip: '会话操作',
        padding: EdgeInsets.zero,
        onSelected: onSelected,
        child: Center(
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: p.elevated,
              shape: BoxShape.circle,
              border: dark
                  ? Border.all(
                      color: Colors.white.withValues(alpha: 0.09),
                      width: 0.75,
                    )
                  : null,
              boxShadow: p.pillShadow,
            ),
            child: Icon(Icons.more_horiz_rounded, color: p.textPrimary, size: 20),
          ),
        ),
        itemBuilder: (_) => [
          if (hasCompact)
            const PopupMenuItem(
              value: 'compact',
              child: Row(
                children: [Icon(Icons.compress_rounded, size: 19), SizedBox(width: 10), Text('压缩上下文')],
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
      ),
    );
  }
}

/// Centered circular assistant avatar with a tucked badge-style name pill below.
class _AssistantHeroIdentity extends StatelessWidget {
  const _AssistantHeroIdentity({
    required this.config,
    required this.chat,
    required this.profile,
    required this.avatarSize,
    required this.topInset,
    required this.onTap,
  });

  final AppConfig config;
  final ChatState chat;
  final ProfileInfo? profile;
  final double avatarSize;
  final double topInset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final name = effectiveAssistantName(config, profile);
    final avatar = effectiveAssistantAvatar(config, profile);

    final activeHint = chat.command.isNotEmpty
        ? '执行 ${chat.command}'
        : chat.activity.isNotEmpty
            ? chat.activity
            : chat.streaming
                ? '思考中…'
                : null;

    return Semantics(
      button: true,
      label: '查看 $name 连接状态',
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(24),
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 216, minHeight: 48),
            child: Padding(
              padding: EdgeInsets.fromLTRB(6, topInset, 6, 2),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    alignment: Alignment.topCenter,
                    children: [
                      AssistantAvatar(
                        avatarUrl: avatar,
                        size: avatarSize,
                        thinking: chat.streaming,
                        elevated: true,
                        circular: true,
                      ),
                      Padding(
                        padding: EdgeInsets.only(top: avatarSize - 10),
                        child: Container(
                          key: const ValueKey('hero-name-pill'),
                          constraints: const BoxConstraints(maxWidth: 200),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 5.5,
                          ),
                          decoration: BoxDecoration(
                            color: p.elevated,
                            border: Theme.of(context).brightness == Brightness.dark
                                ? Border.all(color: p.hairline)
                                : null,
                            borderRadius: BorderRadius.circular(999),
                            boxShadow: p.pillShadow,
                          ),
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.titleSmall?.copyWith(
                              fontSize: 14,
                              color: p.textPrimary,
                              fontWeight: FontWeight.w700,
                              height: 1.15,
                              letterSpacing: -0.1,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (activeHint != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        activeHint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelSmall?.copyWith(
                          color: p.accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Row(
      children: [
        Text(label, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.textMuted)),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: p.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
          ),
        ),
      ],
    );
  }
}

class _DrawerItem extends StatelessWidget {
  const _DrawerItem({
    required this.icon,
    required this.inactiveIcon,
    required this.label,
    this.badge = 0,
    this.selected = false,
    this.enabled = true,
    this.onTap,
  });

  final IconData icon;
  final IconData inactiveIcon;
  final String label;
  final int badge;
  final bool selected;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final fg = !enabled
        ? p.textSubtle.withValues(alpha: 0.72)
        : selected
            ? p.accent
            : p.textPrimary;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: selected ? p.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: [
                Icon(selected ? icon : inactiveIcon, size: 20, color: fg),
                const SizedBox(width: 13),
                Expanded(
                  child: Text(
                    label,
                    style: textTheme.labelLarge?.copyWith(
                      color: fg,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    ),
                  ),
                ),
                if (badge > 0)
                  Container(
                    constraints: const BoxConstraints(minWidth: 22),
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      gradient: TalariaBrandColors.wingActionGradient,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      badge > 99 ? '99+' : '$badge',
                      textAlign: TextAlign.center,
                      style: textTheme.labelSmall?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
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

class _MessageSearchSheet extends StatefulWidget {
  const _MessageSearchSheet({required this.messages, required this.assistantName, this.onSelect});

  final List<Message> messages;
  final String assistantName;
  final ValueChanged<int>? onSelect;

  @override
  State<_MessageSearchSheet> createState() => _MessageSearchSheetState();
}

class _MessageSearchSheetState extends State<_MessageSearchSheet> {
  final _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final query = _query.trim().toLowerCase();
    final results = query.isEmpty
        ? const <Message>[]
        : widget.messages
              .where((m) => m.id > 0 && m.contentMd.toLowerCase().contains(query))
              .toList()
              .reversed
              .toList();
    return Padding(
      padding: EdgeInsets.fromLTRB(18, 12, 18, MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .86,
        child: Column(
          children: [
            Row(
              children: [
                Expanded(child: Text('搜索历史消息', style: Theme.of(context).textTheme.titleMedium)),
                if (query.isNotEmpty) Text('${results.length} 条'),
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
              onChanged: (value) => setState(() => _query = value),
              decoration: InputDecoration(
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空',
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _controller.clear();
                          setState(() => _query = '');
                        },
                      ),
                hintText: '输入关键词…',
                prefixIcon: Icon(Icons.search_rounded, size: 20),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: query.isEmpty
                  ? Center(
                      child: Text(
                        '输入关键词搜索',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.textSubtle),
                      ),
                    )
                  : results.isEmpty
                  ? Center(
                      child: Text(
                        '没有匹配「${_controller.text.trim()}」的消息',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.textSubtle),
                      ),
                    )
                  : ListView.separated(
                      itemCount: results.length,
                      separatorBuilder: (_, _) => Divider(height: 1, color: p.hairline),
                      itemBuilder: (context, index) {
                        final message = results[index];
                        final snippet = message.contentMd.replaceAll(RegExp(r'\s+'), ' ').trim();
                        return ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                          leading: message.isUser
                              ? Icon(Icons.person_outline_rounded, size: 19, color: p.textMuted)
                              : const TalariaWingMark(size: 18),
                          title: Text(snippet, maxLines: 2, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            [
                              message.isUser ? '你' : widget.assistantName,
                              if (DateTime.tryParse(message.createdAt) case final time?)
                                time.toLocal().toString().substring(0, 16),
                            ].join(' · '),
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                          onTap: () {
                            Navigator.of(context).pop();
                            widget.onSelect?.call(message.id);
                          },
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

/// Accepts only rightward horizontal drags so users can swipe right anywhere
/// on the main screen (outside Android's edge back-gesture zone) to open the
/// navigation drawer without competing with leftward swipe-to-quote gestures.
class _RightOnlyHorizontalDragGestureRecognizer extends HorizontalDragGestureRecognizer {
  _RightOnlyHorizontalDragGestureRecognizer({super.debugOwner});

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    final slop = computeHitSlop(pointerDeviceKind, gestureSettings);
    if (globalDistanceMoved < -slop * 0.5) {
      resolve(GestureDisposition.rejected);
      return false;
    }
    return globalDistanceMoved > slop;
  }
}
