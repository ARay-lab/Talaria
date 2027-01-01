import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

enum HorizontalSwipeDirection {
  rightOnly,
  leftOnly,
}

/// Accepts horizontal drags in a single direction and rejects drags moving in
/// the opposite direction early so competing horizontal gestures (such as
/// right-swipe drawer vs. left-swipe message quote) never block each other.
class DirectionalHorizontalDragGestureRecognizer
    extends HorizontalDragGestureRecognizer {
  DirectionalHorizontalDragGestureRecognizer({
    required this.direction,
    super.debugOwner,
  });

  final HorizontalSwipeDirection direction;

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    final slop = computeHitSlop(pointerDeviceKind, gestureSettings);
    return switch (direction) {
      HorizontalSwipeDirection.rightOnly => () {
          if (globalDistanceMoved < -slop * 0.5) {
            resolve(GestureDisposition.rejected);
            return false;
          }
          return globalDistanceMoved > slop;
        }(),
      HorizontalSwipeDirection.leftOnly => () {
          if (globalDistanceMoved > slop * 0.5) {
            resolve(GestureDisposition.rejected);
            return false;
          }
          return globalDistanceMoved < -slop;
        }(),
    };
  }
}

/// Detects rightward horizontal swipes across the body to open the navigation
/// drawer without conflicting with leftward swipe-to-quote or active text selection.
class RightSwipeDrawerDetector extends StatefulWidget {
  const RightSwipeDrawerDetector({
    super.key,
    required this.enabled,
    required this.onOpenDrawer,
    required this.child,
  });

  final bool enabled;
  final VoidCallback? onOpenDrawer;
  final Widget child;

  @override
  State<RightSwipeDrawerDetector> createState() =>
      _RightSwipeDrawerDetectorState();
}

class _RightSwipeDrawerDetectorState extends State<RightSwipeDrawerDetector> {
  double _dx = 0.0;
  bool _openedInSwipe = false;

  void _reset() {
    _dx = 0.0;
    _openedInSwipe = false;
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.enabled && widget.onOpenDrawer != null;
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: !active
          ? const <Type, GestureRecognizerFactory>{}
          : <Type, GestureRecognizerFactory>{
              DirectionalHorizontalDragGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                      DirectionalHorizontalDragGestureRecognizer>(
                () => DirectionalHorizontalDragGestureRecognizer(
                  direction: HorizontalSwipeDirection.rightOnly,
                  debugOwner: this,
                ),
                (DirectionalHorizontalDragGestureRecognizer instance) {
                  instance
                    ..dragStartBehavior = DragStartBehavior.down
                    ..onlyAcceptDragOnThreshold = true
                    ..onStart = (_) {
                      _reset();
                    }
                    ..onUpdate = (details) {
                      _dx += details.delta.dx;
                      if (!_openedInSwipe && _dx >= 48.0) {
                        _openedInSwipe = true;
                        widget.onOpenDrawer?.call();
                      }
                    }
                    ..onEnd = (details) {
                      final velocity = details.primaryVelocity ?? 0.0;
                      if (!_openedInSwipe && _dx > 16.0 && velocity > 260.0) {
                        _openedInSwipe = true;
                        widget.onOpenDrawer?.call();
                      }
                      _reset();
                    }
                    ..onCancel = _reset;
                },
              ),
            },
      child: widget.child,
    );
  }
}
