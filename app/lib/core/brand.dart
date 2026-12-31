import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'media_cache.dart';
import 'config.dart';

/// Official Talaria brand palette (Nebula Violet-Cyan).
abstract final class TalariaBrandColors {
  static const midnightStart = Color(0xFF1E2340);
  static const midnightMid = Color(0xFF171B34);
  static const midnightEnd = Color(0xFF12162B);

  static const wingStops = <Color>[
    Color(0xFF843EF2), // 0%   Electric violet
    Color(0xFF6A6AF2), // 28%  Vivid indigo-violet
    Color(0xFF4B94F5), // 58%  Bright azure blue
    Color(0xFF32BCF2), // 82%  Sky cyan
    Color(0xFF22D3EE), // 100% Luminous cyan
  ];

  static const wingStopOffsets = <double>[0.0, 0.28, 0.58, 0.82, 1.0];

  static const wingGradient = LinearGradient(
    begin: Alignment.bottomLeft,
    end: Alignment.topRight,
    colors: wingStops,
    stops: wingStopOffsets,
  );

  /// Deeper high-contrast violet-azure gradient for white icons/badges (>= 4.5:1 at every stop).
  static const wingActionStops = <Color>[
    Color(0xFF6A28D9),
    Color(0xFF4347DF),
    Color(0xFF1E64C8),
  ];

  static const wingActionGradient = LinearGradient(
    begin: Alignment.bottomLeft,
    end: Alignment.topRight,
    colors: wingActionStops,
  );

  static const badgeBackground = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [midnightStart, midnightMid, midnightEnd],
    stops: [0.0, 0.55, 1.0],
  );
}

/// Pure-vector rendering of the official 3-feather Talaria wing mark.
/// Supports monochrome tinting and an optional subtle luminous flow animation
/// while the assistant is thinking/streaming.
class TalariaWingMark extends StatefulWidget {
  const TalariaWingMark({
    super.key,
    this.size = 24,
    this.color,
    this.animated = false,
  });

  final double size;
  final Color? color;
  final bool animated;

  @override
  State<TalariaWingMark> createState() => _TalariaWingMarkState();
}

class _TalariaWingMarkState extends State<TalariaWingMark> with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant TalariaWingMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animated != widget.animated || oldWidget.color != widget.color) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final shouldAnimate = widget.animated && !reduceMotion && widget.color == null;
    if (shouldAnimate) {
      _controller ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 2200),
      )..repeat();
    } else {
      _controller?.dispose();
      _controller = null;
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _controller;
    if (ctrl == null) {
      return SizedBox.square(
        dimension: widget.size,
        child: CustomPaint(
          painter: _TalariaWingPainter(color: widget.color, phase: 0),
        ),
      );
    }
    return AnimatedBuilder(
      animation: ctrl,
      builder: (context, _) => SizedBox.square(
        dimension: widget.size,
        child: CustomPaint(
          painter: _TalariaWingPainter(color: null, phase: ctrl.value),
        ),
      ),
    );
  }
}

class _TalariaWingPainter extends CustomPainter {
  _TalariaWingPainter({required this.color, required this.phase});

  final Color? color;
  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 1024.0;
    canvas.save();
    canvas.scale(scale, scale);
    canvas.translate(1.04, 1.04);

    final paint = Paint()..style = PaintingStyle.fill;
    if (color != null) {
      paint.color = color!;
    } else {
      // Shift gradient softly along the feather axis when thinking.
      final shift = phase == 0 ? 0.0 : (phase < 0.5 ? phase * 2 : (1 - phase) * 2) * 140.0;
      paint.shader = const LinearGradient(
        begin: Alignment.bottomLeft,
        end: Alignment.topRight,
        colors: TalariaBrandColors.wingStops,
        stops: TalariaBrandColors.wingStopOffsets,
      ).createShader(
        Rect.fromLTRB(
          188.6 - shift * 0.4,
          172.0 - shift * 0.4,
          833.3 + shift * 0.4,
          849.9 + shift * 0.4,
        ),
      );
    }

    canvas.drawPath(_topFeather(), paint);
    canvas.drawPath(_midFeather(), paint);
    canvas.drawPath(_bottomFeather(), paint);
    canvas.restore();
  }

  static Path _topFeather() => Path()
    ..moveTo(242.53, 604.70)
    ..cubicTo(244.68, 604.18, 246.82, 605.75, 249.26, 604.71)
    ..cubicTo(254.73, 602.39, 258.91, 595.62, 262.87, 591.39)
    ..cubicTo(270.53, 583.21, 278.81, 575.45, 287.61, 568.50)
    ..cubicTo(315.33, 546.60, 348.18, 530.01, 380.64, 516.47)
    ..cubicTo(468.12, 479.98, 560.79, 457.27, 647.27, 418.29)
    ..cubicTo(687.55, 400.14, 727.69, 379.17, 759.95, 348.47)
    ..cubicTo(793.31, 316.71, 818.59, 278.02, 828.82, 232.62)
    ..cubicTo(833.22, 213.10, 835.79, 193.30, 830.87, 174.12)
    ..cubicTo(827.34, 173.77, 825.91, 170.81, 821.40, 171.54)
    ..cubicTo(816.83, 172.28, 813.24, 178.09, 810.30, 181.17)
    ..cubicTo(801.85, 189.98, 793.08, 198.55, 784.22, 206.94)
    ..cubicTo(754.29, 235.30, 719.79, 259.94, 684.66, 281.45)
    ..cubicTo(618.03, 322.22, 547.13, 353.74, 476.07, 385.79)
    ..cubicTo(426.59, 408.11, 375.83, 428.81, 332.30, 461.83)
    ..cubicTo(299.24, 486.90, 272.07, 518.51, 254.72, 556.36)
    ..cubicTo(249.18, 568.42, 241.59, 583.53, 240.98, 596.99)
    ..cubicTo(240.86, 599.80, 242.51, 602.23, 242.53, 604.70)
    ..close();

  static Path _midFeather() => Path()
    ..moveTo(217.65, 719.88)
    ..cubicTo(219.94, 719.20, 222.68, 721.23, 225.40, 720.10)
    ..cubicTo(230.49, 717.97, 234.06, 711.17, 237.67, 707.20)
    ..cubicTo(245.86, 698.22, 255.23, 689.98, 264.92, 682.65)
    ..cubicTo(291.39, 662.64, 322.42, 647.71, 353.60, 636.62)
    ..cubicTo(469.64, 595.36, 607.60, 603.15, 709.27, 525.80)
    ..cubicTo(738.28, 503.73, 760.22, 474.63, 773.55, 440.77)
    ..cubicTo(778.21, 428.96, 784.98, 413.46, 783.62, 400.50)
    ..cubicTo(783.35, 397.90, 781.49, 396.16, 780.98, 393.85)
    ..cubicTo(777.93, 394.17, 775.21, 392.24, 771.62, 393.08)
    ..cubicTo(766.77, 394.21, 761.73, 399.31, 757.77, 402.19)
    ..cubicTo(748.09, 409.24, 738.51, 416.28, 728.20, 422.42)
    ..cubicTo(700.37, 439.01, 670.53, 453.25, 640.39, 465.11)
    ..cubicTo(576.54, 490.24, 510.32, 507.83, 445.13, 528.94)
    ..cubicTo(396.87, 544.57, 347.92, 561.52, 306.45, 591.49)
    ..cubicTo(275.21, 614.06, 249.00, 641.37, 231.09, 675.81)
    ..cubicTo(225.35, 686.86, 218.11, 700.66, 216.70, 713.18)
    ..cubicTo(216.43, 715.57, 217.77, 717.77, 217.65, 719.88)
    ..close();

  static Path _bottomFeather() => Path()
    ..moveTo(190.70, 849.48)
    ..cubicTo(193.03, 848.99, 195.30, 851.57, 198.28, 850.19)
    ..cubicTo(203.20, 847.92, 205.77, 839.83, 208.40, 835.43)
    ..cubicTo(214.72, 824.89, 222.29, 814.89, 230.42, 805.67)
    ..cubicTo(251.48, 781.76, 278.51, 764.51, 307.89, 752.59)
    ..cubicTo(401.25, 714.69, 508.19, 740.28, 598.84, 693.22)
    ..cubicTo(627.42, 678.37, 651.41, 655.29, 668.61, 628.14)
    ..cubicTo(673.93, 619.75, 682.07, 609.07, 683.29, 598.98)
    ..cubicTo(683.62, 596.32, 681.86, 594.02, 681.98, 591.74)
    ..cubicTo(679.42, 591.79, 677.26, 589.77, 674.15, 590.22)
    ..cubicTo(669.89, 590.85, 665.43, 594.32, 661.61, 596.22)
    ..cubicTo(654.04, 599.97, 646.32, 603.27, 638.37, 606.14)
    ..cubicTo(612.36, 615.54, 585.91, 622.29, 558.91, 628.16)
    ..cubicTo(457.76, 650.15, 337.39, 649.74, 256.98, 724.40)
    ..cubicTo(244.40, 736.08, 233.31, 749.48, 223.63, 763.63)
    ..cubicTo(211.54, 781.30, 202.40, 800.29, 195.50, 820.54)
    ..cubicTo(193.08, 827.65, 188.96, 836.49, 188.77, 844.05)
    ..cubicTo(188.72, 846.16, 190.62, 847.67, 190.70, 849.48)
    ..close();

  @override
  bool shouldRepaint(covariant _TalariaWingPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.phase != phase;
}

/// Official Talaria squircle (or circular) icon badge (deep midnight indigo + luminous wing).
class TalariaAppBadge extends StatelessWidget {
  const TalariaAppBadge({
    super.key,
    this.size = 44,
    this.animated = false,
    this.elevated = true,
    this.circular = false,
  });

  final double size;
  final bool animated;
  final bool elevated;
  final bool circular;

  @override
  Widget build(BuildContext context) {
    final radius = size * 0.30;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: TalariaBrandColors.badgeBackground,
        shape: circular ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: circular ? null : BorderRadius.circular(radius),
        border: Border.all(
          color: dark
              ? Colors.white.withValues(alpha: circular ? 0.16 : 0.24)
              : (circular ? Colors.white : Colors.white.withValues(alpha: 0.14)),
          width: circular ? (dark ? 1.5 : 2.0) : 0.9,
        ),
        boxShadow: elevated
            ? [
                BoxShadow(
                  color: dark
                      ? Colors.black.withValues(alpha: circular ? 0.42 : 0.45)
                      : const Color(0xFF1E2866).withValues(alpha: circular ? 0.16 : 0.22),
                  blurRadius: size * (circular ? 0.28 : 0.42),
                  offset: Offset(0, size * (circular ? 0.10 : 0.14)),
                ),
              ]
            : null,
      ),
      alignment: Alignment.center,
      child: TalariaWingMark(size: size * (circular ? 0.64 : 0.72), animated: animated),
    );
  }
}

bool isLegacyAvatarPath(String path, AppConfig config) =>
    path == config.assistantAvatarOverride.trim() &&
    path.startsWith('/') &&
    RegExp(r'/assistant_avatar_[0-9]+\.[^/]+$').hasMatch(path);

/// Renders the user's custom assistant avatar (server-managed URL, remote URL
/// or legacy local file) when provided, falling back smoothly to the official
/// TalariaAppBadge.
class AssistantAvatar extends ConsumerWidget {
  const AssistantAvatar({
    super.key,
    this.avatarUrl,
    this.size = 48,
    this.thinking = false,
    this.elevated = true,
    this.circular = false,
  });

  final String? avatarUrl;
  final double size;
  final bool thinking;
  final bool elevated;
  final bool circular;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = avatarUrl?.trim() ?? '';
    if (source.isEmpty) {
      return TalariaAppBadge(
        size: size,
        animated: thinking,
        elevated: elevated,
        circular: circular,
      );
    }
    final config = ref.watch(configProvider);
    final isLocal = isLegacyAvatarPath(source, config);
    final isNetworkSource = source.startsWith('http://') ||
        source.startsWith('https://') ||
        (source.startsWith('/') && !isLocal);
    final resolvedSource = config.resolveUrl(source) ?? source;
    final isSameServer = source.startsWith('/') ||
        (config.baseUrl.isNotEmpty &&
            resolvedSource.startsWith('${config.baseUrl}/'));
    final headers = isNetworkSource && isSameServer && config.token.trim().isNotEmpty
        ? {'Authorization': 'Bearer ${config.token.trim()}'}
        : null;
    final radius = size * 0.30;
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget fallback() => TalariaAppBadge(
          size: size,
          animated: thinking,
          elevated: false,
          circular: circular,
        );
    if (!isLocal && !isNetworkSource) return fallback();
    final Widget imageWidget = isNetworkSource
        ? Image(
            image: DiskNetworkImage(resolvedSource, headers: headers),
            key: ValueKey(resolvedSource),
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => fallback(),
          )
        : Image.file(
            File(source),
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => fallback(),
          );
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: circular ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: circular ? null : BorderRadius.circular(radius),
        boxShadow: elevated
            ? [
                BoxShadow(
                  color: dark
                      ? Colors.black.withValues(alpha: circular ? 0.42 : 0.45)
                      : const Color(0xFF1E2866).withValues(alpha: circular ? 0.16 : 0.18),
                  blurRadius: size * (circular ? 0.28 : 0.42),
                  offset: Offset(0, size * (circular ? 0.10 : 0.14)),
                ),
              ]
            : null,
      ),
      foregroundDecoration: circular
          ? BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: dark
                    ? Colors.white.withValues(alpha: 0.16)
                    : Colors.white,
                width: dark ? 1.5 : 2.0,
              ),
            )
          : null,
      child: circular
          ? ClipOval(child: imageWidget)
          : ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: imageWidget,
            ),
    );
  }
}
