import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/error_format.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import 'attachment_transfer.dart';
import 'image_preview.dart';

class AttachmentList extends ConsumerWidget {
  const AttachmentList({
    super.key,
    required this.attachments,
    this.onPrimary = false,
    this.onUserBubble = false,
    this.aboveText = false,
    this.hasFollowingText = false,
  });

  final List<AttachmentInfo> attachments;
  final bool onPrimary;
  final bool onUserBubble;
  final bool aboveText;
  final bool hasFollowingText;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userStyle = onPrimary || onUserBubble;
    final deleted =
        ref.watch(deletedResourcesProvider).value ?? const <String>{};
    final visible =
        attachments.where((a) => a.kind != 'deleted' && !deleted.contains(a.id));
    final images = visible.where((a) => a.isImage).toList(growable: false);
    final files = visible.where((a) => !a.isImage).toList(growable: false);
    return Padding(
      padding: aboveText
          ? EdgeInsets.only(
              bottom: hasFollowingText ? (userStyle ? 8 : 10) : 0,
            )
          : const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (images.length + files.length < attachments.length)
            const Text('文件已删除'),
          if (images.length == 1)
            _AttachmentImage(
              attachment: images.first,
              allImages: images,
              index: 0,
              onUserBubble: userStyle,
            )
          else if (images.length > 1)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < images.length; i++)
                  _AttachmentImage(
                    attachment: images[i],
                    allImages: images,
                    index: i,
                    onUserBubble: userStyle,
                    maxSize: 136,
                    radius: 12,
                  ),
              ],
            ),
          if (images.isNotEmpty && files.isNotEmpty) const SizedBox(height: 8),
          for (final file in files)
            _FileAttachmentTile(attachment: file, onUserBubble: userStyle),
        ],
      ),
    );
  }
}

class _AttachmentImage extends ConsumerWidget {
  const _AttachmentImage({
    required this.attachment,
    required this.allImages,
    required this.index,
    required this.onUserBubble,
    this.maxSize,
    this.radius = 14,
  });

  final AttachmentInfo attachment;
  final List<AttachmentInfo> allImages;
  final int index;
  final bool onUserBubble;
  final double? maxSize;
  final double radius;

  void _openPreview(BuildContext context, Uint8List bytes) {
    final items = allImages.length <= 1
        ? [ImagePreviewItem.attachment(attachment: attachment, bytes: bytes)]
        : [
            for (var i = 0; i < allImages.length; i++)
              if (i == index)
                ImagePreviewItem.attachment(
                  attachment: attachment,
                  bytes: bytes,
                )
              else
                ImagePreviewItem.managed(
                  attachmentId: allImages[i].id,
                  semanticLabel: allImages[i].filename,
                  filename: allImages[i].filename,
                  mimeType: allImages[i].mimeType,
                ),
          ];
    unawaited(showImagePreview(context, items, initialIndex: index));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final side = maxSize ?? (onUserBubble ? 196.0 : 216.0);
    final source = attachmentBytesProvider(attachment.id);
    Widget failed(String error) => TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: onUserBubble ? p.userBubbleText : p.textMuted,
          ),
          icon: const Icon(Icons.refresh_rounded, size: 17),
          label: Text(
            '$error · 点按重试',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          onPressed: () => ref.invalidate(source),
        );
    return ref.watch(source).when(
          loading: () => ConstrainedBox(
            constraints: BoxConstraints(maxWidth: side),
            child: AspectRatio(
              aspectRatio: 1,
              child: Container(
                decoration: BoxDecoration(
                  color: p.surfaceSoft,
                  borderRadius: BorderRadius.circular(radius),
                  border: Border.all(color: p.hairline),
                ),
                child: const Center(
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
          ),
          error: (error, _) => failed(formatUserError(error)),
          data: (bytes) {
            final single = maxSize == null;
            final corners = BorderRadius.circular(radius);
            return ConstrainedBox(
              constraints: single
                  ? BoxConstraints(maxWidth: side, maxHeight: side * 1.6)
                  : BoxConstraints.tightFor(width: side, height: side),
              child: InkWell(
                borderRadius: corners,
                onTap: () => _openPreview(context, bytes),
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    borderRadius: corners,
                    border: Border.all(color: p.hairline),
                  ),
                  child: ClipRRect(
                    borderRadius: corners,
                    child: Image.memory(
                      bytes,
                      cacheWidth: 560,
                      fit: single ? BoxFit.contain : BoxFit.cover,
                      semanticLabel: attachment.filename,
                      frameBuilder: (_, child, frame, _) => frame == null
                          ? ColoredBox(
                              color: p.surfaceSoft,
                              child: const AspectRatio(aspectRatio: 1),
                            )
                          : child,
                      errorBuilder: (_, _, _) => failed('无法解码图片'),
                    ),
                  ),
                ),
              ),
            );
          },
        );
  }
}

class _FileAttachmentTile extends ConsumerWidget {
  const _FileAttachmentTile({
    required this.attachment,
    required this.onUserBubble,
  });

  final AttachmentInfo attachment;
  final bool onUserBubble;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.talaria;
    final fg = onUserBubble ? p.userBubbleText : p.textPrimary;
    final sizeLabel = attachment.size >= 1024 * 1024
        ? '${(attachment.size / (1024 * 1024)).toStringAsFixed(1)} MB'
        : '${(attachment.size / 1024).toStringAsFixed(attachment.size < 1024 * 10 ? 1 : 0)} KB';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: onUserBubble ? p.elevated.withValues(alpha: 0.45) : p.elevated,
        border: Border.all(color: p.hairline),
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
                  sizeLabel,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: onUserBubble
                            ? p.userBubbleText.withValues(alpha: 0.72)
                            : p.textSubtle,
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
                final saved = await saveOriginal(context, api, attachment);
                if (saved != null && messenger != null && messenger.mounted) {
                  messenger.showSnackBar(
                    const SnackBar(content: Text('附件已保存')),
                  );
                }
              } catch (e) {
                messenger?.showSnackBar(
                  SnackBar(content: Text(formatUserError(e, prefix: '下载失败'))),
                );
              }
            },
          ),
        ],
      ),
    );
  }
}
