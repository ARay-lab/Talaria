import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

Future<void> openWebLink(BuildContext context, String raw) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final uri = Uri.tryParse(raw.trim());
  try {
    if (uri != null &&
        const {'https', 'http'}.contains(uri.scheme) &&
        uri.host.isNotEmpty &&
        await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      return;
    }
    debugPrint('External link unavailable');
  } catch (e) {
    debugPrint('External link failed: ' + e.runtimeType.toString());
  }
  if (messenger != null && messenger.mounted) {
    messenger.showSnackBar(
      SnackBar(
        content: const Text('无法打开链接'),
        action: SnackBarAction(
          label: '复制链接',
          onPressed: () => Clipboard.setData(ClipboardData(text: raw)),
        ),
      ),
    );
  }
}
