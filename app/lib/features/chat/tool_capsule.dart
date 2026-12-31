import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../core/theme.dart';
import '../../core/ui_primitives.dart';

class ToolCapsule extends StatefulWidget {
  const ToolCapsule({super.key, required this.entry});

  final ToolTraceEntry entry;

  @override
  State<ToolCapsule> createState() => _ToolCapsuleState();
}

class _ToolCapsuleState extends State<ToolCapsule> {
  bool _expanded = false;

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
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final preview = entry.arguments.replaceAll('\n', ' ').trim();
    final statusColor = entry.isError
        ? p.danger
        : entry.isRunning
        ? p.accent
        : p.success;

    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 6),
        decoration: BoxDecoration(
          color: p.elevated,
          border: Border.all(color: p.hairline),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  children: [
                    if (entry.isRunning)
                      StatusDot(color: p.accent, size: 8, pulse: true, useBrandGradient: true)
                    else
                      Icon(
                        entry.isError ? Icons.error_outline_rounded : Icons.check_circle_rounded,
                        size: 15,
                        color: statusColor,
                      ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: entry.name,
                              style: textTheme.labelMedium?.copyWith(
                                color: p.textPrimary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (preview.isNotEmpty)
                              TextSpan(
                                text: '  ${_truncate(preview, 44)}',
                                style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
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
                        child: Text(
                          _duration,
                          style: textTheme.labelSmall?.copyWith(
                            color: p.textSubtle,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    const SizedBox(width: 2),
                    Icon(
                      _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      size: 17,
                      color: p.textSubtle,
                    ),
                  ],
                ),
              ),
            ),
            if (_expanded)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: SingleChildScrollView(
                  primary: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Divider(height: 12, color: p.hairline),
                        if (entry.arguments.trim().isNotEmpty) ...[
                          Text('参数', style: textTheme.labelSmall?.copyWith(color: p.textSubtle)),
                          const SizedBox(height: 3),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(9),
                            decoration: BoxDecoration(
                              color: p.codeSurface,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: SelectableText(
                              entry.arguments,
                              style: textTheme.bodySmall?.copyWith(
                                fontFamily: 'monospace',
                                color: p.textPrimary,
                                height: 1.4,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                        if (entry.output.trim().isNotEmpty) ...[
                          Text('结果', style: textTheme.labelSmall?.copyWith(color: p.textSubtle)),
                          const SizedBox(height: 3),
                          SelectableText(
                            entry.output,
                            style: textTheme.bodySmall?.copyWith(color: p.textPrimary, height: 1.45),
                          ),
                        ],
                        if (entry.error != null && entry.error!.trim().isNotEmpty) ...[
                          const SizedBox(height: 4),
                          SelectableText(
                            entry.error!,
                            style: textTheme.bodySmall?.copyWith(color: p.danger),
                          ),
                        ],
                        if (entry.arguments.trim().isEmpty &&
                            entry.output.trim().isEmpty &&
                            (entry.error == null || entry.error!.isEmpty))
                          Text('已完成，无额外输出', style: textTheme.labelSmall?.copyWith(color: p.textSubtle)),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _truncate(String text, int max) => text.length <= max ? text : '${text.substring(0, max)}…';
}
