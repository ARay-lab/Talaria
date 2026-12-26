import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';

class ToolCapsule extends StatefulWidget {
  const ToolCapsule({super.key, required this.entry});

  final ToolTraceEntry entry;

  @override
  State<ToolCapsule> createState() => _ToolCapsuleState();
}

class _ToolCapsuleState extends State<ToolCapsule> {
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant ToolCapsule oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.isRunning && !widget.entry.isRunning && _expanded) {
      setState(() => _expanded = false);
    }
  }

  String get _duration {
    final start = DateTime.tryParse(widget.entry.startedAt ?? '');
    final end = DateTime.tryParse(widget.entry.finishedAt ?? '') ?? DateTime.now().toUtc();
    if (start == null) return '';
    final ms = end.difference(start).inMilliseconds.clamp(0, 3600000);
    if (ms < 1000) return '${ms}ms';
    return '${(ms / 1000).toStringAsFixed(1)}s';
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final preview = entry.arguments.replaceAll('\n', ' ').trim();
    final statusColor = entry.isError
        ? scheme.error
        : entry.isRunning
            ? scheme.primary
            : const Color(0xFF2E7D5B);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.8)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  if (entry.isRunning)
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2, color: statusColor),
                    )
                  else
                    Icon(
                      entry.isError ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
                      size: 16,
                      color: statusColor,
                    ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: entry.name, style: textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700)),
                          if (preview.isNotEmpty)
                            TextSpan(
                              text: '  ${_truncate(preview, 44)}',
                              style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (_duration.isNotEmpty && !entry.isRunning)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(_duration, style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                    ),
                  Icon(
                    _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Divider(height: 10, color: scheme.outlineVariant),
                  if (entry.arguments.trim().isNotEmpty) ...[
                    Text('参数', style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                    const SizedBox(height: 2),
                    SelectableText(entry.arguments, style: textTheme.bodySmall?.copyWith(fontFamily: 'monospace', height: 1.4)),
                    const SizedBox(height: 6),
                  ],
                  if (entry.output.trim().isNotEmpty) ...[
                    Text('结果', style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                    const SizedBox(height: 2),
                    SelectableText(_truncate(entry.output, 1200), style: textTheme.bodySmall?.copyWith(height: 1.4)),
                  ],
                  if (entry.error != null && entry.error!.trim().isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(entry.error!, style: textTheme.bodySmall?.copyWith(color: scheme.error)),
                  ],
                  if (entry.arguments.trim().isEmpty && entry.output.trim().isEmpty && (entry.error == null || entry.error!.isEmpty))
                    Text('已完成，无额外输出', style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _truncate(String text, int max) => text.length <= max ? text : '${text.substring(0, max)}…';
}
