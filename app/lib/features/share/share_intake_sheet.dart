import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/native_bridge.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';

class ShareIntakeSheet extends ConsumerStatefulWidget {
  const ShareIntakeSheet({super.key, required this.content});

  final SharedContent content;

  @override
  ConsumerState<ShareIntakeSheet> createState() => _ShareIntakeSheetState();
}

class _ShareIntakeSheetState extends ConsumerState<ShareIntakeSheet> {
  static int _seq = 0;
  final _note = TextEditingController();
  String? _sendingTarget;
  bool get _busy => _sendingTarget != null;
  late String _requestId = _newRequestId();
  String? _lastTarget;
  final _uploaded = <String, String>{};
  String? _error;

  String _newRequestId() => '${DateTime.now().microsecondsSinceEpoch}-${++_seq}';

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _send(String target) async {
    if (_busy) return;
    final api = ref.read(apiProvider);
    if (api == null) {
      setState(() => _error = '请先在「设置」中配置服务器地址与 Token');
      return;
    }
    setState(() {
      _sendingTarget = target;
      _error = null;
    });
    try {
      final attachmentIds = <String>[];
      for (final path in widget.content.filePaths) {
        final existing = _uploaded[path];
        if (existing != null) {
          attachmentIds.add(existing);
          continue;
        }
        final file = File(path);
        if (!await file.exists()) continue;
        final bytes = await file.readAsBytes();
        final uploaded = await api.uploadAttachment(
          filename: p.basename(path),
          bytes: bytes,
        );
        _uploaded[path] = uploaded.id;
        attachmentIds.add(uploaded.id);
      }
      if (_lastTarget != null && _lastTarget != target) {
        _requestId = _newRequestId();
      }
      _lastTarget = target;
      final response = await api.share(
        requestId: _requestId,
        target: target,
        text: widget.content.text,
        url: widget.content.url.isEmpty ? null : widget.content.url,
        note: _note.text.trim().isEmpty ? null : _note.text.trim(),
        attachmentIds: attachmentIds,
      );
      if (!mounted) return;
      if (target == 'chat') ref.read(chatControllerProvider.notifier).accept(response);
      Navigator.of(context).pop(target);
    } catch (e) {
      if (mounted) {
        setState(() {
          _sendingTarget = null;
          _error = '发送失败：$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final configured = ref.watch(configProvider).isConfigured;
    final content = widget.content;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        4,
        20,
        MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const TalariaAppBadge(size: 34, elevated: false),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('分享给 Hermes', style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                      Text(
                        '选择要送达的位置',
                        style: textTheme.labelSmall?.copyWith(color: palette.textSubtle),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '取消',
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close_rounded, color: palette.textSubtle, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(15),
              decoration: BoxDecoration(
                color: palette.surfaceSoft,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (content.subject.trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(
                        content.subject.trim(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  if (content.text.trim().isNotEmpty)
                    Text(
                      content.text.trim(),
                      maxLines: 5,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodyMedium?.copyWith(height: 1.45),
                    ),
                  if (content.url.trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        content.url.trim(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(color: palette.accent),
                      ),
                    ),
                  if (content.filePaths.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final path in content.filePaths)
                            Chip(
                              backgroundColor: palette.elevated,
                              side: BorderSide.none,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                              avatar: Icon(Icons.attach_file_rounded, size: 15, color: palette.accent),
                              label: Text(p.basename(path), overflow: TextOverflow.ellipsis),
                              visualDensity: VisualDensity.compact,
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _note,
              enabled: !_busy,
              onChanged: (_) => _requestId = _newRequestId(),
              decoration: const InputDecoration(
                labelText: '附言（可选）',
                hintText: '告诉 Hermes 为什么值得看，或希望它做什么…',
              ),
              maxLines: 2,
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: palette.dangerSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  _error!,
                  style: textTheme.bodySmall?.copyWith(color: palette.danger),
                ),
              ),
            ],
            if (!configured) ...[
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : () => Navigator.of(context).pop('settings'),
                icon: const Icon(Icons.tune_rounded, size: 17),
                label: const Text('去设置服务器'),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _busy || !configured ? null : () => _send('chat'),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              icon: _sendingTarget == 'chat'
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.send_rounded, size: 17),
              label: const Text('发给助手'),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: palette.surfaceSoft,
                      foregroundColor: palette.textPrimary,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    onPressed: _busy || !configured ? null : () => _send('feed'),
                    icon: _sendingTarget == 'feed'
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.dynamic_feed_outlined, size: 17),
                    label: const Text('存为动态'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: palette.surfaceSoft,
                      foregroundColor: palette.textPrimary,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    onPressed: _busy || !configured ? null : () => _send('space'),
                    icon: _sendingTarget == 'space'
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.folder_outlined, size: 17),
                    label: const Text('存入空间'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
