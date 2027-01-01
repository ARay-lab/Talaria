import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme.dart';
import '../tokens.dart';

/// Floating banner for connection/info notices and expandable error details.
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
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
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
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: color),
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

/// Consistent empty-state view across Feed, Goals, Archived Goals and Library.
class TalariaEmptyState extends StatelessWidget {
  const TalariaEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.action,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            color: p.surfaceSoft,
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 26, color: p.textSubtle),
        ),
        const SizedBox(height: TalariaSpacing.md),
        Text(
          title,
          textAlign: TextAlign.center,
          style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        Text(
          subtitle,
          textAlign: TextAlign.center,
          style: textTheme.bodySmall?.copyWith(
            color: p.textMuted,
            height: 1.55,
          ),
        ),
        if (action != null) ...[
          const SizedBox(height: 22),
          action!,
        ],
      ],
    );
  }
}

/// Standard confirmation dialog with optional destructive styling.
Future<bool> showTalariaConfirmDialog(
  BuildContext context, {
  required String title,
  required String content,
  required String confirmLabel,
  String cancelLabel = '取消',
  bool destructive = false,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final p = ctx.talaria;
      return AlertDialog(
        backgroundColor: p.elevated,
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(cancelLabel),
          ),
          TextButton(
            style: destructive
                ? TextButton.styleFrom(foregroundColor: p.danger)
                : null,
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      );
    },
  );
  return result == true;
}
