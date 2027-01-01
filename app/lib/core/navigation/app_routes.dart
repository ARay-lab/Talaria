import 'package:material_ui/material_ui.dart';

import '../../features/goals/goal_detail_page.dart';
import '../../features/goals/goals_page.dart';
import '../../features/resources/library.dart';
import '../../features/settings/settings_page.dart';
import '../models.dart';

/// Centralized route builder & push helpers so page navigation shares one
/// entry point and consistent transitions across the app.
abstract final class AppRoutes {
  static Route<T> page<T>(Widget child) =>
      MaterialPageRoute<T>(builder: (_) => child);

  static Future<T?> push<T>(BuildContext context, Widget child) =>
      Navigator.of(context).push<T>(page<T>(child));

  static Future<void> openSettings(
    BuildContext context, {
    VoidCallback? onStatus,
  }) =>
      push<void>(context, SettingsPage(onStatus: onStatus));

  static Future<void> openAssistantManagement(
    BuildContext context, {
    required VoidCallback onStatus,
  }) =>
      push<void>(context, SettingsPage.assistant(onStatus: onStatus));

  static Future<void> openArchivedGoals(
    BuildContext context, {
    required VoidCallback onOpenChat,
  }) =>
      push<void>(context, ArchivedGoalsPage(onOpenChat: onOpenChat));

  static Future<void> openGoalDetail(
    BuildContext context, {
    required int goalId,
    GoalItem? initial,
    VoidCallback? onOpenChat,
  }) =>
      push<void>(
        context,
        GoalDetailPage(
          goalId: goalId,
          initial: initial,
          onOpenChat: onOpenChat,
        ),
      );

  static Future<List<AttachmentInfo>> openResourceLibrary(
    BuildContext context, {
    bool picking = false,
  }) async =>
      await push<List<AttachmentInfo>>(
        context,
        LibraryPage(picking: picking),
      ) ??
      const <AttachmentInfo>[];
}
