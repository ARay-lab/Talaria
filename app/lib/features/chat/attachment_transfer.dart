import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../core/models.dart';

Future<File> fetchAttachment(
  BuildContext context,
  TalariaApi api,
  AttachmentInfo attachment,
) async {
  final progress = ValueNotifier<double?>(null);
  final nav = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(
          attachment.filename,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        content: ValueListenableBuilder<double?>(
          valueListenable: progress,
          builder: (_, value, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LinearProgressIndicator(value: value),
              const SizedBox(height: 12),
              Text(
                value == null ? '正在读取附件…' : '正在下载 ${(value * 100).floor()}%',
              ),
            ],
          ),
        ),
      ),
    ),
  );
  final timer = Future<void>.delayed(const Duration(milliseconds: 300));
  var finished = false;
  timer.then((_) {
    if (!finished && context.mounted) nav.push(route);
  });
  try {
    return await api.downloadFile(
      attachment.id,
      onProgress: (v) => progress.value = v,
    );
  } finally {
    finished = true;
    if (route.isActive) nav.removeRoute(route);
    progress.dispose();
  }
}

Future<Uri?> saveOriginal(
  BuildContext context,
  TalariaApi api,
  AttachmentInfo attachment,
) async {
  final name = attachment.filename.trim().replaceAll(
    RegExp(r'[\\/:*?"<>|\x00-\x1f]'),
    '_',
  );
  final safe = ['', '.', '..'].contains(name)
      ? 'attachment_${attachment.id}'
      : name;
  if (FilePicker.supportsSaveFileFromStream) {
    final file = await fetchAttachment(context, api, attachment);
    if (!context.mounted) return null;
    return FilePicker.saveFileFromStream(
      fileName: safe,
      mimeType: attachment.mimeType,
      data: file.openRead().map(
        (chunk) => chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
      ),
    );
  }
  if (attachment.size > 4 * 1024 * 1024) {
    throw UnsupportedError('当前平台不支持大文件另存，请使用系统分享');
  }
  return FilePicker.saveFile(
    fileName: safe,
    mimeType: attachment.mimeType,
    bytes: Uint8List.fromList(await api.downloadAttachment(attachment.id)),
  );
}
