import 'package:material_ui/material_ui.dart';

import '../../design_system/design_system.dart';

/// Shared Muse-style scaffold for Settings home and its detail subpages.
class SettingsScaffold extends StatelessWidget {
  const SettingsScaffold({
    super.key,
    required this.title,
    required this.body,
    this.trailing,
    this.bottomBar,
    this.dirty = false,
  });

  final String title;
  final Widget body;
  final Widget? trailing;
  final Widget? bottomBar;
  final bool dirty;

  @override
  Widget build(BuildContext context) {
    return TalariaSubpageScaffold(
      title: title,
      body: body,
      trailing: trailing,
      bottomBar: bottomBar,
      dirty: dirty,
      constrainContent: true,
    );
  }
}
