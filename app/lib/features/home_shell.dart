import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/config.dart';
import '../core/models.dart' show ProfileInfo;
import '../core/native_bridge.dart';
import '../core/navigation/app_routes.dart';
import '../core/providers.dart';
import '../design_system/design_system.dart';
import '../shell/app_drawer.dart';
import '../shell/floating_top_bar.dart';
import '../shell/realtime_coordinator.dart';
import 'chat/chat_page.dart';
import 'chat/message_search.dart';
import 'feed/feed_page.dart' as feed_page;
import 'goals/goals_page.dart';
import 'resources/library.dart';
import 'share/share_intake_sheet.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell>
    with WidgetsBindingObserver {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  late final RealtimeCoordinator _realtimeCoordinator =
      RealtimeCoordinator(ref);
  int _index = 0;
  bool _openingShare = false;
  bool _drawerOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NativeBridge.setShareHandler(
      _handleNativeShare,
      onNotification: _notification,
    );
    unawaited(NativeBridge.setNotificationMode(ref.read(displayPrefs)['notify']));
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final chat = ref.read(chatControllerProvider.notifier);
      final feed = ref.read(feedControllerProvider.notifier);
      final goals = ref.read(goalsControllerProvider.notifier);
      await Future.wait([chat.initialize(), feed.initialize(), goals.initialize()]);
      if (!mounted) return;
      _realtimeCoordinator.connect(ref.read(configProvider));
      await _checkPendingShare();
      if (mounted) await _notification();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    NativeBridge.setShareHandler(null);
    _realtimeCoordinator.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        mounted &&
        ref.read(configProvider).isConfigured) {
      _realtimeCoordinator.resume();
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

  void _selectTab(int index) {
    _dismissKeyboard();
    if (_index != index) {
      setState(() => _index = index);
    }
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
        builder: (_) =>
            ShareIntakeSheet(content: content, onSettings: _openSettings),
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
    final alreadyLoaded =
        ref.read(chatControllerProvider).messages.any((m) => m.id == id);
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
    await AppRoutes.openSettings(
      context,
      onStatus: _openAssistantStatusSheet,
    );
  }

  Future<void> _openAssistantManagement() async {
    if (!mounted) return;
    _dismissKeyboard();
    await AppRoutes.openAssistantManagement(
      context,
      onStatus: _openAssistantStatusSheet,
    );
  }

  Future<void> _openLibrary() async {
    _dismissKeyboard();
    final api = ref.read(apiProvider);
    final selected = await openLibrary(context);
    if (!mounted || selected.isEmpty || !identical(api, ref.read(apiProvider))) {
      return;
    }
    setState(() => _index = 0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(api, ref.read(apiProvider))) {
        ref.read(resourceDraftProvider.notifier).select(selected);
      }
    });
  }

  void _openAssistantStatusSheet() {
    _dismissKeyboard();
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      builder: (_) => AssistantStatusSheet(
        onOpenSettings: () => unawaited(_openSettings()),
      ),
    );
  }

  void _openSearch() {
    _dismissKeyboard();
    final config = ref.read(configProvider);
    final profile = ref.read(displayProfileProvider);
    final assistantName = effectiveAssistantName(config, profile);
    showModalBottomSheet<void>(
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      context: context,
      builder: (_) => MessageSearchSheet(assistantName: assistantName),
    );
  }

  void _onChatMenu(String value) {
    switch (value) {
      case 'compact':
        unawaited(
          ref.read(chatControllerProvider.notifier).executeCommand('/compact'),
        );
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
    final chatHeader = ref.watch(
      chatControllerProvider.select(
        (s) => (
          streaming: s.streaming,
          activity: s.activity,
          command: s.command,
        ),
      ),
    );
    final unread = ref.watch(
      feedControllerProvider.select((state) => state.unreadCount),
    );
    final activeGoalCount = ref.watch(
      goalsControllerProvider.select((state) => state.activeCount),
    );
    final archivedGoalCount = ref.watch(
      goalsControllerProvider.select((state) => state.archivedCount),
    );
    final profile = ref.watch(displayProfileProvider);
    final p = context.talaria;

    ref.listen<AsyncValue<ProfileInfo?>>(profileProvider, (previous, next) {
      final nextProfile = next.value;
      final prevProfile = previous?.value;
      if (nextProfile != null &&
          (prevProfile?.assistantName != nextProfile.assistantName ||
              prevProfile?.avatarUrl != nextProfile.avatarUrl)) {
        _realtimeCoordinator.syncNativeConfig(
          ref.read(configProvider),
          nextProfile,
        );
      }
    });

    ref.listen<AppConfig>(configProvider, (previous, next) {
      if (previous == null) return;
      final connectionChanged =
          previous.baseUrl != next.baseUrl || previous.token != next.token;
      if (connectionChanged) {
        _realtimeCoordinator.disconnect();
        ref.read(serverHealthProvider.notifier).reset();
        ref.read(pendingQuoteProvider.notifier).clear();
        ref.read(draftProvider.notifier).clear();
        unawaited(
          ref.read(chatControllerProvider.notifier).resetAndLoad().then((_) {
            if (!mounted) return;
            final current = ref.read(configProvider);
            if (current.baseUrl == next.baseUrl &&
                current.token == next.token) {
              _realtimeCoordinator.connect(current);
            }
          }),
        );
        unawaited(ref.read(feedControllerProvider.notifier).resetAndLoad());
        unawaited(ref.read(goalsControllerProvider.notifier).resetAndLoad());
      } else {
        _realtimeCoordinator.syncNativeConfig(next, profile);
      }
    });

    final hasCompact =
        ref.watch(commandsProvider).value?.any((c) => c.name == 'compact') ??
            false;
    final hasActiveSelection = ref.watch(activeTextSelectionProvider);
    final statusBarHeight = MediaQuery.paddingOf(context).top;
    final isWide =
        MediaQuery.sizeOf(context).width >= TalariaLayout.wideBreakpoint;
    final hasActiveHint = chatHeader.command.isNotEmpty ||
        chatHeader.activity.isNotEmpty ||
        chatHeader.streaming;
    final chatTopPadding = statusBarHeight + (hasActiveHint ? 140.0 : 122.0);
    final feedTopPadding = statusBarHeight + 66.0;
    final goalsTopPadding = statusBarHeight + 66.0;
    final statusBarScrimHeight = _index == 0
        ? statusBarHeight + (hasActiveHint ? 132.0 : 114.0)
        : statusBarHeight + 70.0;
    final solidEnd = _index == 0
        ? ((statusBarHeight + 22.0) / statusBarScrimHeight).clamp(0.28, 0.52)
        : ((statusBarHeight + 28.0) / statusBarScrimHeight).clamp(0.36, 0.68);
    final connectionStatus = ref.watch(serverConnectionStatusProvider);
    final health = ref.watch(serverHealthProvider);

    final Widget mainContent = Stack(
      children: [
        Positioned.fill(
          child: RightSwipeDrawerDetector(
            enabled: !isWide && !hasActiveSelection,
            onOpenDrawer: isWide ? null : _openDrawer,
            child: IndexedStack(
              index: _index,
              children: [
                ChatPage(
                  topContentPadding: chatTopPadding,
                  onOpenSettings: () => unawaited(_openSettings()),
                  onOpenDrawer: isWide ? null : _openDrawer,
                ),
                feed_page.FeedPage(
                  active: _index == 1 && !_drawerOpen,
                  topContentPadding: feedTopPadding,
                  onOpenChat: () => _selectTab(0),
                  onOpenSettings: () => unawaited(_openSettings()),
                ),
                GoalsPage(
                  topContentPadding: goalsTopPadding,
                  onOpenChat: () => _selectTab(0),
                ),
              ],
            ),
          ),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: TopFadeScrim(
            scrimKey: const ValueKey('top-status-bar-fade'),
            height: statusBarScrimHeight,
            solidEnd: solidEnd,
          ),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: ShellFloatingTopBar(
            index: _index,
            config: config,
            streaming: chatHeader.streaming,
            activity: chatHeader.activity,
            command: chatHeader.command,
            profile: profile,
            unreadCount: unread,
            archivedGoalCount: archivedGoalCount,
            hasCompact: hasCompact,
            showDrawerButton: !isWide,
            onOpenDrawer: _openDrawer,
            onBackToChat: () => _selectTab(0),
            onTapAssistant: () => unawaited(_openAssistantManagement()),
            onChatMenu: _onChatMenu,
            onRefreshFeed: () =>
                ref.read(feedControllerProvider.notifier).refresh(),
            onOpenArchivedGoals: () {
              _dismissKeyboard();
              unawaited(
                AppRoutes.openArchivedGoals(
                  context,
                  onOpenChat: () => _selectTab(0),
                ),
              );
            },
            onChatNewGoal: () {
              startGoalChatCreation(ref, () => _selectTab(0));
            },
          ),
        ),
      ],
    );

    return PopScope(
      canPop: _index == 0 || _drawerOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _index != 0) {
          _selectTab(0);
        }
      },
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: p.canvas,
        drawerEnableOpenDragGesture: !isWide && !hasActiveSelection,
        drawerEdgeDragWidth: 64,
        onDrawerChanged: (opened) {
          if (opened) _dismissKeyboard();
          if (mounted && _drawerOpen != opened) {
            setState(() => _drawerOpen = opened);
          }
        },
        drawer: isWide
            ? null
            : AppDrawer(
                selectedIndex: _index,
                config: config,
                unreadFeedCount: unread,
                activeGoalCount: activeGoalCount,
                connectionStatus: connectionStatus,
                health: health,
                onSelectTab: _selectTab,
                onOpenLibrary: () => unawaited(_openLibrary()),
                onOpenAssistantStatus: _openAssistantStatusSheet,
                onOpenSettings: () => unawaited(_openSettings()),
              ),
        body: isWide
            ? Row(
                children: [
                  SizedBox(
                    width: TalariaLayout.railWidth,
                    child: Material(
                      color: p.elevated,
                      child: AppNavigationContent(
                        selectedIndex: _index,
                        config: config,
                        unreadFeedCount: unread,
                        activeGoalCount: activeGoalCount,
                        connectionStatus: connectionStatus,
                        health: health,
                        onSelectTab: _selectTab,
                        onOpenLibrary: () => unawaited(_openLibrary()),
                        onOpenAssistantStatus: _openAssistantStatusSheet,
                        onOpenSettings: () => unawaited(_openSettings()),
                      ),
                    ),
                  ),
                  VerticalDivider(width: 1, thickness: 1, color: p.hairline),
                  Expanded(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: TalariaLayout.contentMaxWidth + 60,
                        ),
                        child: mainContent,
                      ),
                    ),
                  ),
                ],
              )
            : mainContent,
      ),
    );
  }
}
