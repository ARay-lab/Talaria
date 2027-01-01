import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../openui/renderer.dart';
import '../../openui/splitter.dart';

/// Visual tone for the Composer Action Dock.
///
/// [standard] is used by OpenUI interactive prompts (ChoiceList, ActionButtons,
/// QuickForm). [security] is reserved for high-risk tool approval prompts
/// (Issue #81) sharing the same dock region.
enum ComposerDockTone {
  standard,
  security,
}

/// Polymorphic dock item hosted directly above the chat Composer.
///
/// Future interactive dock types (such as high-risk tool approval in Issue #81)
/// extend this sealed class and plug into [ComposerActionDockFrame] without
/// changing chat layout or scroll/bottom-button geometry.
sealed class ComposerDockItem {
  const ComposerDockItem({
    required this.id,
    required this.title,
    this.subtitle,
    this.badge,
    this.tone = ComposerDockTone.standard,
    this.dismissible = true,
  });

  final String id;
  final String title;
  final String? subtitle;
  final String? badge;
  final ComposerDockTone tone;
  final bool dismissible;
}

class OpenUIActionDockItem extends ComposerDockItem {
  OpenUIActionDockItem({
    required super.id,
    required this.messageId,
    required this.spec,
    String? title,
    String? subtitle,
  }) : super(
          title: title ?? spec.defaultTitle,
          subtitle: subtitle ?? spec.promptText,
          badge: spec.modeBadge,
          tone: ComposerDockTone.standard,
          dismissible: true,
        );

  final int messageId;
  final OpenUIInteractiveSpec spec;
}

class ToolApprovalDockItem extends ComposerDockItem {
  ToolApprovalDockItem({
    required this.approval,
  }) : super(
          id: 'approval-${approval.turnId}-${approval.approvalId}',
          title: '高危工具审批 · ${approval.toolName}',
          subtitle: approval.description.isEmpty && approval.why.isEmpty
              ? '请核对命令与风险说明后再决定是否允许' : null,
          badge: approval.isExpired
              ? '已超时'
              : (approval.isResolved
                  ? approval.decisionLabel
                  : (approval.isCancelled
                      ? '已取消'
                      : (approval.isEdit
                          ? '文件编辑'
                          : (approval.isClarify ? '确认选项' : '高危操作')))),
          tone: ComposerDockTone.security,
          dismissible: !approval.isPending || approval.isExpired,
        );

  final ToolApprovalRequest approval;
}

/// Provider that resolves the current dock item while ignoring high-frequency
/// streaming text/tool updates so [Composer] does not rebuild per token.
final pendingComposerDockItemProvider = Provider<ComposerDockItem?>((ref) {
  final snapshot = ref.watch(
    chatControllerProvider.select(
      (s) => (
        pendingApproval: s.pendingApproval,
        messages: s.messages,
        cards: s.cards,
        dismissedDockCards: s.dismissedDockCards,
        turns: s.turns,
        queuedMessages: s.queuedMessages,
      ),
    ),
  );
  if (snapshot.pendingApproval != null) {
    return ToolApprovalDockItem(approval: snapshot.pendingApproval!);
  }
  return _resolvePendingOpenUIDockItem(
    messages: snapshot.messages,
    cards: snapshot.cards,
    dismissedDockCards: snapshot.dismissedDockCards,
    turns: snapshot.turns,
    queuedMessages: snapshot.queuedMessages,
  );
});

/// Resolves the highest-priority pending dock item above the Composer.
///
/// High-risk tool approvals always take precedence over OpenUI interactive
/// prompts so security confirmations are never obscured or delayed.
ComposerDockItem? resolvePendingComposerDockItem(ChatState chat) {
  final approval = chat.pendingApproval;
  if (approval != null) {
    return ToolApprovalDockItem(approval: approval);
  }
  return resolvePendingOpenUIDockItem(chat);
}

/// Resolves at most one pending interactive OpenUI dock item from the latest
/// unhandled assistant message in [chat].
///
/// Returns `null` once the user submits an interaction, taps "跳过", sends a
/// typed reply, starts a new segment, or has a newer queued/active turn.
OpenUIActionDockItem? resolvePendingOpenUIDockItem(ChatState chat) =>
    _resolvePendingOpenUIDockItem(
      messages: chat.messages,
      cards: chat.cards,
      dismissedDockCards: chat.dismissedDockCards,
      turns: chat.turns,
      queuedMessages: chat.queuedMessages,
    );

OpenUIActionDockItem? _resolvePendingOpenUIDockItem({
  required List<Message> messages,
  required Set<String> cards,
  required Set<String> dismissedDockCards,
  required List<int> turns,
  required Map<int, Message> queuedMessages,
}) {
  for (var i = messages.length - 1; i >= 0; i--) {
    final msg = messages[i];
    if (msg.isUser || msg.segmentId != messages.last.segmentId) return null;
    if (msg.role == 'system' && msg.contentMd.trim().startsWith('──')) {
      return null;
    }
    if (msg.role != 'assistant') continue;

    final resolved = splitMessageOpenUI(msg);
    final spec = resolved.interactive;
    if (spec == null || spec.isEmpty) continue;

    final cardId = 'message-${msg.id}';
    if (cards.contains(cardId) || dismissedDockCards.contains(cardId)) {
      return null;
    }
    if (turns.isNotEmpty || queuedMessages.isNotEmpty) {
      return null;
    }
    return OpenUIActionDockItem(
      id: cardId,
      messageId: msg.id,
      spec: spec,
    );
  }
  return null;
}

/// Reusable elevated dock container positioned directly above the Composer pill.
class ComposerActionDockFrame extends StatelessWidget {
  const ComposerActionDockFrame({
    super.key,
    required this.title,
    this.subtitle,
    this.badge,
    this.tone = ComposerDockTone.standard,
    this.onDismiss,
    this.dismissLabel = '跳过',
    this.maxBodyHeight = 280,
    this.scrollableBody = true,
    required this.child,
  });

  final String title;
  final String? subtitle;
  final String? badge;
  final ComposerDockTone tone;
  final VoidCallback? onDismiss;
  final String dismissLabel;
  final double maxBodyHeight;
  final bool scrollableBody;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final isSecurity = tone == ComposerDockTone.security;
    final accent = isSecurity ? p.warning : p.accent;
    final accentSoft = isSecurity ? p.warningSoft : p.accentSoft;
    final borderColor = isSecurity
        ? p.warning.withValues(alpha: 0.42)
        : p.accent.withValues(alpha: 0.24);

    return Container(
      key: const Key('composer-action-dock'),
      decoration: BoxDecoration(
        color: p.elevated,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: borderColor, width: 1.1),
        boxShadow: p.pillShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
            child: Row(
              children: [
                Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: accentSoft,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    isSecurity ? Icons.shield_outlined : Icons.touch_app_rounded,
                    size: 14,
                    color: accent,
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: p.textPrimary,
                              ),
                            ),
                          ),
                          if (badge != null && badge!.trim().isNotEmpty) ...[
                            const SizedBox(width: 7),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: accentSoft,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                badge!.trim(),
                                style: textTheme.labelSmall?.copyWith(
                                  fontSize: 10.5,
                                  color: accent,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (subtitle != null && subtitle!.trim().isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            subtitle!.trim(),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.labelSmall?.copyWith(
                              color: p.textMuted,
                              height: 1.3,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (onDismiss != null)
                  TextButton(
                    key: const Key('dock-dismiss-button'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      foregroundColor: p.textMuted,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    ),
                    onPressed: onDismiss,
                    child: Text(dismissLabel),
                  ),
              ],
            ),
          ),
          Divider(height: 1, color: p.hairline),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxBodyHeight),
            child: scrollableBody
                ? SingleChildScrollView(
                    primary: false,
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                    child: child,
                  )
                : child,
          ),
        ],
      ),
    );
  }
}

class ComposerActionDock extends ConsumerWidget {
  const ComposerActionDock({
    super.key,
    required this.item,
    this.maxBodyHeight = 280,
  });

  final ComposerDockItem? item;
  final double maxBodyHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 200),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.08),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        child: item == null
            ? const SizedBox.shrink(key: ValueKey('dock-empty'))
            : Padding(
                key: ValueKey('dock-slot-${item!.id}'),
                padding: const EdgeInsets.only(bottom: 8),
                child: _buildItem(context, ref, item!),
              ),
      ),
    );
  }

  Widget _buildItem(BuildContext context, WidgetRef ref, ComposerDockItem dockItem) {
    return switch (dockItem) {
      OpenUIActionDockItem() => ComposerActionDockFrame(
          title: dockItem.title,
          subtitle: dockItem.subtitle,
          badge: dockItem.badge,
          tone: dockItem.tone,
          maxBodyHeight: maxBodyHeight,
          onDismiss: dockItem.dismissible
              ? () => ref.read(chatControllerProvider.notifier).dismissDockCard(dockItem.id)
              : null,
          child: _OpenUIDockBody(
            key: ValueKey('dock-body-${dockItem.id}'),
            item: dockItem,
          ),
        ),
      ToolApprovalDockItem() => ComposerActionDockFrame(
          title: dockItem.title,
          subtitle: dockItem.subtitle,
          badge: dockItem.badge,
          tone: dockItem.tone,
          maxBodyHeight: maxBodyHeight,
          scrollableBody: false,
          dismissLabel: '关闭',
          onDismiss: dockItem.dismissible
              ? () => ref.read(chatControllerProvider.notifier).dismissSettledApproval()
              : null,
          child: _ToolApprovalDockBody(
            key: ValueKey('dock-approval-${dockItem.approval.approvalId}'),
            item: dockItem,
          ),
        ),
    };
  }
}

class _OpenUIDockBody extends ConsumerStatefulWidget {
  const _OpenUIDockBody({super.key, required this.item});

  final OpenUIActionDockItem item;

  @override
  ConsumerState<_OpenUIDockBody> createState() => _OpenUIDockBodyState();
}

class _OpenUIDockBodyState extends ConsumerState<_OpenUIDockBody> {
  final Map<String, Set<String>> _choiceSelections = {};
  final Map<String, String> _formValues = {};
  bool _submitting = false;

  OpenUIInteractiveSpec get _spec => widget.item.spec;

  bool get _hasAnyChoiceSelected =>
      _choiceSelections.values.any((set) => set.isNotEmpty);

  void _toggleChoice(OpenUIChoiceGroupSpec group, String value) {
    if (_submitting) return;
    final selected = _choiceSelections.putIfAbsent(group.id, () => <String>{});
    setState(() {
      if (group.multi) {
        if (!selected.add(value)) selected.remove(value);
      } else {
        selected
          ..clear()
          ..add(value);
      }
    });
  }

  List<Map<String, dynamic>> _buildChoiceDetails() {
    final details = <Map<String, dynamic>>[];
    final visited = <String>{};
    final totalGroups = _spec.choiceGroups.length;
    final cardTitle = _spec.cardTitle?.trim();

    for (final group in _spec.choiceGroups) {
      visited.add(group.id);
      final selectedValues = _choiceSelections[group.id] ?? const <String>{};
      if (selectedValues.isEmpty) continue;
      final selected = <Map<String, String>>[];
      for (final option in group.options) {
        if (selectedValues.contains(option.value)) {
          selected.add({'value': option.value, 'label': option.label});
        }
      }
      for (final value in selectedValues.toList()..sort()) {
        if (!selected.any((entry) => entry['value'] == value)) {
          selected.add({'value': value, 'label': value});
        }
      }
      if (selected.isEmpty) continue;
      var title = group.title?.trim();
      if (title != null &&
          title.isNotEmpty &&
          !group.explicitTitle &&
          totalGroups <= 1 &&
          title == cardTitle) {
        title = null;
      }
      details.add({
        'id': group.id,
        if (title != null && title.isNotEmpty) 'title': title,
        'multi': group.multi,
        'selected': selected,
        'values': [for (final item in selected) item['value']!],
        'labels': [for (final item in selected) item['label']!],
      });
    }

    for (final entry in _choiceSelections.entries) {
      if (visited.contains(entry.key) || entry.value.isEmpty) continue;
      final values = entry.value.toList()..sort();
      details.add({
        'id': entry.key,
        'multi': values.length > 1,
        'selected': [for (final v in values) {'value': v, 'label': v}],
        'values': values,
        'labels': values,
      });
    }
    return details;
  }

  List<Map<String, dynamic>> _buildFormFields() {
    final fields = <Map<String, dynamic>>[];
    final visited = <String>{};
    for (final form in _spec.forms) {
      for (final field in form.fields) {
        if (!visited.add(field.name)) continue;
        final value = (_formValues[field.name] ?? '').trim();
        if (value.isEmpty) continue;
        fields.add({
          'name': field.name,
          'label': field.label,
          'value': value,
        });
      }
    }
    for (final entry in _formValues.entries) {
      if (visited.contains(entry.key)) continue;
      final value = entry.value.trim();
      if (value.isEmpty) continue;
      fields.add({
        'name': entry.key,
        'label': entry.key,
        'value': value,
      });
    }
    return fields;
  }

  Map<String, dynamic> _buildPayload(Map<String, dynamic> extra) {
    final choiceDetails = _buildChoiceDetails();
    final formFields = _buildFormFields();
    final cardTitle = _spec.cardTitle?.trim();
    return {
      'card_id': widget.item.id,
      if (widget.item.messageId > 0) 'message_id': widget.item.messageId,
      if (cardTitle != null && cardTitle.isNotEmpty) 'card_title': cardTitle,
      if (_choiceSelections.isNotEmpty)
        'choices': {
          for (final item in _choiceSelections.entries)
            if (item.value.isNotEmpty) item.key: item.value.toList()..sort(),
        },
      if (choiceDetails.isNotEmpty) 'choice_details': choiceDetails,
      if (_formValues.isNotEmpty) 'values': Map<String, String>.from(_formValues),
      if (formFields.isNotEmpty) 'form_fields': formFields,
      ...extra,
    };
  }

  Future<void> _submit(String actionId, Map<String, dynamic> extra) async {
    if (_submitting) return;
    final chat = ref.read(chatControllerProvider);
    if (resolvePendingComposerDockItem(chat)?.id != widget.item.id) return;
    setState(() => _submitting = true);
    try {
      await ref.read(chatControllerProvider.notifier).submitDockCard(
        cardId: widget.item.id,
        messageId: widget.item.messageId,
        actionId: actionId,
        payload: _buildPayload(extra),
      );
    } catch (error) {
      if (mounted) {
        final message = switch (error) {
          TimeoutException() => '未确认提交结果，请刷新后查看。已保留选择。',
          StateError() => error.message,
          _ => '未确认提交结果，已保留选择。请刷新或重试。',
        };
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _submitAction(OpenUIActionItemSpec action) async {
    await _submit(action.id, {
      'action_id': action.id,
      if (action.label.trim().isNotEmpty) 'action_label': action.label.trim(),
    });
  }

  Future<void> _submitFormOrChoices([String label = '提交']) async {
    await _submit('submit', {
      'values': Map<String, String>.from(_formValues),
      if (label.trim().isNotEmpty) 'action_label': label.trim(),
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final hasActions = _spec.actions.isNotEmpty;
    final hasForms = _spec.forms.isNotEmpty;
    final hasChoices = _spec.choiceGroups.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasChoices)
          for (var gIndex = 0; gIndex < _spec.choiceGroups.length; gIndex++) ...[
            if (gIndex > 0) const SizedBox(height: 12),
            Builder(
              builder: (context) {
                final group = _spec.choiceGroups[gIndex];
                final selected = _choiceSelections[group.id] ?? const <String>{};
                final showGroupTitle = group.title != null &&
                    group.title!.trim().isNotEmpty &&
                    group.title!.trim() != widget.item.title.trim();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (showGroupTitle)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 7),
                        child: Text(
                          group.title!.trim(),
                          style: textTheme.labelMedium?.copyWith(
                            color: p.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    for (var i = 0; i < group.options.length; i++) ...[
                      if (i > 0) const SizedBox(height: 7),
                      OpenUIChoiceRow(
                        label: group.options[i].label,
                        selected: selected.contains(group.options[i].value),
                        enabled: !_submitting,
                        onTap: () => _toggleChoice(group, group.options[i].value),
                      ),
                    ],
                  ],
                );
              },
            ),
          ],
        if (hasForms) ...[
          if (hasChoices) const SizedBox(height: 12),
          for (var fIndex = 0; fIndex < _spec.forms.length; fIndex++) ...[
            if (fIndex > 0) const SizedBox(height: 10),
            for (final field in _spec.forms[fIndex].fields)
              Padding(
                padding: const EdgeInsets.only(bottom: 9),
                child: TextFormField(
                  key: Key('openui-field-${field.name}'),
                  enabled: !_submitting,
                  initialValue: _formValues[field.name] ?? '',
                  onChanged: (value) => _formValues[field.name] = value,
                  decoration: InputDecoration(
                    labelText: field.label,
                    hintText: field.placeholder,
                    isDense: true,
                  ),
                ),
              ),
            if (!hasActions)
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: _submitting
                      ? null
                      : () => _submitFormOrChoices(_spec.forms[fIndex].submitLabel),
                  child: Text(_spec.forms[fIndex].submitLabel),
                ),
              ),
          ],
        ],
        if (hasActions) ...[
          if (hasChoices || hasForms) const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final action in _spec.actions)
                _DockActionButton(
                  action: action,
                  busy: _submitting,
                  onTap: () => _submitAction(action),
                ),
            ],
          ),
        ] else if (hasChoices && !hasForms) ...[
          const SizedBox(height: 12),
          FilledButton(
            key: const Key('dock-submit-button'),
            onPressed: (_submitting || !_hasAnyChoiceSelected)
                ? null
                : () => _submitFormOrChoices('提交'),
            child: const Text('提交'),
          ),
        ],
        if (_submitting)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: const LinearProgressIndicator(minHeight: 3, semanticsLabel: '正在提交'),
            ),
          ),
      ],
    );
  }
}

class _DockActionButton extends StatelessWidget {
  const _DockActionButton({
    required this.action,
    required this.busy,
    required this.onTap,
  });

  final OpenUIActionItemSpec action;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    if (action.style == 'primary') {
      return FilledButton(
        onPressed: busy ? null : onTap,
        child: Text(action.label),
      );
    }
    if (action.style == 'danger') {
      return FilledButton(
        style: FilledButton.styleFrom(backgroundColor: p.danger, foregroundColor: p.onDanger),
        onPressed: busy ? null : onTap,
        child: Text(action.label),
      );
    }
    return FilledButton.tonal(
      style: FilledButton.styleFrom(
        backgroundColor: p.surfaceSoft,
        foregroundColor: p.textPrimary,
      ),
      onPressed: busy ? null : onTap,
      child: Text(action.label),
    );
  }
}

class _ToolApprovalDockBody extends ConsumerStatefulWidget {
  const _ToolApprovalDockBody({super.key, required this.item});

  final ToolApprovalDockItem item;

  @override
  ConsumerState<_ToolApprovalDockBody> createState() => _ToolApprovalDockBodyState();
}

class _ToolApprovalDockBodyState extends ConsumerState<_ToolApprovalDockBody> {
  Timer? _countdownTimer;

  ToolApprovalRequest get _approval => widget.item.approval;

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant _ToolApprovalDockBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.approval.approvalId != _approval.approvalId ||
        oldWidget.item.approval.status != _approval.status ||
        oldWidget.item.approval.expiresAt != _approval.expiresAt) {
      _syncTimer();
    }
  }

  void _syncTimer() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    if (!_approval.isPending || _approval.expiresAtDateTime == null) return;
    if (_approval.isPastExpiry()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(chatControllerProvider.notifier).expirePendingApprovalIfNeeded();
        }
      });
      return;
    }
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (!_approval.isPending || _approval.isPastExpiry()) {
        _countdownTimer?.cancel();
        _countdownTimer = null;
        ref.read(chatControllerProvider.notifier).expirePendingApprovalIfNeeded();
      }
      setState(() {});
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    super.dispose();
  }

  String _formatRemaining(Duration remaining) {
    final totalSec = remaining.inSeconds.clamp(0, 86400);
    final mins = totalSec ~/ 60;
    final secs = totalSec % 60;
    final mm = mins.toString().padLeft(2, '0');
    final ss = secs.toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final chat = ref.watch(chatControllerProvider);
    final approval = _approval;
    final expired = approval.isExpired;
    final settled = !approval.isPending || expired;
    final submitting = chat.submittingApproval;
    final locked = settled || submitting ||
        chat.pendingApproval?.approvalId != approval.approvalId ||
        chat.pendingApproval?.turnId != approval.turnId;
    final remaining = approval.remainingDuration();
    final showWhy = approval.why.isNotEmpty && approval.why != approval.description;

    Widget buildButton({
      required Key key,
      required String decision,
      required String label,
      required _ApprovalButtonKind kind,
    }) {
      final isSubmittingThis = submitting && chat.submittingApprovalDecision == decision;
      final onPressed = locked
          ? null
          : () => unawaited(
                ref.read(chatControllerProvider.notifier).submitApproval(decision, displayed: approval),
              );
      final child = isSubmittingThis
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 6),
                Text(label),
              ],
            )
          : Text(label);

      return switch (kind) {
        _ApprovalButtonKind.deny => OutlinedButton(
            key: key,
            style: OutlinedButton.styleFrom(
              foregroundColor: p.danger,
              side: BorderSide(
                color: locked
                    ? p.hairline
                    : p.danger.withValues(alpha: 0.45),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            ),
            onPressed: onPressed,
            child: child,
          ),
        _ApprovalButtonKind.allowOnce => FilledButton(
            key: key,
            style: FilledButton.styleFrom(
              backgroundColor: p.warning,
              foregroundColor: Theme.of(context).brightness == Brightness.dark
                  ? Colors.black : Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            ),
            onPressed: onPressed,
            child: child,
          ),
        _ApprovalButtonKind.allowSession => FilledButton.tonal(
            key: key,
            style: FilledButton.styleFrom(
              backgroundColor: p.warningSoft,
              foregroundColor: p.warning,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            ),
            onPressed: onPressed,
            child: child,
          ),
      };
    }

    final kindIcon = approval.isEdit
        ? Icons.edit_note_rounded
        : (approval.isClarify ? Icons.help_outline_rounded : Icons.terminal_rounded);
    final kindLabel = approval.isEdit
        ? '编辑预览'
        : (approval.isClarify ? '待确认' : '命令执行');
    final showCountdown = remaining != null && approval.isPending && !expired;

    return Opacity(
      opacity: expired ? 0.62 : 1.0,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            fit: FlexFit.loose,
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (expired) ...[
                    Container(
                      key: const Key('approval-expired-banner'),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: p.surfaceSoft,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: p.hairline),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.schedule_outlined, size: 15, color: p.textSubtle),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              approval.reason == 'timeout'
                                  ? '该审批请求已超时，请核对执行结果'
                                  : '该审批请求已失效或已在其他端处理',
                              style: textTheme.labelMedium?.copyWith(
                                color: p.textMuted,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                  ] else if (approval.isResolved || approval.isCancelled) ...[
                    Container(
                      key: const Key('approval-locked-banner'),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: approval.decision == 'deny' || approval.isCancelled
                            ? p.dangerSoft
                            : p.successSoft,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            approval.decision == 'deny' || approval.isCancelled
                                ? Icons.block_rounded
                                : Icons.check_circle_outline_rounded,
                            size: 15,
                            color: approval.decision == 'deny' || approval.isCancelled
                                ? p.danger
                                : p.success,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              approval.decisionLabel,
                              style: textTheme.labelMedium?.copyWith(
                                color: approval.decision == 'deny' || approval.isCancelled
                                    ? p.danger
                                    : p.success,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (showCountdown)
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: p.surfaceSoft,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(kindIcon, size: 13, color: p.textMuted),
                              const SizedBox(width: 5),
                              Text(
                                kindLabel,
                                style: textTheme.labelSmall?.copyWith(
                                  color: p.textPrimary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          key: const Key('approval-countdown'),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: p.warningSoft,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.timer_outlined, size: 12, color: p.warning),
                              const SizedBox(width: 4),
                              Text(
                                '剩余 ${_formatRemaining(remaining)}',
                                style: textTheme.labelSmall?.copyWith(
                                  color: p.warning,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  if (approval.description.isNotEmpty) ...[
                    if (showCountdown) const SizedBox(height: 8),
                    Text(
                      approval.description,
                      style: textTheme.bodySmall?.copyWith(
                        color: p.textPrimary,
                        height: 1.35,
                      ),
                    ),
                  ],
                  if (showWhy) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: p.warningSoft,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.info_outline_rounded, size: 15, color: p.warning),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              approval.why,
                              style: textTheme.bodySmall?.copyWith(
                                color: p.textPrimary,
                                height: 1.35,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (approval.command.trim().isNotEmpty) ...[
                    if (showCountdown || approval.description.isNotEmpty || showWhy)
                      const SizedBox(height: 8),
                    Container(
                      key: const Key('approval-command-preview'),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: p.codeSurface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: p.hairline),
                      ),
                      child: SelectableText(
                        approval.command,
                        style: textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                          fontSize: 12,
                          height: 1.45,
                          color: p.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Divider(height: 1, color: p.hairline),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (approval.canDeny)
                  buildButton(
                    key: const Key('approval-deny-button'),
                    decision: 'deny',
                    label: '拒绝',
                    kind: _ApprovalButtonKind.deny,
                  ),
                if (approval.canAllowOnce)
                  buildButton(
                    key: const Key('approval-allow-once-button'),
                    decision: 'allow_once',
                    label: '允许一次',
                    kind: _ApprovalButtonKind.allowOnce,
                  ),
                if (approval.canAllowSession)
                  buildButton(
                    key: const Key('approval-allow-session-button'),
                    decision: 'allow_session',
                    label: '本会话允许',
                    kind: _ApprovalButtonKind.allowSession,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _ApprovalButtonKind { deny, allowOnce, allowSession }
