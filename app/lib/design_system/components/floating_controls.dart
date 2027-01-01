import 'package:material_ui/material_ui.dart';

import '../../core/brand.dart';
import '../../core/theme.dart';
import '../tokens.dart';

/// Shared decoration for floating circular top-bar controls.
BoxDecoration floatingCircleDecoration(
  BuildContext context, {
  Color? color,
}) {
  final p = context.talaria;
  final dark = Theme.of(context).brightness == Brightness.dark;
  return BoxDecoration(
    color: color ?? p.elevated,
    shape: BoxShape.circle,
    border: dark
        ? Border.all(
            color: Colors.white.withValues(alpha: 0.09),
            width: 0.75,
          )
        : null,
    boxShadow: p.pillShadow,
  );
}

/// Muse-inspired floating circular icon button with soft ambient elevation.
class FloatingCircleButton extends StatelessWidget {
  const FloatingCircleButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.showBadge = false,
    this.size = 42,
  });

  final Widget icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final bool showBadge;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final hitSize =
        size < TalariaLayout.minTapTarget ? TalariaLayout.minTapTarget : size;
    final button = Semantics(
      button: true,
      enabled: onPressed != null,
      label: tooltip,
      child: SizedBox(
        width: hitSize,
        height: hitSize,
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: Center(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: size,
                    height: size,
                    decoration: floatingCircleDecoration(context),
                    child: Center(
                      child: IconTheme(
                        data: IconThemeData(color: p.textPrimary, size: 20),
                        child: icon,
                      ),
                    ),
                  ),
                  if (showBadge)
                    Positioned(
                      top: 1,
                      right: 1,
                      child: Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          gradient: TalariaBrandColors.wingGradient,
                          shape: BoxShape.circle,
                          border: Border.all(color: p.elevated, width: 1.8),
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
    if (tooltip == null) return button;
    return Tooltip(message: tooltip!, child: button);
  }
}

/// Floating circular [PopupMenuButton] sharing the exact geometry, border and
/// elevation of [FloatingCircleButton].
class FloatingCircleMenuButton<T> extends StatelessWidget {
  const FloatingCircleMenuButton({
    super.key,
    required this.tooltip,
    required this.onSelected,
    required this.itemBuilder,
    this.menuKey,
    this.size = 42,
    this.icon = const Icon(Icons.more_horiz_rounded),
  });

  final Key? menuKey;
  final String tooltip;
  final ValueChanged<T> onSelected;
  final PopupMenuItemBuilder<T> itemBuilder;
  final double size;
  final Widget icon;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final hitSize =
        size < TalariaLayout.minTapTarget ? TalariaLayout.minTapTarget : size;
    return SizedBox(
      width: hitSize,
      height: hitSize,
      child: PopupMenuButton<T>(
        key: menuKey,
        tooltip: tooltip,
        padding: EdgeInsets.zero,
        onSelected: onSelected,
        itemBuilder: itemBuilder,
        child: Center(
          child: Container(
            width: size,
            height: size,
            decoration: floatingCircleDecoration(context),
            child: Center(
              child: IconTheme(
                data: IconThemeData(color: p.textPrimary, size: 20),
                child: icon,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Minimalist two-line asymmetric menu glyph (echoing Muse's `=` button).
class MinimalMenuIcon extends StatelessWidget {
  const MinimalMenuIcon({super.key, this.color, this.size = 18});

  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = color ?? context.talaria.textPrimary;
    return SizedBox(
      width: size,
      height: size,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: size,
            height: 2,
            decoration: BoxDecoration(
              color: c,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 5),
          Container(
            width: size * 0.72,
            height: 2,
            decoration: BoxDecoration(
              color: c,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      ),
    );
  }
}
