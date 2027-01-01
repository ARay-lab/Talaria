import 'package:material_ui/material_ui.dart';

/// Semantic visual tokens for Talaria's Nebula Air design system.
/// Derived directly from the official Talaria Violet-Cyan & Midnight Indigo brand assets.
@immutable
class TalariaPalette extends ThemeExtension<TalariaPalette> {
  const TalariaPalette({
    required this.canvas,
    required this.elevated,
    required this.surfaceSoft,
    required this.aiBubble,
    required this.userBubble,
    required this.userBubbleText,
    required this.textPrimary,
    required this.textMuted,
    required this.textSubtle,
    required this.hairline,
    required this.dashedStroke,
    required this.accent,
    required this.onAccent,
    required this.accentSoft,
    required this.atomSurface,
    required this.success,
    required this.successSoft,
    required this.warning,
    required this.warningSoft,
    required this.danger,
    required this.onDanger,
    required this.dangerSoft,
    required this.codeSurface,
    required this.codeKeyword,
    required this.codeString,
    required this.codeNumber,
    required this.shadowColor,
  });

  final Color canvas;
  final Color elevated;
  final Color surfaceSoft;
  final Color aiBubble;
  final Color userBubble;
  final Color userBubbleText;
  final Color textPrimary;
  final Color textMuted;
  final Color textSubtle;
  final Color hairline;
  final Color dashedStroke;
  final Color accent;
  final Color onAccent;
  final Color accentSoft;
  final Color atomSurface;
  final Color success;
  final Color successSoft;
  final Color warning;
  final Color warningSoft;
  final Color danger;
  final Color onDanger;
  final Color dangerSoft;
  final Color codeSurface;
  final Color codeKeyword;
  final Color codeString;
  final Color codeNumber;
  final Color shadowColor;

  List<BoxShadow> get cardShadow => [
        BoxShadow(
          color: shadowColor.withValues(alpha: 0.06),
          blurRadius: 18,
          offset: const Offset(0, 4),
        ),
      ];

  List<BoxShadow> get pillShadow => [
        BoxShadow(
          color: shadowColor.withValues(alpha: 0.09),
          blurRadius: 20,
          offset: const Offset(0, 6),
        ),
      ];

  static const light = TalariaPalette(
    canvas: Color(0xFFF7F8FC),
    elevated: Color(0xFFFFFFFF),
    surfaceSoft: Color(0xFFEEF1F8),
    aiBubble: Color(0xFFECEFF6),
    userBubble: Color(0xFFDCE8FF),
    userBubbleText: Color(0xFF141B38),
    textPrimary: Color(0xFF15192C),
    textMuted: Color(0xFF4B536E),
    textSubtle: Color(0xFF5D6582),
    hairline: Color(0x1415192C),
    dashedStroke: Color(0x3815192C),
    accent: Color(0xFF3D4ED4),
    onAccent: Color(0xFFFFFFFF),
    accentSoft: Color(0x1A3D4ED4),
    atomSurface: Color(0xFFFFFFFF),
    success: Color(0xFF096940),
    successSoft: Color(0x18096940),
    warning: Color(0xFF874D00),
    warningSoft: Color(0x1C874D00),
    danger: Color(0xFFB42323),
    onDanger: Color(0xFFFFFFFF),
    dangerSoft: Color(0x18B42323),
    codeSurface: Color(0xFFF3F5FB),
    codeKeyword: Color(0xFF5B2FD6),
    codeString: Color(0xFF0B6B52),
    codeNumber: Color(0xFF03669E),
    shadowColor: Color(0xFF12162B),
  );

  static const dark = TalariaPalette(
    canvas: Color(0xFF0F1221),
    elevated: Color(0xFF252C48),
    surfaceSoft: Color(0xFF14182B),
    aiBubble: Color(0xFF1B2139),
    userBubble: Color(0xFF26356A),
    userBubbleText: Color(0xFFEEF3FF),
    textPrimary: Color(0xFFEFF2FA),
    textMuted: Color(0xFFAEB7D4),
    textSubtle: Color(0xFF8D97B8),
    hairline: Color(0x32EFF2FA),
    dashedStroke: Color(0x42A7B8F0),
    accent: Color(0xFF9DAFFF),
    onAccent: Color(0xFF0F1221),
    accentSoft: Color(0x26859BFF),
    atomSurface: Color(0xFF232A47),
    success: Color(0xFF34D399),
    successSoft: Color(0x2234D399),
    warning: Color(0xFFFBBF24),
    warningSoft: Color(0x22FBBF24),
    danger: Color(0xFFFF9191),
    onDanger: Color(0xFF2B0707),
    dangerSoft: Color(0x22F87171),
    codeSurface: Color(0xFF12172A),
    codeKeyword: Color(0xFFB49BFF),
    codeString: Color(0xFF5EEAD4),
    codeNumber: Color(0xFF38BDF8),
    shadowColor: Color(0xFF000000),
  );

  @override
  TalariaPalette copyWith({
    Color? canvas,
    Color? elevated,
    Color? surfaceSoft,
    Color? aiBubble,
    Color? userBubble,
    Color? userBubbleText,
    Color? textPrimary,
    Color? textMuted,
    Color? textSubtle,
    Color? hairline,
    Color? dashedStroke,
    Color? accent,
    Color? onAccent,
    Color? accentSoft,
    Color? atomSurface,
    Color? success,
    Color? successSoft,
    Color? warning,
    Color? warningSoft,
    Color? danger,
    Color? onDanger,
    Color? dangerSoft,
    Color? codeSurface,
    Color? codeKeyword,
    Color? codeString,
    Color? codeNumber,
    Color? shadowColor,
  }) {
    return TalariaPalette(
      canvas: canvas ?? this.canvas,
      elevated: elevated ?? this.elevated,
      surfaceSoft: surfaceSoft ?? this.surfaceSoft,
      aiBubble: aiBubble ?? this.aiBubble,
      userBubble: userBubble ?? this.userBubble,
      userBubbleText: userBubbleText ?? this.userBubbleText,
      textPrimary: textPrimary ?? this.textPrimary,
      textMuted: textMuted ?? this.textMuted,
      textSubtle: textSubtle ?? this.textSubtle,
      hairline: hairline ?? this.hairline,
      dashedStroke: dashedStroke ?? this.dashedStroke,
      accent: accent ?? this.accent,
      onAccent: onAccent ?? this.onAccent,
      accentSoft: accentSoft ?? this.accentSoft,
      atomSurface: atomSurface ?? this.atomSurface,
      success: success ?? this.success,
      successSoft: successSoft ?? this.successSoft,
      warning: warning ?? this.warning,
      warningSoft: warningSoft ?? this.warningSoft,
      danger: danger ?? this.danger,
      onDanger: onDanger ?? this.onDanger,
      dangerSoft: dangerSoft ?? this.dangerSoft,
      codeSurface: codeSurface ?? this.codeSurface,
      codeKeyword: codeKeyword ?? this.codeKeyword,
      codeString: codeString ?? this.codeString,
      codeNumber: codeNumber ?? this.codeNumber,
      shadowColor: shadowColor ?? this.shadowColor,
    );
  }

  @override
  TalariaPalette lerp(ThemeExtension<TalariaPalette>? other, double t) {
    if (other is! TalariaPalette) return this;
    return TalariaPalette(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      elevated: Color.lerp(elevated, other.elevated, t)!,
      surfaceSoft: Color.lerp(surfaceSoft, other.surfaceSoft, t)!,
      aiBubble: Color.lerp(aiBubble, other.aiBubble, t)!,
      userBubble: Color.lerp(userBubble, other.userBubble, t)!,
      userBubbleText: Color.lerp(userBubbleText, other.userBubbleText, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      textSubtle: Color.lerp(textSubtle, other.textSubtle, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
      dashedStroke: Color.lerp(dashedStroke, other.dashedStroke, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      atomSurface: Color.lerp(atomSurface, other.atomSurface, t)!,
      success: Color.lerp(success, other.success, t)!,
      successSoft: Color.lerp(successSoft, other.successSoft, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      warningSoft: Color.lerp(warningSoft, other.warningSoft, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      onDanger: Color.lerp(onDanger, other.onDanger, t)!,
      dangerSoft: Color.lerp(dangerSoft, other.dangerSoft, t)!,
      codeSurface: Color.lerp(codeSurface, other.codeSurface, t)!,
      codeKeyword: Color.lerp(codeKeyword, other.codeKeyword, t)!,
      codeString: Color.lerp(codeString, other.codeString, t)!,
      codeNumber: Color.lerp(codeNumber, other.codeNumber, t)!,
      shadowColor: Color.lerp(shadowColor, other.shadowColor, t)!,
    );
  }
}

extension TalariaThemeContext on BuildContext {
  TalariaPalette get talaria {
    final theme = Theme.of(this);
    return theme.extension<TalariaPalette>() ??
        (theme.brightness == Brightness.dark ? TalariaPalette.dark : TalariaPalette.light);
  }
}

class TalariaTheme {
  static const seed = Color(0xFF5568F2);
  static const lightCanvas = Color(0xFFF7F8FC);
  static const darkCanvas = Color(0xFF0F1221);

  static ThemeData light() {
    const p = TalariaPalette.light;
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: Brightness.light,
      surface: p.canvas,
    ).copyWith(
      primary: p.accent,
      onPrimary: Colors.white,
      primaryContainer: const Color(0xFFE3E8FF),
      onPrimaryContainer: const Color(0xFF192466),
      secondary: const Color(0xFF22B8CF),
      surface: p.canvas,
      surfaceContainerLow: p.elevated,
      surfaceContainer: p.surfaceSoft,
      surfaceContainerHighest: p.aiBubble,
      onSurface: p.textPrimary,
      onSurfaceVariant: p.textMuted,
      outlineVariant: p.hairline,
      error: p.danger,
      onError: p.onDanger,
    );
    return _base(scheme, p).copyWith(
      scaffoldBackgroundColor: p.canvas,
      cardTheme: CardThemeData(
        color: p.elevated,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        margin: EdgeInsets.zero,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surfaceSoft,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide(color: p.accent, width: 1.5),
        ),
        labelStyle: TextStyle(color: p.textMuted, fontSize: 13.5),
        hintStyle: TextStyle(color: p.textSubtle, fontSize: 14.5),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: p.elevated,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        dragHandleColor: p.textSubtle.withValues(alpha: 0.35),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF171B34),
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13.5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    );
  }

  static ThemeData dark() {
    const p = TalariaPalette.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: Brightness.dark,
      surface: p.canvas,
    ).copyWith(
      primary: p.accent,
      onPrimary: const Color(0xFF0B1024),
      primaryContainer: const Color(0xFF242E5E),
      onPrimaryContainer: const Color(0xFFE4EAFF),
      secondary: const Color(0xFF22D3EE),
      surface: p.canvas,
      surfaceContainerLow: p.elevated,
      surfaceContainer: p.surfaceSoft,
      surfaceContainerHighest: const Color(0xFF232A47),
      onSurface: p.textPrimary,
      onSurfaceVariant: p.textMuted,
      outlineVariant: p.hairline,
      error: p.danger,
      onError: p.onDanger,
    );
    return _base(scheme, p).copyWith(
      scaffoldBackgroundColor: p.canvas,
      cardTheme: CardThemeData(
        color: p.elevated,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        margin: EdgeInsets.zero,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surfaceSoft,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide(color: p.hairline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide(color: p.hairline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide(color: p.accent, width: 1.5),
        ),
        labelStyle: TextStyle(color: p.textMuted, fontSize: 13.5),
        hintStyle: TextStyle(color: p.textSubtle, fontSize: 14.5),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: p.elevated,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        dragHandleColor: p.textSubtle.withValues(alpha: 0.45),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF232B4C),
        contentTextStyle: const TextStyle(color: Color(0xFFEFF2FA), fontSize: 13.5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    );
  }

  static ThemeData _base(ColorScheme scheme, TalariaPalette palette) {
    final base = ThemeData(useMaterial3: true, colorScheme: scheme);
    final text = base.textTheme;
    return base.copyWith(
      extensions: [palette],
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
      ),
      dividerTheme: DividerThemeData(
        color: palette.hairline,
        thickness: 1,
        space: 1,
      ),
      textTheme: text.copyWith(
        headlineSmall: text.headlineSmall?.copyWith(
          fontWeight: FontWeight.w700,
          letterSpacing: -0.45,
          color: palette.textPrimary,
        ),
        titleLarge: text.titleLarge?.copyWith(
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
          color: palette.textPrimary,
        ),
        titleMedium: text.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
          letterSpacing: -0.15,
          color: palette.textPrimary,
        ),
        titleSmall: text.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
          color: palette.textPrimary,
        ),
        bodyMedium: text.bodyMedium?.copyWith(
          fontSize: 15.5,
          height: 1.54,
          color: palette.textPrimary,
        ),
        bodySmall: text.bodySmall?.copyWith(
          fontSize: 13.5,
          height: 1.46,
          color: palette.textMuted,
        ),
        labelLarge: text.labelLarge?.copyWith(
          fontWeight: FontWeight.w600,
          letterSpacing: -0.1,
        ),
        labelMedium: text.labelMedium?.copyWith(
          fontWeight: FontWeight.w600,
          color: palette.textMuted,
        ),
        labelSmall: text.labelSmall?.copyWith(
          fontWeight: FontWeight.w500,
          color: palette.textSubtle,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: palette.elevated,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          side: BorderSide(color: palette.textMuted.withValues(alpha: 0.4), width: 1.2),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: palette.elevated,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shadowColor: palette.shadowColor.withValues(alpha: 0.16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: palette.hairline),
        ),
      ),
    );
  }
}
