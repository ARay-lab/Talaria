import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'brand.dart';
import 'theme.dart';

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
    final dark = Theme.of(context).brightness == Brightness.dark;
    final hitSize = size < 48 ? 48.0 : size;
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
            decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(2)),
          ),
          const SizedBox(height: 5),
          Container(
            width: size * 0.72,
            height: 2,
            decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(2)),
          ),
        ],
      ),
    );
  }
}

/// Clean rounded segmented pill control with compact track proportions.
class SegmentedPill<T> extends StatelessWidget {
  const SegmentedPill({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.compact = false,
  });

  final List<(T, String)> options;
  final T value;
  final ValueChanged<T> onChanged;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final trackMinHeight = compact ? 34.0 : 36.0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: trackMinHeight),
        child: Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: p.surfaceSoft,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: p.hairline, width: 1),
          ),
          child: IntrinsicHeight(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (optValue, label) in options)
                  _SegmentItem(
                    label: label,
                    selected: optValue == value,
                    compact: compact,
                    onTap: () => onChanged(optValue),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SegmentItem extends StatelessWidget {
  const _SegmentItem({
    required this.label,
    required this.selected,
    required this.compact,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final radius = BorderRadius.circular(999);
    return Semantics(
      button: true,
      selected: selected,
      enabled: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            constraints: BoxConstraints(
              minWidth: compact ? 48 : 56,
              minHeight: compact ? 28 : 30,
            ),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 11 : 13,
              vertical: compact ? 4.5 : 5.5,
            ),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? p.elevated : Colors.transparent,
              borderRadius: radius,
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: p.shadowColor.withValues(alpha: 0.08),
                        blurRadius: 6,
                        offset: const Offset(0, 1.5),
                      ),
                    ]
                  : null,
            ),
            child: Text(
              label,
              maxLines: 1,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    fontSize: compact ? 12 : 12.5,
                    height: 1.15,
                    color: selected ? p.textPrimary : p.textMuted,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Draws a smooth rounded rectangle with either a dashed or solid border,
/// used for Muse-inspired interactive choice rows inside bubbles.
class DashedRRectBox extends StatelessWidget {
  const DashedRRectBox({
    super.key,
    required this.child,
    required this.borderColor,
    this.backgroundColor = Colors.transparent,
    this.radius = 15,
    this.strokeWidth = 1.3,
    this.dashed = true,
    this.onTap,
  });

  final Widget child;
  final Color borderColor;
  final Color backgroundColor;
  final double radius;
  final double strokeWidth;
  final bool dashed;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final borderRadius = BorderRadius.circular(radius);
    return CustomPaint(
      foregroundPainter: _DashedRRectPainter(
        color: borderColor,
        radius: radius,
        strokeWidth: strokeWidth,
        dashed: dashed,
      ),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: borderRadius,
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: borderRadius,
          child: InkWell(
            borderRadius: borderRadius,
            onTap: onTap,
            child: child,
          ),
        ),
      ),
    );
  }
}

class _DashedRRectPainter extends CustomPainter {
  _DashedRRectPainter({
    required this.color,
    required this.radius,
    required this.strokeWidth,
    required this.dashed,
  });

  final Color color;
  final double radius;
  final double strokeWidth;
  final bool dashed;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect.deflate(strokeWidth / 2),
      Radius.circular(radius),
    );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;

    if (!dashed) {
      canvas.drawRRect(rrect, paint);
      return;
    }

    final path = Path()..addRRect(rrect);
    const dashLen = 6.0;
    const gapLen = 4.5;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = (distance + dashLen).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance += dashLen + gapLen;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRRectPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.radius != radius ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.dashed != dashed;
}

/// Crisp status dot with optional gentle pulse for active/thinking states.
class StatusDot extends StatefulWidget {
  const StatusDot({
    super.key,
    required this.color,
    this.size = 7,
    this.pulse = false,
    this.useBrandGradient = false,
  });

  final Color color;
  final double size;
  final bool pulse;
  final bool useBrandGradient;

  @override
  State<StatusDot> createState() => _StatusDotState();
}

class _StatusDotState extends State<StatusDot> with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant StatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pulse != widget.pulse) _sync();
  }

  void _sync() {
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (widget.pulse && !reduce) {
      _controller ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1100),
      )..repeat(reverse: true);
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
    final dot = Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: widget.useBrandGradient ? null : widget.color,
        gradient: widget.useBrandGradient ? TalariaBrandColors.wingGradient : null,
      ),
    );
    final ctrl = _controller;
    if (ctrl == null) return dot;
    return AnimatedBuilder(
      animation: ctrl,
      builder: (_, child) => Opacity(
        opacity: lerpDouble(0.42, 1.0, ctrl.value) ?? 1.0,
        child: child,
      ),
      child: dot,
    );
  }
}

class TalariaFloatingBanner extends StatelessWidget {
  const TalariaFloatingBanner({
    super.key,
    required this.message,
    this.detail,
    this.onRetry,
    this.onClose,
    this.info = false,
    this.action = '重试',
  });
  final String message;
  final String? detail;
  final VoidCallback? onRetry;
  final VoidCallback? onClose;
  final bool info;
  final String action;

  void _showDetail(BuildContext context) {
    final text = detail ?? message;
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('错误详情'),
        content: SelectableText(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              Navigator.pop(context);
            },
            child: const Text('复制'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final color = info ? p.accent : p.danger;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      decoration: BoxDecoration(
        color: Color.alphaBlend(info ? p.accentSoft : p.dangerSoft, p.elevated),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: color.withValues(alpha: .22)),
        boxShadow: p.cardShadow,
      ),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: info ? null : () => _showDetail(context),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
          child: Row(
            children: [
              Icon(
                info ? Icons.sensors_off_rounded : Icons.error_outline_rounded,
                color: color,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
                ),
              ),
              if (onRetry != null)
                TextButton(
                  onPressed: onRetry,
                  style: TextButton.styleFrom(
                    foregroundColor: color,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  child: Text(action),
                ),
              if (onClose != null)
                IconButton(
                  tooltip: '关闭提示',
                  onPressed: onClose,
                  icon: Icon(Icons.close_rounded, color: color, size: 18),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class CompactTable extends StatelessWidget {
  const CompactTable({super.key, required this.headers, required this.rows});
  final List<Widget> headers;
  final List<List<Widget>> rows;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final count = headers.length;
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.hasBoundedWidth ? constraints.maxWidth : 0.0;
        final minimum = count <= 3 && available > 0 ? available : count * 122.0;
        final width = available > minimum ? available : minimum;
        TableRow row(List<Widget> cells, bool header) => TableRow(
          decoration: header ? BoxDecoration(color: p.surfaceSoft) : null,
          children: [
            for (final cell in cells)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 10, vertical: header ? 8 : 10),
                child: DefaultTextStyle.merge(
                  style: TextStyle(
                    fontSize: header ? 12 : 13,
                    height: 1.45,
                    color: header ? p.textMuted : p.textPrimary,
                    fontWeight: header ? FontWeight.w700 : FontWeight.normal,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                  child: cell,
                ),
              ),
          ],
        );
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: available, maxWidth: width),
            child: Table(
              border: TableBorder(horizontalInside: BorderSide(color: p.hairline)),
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [row(headers, true), for (final cells in rows) row(cells, false)],
            ),
          ),
        );
      },
    );
  }
}
