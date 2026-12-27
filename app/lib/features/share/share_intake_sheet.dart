import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/config.dart';
import '../../core/native_bridge.dart';
import '../../core/providers.dart';

class ShareIntakeSheet extends ConsumerStatefulWidget {
  const ShareIntakeSheet({super.key, required this.content});

  final SharedContent content;

  @override
  ConsumerState<ShareIntakeSheet> createState() => _ShareIntakeSheetState();
}

class _ShareIntakeSheetState extends ConsumerState<ShareIntakeSheet> {
  static int _seq = 0;
  final _note = TextEditingController();
  bool _busy = false;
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
      _busy = true;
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
          _busy = false;
          _error = '发送失败：$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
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
                Icon(Icons.ios_share_rounded, color: scheme.primary),
                const SizedBox(width: 8),
                Text('分享给 Hermes', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (content.subject.trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(content.subject.trim(), maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                    ),
                  if (content.text.trim().isNotEmpty)
                    Text(content.text.trim(), maxLines: 5, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.4)),
                  if (content.url.trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(content.url.trim(), maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.primary)),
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
                              avatar: const Icon(Icons.attach_file_rounded, size: 15),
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
              Text(_error!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.error)),
            ],
            if (!configured) ...[
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : () => Navigator.of(context).pop('settings'),
                icon: const Icon(Icons.settings_rounded, size: 17),
                label: const Text('去设置服务器'),
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                OutlinedButton.icon(
                  onPressed: _busy || !configured ? null : () => _send('space'),
                  icon: const Icon(Icons.folder_outlined, size: 17),
                  label: const Text('存入空间'),
                ),
                OutlinedButton.icon(
                  onPressed: _busy || !configured ? null : () => _send('feed'),
                  icon: const Icon(Icons.dynamic_feed_outlined, size: 17),
                  label: const Text('存为动态'),
                ),
                FilledButton.icon(
                  onPressed: _busy || !configured ? null : () => _send('chat'),
                  icon: _busy
                      ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.send_rounded, size: 17),
                  label: const Text('发给助手'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
