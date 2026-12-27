import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/models.dart';
import '../../core/config.dart';
import '../../core/api_client.dart';
import '../../core/providers.dart';
import '../../openui/parser.dart';
import '../../openui/renderer.dart';
import 'markdown_view.dart';
import 'tool_capsule.dart';

class MessageBubble extends ConsumerWidget {
  const MessageBubble({super.key, required this.message, this.showAvatar = true});

  final Message message;
  final bool showAvatar;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (message.role == 'system') {
      final content = message.contentMd.trim();
      if (content.startsWith('──')) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            children: [
              const Expanded(child: Divider()),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  content,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        letterSpacing: 0.6,
                      ),
                ),
              ),
              const Expanded(child: Divider()),
            ],
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 560),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.terminal_rounded, size: 15, color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 8),
                Flexible(
                  child: MarkdownView(message.contentMd, compact: true, baseStyle: Theme.of(context).textTheme.bodySmall),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (message.isUser) {
      return _UserBubble(message: message);
    }

    final scheme = Theme.of(context).colorScheme;
    final isError = message.sourceType == 'system';
    final quote = message.quoteRef;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showAvatar)
            Container(
              width: 28,
              height: 28,
              margin: const EdgeInsets.only(right: 9, top: 2),
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.auto_awesome_rounded, size: 15, color: scheme.onPrimaryContainer),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (quote != null) _QuoteBlock(quote: quote),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                  decoration: BoxDecoration(
                    color: isError ? scheme.errorContainer.withValues(alpha: 0.55) : scheme.surfaceContainerLow,
                    borderRadius: const BorderRadius.only(
                      topLeft: Radius.circular(6),
                      topRight: Radius.circular(20),
                      bottomLeft: Radius.circular(20),
                      bottomRight: Radius.circular(20),
                    ),
                    border: Border.all(
                      color: isError ? scheme.error.withValues(alpha: 0.25) : scheme.outlineVariant.withValues(alpha: 0.65),
                    ),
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
                              Icon(Icons.error_outline_rounded, size: 16, color: scheme.error),
                              const SizedBox(width: 6),
                              Text('执行未完成', style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.error, fontWeight: FontWeight.w700)),
                            ],
                          ),
                        ),
                      MarkdownView(message.contentMd, baseStyle: Theme.of(context).textTheme.bodyMedium),
                      if (message.attachments.isNotEmpty) AttachmentList(attachments: message.attachments),
                      if (message.openuiDsl != null && message.openuiDsl!.trim().isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: OpenUIRenderer(
                            submitted: ref.watch(
                              chatControllerProvider.select(
                                (s) => s.cards.contains('message-' + message.id.toString()),
                              ),
                            ),
                            document: parseOpenUI(message.openuiDsl!),
                            cardId: 'message-${message.id}',
                            messageId: message.id > 0 ? message.id : null,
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
        ],
      ),
    );
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({required this.message});

  final Message message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final quote = message.quoteRef;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12, left: 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (quote != null) _QuoteBlock(quote: quote, alignEnd: true),
          Container(
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.82),
            padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(20),
                topRight: Radius.circular(20),
                bottomLeft: Radius.circular(20),
                bottomRight: Radius.circular(6),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (message.contentMd.trim().isNotEmpty)
                  SelectableText(
                    message.contentMd,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onPrimary, height: 1.4),
                  ),
                if (message.attachments.isNotEmpty)
                  AttachmentList(attachments: message.attachments, onPrimary: true),
              ],
            ),
          ),
        ],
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
    final scheme = Theme.of(context).colorScheme;
    final title = '${quote['title'] ?? quote['summary'] ?? '引用内容'}';
    final content = '${quote['content_md'] ?? quote['text'] ?? quote['summary'] ?? ''}'.trim();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('引用 · $title', maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w700, color: scheme.primary)),
          if (content.isNotEmpty)
            Text(content, maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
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
    final scheme = Theme.of(context).colorScheme;
    final hasText = text.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 28,
            height: 28,
            margin: const EdgeInsets.only(right: 9, top: 2),
            decoration: BoxDecoration(color: scheme.primaryContainer, shape: BoxShape.circle),
            child: Icon(Icons.auto_awesome_rounded, size: 15, color: scheme.onPrimaryContainer),
          ),
          Expanded(
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(6),
                  topRight: Radius.circular(20),
                  bottomLeft: Radius.circular(20),
                  bottomRight: Radius.circular(20),
                ),
                border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.65)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (commentary.trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        children: [
                          SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.8)),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(commentary.trim(), maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                          ),
                        ],
                      ),
                    ),
                  if (hasText)
                    MarkdownView(text, baseStyle: Theme.of(context).textTheme.bodyMedium)
                  else if (commentary.trim().isEmpty)
                    Row(
                      children: [
                        const _TypingDots(),
                        const SizedBox(width: 8),
                        Text('Hermes 正在思考…', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                      ],
                    ),
                  if (tools.isNotEmpty) _ToolList(tools),
                ],
              ),
            ),
          ),
        ],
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
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i++)
              Padding(
                padding: const EdgeInsets.only(right: 3),
                child: Opacity(
                  opacity: 0.35 + 0.65 * ((_controller.value * 3 - i) % 1).clamp(0.0, 1.0),
                  child: Container(width: 5, height: 5, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                ),
              ),
          ],
        );
      },
    );
  }
}

class AttachmentList extends ConsumerWidget {
  const AttachmentList({super.key, required this.attachments, this.onPrimary = false});

  final List<AttachmentInfo> attachments;
  final bool onPrimary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final attachment in attachments)
            if (attachment.isImage) ...[
              _AttachmentImage(attachment: attachment, onPrimary: onPrimary),
              const SizedBox(height: 6),
            ] else
              _FileAttachmentTile(attachment: attachment, onPrimary: onPrimary),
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
      return ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text('调用了 ' + tools.length.toString() + ' 个工具', style: Theme.of(context).textTheme.bodySmall),
        children: children,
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
  const _AttachmentImage({required this.attachment, required this.onPrimary});
  final AttachmentInfo attachment;
  final bool onPrimary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = _imageBytes(attachment.id);
    Widget failed(String error) => TextButton.icon(
      style: TextButton.styleFrom(foregroundColor: onPrimary ? Theme.of(context).colorScheme.onPrimary : null),
      icon: const Icon(Icons.refresh_rounded),
      label: Text('$error · 点按重试', maxLines: 2, overflow: TextOverflow.ellipsis),
      onPressed: () => ref.invalidate(source),
    );
    return ref
        .watch(source)
        .when(
          loading: () => const SizedBox(height: 120, child: Center(child: CircularProgressIndicator())),
          error: (error, _) => failed(error is TalariaApiException ? error.message : '图片加载失败'),
          data: (bytes) => InkWell(
            onTap: () => showDialog<void>(
              context: context,
              builder: (context) => Dialog.fullscreen(
                child: Scaffold(
                  appBar: AppBar(title: Text(attachment.filename)),
                  body: Center(
                    child: InteractiveViewer(maxScale: 6, child: Image.memory(bytes, fit: BoxFit.contain)),
                  ),
                ),
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.memory(
                bytes,
                height: 190,
                cacheHeight: 570,
                fit: BoxFit.contain,
                semanticLabel: attachment.filename,
                errorBuilder: (_, e, s) => failed('无法解码图片'),
              ),
            ),
          ),
        );
  }
}

class _FileAttachmentTile extends ConsumerWidget {
  const _FileAttachmentTile({required this.attachment, required this.onPrimary});

  final AttachmentInfo attachment;
  final bool onPrimary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final fg = onPrimary ? scheme.onPrimary : scheme.onSurface;
    final name = attachment.filename.toLowerCase();
    final textFile = attachment.mimeType.startsWith('text/') || name.endsWith('.md') || name.endsWith('.txt');
    final sizeKb = (attachment.size / 1024).toStringAsFixed(attachment.size < 1024 * 10 ? 1 : 0);
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: onPrimary ? Colors.white.withValues(alpha: 0.14) : scheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: onPrimary ? Colors.white.withValues(alpha: 0.22) : scheme.outlineVariant),
      ),
      child: Row(
        children: [
          Icon(Icons.insert_drive_file_outlined, size: 18, color: fg),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  attachment.filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(color: fg, fontWeight: FontWeight.w600),
                ),
                Text(
                  textFile && attachment.size > 65536 ? '$sizeKb KB · 助手仅读取前 64 KiB' : '$sizeKb KB',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: onPrimary ? scheme.onPrimary.withValues(alpha: 0.75) : scheme.onSurfaceVariant,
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
