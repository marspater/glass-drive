import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import 'glass_tokens.dart';

export 'glass_tokens.dart';

/// Enables continuous ambient motion (breathing mount pulse, loading shimmer,
/// progress sheen) in the live app while keeping `flutter test` deterministic
/// under `tester.pumpAndSettle()`.
///
/// Widgets with a [BuildContext] should prefer
/// `MotionScope.isAmbientEnabled(context)` so live Reduce Motion toggles
/// immediately start/stop ambient animations.

/// Converts a bridged [P3ColorData] payload into a Display P3 (or sRGB) [Color].
Color colorFromP3Data(P3ColorData data) {
  return Color.from(
    alpha: data.a.clamp(0.0, 1.0),
    red: data.r.clamp(0.0, 1.0),
    green: data.g.clamp(0.0, 1.0),
    blue: data.b.clamp(0.0, 1.0),
    colorSpace: data.isDisplayP3 ? ColorSpace.displayP3 : ColorSpace.sRGB,
  );
}

/// Disables Flutter's implicit desktop scrollbars globally so Glass Drive uses
/// its single bespoke [GlassOverlayScrollbar] with zero duplicate scrollbars.
class GlassDriveScrollBehavior extends MaterialScrollBehavior {
  const GlassDriveScrollBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}

/// Canonical typography scale for Glass Drive (macOS SF Pro + SF Mono).
///
/// Pass `tabular: true` for every dynamic number, byte size, count, date,
/// duration, percentage, latency, transfer speed, or ETA.
abstract final class GlassText {
  static const List<FontFeature> _tabularFeatures = <FontFeature>[
    FontFeature.tabularFigures(),
  ];

  static TextStyle _build({
    required String fontFamily,
    required List<String> fallback,
    required double fontSize,
    required FontWeight fontWeight,
    double? letterSpacing,
    double? height,
    Color? color,
    bool tabular = false,
    TextDecoration? decoration,
  }) {
    return TextStyle(
      fontFamily: fontFamily,
      fontFamilyFallback: fallback,
      fontSize: fontSize,
      fontWeight: fontWeight,
      letterSpacing: letterSpacing,
      height: height,
      color: color,
      fontFeatures: tabular ? _tabularFeatures : null,
      decoration: decoration,
    );
  }

  /// 22pt w700 Display (-0.45): page titles (`MainPaneHeader`, `AnalyticsView`,
  /// `CleanupView`, `DuplicatesView`).
  static TextStyle display({
    Color? color,
    FontWeight weight = FontWeight.w700,
    bool tabular = false,
    double? height,
  }) => _build(
    fontFamily: DriveGlassTheme.displayFont,
    fallback: DriveGlassTheme.fontFallback,
    fontSize: GlassType.display,
    fontWeight: weight,
    letterSpacing: -0.45,
    height: height,
    color: color,
    tabular: tabular,
  );

  /// 17pt w600 Display (-0.30): sheet/dialog titles and hero KPI numbers.
  static TextStyle headline({
    Color? color,
    FontWeight weight = FontWeight.w600,
    bool tabular = false,
    double? height,
  }) => _build(
    fontFamily: DriveGlassTheme.displayFont,
    fallback: DriveGlassTheme.fontFallback,
    fontSize: GlassType.headline,
    fontWeight: weight,
    letterSpacing: -0.30,
    height: height,
    color: color,
    tabular: tabular,
  );

  /// 15pt w600 Display (-0.25): modal titles, section titles, empty states.
  static TextStyle title({
    Color? color,
    FontWeight weight = FontWeight.w600,
    bool tabular = false,
    double? height,
  }) => _build(
    fontFamily: DriveGlassTheme.displayFont,
    fallback: DriveGlassTheme.fontFallback,
    fontSize: GlassType.title,
    fontWeight: weight,
    letterSpacing: -0.25,
    height: height,
    color: color,
    tabular: tabular,
  );

  /// 13pt w400 Text: primary UI copy, inputs, list rows.
  static TextStyle body({
    Color? color,
    FontWeight weight = FontWeight.w400,
    bool tabular = false,
    double? height,
    TextDecoration? decoration,
  }) => _build(
    fontFamily: DriveGlassTheme.textFont,
    fallback: DriveGlassTheme.fontFallback,
    fontSize: GlassType.body,
    fontWeight: weight,
    height: height,
    color: color,
    tabular: tabular,
    decoration: decoration,
  );

  /// 13pt w500 Text: emphasized row titles and labels.
  static TextStyle bodyMedium({
    Color? color,
    bool tabular = false,
    double? height,
  }) => body(
    color: color,
    weight: FontWeight.w500,
    tabular: tabular,
    height: height,
  );

  /// 13pt w600 Text: card titles and bold primary labels.
  static TextStyle bodyStrong({
    Color? color,
    bool tabular = false,
    double? height,
  }) => _build(
    fontFamily: DriveGlassTheme.textFont,
    fallback: DriveGlassTheme.fontFallback,
    fontSize: GlassType.body,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.1,
    height: height,
    color: color,
    tabular: tabular,
  );

  /// 12pt w400 Text: secondary descriptions and controls.
  static TextStyle callout({
    Color? color,
    FontWeight weight = FontWeight.w400,
    bool tabular = false,
    double? height,
  }) => _build(
    fontFamily: DriveGlassTheme.textFont,
    fallback: DriveGlassTheme.fontFallback,
    fontSize: GlassType.callout,
    fontWeight: weight,
    height: height,
    color: color,
    tabular: tabular,
  );

  /// 12pt w600 Text: active controls, pills, button labels.
  static TextStyle calloutStrong({
    Color? color,
    bool tabular = false,
    double? height,
  }) => callout(
    color: color,
    weight: FontWeight.w600,
    tabular: tabular,
    height: height,
  );

  /// 11pt w400 Text: metadata, hints, timestamps.
  static TextStyle caption({
    Color? color,
    FontWeight weight = FontWeight.w400,
    bool tabular = false,
    double? height,
  }) => _build(
    fontFamily: DriveGlassTheme.textFont,
    fallback: DriveGlassTheme.fontFallback,
    fontSize: GlassType.caption,
    fontWeight: weight,
    height: height,
    color: color,
    tabular: tabular,
  );

  /// 11pt w600 Text: compact badges and metadata emphasis.
  static TextStyle captionStrong({
    Color? color,
    bool tabular = false,
    double? height,
  }) => caption(
    color: color,
    weight: FontWeight.w600,
    tabular: tabular,
    height: height,
  );

  /// 11pt w600 Text (+0.7 tracking): uppercase section labels.
  static TextStyle overline({
    Color? color,
    bool tabular = false,
    double? height,
  }) => _build(
    fontFamily: DriveGlassTheme.textFont,
    fallback: DriveGlassTheme.fontFallback,
    fontSize: GlassType.caption,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.7,
    height: height,
    color: color,
    tabular: tabular,
  );

  /// 10pt w600 Text: compact chips, shortcut keycaps, chart axis ticks.
  static TextStyle micro({
    Color? color,
    FontWeight weight = FontWeight.w600,
    bool tabular = false,
    double? height,
  }) => _build(
    fontFamily: DriveGlassTheme.textFont,
    fallback: DriveGlassTheme.fontFallback,
    fontSize: GlassType.micro,
    fontWeight: weight,
    height: height,
    color: color,
    tabular: tabular,
  );

  /// 11pt w400 SF Mono (`['Menlo', 'monospace']`): logs, command preview,
  /// diagnostics.
  static TextStyle mono({
    Color? color,
    double fontSize = GlassType.caption,
    FontWeight weight = FontWeight.w400,
    bool tabular = true,
    double height = 1.4,
  }) => _build(
    fontFamily: DriveGlassTheme.monoFont,
    fallback: DriveGlassTheme.monoFallback,
    fontSize: fontSize,
    fontWeight: weight,
    height: height,
    color: color,
    tabular: tabular,
  );
}

/// Semantic Display P3 color and elevation tokens for Glass Drive in Light & Dark modes.
class DriveGlassPalette extends ThemeExtension<DriveGlassPalette> {
  const DriveGlassPalette({
    required this.brightness,
    required this.accent,
    required this.accentSoft,
    required this.accentBorder,
    required this.canvasBackground,
    required this.cardSurface,
    required this.cardHoverSurface,
    required this.cardInsetSurface,
    required this.controlSurface,
    required this.controlHoverSurface,
    required this.hairlineBorder,
    required this.strongHairline,
    required this.specularEdge,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.statusGreen,
    required this.statusAmber,
    required this.statusRed,
    required this.badge4kGold,
    required this.cardShadow,
  });

  final Brightness brightness;
  final Color accent;
  final Color accentSoft;
  final Color accentBorder;
  final Color canvasBackground;
  final Color cardSurface;
  final Color cardHoverSurface;
  final Color cardInsetSurface;
  final Color controlSurface;
  final Color controlHoverSurface;
  final Color hairlineBorder;
  final Color strongHairline;
  final Color specularEdge;
  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;
  final Color statusGreen;
  final Color statusAmber;
  final Color statusRed;
  final Color badge4kGold;
  final Color cardShadow;

  bool get isDark => brightness == Brightness.dark;

  static const Color darkInk = Color(0xFF14161D);

  /// Text and icons on an [accent] or dark status fill.
  Color get onAccent => const Color(0xFFFFFFFF);

  /// Accent background calibrated for prominent buttons, checkboxes, and
  /// switches: darkens bright saturated system accents (like macOS Dark Mode
  /// Blue `#0A84FF`) just enough that crisp white [onAccent] ink achieves
  /// ≥4.5:1 WCAG AA contrast, while leaving very light accents (e.g. yellow)
  /// untouched so [onFill] selects [darkInk].
  Color get accentFill {
    if (wcagContrastRatio(onAccent, accent) >= 4.5) return accent;
    if (accent.computeLuminance() >= 0.45) return accent;
    return _ensureContrast(accent, onAccent, minRatio: 4.55);
  }

  /// Text and icons on an arbitrary [fill], chosen by true WCAG contrast ratio
  /// against [onAccent] vs [darkInk] so bright fills like green or amber never
  /// receive low-contrast white text.
  Color onFill(Color fill) {
    final opaque = fill.a < 1.0 ? Color.alphaBlend(fill, cardSurface) : fill;
    return wcagContrastRatio(onAccent, opaque) >=
            wcagContrastRatio(darkInk, opaque)
        ? onAccent
        : darkInk;
  }

  /// Keyboard focus fill for list rows, menu items and icon buttons. High
  /// Contrast roughly doubles it so the focused item stands out (A11Y-18).
  Color focusTint({bool highContrast = false}) => accent.withValues(
    alpha: highContrast ? (isDark ? 0.52 : 0.40) : (isDark ? 0.28 : 0.18),
  );

  /// Hover fill; High Contrast uses the strong hairline tone instead of the
  /// faint control hover.
  Color hoverTint({bool highContrast = false}) =>
      highContrast ? strongHairline : controlHoverSurface;

  /// Inner separator of the dual-tone focus ring on tonal surfaces; opaque
  /// in High Contrast.
  Color focusHalo({bool highContrast = false}) => isDark
      ? (highContrast ? const Color(0xFF000000) : const Color(0xD9000000))
      : (highContrast ? const Color(0xFFFFFFFF) : const Color(0xF2FFFFFF));

  /// Accent color calibrated to guarantee ≥4.5:1 WCAG AA contrast for text and
  /// icons sitting on cards, inset surfaces, and tonal pills in both modes.
  Color get accentText => _ensureContrast(
    accent,
    isDark ? cardHoverSurface : cardInsetSurface,
    minRatio: 4.7,
  );

  /// Fill of a selected chip on a glass surface (sidebar filters).
  Color get accentSelectedFill => accent.withValues(alpha: 0.16);

  /// The selected tab is the bar lifted by one step, not a coloured control:
  /// an opaque tint of the bar's own surface, so no rim or thumbnail reads
  /// through it and the strip stays one material.
  Color get tabSelectedFill => Color.alphaBlend(
    textPrimary.withValues(alpha: isDark ? 0.10 : 0.06),
    Color.alphaBlend(controlSurface, cardSurface),
  );

  /// Hairline around the selected tab, one step above the separator.
  Color get tabSelectedEdge => Color.alphaBlend(
    textPrimary.withValues(alpha: isDark ? 0.08 : 0.05),
    strongHairline,
  );

  /// Accent rims, weakest to strongest: a hovered control, a tonal badge,
  /// the active tab.
  Color get accentBorderHover => accentBorder.withValues(alpha: 0.45);
  Color get accentBorderSoft => accentBorder.withValues(alpha: 0.55);
  Color get accentBorderActive => accentBorder.withValues(alpha: 0.65);

  /// Fill and rim of a starred toggle button.
  Color get starredFill => statusRed.withValues(alpha: 0.16);
  Color get starredBorder => statusRed.withValues(alpha: 0.55);

  /// Glyph on an empty folder placeholder.
  Color get placeholderGlyph => textTertiary.withValues(alpha: 0.65);

  /// Tinted fill behind the rating badge.
  Color get badge4kGoldFill => badge4kGoldText.withValues(alpha: 0.14);

  /// 4K gold highlight for dark media badges (over thumbnails / dark backing).
  Color get badge4kGoldOnMedia => p3Color(1.0, 0.87, 0.20);

  /// 4K gold text/icon color calibrated for ≥5.5:1 contrast in Light mode and
  /// crisp luminance in Dark mode.
  Color get badge4kGoldText =>
      isDark ? p3Color(1.0, 0.86, 0.22) : p3Color(0.52, 0.35, 0.0);

  /// Dark gold-tinted surface backing for over-media 4K resolution chips.
  Color get badge4kSurface => p3Color(0.14, 0.10, 0.02, 0.88);

  /// Background of text fields and inline editors.
  Color get fieldSurface => isDark
      ? p3Color(0.055, 0.065, 0.095, 0.62)
      : p3Color(1.0, 1.0, 1.0, 0.78);

  /// Background of hovered text fields and search pills.
  Color get fieldHoverSurface => isDark
      ? p3Color(0.050, 0.060, 0.088, 0.72)
      : p3Color(1.0, 1.0, 1.0, 0.88);

  /// Background of focused text fields and search pills.
  Color get fieldFocusedSurface => isDark
      ? p3Color(0.040, 0.048, 0.072, 0.84)
      : p3Color(1.0, 1.0, 1.0, 0.96);

  /// Opaque-ish background of popup menus and dropdowns.
  Color get menuSurface => isDark
      ? p3Color(0.12, 0.135, 0.175, 0.97)
      : p3Color(0.99, 0.995, 1.0, 0.98);

  /// Recessed well behind code and log text.
  Color get wellSurface =>
      isDark ? p3Color(0.04, 0.048, 0.068) : p3Color(0.92, 0.935, 0.96);

  /// Opaque dark chip behind toasts and tooltips, in both modes.
  Color get overlaySurface => isDark
      ? p3Color(0.12, 0.135, 0.175, 0.95)
      : p3Color(0.10, 0.11, 0.14, 0.94);

  /// Six-color Display P3 categorical palette for analytics charts.
  List<Color> get chartSeries => <Color>[
    accent,
    statusGreen,
    statusAmber,
    isDark ? p3Color(0.72, 0.44, 1.0) : p3Color(0.56, 0.24, 0.86),
    isDark ? p3Color(0.22, 0.80, 0.88) : p3Color(0.05, 0.50, 0.60),
    textTertiary,
  ];

  /// Default macOS Display P3 blue accent calibrated for ≥4.5:1 with white ink.
  static final Color defaultAccentP3 = p3Color(0.04, 0.43, 0.94);

  static Color _ensureContrast(Color fg, Color bg, {required double minRatio}) {
    if (wcagContrastRatio(fg, bg) >= minRatio) return fg;
    // Same colour space as fg, so a Display P3 accent stays P3. Color.lerp
    // would also convert to the wider space, but this keeps it explicit.
    final target =
        (bg.computeLuminance() < 0.5
                ? const Color(0xFFFFFFFF)
                : const Color(0xFF0A0C12))
            .withValues(colorSpace: fg.colorSpace);
    var lo = 0.0;
    var hi = 1.0;
    for (var i = 0; i < 10; i++) {
      final mid = (lo + hi) * 0.5;
      final candidate = Color.lerp(fg, target, mid)!;
      if (wcagContrastRatio(candidate, bg) >= minRatio) {
        hi = mid;
      } else {
        lo = mid;
      }
    }
    return Color.lerp(fg, target, hi)!;
  }

  static DriveGlassPalette dark(Color accent) {
    return DriveGlassPalette(
      brightness: Brightness.dark,
      accent: accent,
      accentSoft: accent.withValues(alpha: 0.22),
      accentBorder: accent.withValues(alpha: 0.64),
      canvasBackground: p3Color(0.055, 0.063, 0.084),
      cardSurface: p3Color(0.092, 0.104, 0.134),
      cardHoverSurface: p3Color(0.122, 0.138, 0.176),
      cardInsetSurface: p3Color(0.068, 0.076, 0.100),
      controlSurface: p3Color(1.0, 1.0, 1.0, 0.078),
      controlHoverSurface: p3Color(1.0, 1.0, 1.0, 0.135),
      hairlineBorder: p3Color(1.0, 1.0, 1.0, 0.095),
      strongHairline: p3Color(1.0, 1.0, 1.0, 0.19),
      specularEdge: p3Color(1.0, 1.0, 1.0, 0.26),
      textPrimary: p3Color(0.955, 0.962, 0.978),
      textSecondary: p3Color(0.68, 0.71, 0.77),
      textTertiary: p3Color(0.59, 0.625, 0.695),
      statusGreen: p3Color(0.24, 0.86, 0.42),
      statusAmber: p3Color(1.0, 0.84, 0.12),
      statusRed: p3Color(1.0, 0.42, 0.38),
      badge4kGold: p3Color(1.0, 0.86, 0.22),
      cardShadow: p3Color(0.0, 0.0, 0.0, 0.46),
    );
  }

  static DriveGlassPalette light(Color accent) {
    return DriveGlassPalette(
      brightness: Brightness.light,
      accent: accent,
      accentSoft: accent.withValues(alpha: 0.14),
      accentBorder: accent.withValues(alpha: 0.52),
      canvasBackground: p3Color(0.962, 0.968, 0.984),
      cardSurface: p3Color(1.0, 1.0, 1.0),
      cardHoverSurface: p3Color(0.992, 0.996, 1.0),
      cardInsetSurface: p3Color(0.935, 0.946, 0.968),
      controlSurface: p3Color(0.0, 0.0, 0.0, 0.055),
      controlHoverSurface: p3Color(0.0, 0.0, 0.0, 0.095),
      hairlineBorder: p3Color(0.0, 0.0, 0.0, 0.095),
      strongHairline: p3Color(0.0, 0.0, 0.0, 0.19),
      specularEdge: p3Color(1.0, 1.0, 1.0, 0.94),
      textPrimary: p3Color(0.080, 0.088, 0.116),
      textSecondary: p3Color(0.27, 0.30, 0.37),
      textTertiary: p3Color(0.36, 0.39, 0.46),
      statusGreen: p3Color(0.08, 0.48, 0.19),
      statusAmber: p3Color(0.64, 0.33, 0.0),
      statusRed: p3Color(0.82, 0.08, 0.12),
      badge4kGold: p3Color(0.52, 0.35, 0.0),
      cardShadow: p3Color(0.08, 0.11, 0.18, 0.09),
    );
  }

  static DriveGlassPalette of(BuildContext context) {
    final ext = Theme.of(context).extension<DriveGlassPalette>();
    if (ext != null) return ext;
    final brightness = Theme.of(context).brightness;
    final accent = Theme.of(context).colorScheme.primary;
    return brightness == Brightness.dark ? dark(accent) : light(accent);
  }

  @override
  DriveGlassPalette copyWith({
    Brightness? brightness,
    Color? accent,
    Color? accentSoft,
    Color? accentBorder,
    Color? canvasBackground,
    Color? cardSurface,
    Color? cardHoverSurface,
    Color? cardInsetSurface,
    Color? controlSurface,
    Color? controlHoverSurface,
    Color? hairlineBorder,
    Color? strongHairline,
    Color? specularEdge,
    Color? textPrimary,
    Color? textSecondary,
    Color? textTertiary,
    Color? statusGreen,
    Color? statusAmber,
    Color? statusRed,
    Color? badge4kGold,
    Color? cardShadow,
  }) {
    return DriveGlassPalette(
      brightness: brightness ?? this.brightness,
      accent: accent ?? this.accent,
      accentSoft: accentSoft ?? this.accentSoft,
      accentBorder: accentBorder ?? this.accentBorder,
      canvasBackground: canvasBackground ?? this.canvasBackground,
      cardSurface: cardSurface ?? this.cardSurface,
      cardHoverSurface: cardHoverSurface ?? this.cardHoverSurface,
      cardInsetSurface: cardInsetSurface ?? this.cardInsetSurface,
      controlSurface: controlSurface ?? this.controlSurface,
      controlHoverSurface: controlHoverSurface ?? this.controlHoverSurface,
      hairlineBorder: hairlineBorder ?? this.hairlineBorder,
      strongHairline: strongHairline ?? this.strongHairline,
      specularEdge: specularEdge ?? this.specularEdge,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textTertiary: textTertiary ?? this.textTertiary,
      statusGreen: statusGreen ?? this.statusGreen,
      statusAmber: statusAmber ?? this.statusAmber,
      statusRed: statusRed ?? this.statusRed,
      badge4kGold: badge4kGold ?? this.badge4kGold,
      cardShadow: cardShadow ?? this.cardShadow,
    );
  }

  @override
  DriveGlassPalette lerp(ThemeExtension<DriveGlassPalette>? other, double t) {
    if (other is! DriveGlassPalette) return this;
    return DriveGlassPalette(
      brightness: t < 0.5 ? brightness : other.brightness,
      accent: Color.lerp(accent, other.accent, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      accentBorder: Color.lerp(accentBorder, other.accentBorder, t)!,
      canvasBackground: Color.lerp(
        canvasBackground,
        other.canvasBackground,
        t,
      )!,
      cardSurface: Color.lerp(cardSurface, other.cardSurface, t)!,
      cardHoverSurface: Color.lerp(
        cardHoverSurface,
        other.cardHoverSurface,
        t,
      )!,
      cardInsetSurface: Color.lerp(
        cardInsetSurface,
        other.cardInsetSurface,
        t,
      )!,
      controlSurface: Color.lerp(controlSurface, other.controlSurface, t)!,
      controlHoverSurface: Color.lerp(
        controlHoverSurface,
        other.controlHoverSurface,
        t,
      )!,
      hairlineBorder: Color.lerp(hairlineBorder, other.hairlineBorder, t)!,
      strongHairline: Color.lerp(strongHairline, other.strongHairline, t)!,
      specularEdge: Color.lerp(specularEdge, other.specularEdge, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textTertiary: Color.lerp(textTertiary, other.textTertiary, t)!,
      statusGreen: Color.lerp(statusGreen, other.statusGreen, t)!,
      statusAmber: Color.lerp(statusAmber, other.statusAmber, t)!,
      statusRed: Color.lerp(statusRed, other.statusRed, t)!,
      badge4kGold: Color.lerp(badge4kGold, other.badge4kGold, t)!,
      cardShadow: Color.lerp(cardShadow, other.cardShadow, t)!,
    );
  }
}

/// Builds Light and Dark [ThemeData] calibrated for macOS 27 Display P3 Liquid Glass.
abstract final class DriveGlassTheme {
  static const String displayFont = '.SF Pro Display';
  static const String textFont = '.SF Pro Text';
  static const String monoFont = 'SF Mono';
  static const List<String> fontFallback = <String>[
    '.SF Pro Text',
    '.SF Pro Display',
    '-apple-system',
    'SF Pro',
    'Helvetica Neue',
  ];
  static const List<String> monoFallback = <String>['Menlo', 'monospace'];

  static ThemeData build({
    required Brightness brightness,
    required Color accentColor,
    bool highContrast = false,
    double hairline = 1.0,
  }) {
    final palette = brightness == Brightness.dark
        ? DriveGlassPalette.dark(accentColor)
        : DriveGlassPalette.light(accentColor);

    final srgbAccent = accentColor.withValues(colorSpace: ColorSpace.sRGB);
    final srgbSurface = palette.canvasBackground.withValues(
      colorSpace: ColorSpace.sRGB,
    );
    final colorScheme = ColorScheme.fromSeed(
      seedColor: srgbAccent,
      brightness: brightness,
      primary: srgbAccent,
      surface: srgbSurface,
    );

    final baseTextTheme = ThemeData(brightness: brightness).textTheme.apply(
      fontFamily: textFont,
      fontFamilyFallback: fontFallback,
      bodyColor: palette.textPrimary,
      displayColor: palette.textPrimary,
    );

    final controlShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(GlassRadii.control),
    );
    final buttonText = GlassText.calloutStrong();
    final focusTint = palette.focusTint(highContrast: highContrast);
    final hoverTint = palette.hoverTint(highContrast: highContrast);

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: Colors.transparent,
      canvasColor: palette.cardSurface.withValues(colorSpace: ColorSpace.sRGB),
      fontFamily: textFont,
      fontFamilyFallback: fontFallback,
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      focusColor: focusTint.withValues(colorSpace: ColorSpace.sRGB),
      // Popup menu items paint their focus and hover through InkWell, which
      // reads these two, so they are also the menu focus tint.
      hoverColor: hoverTint.withValues(colorSpace: ColorSpace.sRGB),
      dividerColor: palette.hairlineBorder.withValues(
        colorSpace: ColorSpace.sRGB,
      ),
      textTheme: baseTextTheme.copyWith(
        headlineMedium: GlassText.display(color: palette.textPrimary),
        headlineSmall: GlassText.display(
          color: palette.textPrimary,
          weight: FontWeight.w600,
        ),
        titleLarge: GlassText.headline(color: palette.textPrimary),
        titleMedium: GlassText.title(color: palette.textPrimary),
        titleSmall: GlassText.bodyStrong(color: palette.textPrimary),
        bodyLarge: GlassText.bodyMedium(color: palette.textPrimary),
        bodyMedium: GlassText.body(color: palette.textPrimary),
        bodySmall: GlassText.caption(color: palette.textSecondary),
        labelLarge: GlassText.calloutStrong(color: palette.textPrimary),
        labelMedium: GlassText.captionStrong(color: palette.textSecondary),
        labelSmall: GlassText.overline(color: palette.textTertiary),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: GlassAmbientMotion.tooltipWait,
        padding: const EdgeInsets.symmetric(
          horizontal: GlassSpace.smPlus,
          vertical: GlassSpace.xsPlus,
        ),
        decoration: BoxDecoration(
          color: palette.overlaySurface,
          borderRadius: BorderRadius.circular(GlassRadii.small),
          border: Border.all(color: GlassMedia.hairline, width: hairline),
        ),
        textStyle: GlassText.caption(
          color: GlassMedia.onMedia,
          weight: FontWeight.w500,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: palette.menuSurface,
        elevation: 16,
        shadowColor: Colors.black.withValues(
          alpha: palette.isDark ? 0.55 : 0.18,
        ),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(GlassRadii.menu),
          side: BorderSide(
            color: palette.strongHairline,
            width: highContrast ? GlassControl.borderHover : hairline,
          ),
        ),
        textStyle: GlassText.body(color: palette.textPrimary),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: palette.accentFill,
          foregroundColor: palette.onFill(palette.accentFill),
          shape: controlShape,
          textStyle: buttonText,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: palette.textPrimary,
          side: BorderSide(color: palette.strongHairline, width: hairline),
          shape: controlShape,
          textStyle: buttonText,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: palette.accentText,
          shape: controlShape,
          textStyle: buttonText,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: palette.textSecondary,
          hoverColor: hoverTint,
          focusColor: focusTint,
          shape: controlShape,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accentColor,
        strokeWidth: GlassControl.spinnerStroke,
        strokeCap: StrokeCap.round,
      ),
      sliderTheme: SliderThemeData(
        trackHeight: GlassControl.sliderTrack,
        activeTrackColor: accentColor,
        inactiveTrackColor: palette.strongHairline,
        thumbColor: Colors.white,
        overlayColor: accentColor.withValues(alpha: 0.16),
        thumbShape: const RoundSliderThumbShape(
          enabledThumbRadius: GlassControl.sliderThumbRadius,
          elevation: GlassControl.sliderThumbElevation,
        ),
        overlayShape: const RoundSliderOverlayShape(
          overlayRadius: GlassControl.sliderOverlayRadius,
        ),
      ),
      extensions: <ThemeExtension<dynamic>>[palette],
    );
  }
}

/// Paints a top-lit Display P3 Liquid Glass specular hairline border and inner
/// luminance sheen around major glass surfaces (sidebar, toolbar, HUD, popover).
class SpecularGlassFrame extends StatelessWidget {
  const SpecularGlassFrame({
    super.key,
    required this.palette,
    required this.borderRadius,
    required this.child,
    this.elevated = false,
  });

  final DriveGlassPalette palette;
  final BorderRadius borderRadius;
  final Widget child;
  final bool elevated;

  @override
  Widget build(BuildContext context) {
    final shape = RoundedSuperellipseBorder(borderRadius: borderRadius);
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    return CustomPaint(
      foregroundPainter: _SpecularRimPainter(
        isDark: palette.isDark,
        borderRadius: borderRadius,
        elevated: elevated,
        highContrast: highContrast,
      ),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: shape,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: palette.isDark
                ? <Color>[
                    p3Color(1.0, 1.0, 1.0, elevated ? 0.095 : 0.065),
                    p3Color(1.0, 1.0, 1.0, 0.015),
                    p3Color(0.0, 0.0, 0.0, 0.045),
                  ]
                : <Color>[
                    p3Color(1.0, 1.0, 1.0, elevated ? 0.56 : 0.38),
                    p3Color(1.0, 1.0, 1.0, 0.12),
                    p3Color(1.0, 1.0, 1.0, 0.02),
                  ],
            stops: const <double>[0.0, 0.35, 1.0],
          ),
        ),
        child: child,
      ),
    );
  }
}

class _SpecularRimPainter extends CustomPainter {
  const _SpecularRimPainter({
    required this.isDark,
    required this.borderRadius,
    required this.elevated,
    required this.highContrast,
  });

  final bool isDark;
  final BorderRadius borderRadius;
  final bool elevated;
  final bool highContrast;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final path = RoundedSuperellipseBorder(borderRadius: borderRadius)
        .getOuterPath(rect.deflate(0.5));

    final strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = highContrast
          ? GlassControl.borderHover * 1.25
          : GlassControl.borderHover
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: isDark
            ? <Color>[
                p3Color(
                  1.0,
                  1.0,
                  1.0,
                  highContrast ? 0.42 : (elevated ? 0.30 : 0.24),
                ),
                p3Color(
                  1.0,
                  1.0,
                  1.0,
                  highContrast ? 0.26 : (elevated ? 0.12 : 0.085),
                ),
                p3Color(
                  1.0,
                  1.0,
                  1.0,
                  highContrast ? 0.22 : (elevated ? 0.085 : 0.055),
                ),
              ]
            : <Color>[
                p3Color(1.0, 1.0, 1.0, elevated ? 0.96 : 0.88),
                p3Color(0.0, 0.0, 0.0, highContrast ? 0.22 : 0.08),
                p3Color(0.0, 0.0, 0.0, highContrast ? 0.26 : 0.115),
              ],
        stops: const <double>[0.0, 0.45, 1.0],
      ).createShader(rect);

    canvas.drawPath(path, strokePaint);
  }

  @override
  bool shouldRepaint(covariant _SpecularRimPainter oldDelegate) =>
      oldDelegate.isDark != isDark ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.elevated != elevated ||
      oldDelegate.highContrast != highContrast;
}
