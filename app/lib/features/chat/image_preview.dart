import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/error_format.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import 'attachment_transfer.dart';

final attachmentBytesProvider = FutureProvider.autoDispose.family<Uint8List, String>((ref, id) async {
  final api = ref.watch(apiProvider);
  if (api == null || !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id)) {
    throw const FormatException('缺少附件编号');
  }
  return Uint8List.fromList(await api.downloadAttachment(id));
}, retry: (_, _) => null);

Future<Uri?> saveAttachmentFile(
  AttachmentInfo attachment,
  List<int> bytes,
) {
  final name = attachment.filename.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  return FilePicker.saveFile(
    fileName: name.isEmpty || name == '.' || name == '..'
        ? 'attachment_${attachment.id}'
        : name,
    mimeType: attachment.mimeType,
    bytes: bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
  );
}

class ImagePreviewItem {
  const ImagePreviewItem({
    this.attachmentId,
    required this.image,
    required this.semanticLabel,
    this.bytes,
    this.filename = '',
    this.mimeType = 'application/octet-stream',
    this.fallbackName = 'image',
  });

  const ImagePreviewItem.managed({
    required String attachmentId,
    required this.semanticLabel,
    required this.filename,
    required this.mimeType,
  })  : attachmentId = attachmentId,
        image = null,
        bytes = null,
        fallbackName = 'image_$attachmentId';

  factory ImagePreviewItem.attachment({
    required AttachmentInfo attachment,
    required Uint8List bytes,
  }) {
    return ImagePreviewItem(
      attachmentId: attachment.id,
      image: MemoryImage(bytes),
      semanticLabel: attachment.filename,
      bytes: bytes,
      filename: attachment.filename,
      mimeType: attachment.mimeType,
      fallbackName: 'attachment_${attachment.id}',
    );
  }

  final String? attachmentId;
  final ImageProvider? image;
  final String semanticLabel;
  final Uint8List? bytes;
  final String filename;
  final String mimeType;
  final String fallbackName;
}

Future<Uri?> _savePreviewItem(ImagePreviewItem item, Uint8List bytes) {
  final name = item.filename.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  return FilePicker.saveFile(
    fileName: name.isEmpty || name == '.' || name == '..' ? item.fallbackName : name,
    mimeType: item.mimeType,
    bytes: bytes,
  );
}

Future<void> showImagePreview(
  BuildContext context,
  List<ImagePreviewItem> items, {
  int initialIndex = 0,
}) async {
  if (items.isEmpty) return;
  FocusManager.instance.primaryFocus?.unfocus();
  final index = initialIndex.clamp(0, items.length - 1);
  await showGeneralDialog<void>(
    context: context,
    barrierDismissible: false,
    barrierLabel: '关闭图片预览',
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (ctx, animation, secondaryAnimation) => _ImagePreviewOverlay(
      items: items,
      initialIndex: index,
    ),
    transitionBuilder: (ctx, animation, secondaryAnimation, child) => FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
      child: child,
    ),
  );
}

class _ImagePreviewOverlay extends ConsumerStatefulWidget {
  const _ImagePreviewOverlay({required this.items, required this.initialIndex});

  final List<ImagePreviewItem> items;
  final int initialIndex;

  @override
  ConsumerState<_ImagePreviewOverlay> createState() => _ImagePreviewOverlayState();
}

class _ImagePreviewOverlayState extends ConsumerState<_ImagePreviewOverlay> {
  late int _index = widget.initialIndex;
  bool _showControls = true;
  bool _saving = false;
  double _dragStart = 0;

  ImagePreviewItem get _current => widget.items[_index];

  void _switchBy(int delta) {
    final next = _index + delta;
    if (next < 0 || next >= widget.items.length) return;
    setState(() => _index = next);
  }

  Future<void> _saveImage(BuildContext scaffoldContext, Uint8List bytes) async {
    if (_saving) return;
    final item = _current;
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.maybeOf(scaffoldContext);
    try {
      final api = ref.read(apiProvider);
      final saved = item.attachmentId != null && api != null && FilePicker.supportsSaveFileFromStream
          ? await saveOriginal(scaffoldContext, api, AttachmentInfo(id:item.attachmentId!,
              filename:item.filename,mimeType:item.mimeType))
          : await _savePreviewItem(item, bytes);
      if (saved != null && messenger != null && messenger.mounted) {
        messenger.showSnackBar(const SnackBar(content: Text('图片已保存')));
      }
    } catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text(formatUserError(e, prefix: '保存失败'))));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final safePadding = MediaQuery.viewPaddingOf(context);
    final item = _current;
    final id = item.attachmentId;
    final source = id == null || item.bytes != null ? null : ref.watch(attachmentBytesProvider(id));
    final bytes = item.bytes ?? source?.asData?.value;
    final image = item.image ?? (bytes == null ? null : MemoryImage(bytes));
    return Scaffold(
      resizeToAvoidBottomInset: false,
      backgroundColor: Colors.transparent,
      body: Builder(
        builder: (scaffoldCtx) => Stack(
          fit: StackFit.expand,
          children: [
            if (image == null)
              GestureDetector(
                onTap: () => setState(() => _showControls = !_showControls),
                onHorizontalDragEnd: (details) {
                  final dx = details.localPosition.dx - _dragStart;
                  if (dx.abs() >= 72) _switchBy(dx < 0 ? 1 : -1);
                },
                onHorizontalDragStart: (details) => _dragStart = details.localPosition.dx,
                child: ColoredBox(
                  color: Colors.black,
                  child: Center(
                    child: source?.hasError == true
                        ? const Icon(Icons.broken_image_outlined, color: Colors.white70, size: 42)
                        : const CircularProgressIndicator(color: Colors.white),
                  ),
                ),
              )
            else
              LayoutBuilder(
                builder: (_, constraints) => _ImagePreviewCanvas(
                  viewport: constraints.biggest,
                  padding: safePadding,
                  provider: image,
                  semanticLabel: item.semanticLabel,
                  onTap: () => setState(() => _showControls = !_showControls),
                  onHorizontalSwipe:
                      widget.items.length > 1 ? _switchBy : null,
                ),
              ),
            if (widget.items.length > 1)
              Positioned(
                top: safePadding.top + 18,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 180),
                    opacity: _showControls ? 1.0 : 0.0,
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.48),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${_index + 1} / ${widget.items.length}',
                          key: const ValueKey('image-preview-page-indicator'),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            // Top-right close button (inside SafeArea)
            Positioned(
              top: safePadding.top + 12,
              right: safePadding.right + 16,
              child: IgnorePointer(
                ignoring: !_showControls,
                child: AnimatedOpacity(
                  key: const ValueKey('image-preview-close-opacity'),
                  duration: const Duration(milliseconds: 180),
                  opacity: _showControls ? 1.0 : 0.0,
                  child: _PreviewOverlayCircleButton(
                    tooltip: '关闭预览',
                    icon: const Icon(Icons.close_rounded, color: Colors.white, size: 22),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ),
              ),
            ),
            // Bottom-right save/download button (above SafeArea)
            if (bytes != null)
              Positioned(
                right: safePadding.right + 16,
                bottom: safePadding.bottom + 18,
                child: IgnorePointer(
                  ignoring: !_showControls,
                  child: AnimatedOpacity(
                    key: const ValueKey('image-preview-save-opacity'),
                    duration: const Duration(milliseconds: 180),
                    opacity: _showControls ? 1.0 : 0.0,
                    child: _PreviewOverlayCircleButton(
                      tooltip: '保存图片',
                      icon: _saving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.download_rounded, color: Colors.white, size: 22),
                      onPressed: _saving ? null : () => unawaited(_saveImage(scaffoldCtx, bytes)),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PreviewOverlayCircleButton extends StatelessWidget {
  const _PreviewOverlayCircleButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final Widget icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: onPressed != null,
        label: tooltip,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Material(
            color: Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: Center(
                child: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.54),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: icon,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// Only the image starts inset. Its bounds expand continuously to the full
// viewport during zoom, and the gesture surface never changes size.
class _PreviewLayout {
  _PreviewLayout(Size viewport, EdgeInsets padding, Size image)
      : screen = Offset.zero & viewport {
    final safe = padding.deflateRect(screen);
    inset = safe.shortestSide > 32 ? safe.deflate(14) : screen;
    final heightAtWidth = inset.width / image.aspectRatio;
    // Keep a normal phone screenshot fully visible even when system bars
    // make the available area slightly shorter than the screenshot.
    final tall = image.aspectRatio < 0.75 && heightAtWidth > inset.height * 1.15;
    size = tall
        ? Size(inset.width, heightAtWidth)
        : applyBoxFit(BoxFit.contain, image, inset.size).destination;
  }

  final Rect screen;
  late final Rect inset;
  late final Size size;

  double insetFraction(double scale) => (1 - (scale - 1) * 5).clamp(0.0, 1.0);

  Rect frame(double scale) => Rect.lerp(screen, inset, insetFraction(scale))!;

  Offset constrain(Offset position, double scale) {
    final area = frame(scale);
    final scaled = size * scale;
    return Offset(
      scaled.width <= area.width
          ? area.center.dx - scaled.width / 2
          : position.dx.clamp(area.right - scaled.width, area.left),
      scaled.height <= area.height
          ? area.center.dy - scaled.height / 2
          : position.dy.clamp(area.bottom - scaled.height, area.top),
    );
  }

  Offset get initial => constrain(inset.topLeft, 1);
}

enum _PreviewDragAxis { none, horizontal, vertical, pan }

class _ImagePreviewCanvas extends StatefulWidget {
  const _ImagePreviewCanvas({
    required this.viewport,
    required this.padding,
    required this.provider,
    required this.semanticLabel,
    required this.onTap,
    this.onHorizontalSwipe,
  });

  final Size viewport;
  final EdgeInsets padding;
  final ImageProvider provider;
  final String semanticLabel;
  final VoidCallback onTap;
  final ValueChanged<int>? onHorizontalSwipe;

  @override
  State<_ImagePreviewCanvas> createState() => _ImagePreviewCanvasState();
}

class _ImagePreviewCanvasState extends State<_ImagePreviewCanvas>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController.unbounded(vsync: this)
    ..addListener(() => setState(() => _tick(_motion.value)));
  late void Function(double) _tick;
  late Widget _image;
  late ImageStream _imageStream;
  late ImageStreamListener _sizeListener;
  Size? _imageSize;
  late _PreviewLayout _layout;
  Offset _position = Offset.zero;
  double _scale = 1;
  double _dragY = 0;
  double _swipeDx = 0;
  bool _canSwipe = false;
  _PreviewDragAxis _dragAxis = _PreviewDragAxis.none;
  Offset _pendingDelta = Offset.zero;
  Offset _doubleTap = Offset.zero;
  double _startScale = 1;
  final _touches = <int, Offset>{};
  Offset? _previousFocal;
  Offset? _pinchPoint;
  bool _canDismiss = false;
  bool _multiTouch = false;
  bool _cancelled = false;

  @override
  void initState() {
    super.initState();
    _sizeListener = ImageStreamListener(
      (info, synchronous) {
        final size = Size(info.image.width.toDouble(), info.image.height.toDouble());
        info.dispose();
        if (!mounted || size == _imageSize) return;
        _imageSize = size;
        if (synchronous) {
          _relayout();
        } else {
          setState(_relayout);
        }
      },
      onError: (_, __) {
        // Image widget handles display errors.
      },
    );
    _bindProvider();
    _relayout();
  }

  void _bindProvider() {
    _image = RepaintBoundary(
      child: Image(
        image: widget.provider,
        fit: BoxFit.contain,
        semanticLabel: widget.semanticLabel,
        errorBuilder: (_, __, ___) => const Center(
          child: Icon(Icons.broken_image_outlined, color: Colors.white70, size: 42),
        ),
      ),
    );
    _imageStream = widget.provider.resolve(ImageConfiguration.empty);
    _imageStream.addListener(_sizeListener);
  }

  @override
  void didUpdateWidget(_ImagePreviewCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.provider != oldWidget.provider ||
        widget.semanticLabel != oldWidget.semanticLabel) {
      _imageStream.removeListener(_sizeListener);
      _imageSize = null;
      _swipeDx = 0;
      _bindProvider();
      _relayout(reset: true);
      return;
    }
    if (widget.viewport != oldWidget.viewport || widget.padding != oldWidget.padding) {
      final rotated = (widget.viewport.aspectRatio > 1) != (oldWidget.viewport.aspectRatio > 1);
      final atRest = _scale == 1 && _position == _layout.initial;
      _relayout(reset: rotated || atRest);
    }
  }

  void _relayout({bool reset = true}) {
    _motion.stop();
    _layout = _PreviewLayout(widget.viewport, widget.padding, _imageSize ?? widget.viewport);
    if (reset) _scale = 1;
    _position = reset ? _layout.initial : _layout.constrain(_position, _scale);
    _dragY = 0;
  }

  @override
  void dispose() {
    _imageStream.removeListener(_sizeListener);
    _motion.dispose();
    super.dispose();
  }

  void _animate(int milliseconds, void Function(double) tick) {
    _tick = tick;
    _motion.value = 0;
    _motion.animateTo(
      1,
      duration: Duration(milliseconds: milliseconds),
      curve: Curves.easeOutCubic,
    );
  }

  void _handleDoubleTap() {
    final start = _scale;
    final target = start > 1 ? 1.0 : 2.5;
    final from = _position;
    final point = (_doubleTap - from) / start;
    final to = target == 1
        ? _layout.initial
        : _layout.constrain(_doubleTap - point * target, target);
    _animate(220, (t) {
      _scale = start + (target - start) * t;
      _position = _layout.constrain(Offset.lerp(from, to, t)!, _scale);
    });
  }

  // ScaleGestureRecognizer ends and restarts a scale whenever fingers change.
  // Dismissal belongs to the whole touch sequence, never to a pinch segment.
  void _pointerDown(PointerDownEvent event) {
    _motion.stop();
    _touches[event.pointer] = event.localPosition;
    _multiTouch = _touches.length > 1;
    _cancelled = false;
    _canDismiss = !_multiTouch && _scale == 1 && _position.dy >= _layout.initial.dy;
    _canSwipe = widget.onHorizontalSwipe != null && !_multiTouch && _scale == 1;
    if (widget.onHorizontalSwipe != null) {
      _dragAxis = _PreviewDragAxis.none;
      _pendingDelta = Offset.zero;
    }
    _resetFocalPoint();
    if (_dragY != 0) setState(() => _dragY = 0);
    if (_swipeDx != 0) setState(() => _swipeDx = 0);
  }

  void _pointerEnd(PointerEvent event) {
    _touches.remove(event.pointer);
    if (event is PointerCancelEvent) _cancelled = true;
    _resetFocalPoint();
  }

  // The recognizer's first delta only covers the last event before it won
  // the arena. Include the earlier movement and rebase when fingers change.
  void _resetFocalPoint() {
    _previousFocal = _touches.isEmpty
        ? null
        : _touches.values.reduce((a, b) => a + b) / _touches.length.toDouble();
    _pinchPoint = _touches.length > 1 ? (_previousFocal! - _position) / _scale : null;
  }

  void _update(ScaleUpdateDetails details) {
    final focal = details.localFocalPoint;
    final delta = _previousFocal == null ? details.focalPointDelta : focal - _previousFocal!;
    _previousFocal = focal;
    if (widget.onHorizontalSwipe != null && _scale == 1 && !_multiTouch) {
      const lockDistance = 24.0;
      if (_dragAxis == _PreviewDragAxis.none) {
        _pendingDelta += delta;
        if (_pendingDelta.dx.abs() < lockDistance &&
            _pendingDelta.dy.abs() < lockDistance) {
          return;
        }
        if (_pendingDelta.dx.abs() > _pendingDelta.dy.abs() && _canSwipe) {
          _dragAxis = _PreviewDragAxis.horizontal;
          final pending = _pendingDelta;
          _pendingDelta = Offset.zero;
          setState(() {
            _swipeDx = (_swipeDx + pending.dx)
                .clamp(-widget.viewport.width, widget.viewport.width);
          });
          return;
        }
        if (_pendingDelta.dy > 0 && _canDismiss) {
          _dragAxis = _PreviewDragAxis.vertical;
          final pending = _pendingDelta;
          _pendingDelta = Offset.zero;
          setState(() {
            _dragY = (_dragY + pending.dy).clamp(0.0, widget.viewport.height);
          });
          return;
        }
        _dragAxis = _PreviewDragAxis.pan;
        final pending = _pendingDelta;
        _pendingDelta = Offset.zero;
        final next = _layout.constrain(_position + pending, _scale);
        if (next != _position) setState(() => _position = next);
        return;
      }
      if (_dragAxis == _PreviewDragAxis.horizontal) {
        _canDismiss = false;
        setState(() {
          _swipeDx = (_swipeDx + delta.dx)
              .clamp(-widget.viewport.width, widget.viewport.width);
        });
        return;
      }
      if (_dragAxis == _PreviewDragAxis.vertical) {
        setState(() {
          _dragY = (_dragY + delta.dy).clamp(0.0, widget.viewport.height);
        });
        return;
      }
      if (_dragAxis == _PreviewDragAxis.pan) {
        final next = _layout.constrain(_position + delta, _scale);
        if (next != _position) setState(() => _position = next);
        return;
      }
    }
    if (_canDismiss && (_dragY > 0 || delta.dy > delta.dx.abs())) {
      setState(() => _dragY = (_dragY + delta.dy).clamp(0.0, widget.viewport.height));
      return;
    }
    if (_canSwipe &&
        _dragY == 0 &&
        (_swipeDx != 0 || (delta.dx.abs() > delta.dy.abs() && delta.dx.abs() > 0))) {
      _canDismiss = false;
      setState(() {
        _swipeDx = (_swipeDx + delta.dx).clamp(-widget.viewport.width, widget.viewport.width);
      });
      return;
    }
    _canDismiss = false;
    final point = _pinchPoint ?? (focal - delta - _position) / _scale;
    final scale = (_startScale * details.scale).clamp(1.0, 6.0);
    final position = _layout.constrain(focal - point * scale, scale);
    if (scale == _scale && position == _position) return;
    setState(() {
      _scale = scale;
      _position = position;
    });
  }

  void _end(ScaleEndDetails details) {
    if (details.pointerCount != 0) return;
    final velocity = details.velocity.pixelsPerSecond;
    if (_swipeDx != 0) {
      final dx = _swipeDx;
      final velocityX = velocity.dx;
      if (dx.abs() >= 72 || velocityX.abs() >= 500) {
        setState(() => _swipeDx = 0);
        widget.onHorizontalSwipe?.call(dx < 0 ? 1 : -1);
      } else {
        final from = _swipeDx;
        _animate(180, (t) => _swipeDx = from * (1 - t));
      }
      return;
    }
    if (_dragY > 0) {
      if (!_cancelled && (_dragY >= 96 || (_dragY > 24 && velocity.dy > 480))) {
        Navigator.of(context).pop();
      } else {
        final from = _dragY;
        _animate(180, (t) => _dragY = from * (1 - t));
      }
      return;
    }
    if (_cancelled || _multiTouch || velocity.distance < kMinFlingVelocity) return;
    final from = _position;
    final direction = velocity / velocity.distance;
    if (_layout.constrain(from + direction, _scale) == from) return;
    _tick = (distance) {
      _position = _layout.constrain(from + direction * distance, _scale);
    };
    _motion.animateWith(ClampingScrollSimulation(position: 0, velocity: velocity.distance));
  }

  Widget _buildImage() {
    final inset = _layout.insetFraction(_scale);
    final image = _position & (_layout.size * _scale);
    final visible = inset == 0 ? _layout.screen : image.intersect(_layout.frame(_scale));
    final offset = _position - visible.topLeft;
    // Keep the decoded image at a stable layout size. Pan and zoom only
    // change its paint transform, even for images taller than the viewport.
    return Positioned.fromRect(
      rect: visible,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12 * inset),
        clipBehavior: inset == 0 ? Clip.none : Clip.antiAlias,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fromRect(
              rect: Offset.zero & _layout.size,
              child: Transform(
                transform: Matrix4.diagonal3Values(_scale, _scale, 1)
                  ..setTranslationRaw(offset.dx, offset.dy, 0),
                child: _image,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final progress = (_dragY / 260).clamp(0.0, 1.0);
    return Listener(
      onPointerDown: _pointerDown,
      onPointerMove: (event) => _touches[event.pointer] = event.localPosition,
      onPointerUp: _pointerEnd,
      onPointerCancel: _pointerEnd,
      child: GestureDetector(
        key: const ValueKey('image-preview-canvas'),
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onTap: widget.onTap,
        onDoubleTapDown: (details) => _doubleTap = details.localPosition,
        onDoubleTap: _handleDoubleTap,
        onScaleStart: (_) => _startScale = _scale,
        onScaleUpdate: _update,
        onScaleEnd: _end,
        child: ColoredBox(
          key: const ValueKey('image-preview-backdrop'),
          color: Colors.black.withValues(alpha: 0.90 * (1 - progress * 0.80)),
          child: Transform.translate(
            offset: Offset(_swipeDx, _dragY),
            child: Transform.scale(
              scale: 1 - progress * 0.16,
              child: Stack(children: [_buildImage()]),
            ),
          ),
        ),
      ),
    );
  }
}
