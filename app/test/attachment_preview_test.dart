import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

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

class _ImageBytesApi extends TalariaApi {
  _ImageBytesApi(this.bytes)
      : super(const AppConfig(serverUrl: 'https://test.invalid', token: 'test'));
  final Uint8List bytes;
  @override
  Future<List<int>> downloadAttachment(String id) async => bytes;
}

Future<Uint8List> _makePng(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF4F5FD5),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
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

  testWidgets('#64: tall screenshot preview fills available width and remains swipe-dismissable for square images',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late Uint8List tallBytes;
    late Uint8List squareBytes;
    await tester.runAsync(() async {
      tallBytes = await _makePng(120, 720);
      squareBytes = await _makePng(240, 240);
    });

    Future<void> openPreview(Uint8List bytes) async {
      final api = _ImageBytesApi(bytes);
      addTearDown(api.close);
      final container = ProviderContainer(overrides: [apiProvider.overrideWithValue(api)]);
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: const Scaffold(
              body: AttachmentList(
                attachments: [
                  AttachmentInfo(id: 'img1', filename: 'shot.png', kind: 'image'),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(Image));
      final thumbnail = tester.widget<Image>(find.byType(Image)).image as ResizeImage;
      await tester.runAsync(() => precacheImage(thumbnail.imageProvider, context));
      await tester.tap(find.byType(Image));
      await tester.pumpAndSettle();
    }

    await openPreview(tallBytes);
    final viewerFinder = find.byType(InteractiveViewer);
    expect(viewerFinder, findsOneWidget);
    // Fullscreen canvas (no boxed 0.90x0.78 SizedBox or ClipRRect around InteractiveViewer).
    final viewerSize = tester.getSize(viewerFinder);
    expect(viewerSize.width, closeTo(390.0, 1.0));
    expect(viewerSize.height, closeTo(844.0, 1.0));
    expect(
      find.ancestor(of: viewerFinder, matching: find.byType(ClipRRect)),
      findsNothing,
    );
    final viewer = tester.widget<InteractiveViewer>(viewerFinder);
    expect(viewer.constrained, isFalse);
    final tallImageSize = tester.getSize(
      find.descendant(of: viewerFinder, matching: find.byType(Image)),
    );
    expect(tallImageSize.width, closeTo(viewerSize.width, 1.0));
    expect(tallImageSize.height, greaterThan(viewerSize.height));

    // Upward drag pans the taller-than-viewport screenshot instead of dismissing it.
    final tallTransform = viewer.transformationController!;
    await tester.dragFrom(tester.getCenter(viewerFinder), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(tallTransform.value.getTranslation().y, lessThan(-10));

    // A landscape offset near the bottom would put the entire portrait
    // image above the viewport if reused after rotation.
    await tester.binding.setSurfaceSize(const Size(844, 390));
    await tester.pumpAndSettle();
    final landscape = tester.widget<InteractiveViewer>(viewerFinder);
    landscape.transformationController!.value = Matrix4.translationValues(0, -3500, 0);
    await tester.pumpAndSettle();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpAndSettle();
    final imageRect = tester.getRect(
      find.descendant(of: viewerFinder, matching: find.byType(Image)),
    );
    final viewport = tester.getRect(viewerFinder);
    expect(imageRect.top, closeTo(viewport.top, 0.5));
    expect(imageRect.bottom, greaterThan(viewport.bottom));
    await tester.drag(viewerFinder, const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(tester.widget<InteractiveViewer>(viewerFinder)
        .transformationController!.value.getTranslation().y, lessThan(-10));

    // Single tap toggles overlay controls rather than dismissing; close button dismisses.
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭预览'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);

    for (final orientation in [6, 8]) {
      final bytes = File('test/fixtures/orientation-$orientation.jpg').readAsBytesSync();
      await openPreview(bytes);
      final image = find.descendant(of: viewerFinder, matching: find.byType(Image));
      final size = tester.getSize(image);
      expect(size.width, closeTo(viewerSize.width, 1));
      if (orientation == 8) {
        expect(size.aspectRatio, closeTo(0.25, 0.01));
      } else {
        // Landscape image fills fullscreen InteractiveViewer with BoxFit.contain.
        expect(size.height, closeTo(viewerSize.height, 1));
        expect(tester.widget<Image>(image).fit, BoxFit.contain);
      }
      final rotated = tester.widget<InteractiveViewer>(viewerFinder);
      expect(rotated.constrained, orientation == 6);
      if (orientation == 8) {
        await tester.drag(viewerFinder, const Offset(0, -160));
        await tester.pumpAndSettle();
        expect(rotated.transformationController!.value.getTranslation().y, lessThan(-10));
      }
      await tester.tap(find.byTooltip('关闭预览'));
      await tester.pumpAndSettle();
    }

    // Square preview uses fullscreen contain canvas and swipe-down dismissal.
    await openPreview(squareBytes);
    final squareViewer = find.byType(InteractiveViewer);
    final squareSize = tester.getSize(squareViewer);
    expect(squareSize.width, closeTo(390.0, 1.0));
    expect(squareSize.height, closeTo(844.0, 1.0));
    expect(tester.widget<InteractiveViewer>(squareViewer).constrained, isTrue);
    await tester.dragFrom(
      tester.getCenter(squareViewer),
      const Offset(0, 180),
    );
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
  });
}
