import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';

/// Semantic low-saturation topic color pairs (foreground, soft background)
/// tuned for light and dark surfaces across Feed and future modules.
enum TalariaTopicTone {
  emerald,
  violet,
  azure,
  amber,
  coral,
  teal,
  slate,
  neutral,
}

extension TalariaTopicToneColors on TalariaTopicTone {
  (Color fg, Color bg) resolve(TalariaPalette palette, Brightness brightness) {
    final dark = brightness == Brightness.dark;
    return switch (this) {
      TalariaTopicTone.emerald => dark
          ? (const Color(0xFF6EE7B7), const Color(0x1E34D399))
          : (const Color(0xFF1F6E50), const Color(0x161F6E50)),
      TalariaTopicTone.violet => dark
          ? (const Color(0xFFB4A3FF), const Color(0x228466FF))
          : (const Color(0xFF5340B8), const Color(0x145340B8)),
      TalariaTopicTone.azure => dark
          ? (const Color(0xFF7CC4FA), const Color(0x1E38BDF8))
          : (const Color(0xFF235D9F), const Color(0x14235D9F)),
      TalariaTopicTone.amber => dark
          ? (const Color(0xFFF3C97A), const Color(0x1EEAB308))
          : (const Color(0xFF8A5A12), const Color(0x168A5A12)),
      TalariaTopicTone.coral => dark
          ? (const Color(0xFFF4A896), const Color(0x1EF97316))
          : (const Color(0xFF964B38), const Color(0x15964B38)),
      TalariaTopicTone.teal => dark
          ? (const Color(0xFF67D5C7), const Color(0x1E14B8A6))
          : (const Color(0xFF1D6B68), const Color(0x151D6B68)),
      TalariaTopicTone.slate => dark
          ? (const Color(0xFFB6C2DA), const Color(0x1E94A3B8))
          : (const Color(0xFF475569), const Color(0x14475569)),
      TalariaTopicTone.neutral => (palette.textMuted, palette.surfaceSoft),
    };
  }
}
