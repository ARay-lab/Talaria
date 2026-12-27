import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/features/chat/message_bubble.dart';

class _PreviewApi extends TalariaApi {
  _PreviewApi() : super(const AppConfig(serverUrl: 'https://test.invalid', token: 'test'));
  final calls = <String>[];
  @override
  Future<List<int>> downloadAttachment(String id) async {
    calls.add(id);
    throw TalariaApiException('附件鉴权失败', statusCode: 401);
  }
}

void main() {
  testWidgets('legacy images use their ID and failed previews retry only on tap', (tester) async {
    final api = _PreviewApi();
    addTearDown(api.close);
    final container = ProviderContainer(overrides: [apiProvider.overrideWithValue(api)]);
    addTearDown(container.dispose);
    Future<void> render(int frame) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  Text('streaming #$frame'),
                  const AttachmentList(
                    attachments: [
                      AttachmentInfo(id: 'abc123', filename: 'a.png', kind: 'image'),
                      AttachmentInfo(id: '', filename: 'missing.png', kind: 'image'),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    for (var i = 0; i < 17; i++) {
      await render(i);
      await tester.pump(const Duration(seconds: 1));
    }
    expect(api.calls, ['abc123']);
    await tester.tap(find.textContaining('附件鉴权失败'));
    await tester.pumpAndSettle();
    expect(api.calls, ['abc123', 'abc123']);
  });
}
