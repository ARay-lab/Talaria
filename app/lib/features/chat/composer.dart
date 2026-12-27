import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/config.dart';
import '../../core/models.dart';
import '../../core/providers.dart';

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
        final attachment = await ref.read(chatControllerProvider.notifier).uploadAttachment(file.name, bytes);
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

  String? _requestId;
  Future<void> _send() async {
    if (_uploading) return;
    final text = _controller.text.trim();
    if (text.isEmpty && _attachments.isEmpty) return;
    if (!ref.read(configProvider).isConfigured) {
      widget.onOpenSettings?.call();
      return;
    }
    final quote = ref.read(pendingQuoteProvider);
    final ok = await ref
        .read(chatControllerProvider.notifier)
        .sendMessage(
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
    final scheme = Theme.of(context).colorScheme;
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

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (chat.turns.length > 1)
            Row(
              children: [
                Expanded(child: Text('已排队 ' + (chat.turns.length - 1).toString() + ' 条')),
                TextButton(
                  onPressed: () => ref.read(chatControllerProvider.notifier).stop(chat.turns.last),
                  child: const Text('取消最后一条'),
                ),
              ],
            ),
          if (chat.command.isNotEmpty) LinearProgressIndicator(semanticsLabel: '正在执行 ' + chat.command),
          if (quote != null) ...[
            Container(
              padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
              decoration: BoxDecoration(
                color: scheme.primaryContainer.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
              ),
              child: Row(
                children: [
                  Icon(Icons.format_quote_rounded, size: 18, color: scheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          quote.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        if (quote.content.trim().isNotEmpty)
                          Text(
                            quote.content.trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '取消引用',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => ref.read(pendingQuoteProvider.notifier).clear(),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
          ],
          if (_attachments.isNotEmpty) ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final attachment in _attachments)
                  InputChip(
                    avatar: Icon(
                      attachment.isImage ? Icons.image_outlined : Icons.attach_file_rounded,
                      size: 16,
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
            const SizedBox(height: 6),
          ],
          if (suggestions.isNotEmpty) ...[
            Container(
              constraints: const BoxConstraints(maxHeight: 214),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: suggestions.length,
                itemBuilder: (context, index) {
                  final command = suggestions[index];
                  return ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    leading: Icon(Icons.terminal_rounded, size: 18, color: scheme.primary),
                    title: Row(
                      children: [
                        Text(command.slash, style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                        if (command.args.trim().isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              command.args,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                        ],
                      ],
                    ),
                    subtitle: command.description.isEmpty
                        ? null
                        : Text(command.description, maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () => _pickCommand(command),
                  );
                },
              ),
            ),
            const SizedBox(height: 6),
          ],
          Container(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: '添加图片或文件',
                  onPressed: _uploading || busy ? null : _pickFiles,
                  icon: _uploading
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(Icons.add_circle_outline_rounded, color: scheme.onSurfaceVariant),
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
                      hintStyle: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                      filled: false,
                      isDense: true,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
                    ),
                  ),
                ),
                if (chat.streaming)
                  IconButton(
                    tooltip: '停止生成',
                    onPressed: chat.activity == '正在停止'
                        ? null
                        : () => ref.read(chatControllerProvider.notifier).stop(),
                    color: scheme.error,
                    icon: const Icon(Icons.stop_rounded),
                  ),
                IconButton.filled(
                  tooltip: chat.streaming ? ref.watch(displayPrefs)['interrupt'] : '发送',
                  onPressed: busy || _uploading || (chat.streaming && !chat.supportsTurns) ? null : _send,
                  icon: busy
                      ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.arrow_upward_rounded),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
