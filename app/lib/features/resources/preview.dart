import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:pdfx/pdfx.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/api_client.dart';
import '../../core/models.dart';
import '../chat/image_preview.dart';
import '../chat/markdown_view.dart';

Future<File> _temporary(AttachmentInfo a, Uint8List bytes) async {
  final root = await getTemporaryDirectory();
  final dir = await Directory(path.join(root.path, 'talaria-export'))
      .create(recursive: true);
  final name = a.filename.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
  final safe = ['', '.', '..'].contains(name) ? 'file' : name;
  final folder = await dir.createTemp();
  return File(path.join(folder.path, safe)).writeAsBytes(bytes);
}

Future<void> exportResource(
  TalariaApi api,
  AttachmentInfo a, {
  required bool share,
}) async {
  final bytes = Uint8List.fromList(await api.downloadAttachment(a.id));
  if (!share) {
    await saveAttachmentFile(a, bytes);
    return;
  }
  final file = await _temporary(a, bytes);
  await SharePlus.instance.share(
    ShareParams(files: [XFile(file.path, mimeType: a.mimeType)]),
  );
}

Future<void> showResource(
  BuildContext context,
  TalariaApi api,
  AttachmentInfo a,
  List<AttachmentInfo> images,
) async {
  if (a.isImage) {
    await showImagePreview(context, [
      for (final i in images)
        ImagePreviewItem.managed(
          attachmentId: i.id,
          semanticLabel: i.filename,
          filename: i.filename,
          mimeType: i.mimeType,
        ),
    ], initialIndex: images.indexOf(a));
    return;
  }
  final ext = path.extension(a.filename).toLowerCase();
  final pdf = ext == '.pdf' || a.mimeType == 'application/pdf';
  final md =
      ext == '.md' ||
      ext == '.markdown' ||
      a.mimeType.startsWith('text/markdown');
  final text =
      md ||
      a.mimeType.startsWith('text/') ||
      const {
        '.txt',
        '.json',
        '.xml',
        '.py',
        '.js',
        '.ts',
        '.dart',
        '.java',
        '.kt',
        '.swift',
        '.c',
        '.cpp',
        '.rs',
        '.go',
        '.sh',
        '.yaml',
        '.yml',
        '.csv',
        '.sql',
        '.toml',
      }.contains(ext);
  final bytes = Uint8List.fromList(await api.downloadAttachment(a.id));
  if (!context.mounted) return;
  if (!pdf && !text) {
    final file = await _temporary(a, bytes);
    final result = await OpenFilex.open(
      file.path,
      type: a.mimeType.split(';').first,
    );
    if (result.type != ResultType.done) throw Exception(result.message);
    return;
  }
  final content = pdf ? '' : utf8.decode(bytes, allowMalformed: true);
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => Scaffold(
        appBar: AppBar(title: Text(a.filename)),
        body: SafeArea(
          child: pdf
              ? _PdfReader(bytes)
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(18),
                  child: md
                      ? MarkdownView(content, selectable: true)
                      : SelectableText(
                          content,
                          style: const TextStyle(fontFamily: 'monospace'),
                        ),
                ),
        ),
      ),
    ),
  );
}

class _PdfReader extends StatefulWidget {
  const _PdfReader(this.bytes);
  final Uint8List bytes;
  @override
  State<_PdfReader> createState() => _PdfReaderState();
}

class _PdfReaderState extends State<_PdfReader> {
  late final controller = PdfControllerPinch(
    document: PdfDocument.openData(widget.bytes),
  );
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PdfViewPinch(controller: controller);
}
