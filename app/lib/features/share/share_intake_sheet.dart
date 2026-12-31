import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/ui_primitives.dart';
import '../../core/error_format.dart';
import '../../core/brand.dart';
import '../../core/config.dart';
import '../../core/native_bridge.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';

class ShareIntakeSheet extends ConsumerStatefulWidget {
  const ShareIntakeSheet({super.key, required this.content, this.onSettings});
  final VoidCallback? onSettings;

  final SharedContent content;

  @override
  ConsumerState<ShareIntakeSheet> createState() => _ShareIntakeSheetState();
}

class _ShareIntakeSheetState extends ConsumerState<ShareIntakeSheet> {
  static int _seq = 0;
  final _note = TextEditingController();
  bool _busy = false;
  double? _progress;
  late String _requestId = _newRequestId();
  final _uploaded = <String, String>{};
  String? _error;
  String? _detail;

  String _newRequestId() => '${DateTime.now().microsecondsSinceEpoch}-${++_seq}';

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_busy) return;
    final api = ref.read(apiProvider);
    if (api == null) {
      setState(() => _error = '请先配置服务器');
      return;
    }
    setState(() {
      _busy = true;
      _progress = null;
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
        final uploaded = await api.uploadStream(p.basename(path), await file.length(), file.openRead(),
          onProgress: (v) { if (mounted) setState(() => _progress = v); });
        _uploaded[path] = uploaded.id;
        attachmentIds.add(uploaded.id);
      }
      final response = await api.share(
        requestId: _requestId,
        target: 'chat',
        text: {
          widget.content.subject.trim(),
          widget.content.text.trim(),
        }.where((part) => part.isNotEmpty).join('\n'),
        url: widget.content.url.isEmpty ? null : widget.content.url,
        note: _note.text.trim().isEmpty ? null : _note.text.trim(),
        attachmentIds: attachmentIds,
      );
      if (!mounted) return;
      ref.read(chatControllerProvider.notifier).accept(response);
      Navigator.of(context).pop('chat');
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _detail = e.toString();
          _error = formatUserError(e, prefix: '发送失败');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.talaria;
    final textTheme = Theme.of(context).textTheme;
    final config = ref.watch(configProvider);
    final profile = ref.watch(profileProvider).value;
    final configured = config.isConfigured;
    final assistantName = effectiveAssistantName(config, profile);
    final assistantAvatar = effectiveAssistantAvatar(config, profile);
    final content = widget.content;

    return PopScope(
      canPop: !_busy,
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 4, 20, MediaQuery.viewInsetsOf(context).bottom + 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  AssistantAvatar(avatarUrl: assistantAvatar, size: 36, elevated: false, circular: true),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Text(
                      '分享给 $assistantName',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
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
                decoration: const InputDecoration(labelText: '附言（可选）', hintText: '添加说明…'),
                maxLines: 2,
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                TalariaFloatingBanner(
                  message: _error!,
                  detail: _detail,
                  onClose: () => setState(() => _error = null),
                ),
              ],
              if (!configured) ...[
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  onPressed: _busy
                      ? null
                      : widget.onSettings ?? () => Navigator.of(context).pop('settings'),
                  icon: const Icon(Icons.tune_rounded, size: 17),
                  label: const Text('去设置服务器'),
                ),
              ],
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _busy || !configured ? null : _send,
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                icon: _busy
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(value: _progress, strokeWidth: 2),
                      )
                    : const Icon(Icons.send_rounded, size: 17),
                label: const Text('发给助手'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
