import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../design_system/design_system.dart';

String previewForQueuedMessage(Message? msg, int turnId) {
  if (msg == null) return '等待发送 #$turnId';
  final text = msg.contentMd.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (text.isNotEmpty) return text;
  if (msg.attachments.isNotEmpty) {
    return '[${msg.attachments.length} 个附件]';
  }
  return '等待发送';
}

/// Collapsible & reorderable panel displaying queued outgoing messages.
class ComposerQueuePanel extends StatelessWidget {
  const ComposerQueuePanel({
    super.key,
    required this.queuedTurnIds,
    required this.queuedMessages,
    required this.expanded,
    required this.queueControls,
    required this.onToggleExpanded,
    required this.onSendNow,
    required this.onCancelTurn,
    required this.onReorder,
  });

  final List<int> queuedTurnIds;
  final Map<int, Message> queuedMessages;
  final bool expanded;
  final bool queueControls;
  final VoidCallback onToggleExpanded;
  final ValueChanged<int> onSendNow;
  final ValueChanged<int> onCancelTurn;
  final ValueChanged<List<int>> onReorder;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        decoration: BoxDecoration(
          color: p.elevated,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: p.hairline),
          boxShadow: p.pillShadow,
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              onTap: onToggleExpanded,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                child: Row(
                  children: [
                    Icon(Icons.schedule_rounded, size: 15, color: p.accent),
                    const SizedBox(width: 7),
                    Expanded(
                      child: queueControls && expanded && queuedTurnIds.length >= 2
                          ? Row(
                              children: [
                                Text(
                                  '已排队 ${queuedTurnIds.length} 条',
                                  style: textTheme.labelMedium?.copyWith(
                                    color: p.textPrimary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    '长按拖动排序',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: textTheme.labelSmall?.copyWith(
                                      color: p.textSubtle,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w400,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : Text(
                              '已排队 ${queuedTurnIds.length} 条 · '
                              '${previewForQueuedMessage(queuedMessages[queuedTurnIds.first], queuedTurnIds.first)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.labelMedium?.copyWith(
                                color: p.textPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                    ),
                    Icon(
                      expanded
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.keyboard_arrow_up_rounded,
                      size: 18,
                      color: p.textSubtle,
                    ),
                    if (queueControls && !expanded && queuedTurnIds.length == 1) ...[
                      const SizedBox(width: 2),
                      IconButton(
                        key: ValueKey(
                          'queue-collapsed-send-now-${queuedTurnIds.first}',
                        ),
                        tooltip: '立即发送',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 34,
                          minHeight: 34,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed: () => onSendNow(queuedTurnIds.first),
                        icon: Icon(
                          Icons.keyboard_return_rounded,
                          size: 17,
                          color: p.accent,
                        ),
                      ),
                    ] else
                      const SizedBox(width: 2),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        foregroundColor: p.danger,
                      ),
                      onPressed: () => onCancelTurn(queuedTurnIds.first),
                      child: Text(queuedTurnIds.length == 1 ? '取消' : '取消首条'),
                    ),
                  ],
                ),
              ),
            ),
            if (expanded) ...[
              Divider(height: 1, color: p.hairline),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 190),
                child: ReorderableListView.builder(
                  shrinkWrap: true,
                  primary: false,
                  buildDefaultDragHandles: queueControls,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: queuedTurnIds.length,
                  onReorderStart: (_) => unawaited(HapticFeedback.lightImpact()),
                  proxyDecorator: (child, index, animation) => Material(
                    elevation: 4,
                    color: p.elevated,
                    borderRadius: BorderRadius.circular(12),
                    clipBehavior: Clip.antiAlias,
                    child: child,
                  ),
                  onReorderItem: (oldIndex, newIndex) {
                    if (oldIndex == newIndex) return;
                    final next = [...queuedTurnIds];
                    final moved = next.removeAt(oldIndex);
                    next.insert(newIndex, moved);
                    onReorder(next);
                  },
                  itemBuilder: (context, idx) {
                    final turnId = queuedTurnIds[idx];
                    final queuedMsg = queuedMessages[turnId];
                    final preview = previewForQueuedMessage(queuedMsg, turnId);
                    final attachCount = queuedMsg?.attachments.length ?? 0;
                    final isLast = idx == queuedTurnIds.length - 1;
                    return Container(
                      key: ValueKey('queued-turn-$turnId'),
                      decoration: isLast
                          ? null
                          : BoxDecoration(
                              border: Border(
                                bottom: BorderSide(color: p.hairline),
                              ),
                            ),
                      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                      child: Row(
                        children: [
                          Container(
                            width: 20,
                            height: 20,
                            decoration: BoxDecoration(
                              color: p.accentSoft,
                              shape: BoxShape.circle,
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              '${idx + 1}',
                              style: textTheme.labelSmall?.copyWith(
                                color: p.accent,
                                fontWeight: FontWeight.w700,
                                fontSize: 11,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  preview,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.bodySmall?.copyWith(
                                    color: p.textPrimary,
                                    height: 1.35,
                                  ),
                                ),
                                if (attachCount > 0)
                                  Text(
                                    '含 $attachCount 个附件',
                                    style: textTheme.labelSmall?.copyWith(
                                      color: p.textSubtle,
                                      fontSize: 11,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (queueControls)
                            IconButton(
                              key: ValueKey('queue-send-now-$turnId'),
                              tooltip: '立即发送',
                              visualDensity: VisualDensity.compact,
                              onPressed: () => onSendNow(turnId),
                              icon: Icon(
                                Icons.keyboard_return_rounded,
                                size: 17,
                                color: p.accent,
                              ),
                            ),
                          IconButton(
                            key: ValueKey('queue-cancel-$turnId'),
                            tooltip: '取消此条排队消息',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => onCancelTurn(turnId),
                            icon: Icon(
                              Icons.close_rounded,
                              size: 17,
                              color: p.danger,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Elevated preview strip for a pending quoted message / feed post / goal.
class ComposerQuoteBanner extends StatelessWidget {
  const ComposerQuoteBanner({
    super.key,
    required this.quote,
    required this.onClear,
  });

  final PendingQuote quote;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      decoration: BoxDecoration(
        color: p.elevated,
        borderRadius: BorderRadius.circular(18),
        boxShadow: p.cardShadow,
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 28,
            decoration: BoxDecoration(
              gradient: TalariaBrandColors.wingGradient,
              borderRadius: BorderRadius.circular(99),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  quote.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelSmall?.copyWith(
                    color: p.accent,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (quote.content.trim().isNotEmpty)
                  Text(
                    quote.content.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelSmall?.copyWith(color: p.textMuted),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: '取消引用',
            visualDensity: VisualDensity.compact,
            onPressed: onClear,
            icon: Icon(Icons.close_rounded, size: 17, color: p.textSubtle),
          ),
        ],
      ),
    );
  }
}

/// Attachment chip strip above the composer capsule.
///
/// Switches to a single horizontal scrolling row when [compactRow] is true
/// (e.g. while the software keyboard is open) so multi-file drafts never push
/// the editor off screen.
class ComposerAttachmentStrip extends StatelessWidget {
  const ComposerAttachmentStrip({
    super.key,
    required this.attachments,
    required this.disabled,
    required this.compactRow,
    required this.onRemove,
  });

  final List<AttachmentInfo> attachments;
  final bool disabled;
  final bool compactRow;
  final ValueChanged<AttachmentInfo> onRemove;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    Widget buildChip(AttachmentInfo attachment) => InputChip(
          backgroundColor: p.elevated,
          side: BorderSide(color: p.hairline),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(TalariaRadii.pill),
          ),
          avatar: Icon(
            attachment.isImage ? Icons.image_outlined : Icons.attach_file_rounded,
            size: 16,
            color: p.accent,
          ),
          label: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              attachment.filename,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          onDeleted: disabled ? null : () => onRemove(attachment),
        );

    if (compactRow) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < attachments.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              buildChip(attachments[i]),
            ],
          ],
        ),
      );
    }

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [for (final attachment in attachments) buildChip(attachment)],
    );
  }
}

/// Autocomplete menu for `/command` inputs.
class ComposerSlashMenu extends StatelessWidget {
  const ComposerSlashMenu({
    super.key,
    required this.suggestions,
    required this.onPick,
  });

  final List<SlashCommand> suggestions;
  final ValueChanged<SlashCommand> onPick;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      clipBehavior: Clip.antiAlias,
      constraints: const BoxConstraints(maxHeight: 220),
      decoration: BoxDecoration(
        color: p.elevated,
        borderRadius: BorderRadius.circular(TalariaRadii.lg),
        border: Border.all(color: p.hairline),
        boxShadow: p.pillShadow,
      ),
      child: ListView.builder(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 6),
        itemCount: suggestions.length,
        itemBuilder: (context, index) {
          final command = suggestions[index];
          return ListTile(
            dense: true,
            visualDensity: VisualDensity.compact,
            leading: Icon(Icons.terminal_rounded, size: 18, color: p.accent),
            title: Row(
              children: [
                Flexible(
                  child: Text(
                    command.slash,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (command.args.trim().isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      command.args,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.labelSmall?.copyWith(color: p.textSubtle),
                    ),
                  ),
                ],
              ],
            ),
            subtitle: command.description.isEmpty
                ? null
                : Text(
                    command.description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelSmall?.copyWith(color: p.textMuted),
                  ),
            onTap: () => onPick(command),
          );
        },
      ),
    );
  }
}
