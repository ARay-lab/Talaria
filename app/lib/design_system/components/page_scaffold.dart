import 'package:material_ui/material_ui.dart';

import '../../core/theme.dart';
import '../tokens.dart';
import 'floating_controls.dart';

/// Multi-stop eased top canvas fade scrim used behind floating top bars so
/// scrolling content feathers cleanly beneath the status bar and controls.
class TopFadeScrim extends StatelessWidget {
  const TopFadeScrim({
    super.key,
    required this.height,
    required this.solidEnd,
    this.scrimKey,
  });

  final double height;
  final double solidEnd;
  final Key? scrimKey;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final clampedSolid = solidEnd.clamp(0.15, 0.85);
    double fadeStop(double t) => clampedSolid + (1.0 - clampedSolid) * t;
    return SizedBox(
      height: height,
      child: IgnorePointer(
        child: DecoratedBox(
          key: scrimKey,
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
                clampedSolid,
                fadeStop(0.30),
                fadeStop(0.60),
                fadeStop(0.83),
                1.0,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Shared subpage scaffold with Nebula Air floating back button, centered
/// title, optional trailing control, and optional unsaved-changes guard.
class TalariaSubpageScaffold extends StatelessWidget {
  const TalariaSubpageScaffold({
    super.key,
    required this.title,
    required this.body,
    this.trailing,
    this.bottomBar,
    this.dirty = false,
    this.constrainContent = false,
  });

  final String title;
  final Widget body;
  final Widget? trailing;
  final Widget? bottomBar;
  final bool dirty;
  final bool constrainContent;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final content = constrainContent
        ? Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: TalariaLayout.contentMaxWidth,
              ),
              child: body,
            ),
          )
        : body;

    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || !dirty) return;
        final discard = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('放弃未保存的更改？'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('继续编辑'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('放弃更改'),
              ),
            ],
          ),
        );
        if (context.mounted && discard == true) Navigator.pop(context);
      },
      child: Scaffold(
        backgroundColor: p.canvas,
        bottomNavigationBar: bottomBar,
        body: Column(
          children: [
            SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  TalariaSpacing.pageHorizontal,
                  8,
                  TalariaSpacing.pageHorizontal,
                  10,
                ),
                child: Row(
                  children: [
                    FloatingCircleButton(
                      tooltip: '返回',
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: const Icon(
                        Icons.arrow_back_ios_new_rounded,
                        size: 18,
                      ),
                    ),
                    Expanded(
                      child: Center(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    trailing ?? const SizedBox(width: TalariaLayout.minTapTarget),
                  ],
                ),
              ),
            ),
            Expanded(child: content),
          ],
        ),
      ),
    );
  }
}
