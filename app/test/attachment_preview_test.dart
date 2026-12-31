import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:talaria/core/api_client.dart';
import 'package:talaria/core/config.dart';
import 'package:talaria/core/models.dart';
import 'package:talaria/core/providers.dart';
import 'package:talaria/features/chat/message_bubble.dart';

const _imageColor = Color(0xFF4F5FD5);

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
    ui.Paint()..color = _imageColor,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  for (final (width, height) in [(120, 720), (720, 120)]) {
    testWidgets('single image clip hugs decoded pixels at $width x $height', (tester) async {
      final bytes = await tester.runAsync(() => _makePng(width, height));
      final api = _ImageBytesApi(bytes!);
      addTearDown(api.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiProvider.overrideWithValue(api)],
          child: const MaterialApp(
            home: Scaffold(
              body: AttachmentList(
                attachments: [AttachmentInfo(id: 'photo', filename: 'photo.png', kind: 'image')],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final image = find.byType(Image);
      final provider = tester.widget<Image>(image).image;
      final context = tester.element(image);
      await tester.runAsync(() => precacheImage(provider, context));
      await tester.pumpAndSettle();
      final clip = find.ancestor(of: image, matching: find.byType(ClipRRect)).first;
      final bounds = tester.getRect(clip);
      expect(bounds, tester.getRect(find.descendant(of: image, matching: find.byType(RawImage))));
      expect(bounds.width / bounds.height, closeTo(width / height, .03));
      expect(bounds.width, lessThanOrEqualTo(216));
      expect(bounds.height, lessThanOrEqualTo(216 * 1.6));
    });
  }

  testWidgets('multiple chat images keep square cover tiles', (tester) async {
    final bytes = await tester.runAsync(() => _makePng(400, 100));
    final api = _ImageBytesApi(bytes!);
    addTearDown(api.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiProvider.overrideWithValue(api)],
        child: const MaterialApp(
          home: Scaffold(
            body: AttachmentList(
              attachments: [
                AttachmentInfo(id: 'one', filename: 'one.png', kind: 'image'),
                AttachmentInfo(id: 'two', filename: 'two.png', kind: 'image'),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNWidgets(2));
    for (final image in tester.widgetList<Image>(find.byType(Image))) {
      expect(image.fit, BoxFit.cover);
      expect(tester.getSize(find.byWidget(image)), const Size.square(136));
    }
  });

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
    await tester.tap(find.textContaining('访问令牌无效'));
    await tester.pumpAndSettle();
    expect(api.calls, ['abc123', 'abc123']);
  });

  final canvas = find.byKey(const ValueKey('image-preview-canvas'));
  final image = find.descendant(of: canvas, matching: find.byType(Image));
  const screen = Size(390, 844);

  Future<void> openPreview(WidgetTester tester, Uint8List bytes) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = screen;
    tester.view.viewPadding = const FakeViewPadding(top: 42, bottom: 24);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewPadding);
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

  Future<void> openPng(WidgetTester tester, int width, int height) async {
    final bytes = await tester.runAsync(() => _makePng(width, height));
    await openPreview(tester, bytes!);
  }

  Future<void> doubleTap(WidgetTester tester, Offset point) async {
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(point);
    await tester.pumpAndSettle();
  }

  double backdrop(WidgetTester tester) => tester
      .widget<ColoredBox>(find.byKey(const ValueKey('image-preview-backdrop')))
      .color.a;

  // Check painted pixels too: the transform can extend past a stale ancestor clip.
  Future<void> checkCorners(WidgetTester tester, {required bool filled}) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.ancestor(of: canvas, matching: find.byType(RepaintBoundary)).first,
    );
    final pixels = await tester.runAsync(() async {
      final frame = await boundary.toImage();
      final data = await frame.toByteData();
      frame.dispose();
      return data!;
    });
    for (final x in [2, screen.width.toInt() - 3]) {
      for (final y in [2, screen.height.toInt() - 3]) {
        final pixel = pixels!.getUint32(4 * (y * screen.width.toInt() + x));
        final rgba = ((_imageColor.toARGB32() & 0xFFFFFF) << 8) | 0xFF;
        expect(pixel == rgba, filled, reason: 'image coverage at ($x, $y)');
      }
    }
  }

  testWidgets('#64: a tall image scrolls to both ends and only dismisses from the top',
      (tester) async {
    await openPng(tester, 120, 720);
    final initial = tester.getRect(image);
    expect(tester.getSize(canvas), screen);
    expect(initial.width, inInclusiveRange(350, 374));
    expect(initial.height, closeTo(initial.width * 6, 0.01));
    expect(initial.top, greaterThan(42));

    await tester.drag(canvas, const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(tester.getRect(image).top, lessThan(0));
    await tester.drag(canvas, const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(tester.getRect(image).bottom, lessThan(screen.height - 24));
    expect(tester.getRect(image).bottom, greaterThan(screen.height - 60));

    // A drag that started partway down can return to the top without closing.
    await tester.drag(canvas, const Offset(0, 3000));
    await tester.pumpAndSettle();
    expect(tester.getRect(image), initial);
    await tester.drag(canvas, const Offset(5, 180));
    await tester.pumpAndSettle();
    expect(canvas, findsNothing);
  });

  testWidgets('tall image coasts after a fling and stops under the next finger',
      (tester) async {
    await openPng(tester, 120, 720);
    await tester.fling(canvas, const Offset(0, -240), 1500);
    await tester.pump();
    final released = tester.getRect(image);
    await tester.pump(const Duration(milliseconds: 100));
    final coasting = tester.getRect(image);
    expect(coasting.top, lessThan(released.top));
    final touch = await tester.startGesture(tester.getCenter(canvas));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getRect(image), coasting);
    await touch.up();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
  });

  testWidgets('rotation resets stale offsets while keeping controls hidden', (tester) async {
    await openPng(tester, 120, 720);
    final initial = tester.getRect(image);
    await tester.tap(canvas);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    tester.view.physicalSize = Size(screen.height, screen.width);
    await tester.pumpAndSettle();
    await tester.drag(canvas, const Offset(0, -3500));
    await tester.pumpAndSettle();
    expect(tester.getRect(image).top, lessThan(-3000));

    tester.view.physicalSize = screen;
    await tester.pumpAndSettle();
    expect(tester.getRect(image), initial);
    expect(tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('image-preview-close-opacity')),
    ).opacity, 0);
    await tester.drag(canvas, const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(tester.getRect(image).top, lessThan(0));
  });

  for (final orientation in [6, 8]) {
    testWidgets('EXIF orientation $orientation uses decoded image bounds', (tester) async {
      final bytes = File('test/fixtures/orientation-$orientation.jpg').readAsBytesSync();
      await openPreview(tester, bytes);
      final initial = tester.getRect(image);
      expect(initial.width, inInclusiveRange(350, 374));
      expect(initial.size.aspectRatio, closeTo(orientation == 8 ? 0.25 : 4, 0.01));
      await tester.drag(canvas, const Offset(0, -160));
      await tester.pumpAndSettle();
      if (orientation == 8) {
        expect(tester.getRect(image).top, lessThan(0));
      } else {
        expect(tester.getRect(image), initial);
      }
    });
  }

  testWidgets('phone screenshot clears system bars, zoom fills screen through IME changes',
      (tester) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await openPng(tester, 390, 844);
    final initial = tester.getRect(image);
    expect(tester.getSize(canvas), screen);
    expect(initial.left, greaterThan(8));
    expect(initial.right, lessThan(screen.width - 8));
    expect(initial.top, greaterThan(42));
    expect(initial.bottom, lessThan(screen.height - 24));
    expect(initial.size.aspectRatio, closeTo(screen.aspectRatio, 0.001));
    await checkCorners(tester, filled: false);
    final corners = find.descendant(of: canvas, matching: find.byType(ClipRRect));
    expect(tester.widget<ClipRRect>(corners).borderRadius, isNot(BorderRadius.zero));

    await doubleTap(tester, initial.center);
    final zoomed = tester.getRect(image);
    expect(zoomed.left, lessThan(0));
    expect(zoomed.top, lessThan(0));
    expect(zoomed.right, greaterThan(screen.width));
    expect(zoomed.bottom, greaterThan(screen.height));
    await checkCorners(tester, filled: true);
    for (final bottom in [225.0, 100.0, 0.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: bottom);
      await tester.pump();
      expect(tester.getRect(image), zoomed);
      expect(tester.getSize(canvas), screen);
    }
    // An actual size change should re-clamp without rebuilding the route.
    tester.view.physicalSize = const Size(390, 800);
    await tester.pumpAndSettle();
    expect(tester.getRect(image).width, greaterThan(screen.width));
    tester.view.physicalSize = screen;
    await tester.pumpAndSettle();
    await tester.drag(canvas, const Offset(1500, 2000));
    await tester.pumpAndSettle();
    expect(tester.getRect(image).topLeft, Offset.zero);
    await tester.drag(canvas, const Offset(-1500, -2000));
    await tester.pumpAndSettle();
    expect(tester.getRect(image).bottomRight, screen.bottomRight(Offset.zero));
    await doubleTap(tester, initial.center);
    expect(tester.getRect(image), initial);
  });

  testWidgets('wide photo stays centered vertically and zooms around the actual tap',
      (tester) async {
    await openPng(tester, 400, 200);
    final initial = tester.getRect(image);
    expect(initial.size.aspectRatio, closeTo(2, 0.001));
    final tap = initial.center + const Offset(80, 0);
    await doubleTap(tester, tap);
    final zoomed = tester.getRect(image);
    expect(zoomed.width, closeTo(initial.width * 2.5, 0.01));
    expect(zoomed.left, closeTo(tap.dx - (tap.dx - initial.left) * 2.5, 0.01));
    expect(zoomed.center.dy, screen.height / 2);
    await tester.drag(canvas, const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(tester.getRect(image), zoomed);
    await tester.drag(canvas, const Offset(-1200, -200));
    await tester.pumpAndSettle();
    expect(tester.getRect(image).right, screen.width);
    expect(tester.getRect(image).center.dy, screen.height / 2);
    await tester.drag(canvas, const Offset(1200, 200));
    await tester.pumpAndSettle();
    expect(tester.getRect(image).left, 0);
  });

  testWidgets('cancel and short dismiss drags restore image and backdrop', (tester) async {
    await openPng(tester, 240, 240);
    final initial = tester.getRect(image);
    final alpha = backdrop(tester);
    final drag = await tester.startGesture(initial.center);
    await drag.moveBy(const Offset(2, 150));
    await tester.pump();
    expect(backdrop(tester), lessThan(alpha));
    expect(tester.getRect(image).width, lessThan(initial.width));
    expect(tester.getRect(image).center.dy, greaterThan(initial.center.dy + 100));
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(tester.getRect(image), initial);
    expect(backdrop(tester), alpha);
    await tester.drag(canvas, const Offset(0, 65));
    await tester.pumpAndSettle();
    expect(tester.getRect(image), initial);
    await tester.drag(canvas, const Offset(0, 180));
    await tester.pumpAndSettle();
    expect(canvas, findsNothing);
  });

  testWidgets('adding a finger mid-dismiss cancels the drag and allows pinch both ways',
      (tester) async {
    await openPng(tester, 240, 240);
    final initial = tester.getRect(image);
    final alpha = backdrop(tester);
    final first = await tester.startGesture(const Offset(140, 300));
    await first.moveBy(const Offset(0, 122));
    await tester.pump();
    expect(backdrop(tester), lessThan(alpha));
    final second = await tester.startGesture(const Offset(250, 422));
    await tester.pump();
    expect(backdrop(tester), alpha);
    expect(tester.getRect(image), initial);
    await first.moveBy(const Offset(-70, 0));
    await second.moveBy(const Offset(70, 0));
    await tester.pump();
    expect(tester.getRect(image).width, greaterThan(initial.width * 2));
    await first.moveBy(const Offset(80, 0));
    await second.moveBy(const Offset(-80, 0));
    await tester.pump();
    expect(tester.getRect(image), initial);
    await second.up();
    await first.moveBy(const Offset(0, 180));
    await first.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(image), initial);
    expect(backdrop(tester), alpha);
    await tester.drag(canvas, const Offset(0, 180));
    await tester.pumpAndSettle();
    expect(canvas, findsNothing);
  });

  testWidgets('slow downward drag counts motion before recognition despite sideways jitter',
      (tester) async {
    await openPng(tester, 120, 720);
    final finger = await tester.startGesture(const Offset(195, 300));
    for (var i = 0; i < 22; i++) {
      await finger.moveBy(Offset(i.isEven ? 6 : -6, 5));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(backdrop(tester), lessThan(0.7));
    await finger.up();
    await tester.pumpAndSettle();
    expect(canvas, findsNothing);
  });

  testWidgets('pinch preserves focus and lifting one finger continues panning',
      (tester) async {
    await openPng(tester, 390, 844);
    final initial = tester.getRect(image);
    final first = await tester.startGesture(const Offset(100, 380));
    final second = await tester.startGesture(const Offset(200, 380));
    for (var i = 0; i < 10; i++) {
      await first.moveBy(const Offset(-5, 0));
      await second.moveBy(const Offset(5, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    final zoomed = tester.getRect(image);
    expect(zoomed.width, closeTo(initial.width * 2, 0.1));
    expect(zoomed.left, closeTo(150 - (150 - initial.left) * 2, 1));
    expect(zoomed.top, closeTo(380 - (380 - initial.top) * 2, 1));
    await second.up();
    await first.moveBy(const Offset(20, 100));
    await tester.pump();
    expect(tester.getRect(image).top, closeTo(zoomed.top + 100, 0.1));
    expect(tester.getRect(image).left, closeTo(zoomed.left + 20, 0.1));
    await first.up();
    await tester.pumpAndSettle();
    expect(canvas, findsOneWidget);
  });
}
