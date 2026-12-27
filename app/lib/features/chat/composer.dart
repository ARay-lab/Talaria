import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';

class Composer extends ConsumerStatefulWidget {
  const Composer({super.key, this.onOpenSettings});

  final VoidCallback? onOpenSettings;

  @override
  ConsumerState<Composer> createState() => _ComposerState();
}

class _ComposerState extends ConsumerState<Composer> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final List<AttachmentInfo> _attachments = [];
  bool _uploading = false;
  String? _requestId;

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _pickFiles() async {
    if (_uploading) return;
    try {
      final files = await FilePicker.pickFiles();
      if (files.isEmpty) return;
      setState(() => _uploading = true);
      for (final file in files) {
        final bytes = await file.readAsBytes();
        final attachment = await ref
            .read(chatControllerProvider.notifier)
            .uploadAttachment(file.name, bytes);
        if (mounted) {
          setState(() {
            _requestId = null;
            _attachments.add(attachment);
          });
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('附件上传失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _send() async {
    if (_uploading) return;
    final text = _controller.text.trim();
    if (text.isEmpty && _attachments.isEmpty) return;
    if (!ref.read(configProvider).isConfigured) {
      widget.onOpenSettings?.call();
      return;
    }
    final quote = ref.read(pendingQuoteProvider);
    final ok = await ref.read(chatControllerProvider.notifier).sendMessage(
          text: text,
          quoteRef: quote?.toRef(),
          attachmentIds: _attachments.map((a) => a.id).toList(),
          interrupt: ref.read(displayPrefs)['interrupt'] == '直接插嘴',
          requestId: _requestId ??= DateTime.now().microsecondsSinceEpoch.toString(),
        );
    if (!mounted || !ok) return;
    _controller.clear();
    setState(() {
      _attachments.clear();
      _requestId = null;
    });
    ref.read(pendingQuoteProvider.notifier).clear();
    _focusNode.requestFocus();
  }

  void _pickCommand(SlashCommand command) {
    _requestId = null;
    final next = '/${command.name} ';
    _controller.text = next;
    _controller.selection = TextSelection.collapsed(offset: next.length);
    _focusNode.requestFocus();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final config = ref.watch(configProvider);
    final chat = ref.watch(chatControllerProvider);
    final quote = ref.watch(pendingQuoteProvider);
    final commands = ref.watch(commandsProvider).when(
          data: (data) => data,
          loading: () => const <SlashCommand>[],
          error: (_, _) => const <SlashCommand>[],
        );

    ref.listen<String>(draftProvider, (previous, next) {
      if (next.isNotEmpty) {
        _requestId = null;
        _controller.text = next;
        _controller.selection = TextSelection.collapsed(offset: next.length);
        _focusNode.requestFocus();
        ref.read(draftProvider.notifier).clear();
        if (mounted) setState(() {});
      }
    });

    final busy = chat.accepting || chat.command.isNotEmpty;
    final rawText = _controller.text.trimLeft();
    final slashToken = !busy && rawText.startsWith('/') && !rawText.contains(' ') && !rawText.contains('\n');
    final query = slashToken ? rawText.substring(1).toLowerCase() : '';
    final suggestions = slashToken
        ? commands.where((c) => c.name.toLowerCase().startsWith(query)).take(8).toList()
        : const <SlashCommand>[];
    final hasInput = _controller.text.trim().isNotEmpty || _attachments.isNotEmpty;
    final canSend = !busy && !_uploading && !(chat.streaming && !chat.supportsTurns) && hasInput;

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [
            p.canvas,
            p.canvas.withValues(alpha: 0.96),
            p.canvas.withValues(alpha: 0.0),
          ],
          stops: const [0.0, 0.78, 1.0],
        ),
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(14, 6, 14, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (chat.turns.length > 1)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
                  decoration: BoxDecoration(
                    color: p.elevated,
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: p.cardShadow,
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.schedule_rounded, size: 15, color: p.accent),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          '已排队 ${chat.turns.length - 1} 条',
                          style: textTheme.labelMedium?.copyWith(color: p.textMuted),
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          foregroundColor: p.danger,
                        ),
                        onPressed: () => ref.read(chatControllerProvider.notifier).stop(chat.turns.last),
                        child: const Text('取消最后一条'),
                      ),
                    ],
                  ),
                ),
              ),
            if (chat.command.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    semanticsLabel: '正在执行 ${chat.command}',
                  ),
                ),
              ),
            if (quote != null) ...[
              Container(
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
                      onPressed: () => ref.read(pendingQuoteProvider.notifier).clear(),
                      icon: Icon(Icons.close_rounded, size: 17, color: p.textSubtle),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
            ],
            if (_attachments.isNotEmpty) ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final attachment in _attachments)
                    InputChip(
                      backgroundColor: p.elevated,
                      side: BorderSide(color: p.hairline),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                      avatar: Icon(
                        attachment.isImage ? Icons.image_outlined : Icons.attach_file_rounded,
                        size: 16,
                        color: p.accent,
                      ),
                      label: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 160),
                        child: Text(attachment.filename, overflow: TextOverflow.ellipsis),
                      ),
                      onDeleted: busy
                          ? null
                          : () => setState(() {
                                _requestId = null;
                                _attachments.remove(attachment);
                              }),
                    ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            if (suggestions.isNotEmpty) ...[
              Container(
                constraints: const BoxConstraints(maxHeight: 220),
                decoration: BoxDecoration(
                  color: p.elevated,
                  borderRadius: BorderRadius.circular(22),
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
                          Text(
                            command.slash,
                            style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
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
                      onTap: () => _pickCommand(command),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
            // Muse-inspired floating soft-capsule composer
            Container(
              padding: const EdgeInsets.fromLTRB(4, 2, 4, 2),
              decoration: BoxDecoration(
                color: p.elevated,
                borderRadius: BorderRadius.circular(30),
                border: Border.all(color: p.hairline),
                boxShadow: p.pillShadow,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  SizedBox(
                    width: 48,
                    height: 48,
                    child: IconButton(
                      tooltip: '添加图片或文件',
                      padding: EdgeInsets.zero,
                      onPressed: _uploading || busy ? null : _pickFiles,
                      icon: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: p.surfaceSoft,
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: _uploading
                            ? const SizedBox(
                                width: 17,
                                height: 17,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : Icon(Icons.add_rounded, color: p.textPrimary, size: 22),
                      ),
                    ),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      focusNode: _focusNode,
                      readOnly: busy,
                      onChanged: (_) => setState(() {
                        _requestId = null;
                      }),
                      minLines: 1,
                      maxLines: 5,
                      keyboardType: TextInputType.multiline,
                      textInputAction: TextInputAction.newline,
                      style: textTheme.bodyMedium,
                      decoration: InputDecoration(
                        hintText: config.isConfigured
                            ? '发消息给 Hermes…（输入 / 调用指令）'
                            : '先配置服务器，再开始对话',
                        hintStyle: textTheme.bodyMedium?.copyWith(color: p.textSubtle),
                        filled: false,
                        isDense: true,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 13),
                      ),
                    ),
                  ),
                  if (chat.streaming)
                    SizedBox(
                      width: 48,
                      height: 48,
                      child: IconButton(
                        tooltip: '停止生成',
                        padding: EdgeInsets.zero,
                        onPressed: chat.activity == '正在停止'
                            ? null
                            : () => ref.read(chatControllerProvider.notifier).stop(),
                        icon: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: p.dangerSoft,
                            shape: BoxShape.circle,
                          ),
                          alignment: Alignment.center,
                          child: Icon(Icons.stop_rounded, color: p.danger, size: 20),
                        ),
                      ),
                    ),
                  _SendCircleButton(
                    tooltip: chat.streaming ? ref.watch(displayPrefs)['interrupt'] ?? '发送' : '发送',
                    enabled: canSend,
                    busy: busy,
                    onPressed: canSend ? _send : null,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SendCircleButton extends StatelessWidget {
  const _SendCircleButton({
    required this.tooltip,
    required this.enabled,
    required this.busy,
    required this.onPressed,
  });

  final String tooltip;
  final bool enabled;
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: onPressed != null,
        label: tooltip,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Material(
            color: Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: enabled ? TalariaBrandColors.wingActionGradient : null,
                    color: enabled ? null : p.surfaceSoft,
                    boxShadow: enabled
                        ? [
                            BoxShadow(
                              color: p.accent.withValues(alpha: 0.34),
                              blurRadius: 12,
                              offset: const Offset(0, 3),
                            ),
                          ]
                        : null,
                  ),
                  child: Center(
                    child: busy
                        ? SizedBox.square(
                            dimension: 17,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: enabled ? Colors.white : p.textSubtle,
                            ),
                          )
                        : Icon(
                            Icons.arrow_upward_rounded,
                            size: 20,
                            color: enabled ? Colors.white : p.textSubtle,
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
