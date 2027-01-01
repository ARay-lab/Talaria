import 'package:material_ui/material_ui.dart';

/// Spacing scale for Talaria's Nebula Air layout system.
abstract final class TalariaSpacing {
  static const double xxs = 4.0;
  static const double xs = 8.0;
  static const double sm = 12.0;
  static const double md = 16.0;
  static const double lg = 20.0;
  static const double xl = 24.0;
  static const double xxl = 32.0;

  static const double pageHorizontal = md;
  static const double sectionGap = 18.0;
  static const double cardPadding = md;
}

/// Canonical corner radii across Talaria surfaces.
abstract final class TalariaRadii {
  static const double xs = 8.0;
  static const double sm = 12.0;
  static const double md = 16.0;
  static const double lg = 22.0;
  static const double sheet = 30.0;
  static const double pill = 999.0;

  static BorderRadius get xsRadius => BorderRadius.circular(xs);
  static BorderRadius get smRadius => BorderRadius.circular(sm);
  static BorderRadius get mdRadius => BorderRadius.circular(md);
  static BorderRadius get lgRadius => BorderRadius.circular(lg);
  static BorderRadius get pillRadius => BorderRadius.circular(pill);
}

/// Standard motion durations and easing curves.
abstract final class TalariaMotion {
  static const Duration fast = Duration(milliseconds: 160);
  static const Duration normal = Duration(milliseconds: 220);
  static const Duration slow = Duration(milliseconds: 280);
  static const Curve curve = Curves.easeOutCubic;
}

/// Responsive layout breakpoints and structural dimensions.
abstract final class TalariaLayout {
  static const double wideBreakpoint = 840.0;
  static const double contentMaxWidth = 760.0;
  static const double drawerWidth = 300.0;
  static const double railWidth = 236.0;
  static const double minTapTarget = 48.0;
}
