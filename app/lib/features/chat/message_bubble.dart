import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/api_client.dart';
import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../openui/parser.dart';
import '../../openui/renderer.dart';
import 'markdown_view.dart';
import 'tool_capsule.dart';

class MessageBubble extends ConsumerWidget {
  const MessageBubble({
    super.key,
    required this.message,
    this.showAvatar = false,
    this.grouped = false,
  });

  final Message message;
  final bool showAvatar;
  final bool grouped;

  Future<void> _copyMessage(BuildContext context) async {
    final text = message.contentMd.trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('已复制到剪贴板')),
      );
    }
  }

  void _quoteMessage(WidgetRef ref) {
    final text = message.contentMd.trim();
    if (text.isEmpty) return;
    ref.read(pendingQuoteProvider.notifier).set(
          PendingQuote(
            title: message.isUser ? '你之前的消息' : 'Hermes 的回复',
            content: text,
            messageId: message.id > 0 ? message.id : null,
          ),
        );
  }

  void _showMessageActions(BuildContext context, WidgetRef ref) {
    final text = message.contentMd.trim();
    if (text.isEmpty) return;
    final p = context.talaria;
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              leading: Icon(Icons.copy_rounded, color: p.textPrimary, size: 20),
              title: const Text('复制消息内容'),
              onTap: () async {
                Navigator.of(ctx).pop();
                await _copyMessage(context);
              },
            ),
            ListTile(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              leading: Icon(Icons.format_quote_rounded, color: p.accent, size: 20),
              title: const Text('引用并回复'),
              onTap: () {
                Navigator.of(ctx).pop();
                _quoteMessage(ref);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;

    if (message.role == 'system') {
      final content = message.contentMd.trim();
      if (content.startsWith('──')) {
        final clean = content.replaceAll('──', '').trim();
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Row(
            children: [
              Expanded(child: Divider(color: p.hairline)),
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 12),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(
                  color: p.surfaceSoft,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  clean.isEmpty ? content : clean,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: p.textSubtle,
                        letterSpacing: 0.3,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
              Expanded(child: Divider(color: p.hairline)),
            ],
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 560),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: p.elevated,
              borderRadius: BorderRadius.circular(16),
              boxShadow: p.cardShadow,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(Icons.terminal_rounded, size: 15, color: p.accent),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: MarkdownView(
                    message.contentMd,
                    compact: true,
                    baseStyle: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.textPrimary),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (message.isUser) {
      return _UserBubble(
        message: message,
        grouped: grouped,
        onLongPress: () => _showMessageActions(context, ref),
        onQuote: () => _quoteMessage(ref),
        onCopyAll: () => _copyMessage(context),
      );
    }

    final isError = message.sourceType == 'system';
    final quote = message.quoteRef;
    final radius = grouped
        ? const BorderRadius.only(
            topLeft: Radius.circular(8),
            topRight: Radius.circular(22),
            bottomLeft: Radius.circular(22),
            bottomRight: Radius.circular(22),
          )
        : const BorderRadius.only(
            topLeft: Radius.circular(22),
            topRight: Radius.circular(22),
            bottomLeft: Radius.circular(8),
            bottomRight: Radius.circular(22),
          );

    return Padding(
      padding: EdgeInsets.only(
        bottom: 10,
        top: grouped ? 0 : 2,
        right: 14,
      ),
      child: GestureDetector(
        onLongPress: () => _showMessageActions(context, ref),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (quote != null) _QuoteBlock(quote: quote),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
              decoration: BoxDecoration(
                color: isError ? p.dangerSoft : p.aiBubble,
                borderRadius: radius,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isError)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        children: [
                          Icon(Icons.error_outline_rounded, size: 16, color: p.danger),
                          const SizedBox(width: 6),
                          Text(
                            '执行未完成',
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                  color: p.danger,
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                        ],
                      ),
                    ),
                  MarkdownView(
                    message.contentMd,
                    baseStyle: Theme.of(context).textTheme.bodyMedium,
                    onQuote: () => _quoteMessage(ref),
                    onCopyAll: () => _copyMessage(context),
                  ),
                  if (message.attachments.isNotEmpty)
                    AttachmentList(attachments: message.attachments),
                  if (message.openuiDsl != null && message.openuiDsl!.trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: OpenUIRenderer(
                        submitted: ref.watch(
                          chatControllerProvider.select(
                            (s) => s.cards.contains('message-${message.id}'),
                          ),
                        ),
                        document: parseOpenUI(message.openuiDsl!),
                        cardId: 'message-${message.id}',
                        messageId: message.id > 0 ? message.id : null,
                        inBubble: true,
                        onSubmit: (actionId, payload) async {
                          final api = ref.read(apiProvider);
                          if (api == null || !api.turns) throw StateError('请升级服务端');
                          final chat = ref.read(chatControllerProvider.notifier);
                          chat.accept(
                            await api.postInteraction(
                              cardId: 'message-${message.id}',
                              actionId: actionId,
                              payload: payload,
                              messageId: message.id > 0 ? message.id : null,
                            ),
                          );
                        },
                      ),
                    ),
                  if (message.toolTrace.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    _ToolList(message.toolTrace),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({
    required this.message,
    required this.grouped,
    required this.onLongPress,
    required this.onQuote,
    required this.onCopyAll,
  });

  final Message message;
  final bool grouped;
  final VoidCallback onLongPress;
  final VoidCallback onQuote;
  final VoidCallback onCopyAll;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final quote = message.quoteRef;
    final radius = grouped
        ? const BorderRadius.only(
            topLeft: Radius.circular(22),
            topRight: Radius.circular(8),
            bottomLeft: Radius.circular(22),
            bottomRight: Radius.circular(22),
          )
        : const BorderRadius.only(
            topLeft: Radius.circular(22),
            topRight: Radius.circular(22),
            bottomLeft: Radius.circular(22),
            bottomRight: Radius.circular(8),
          );
    return Padding(
      padding: EdgeInsets.only(
        bottom: 10,
        top: grouped ? 0 : 2,
        left: 44,
      ),
      child: GestureDetector(
        onLongPress: onLongPress,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (quote != null) _QuoteBlock(quote: quote, alignEnd: true),
            Container(
              constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.82),
              padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
              decoration: BoxDecoration(
                color: p.userBubble,
                borderRadius: radius,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (message.contentMd.trim().isNotEmpty)
                    SelectableText(
                      message.contentMd,
                      contextMenuBuilder: (context, state) => AdaptiveTextSelectionToolbar.buttonItems(
                        anchors: state.contextMenuAnchors,
                        buttonItems: [
                          ...state.contextMenuButtonItems,
                          ContextMenuButtonItem(
                            label: '引用并回复',
                            onPressed: () {
                              ContextMenuController.removeAny();
                              onQuote();
                            },
                          ),
                          ContextMenuButtonItem(
                            label: '复制全文',
                            onPressed: () {
                              ContextMenuController.removeAny();
                              onCopyAll();
                            },
                          ),
                        ],
                      ),
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: p.userBubbleText,
                            fontWeight: FontWeight.w500,
                            height: 1.46,
                          ),
                    ),
                  if (message.attachments.isNotEmpty)
                    AttachmentList(attachments: message.attachments, onUserBubble: true),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuoteBlock extends StatelessWidget {
  const _QuoteBlock({required this.quote, this.alignEnd = false});

  final Map<String, dynamic> quote;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final title = '${quote['title'] ?? quote['summary'] ?? '引用内容'}';
    final content = '${quote['content_md'] ?? quote['text'] ?? quote['summary'] ?? ''}'.trim();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: p.surfaceSoft,
        borderRadius: BorderRadius.circular(14),
        border: Border(left: BorderSide(color: p.accent, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '引用 · $title',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: p.accent,
                ),
          ),
          if (content.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                content,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(color: p.textMuted),
              ),
            ),
        ],
      ),
    );
  }
}

class StreamingBubble extends StatelessWidget {
  const StreamingBubble({
    super.key,
    required this.text,
    required this.commentary,
    required this.tools,
  });

  final String text;
  final String commentary;
  final List<ToolTraceEntry> tools;

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final hasText = text.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, top: 2, right: 14),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
        decoration: BoxDecoration(
          color: p.aiBubble,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(22),
            topRight: Radius.circular(22),
            bottomLeft: Radius.circular(8),
            bottomRight: Radius.circular(22),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (commentary.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    const TalariaWingMark(size: 16, animated: true),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        commentary.trim(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: p.accent,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
            if (hasText)
              MarkdownView(text, baseStyle: Theme.of(context).textTheme.bodyMedium)
            else if (commentary.trim().isEmpty)
              Row(
                children: [
                  const TalariaWingMark(size: 18, animated: true),
                  const SizedBox(width: 10),
                  const _TypingDots(),
                  const SizedBox(width: 8),
                  Text(
                    'Hermes 正在思考…',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.textMuted),
                  ),
                ],
              ),
            if (tools.isNotEmpty) ...[
              const SizedBox(height: 6),
              _ToolList(tools),
            ],
          ],
        ),
      ),
    );
  }
}

class _TypingDots extends StatefulWidget {
  const _TypingDots();

  @override
  State<_TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<_TypingDots> with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduce) {
      _controller?.dispose();
      _controller = null;
    } else {
      _controller ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 950),
      )..repeat();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.talaria;
    final ctrl = _controller;
    if (ctrl == null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.only(right: 3.5),
              child: Opacity(
                opacity: 0.45 + 0.25 * i,
                child: Container(
                  width: 5.5,
                  height: 5.5,
                  decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
                ),
              ),
            ),
        ],
      );
    }
    return AnimatedBuilder(
      animation: ctrl,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i++)
              Padding(
                padding: const EdgeInsets.only(right: 3.5),
                child: Opacity(
                  opacity: 0.3 + 0.7 * ((ctrl.value * 3 - i) % 1).clamp(0.0, 1.0),
                  child: Container(
                    width: 5.5,
                    height: 5.5,
                    decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class AttachmentList extends ConsumerWidget {
  const AttachmentList({
    super.key,
    required this.attachments,
    this.onPrimary = false,
    this.onUserBubble = false,
  });

  final List<AttachmentInfo> attachments;
  final bool onPrimary;
  final bool onUserBubble;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userStyle = onPrimary || onUserBubble;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final attachment in attachments)
            if (attachment.isImage) ...[
              _AttachmentImage(attachment: attachment, onUserBubble: userStyle),
              const SizedBox(height: 6),
            ] else
              _FileAttachmentTile(attachment: attachment, onUserBubble: userStyle),
        ],
      ),
    );
  }
}

class _ToolList extends ConsumerWidget {
  const _ToolList(this.tools);
  final List<ToolTraceEntry> tools;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(displayPrefs.select((m) => m['tools']));
    if (mode == '隐藏') return const SizedBox.shrink();
    final children = [for (final tool in tools) ToolCapsule(key: ValueKey(tool.id), entry: tool)];
    if (mode == '折叠') {
      final p = context.talaria;
      return Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 4),
          dense: true,
          title: Text(
            '调用了 ${tools.length} 个工具',
            style: Theme.of(context).textTheme.labelMedium?.copyWith(color: p.textMuted),
          ),
          children: children,
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }
}

final _imageBytes = FutureProvider.autoDispose.family<Uint8List, String>((ref, id) async {
  final api = ref.watch(apiProvider);
  if (api == null || !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id)) throw const FormatException('缺少附件编号');
  return Uint8List.fromList(await api.downloadAttachment(id));
}, retry: (_, _) => null);

class _AttachmentImage extends ConsumerWidget {
  const _AttachmentImage({required this.attachment, required this.onUserBubble});
  final AttachmentInfo attachment;
  final bool onUserBubble;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final source = _imageBytes(attachment.id);
    Widget failed(String error) => TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: onUserBubble ? p.userBubbleText : p.textMuted,
          ),
          icon: const Icon(Icons.refresh_rounded, size: 17),
          label: Text('$error · 点按重试', maxLines: 2, overflow: TextOverflow.ellipsis),
          onPressed: () => ref.invalidate(source),
        );
    return ref.watch(source).when(
          loading: () => Container(
            height: 120,
            decoration: BoxDecoration(
              color: p.surfaceSoft,
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
          ),
          error: (error, _) => failed(error is TalariaApiException ? error.message : '图片加载失败'),
          data: (bytes) => InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => showDialog<void>(
              context: context,
              builder: (context) => Dialog.fullscreen(
                child: Scaffold(
                  appBar: AppBar(title: Text(attachment.filename)),
                  body: Center(
                    child: InteractiveViewer(
                      maxScale: 6,
                      child: Image.memory(bytes, fit: BoxFit.contain),
                    ),
                  ),
                ),
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Image.memory(
                bytes,
                height: 196,
                cacheHeight: 570,
                fit: BoxFit.contain,
                semanticLabel: attachment.filename,
                errorBuilder: (_, _, _) => failed('无法解码图片'),
              ),
            ),
          ),
        );
  }
}

class _FileAttachmentTile extends ConsumerWidget {
  const _FileAttachmentTile({required this.attachment, required this.onUserBubble});

  final AttachmentInfo attachment;
  final bool onUserBubble;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final fg = onUserBubble ? p.userBubbleText : p.textPrimary;
    final name = attachment.filename.toLowerCase();
    final textFile =
        attachment.mimeType.startsWith('text/') || name.endsWith('.md') || name.endsWith('.txt');
    final sizeKb = (attachment.size / 1024).toStringAsFixed(attachment.size < 1024 * 10 ? 1 : 0);
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: onUserBubble ? p.elevated.withValues(alpha: 0.45) : p.elevated,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(Icons.insert_drive_file_outlined, size: 18, color: p.accent),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  attachment.filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: fg,
                        fontWeight: FontWeight.w600,
                      ),
                ),
                Text(
                  textFile && attachment.size > 65536 ? '$sizeKb KB · 助手仅读取前 64 KiB' : '$sizeKb KB',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: onUserBubble ? p.userBubbleText.withValues(alpha: 0.72) : p.textSubtle,
                      ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '下载附件',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.download_rounded, size: 18, color: fg),
            onPressed: () async {
              final api = ref.read(apiProvider);
              if (api == null) return;
              final messenger = ScaffoldMessenger.maybeOf(context);
              try {
                final bytes = await api.downloadAttachment(attachment.id);
                final docs = await getApplicationDocumentsDirectory();
                final dir = Directory('${docs.path}/talaria_downloads');
                await dir.create(recursive: true);
                final safeName = attachment.filename.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
                final file = File('${dir.path}/$safeName');
                await file.writeAsBytes(bytes, flush: true);
                messenger?.showSnackBar(SnackBar(content: Text('已保存到 ${file.path}')));
              } catch (e) {
                messenger?.showSnackBar(SnackBar(content: Text('下载失败：$e')));
              }
            },
          ),
        ],
      ),
    );
  }
}
