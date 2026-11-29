import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import 'glass_tokens.dart';

export 'glass_tokens.dart';

/// Enables continuous ambient motion (breathing mount pulse, loading shimmer,
/// progress sheen) in the live app while keeping `flutter test` deterministic
/// under `tester.pumpAndSettle()`.
bool get isAmbientMotionEnabled =>
    !GlassMotion.reduced && !Platform.environment.containsKey('FLUTTER_TEST');

/// Constructs a Display P3 wide-gamut [Color].
Color p3Color(double r, double g, double b, [double a = 1.0]) {
  return Color.from(
    alpha: a,
    red: r,
    green: g,
    blue: b,
    colorSpace: ColorSpace.displayP3,
  );
}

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

/// Semantic Display P3 color and elevation tokens for Glass Drive in Light & Dark modes.
class DriveGlassPalette extends ThemeExtension<DriveGlassPalette> {
  const DriveGlassPalette({
    required this.brightness,
    required this.accent,
    required this.accentSoft,
    required this.accentBorder,
    required this.windowTint,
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
  final Color windowTint;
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

  /// Text and icons on an [accent] or status fill.
  Color get onAccent => const Color(0xFFFFFFFF);

  /// Text and icons on an arbitrary [fill]: near-black when the fill is light.
  Color onFill(Color fill) =>
      fill.computeLuminance() > 0.5 ? const Color(0xFF14161D) : onAccent;

  /// Background of text fields and inline editors.
  Color get fieldSurface => isDark
      ? p3Color(0.045, 0.055, 0.08, 0.72)
      : p3Color(1.0, 1.0, 1.0, 0.85);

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
      : p3Color(0.10, 0.11, 0.14, 0.93);

  static final Color defaultAccentP3 = p3Color(0.06, 0.49, 1.0);

  static DriveGlassPalette dark(Color accent) {
    return DriveGlassPalette(
      brightness: Brightness.dark,
      accent: accent,
      accentSoft: accent.withValues(alpha: 0.21),
      accentBorder: accent.withValues(alpha: 0.58),
      windowTint: p3Color(0.04, 0.045, 0.06),
      canvasBackground: p3Color(0.055, 0.063, 0.084),
      cardSurface: p3Color(0.092, 0.104, 0.134),
      cardHoverSurface: p3Color(0.122, 0.138, 0.176),
      cardInsetSurface: p3Color(0.068, 0.076, 0.100),
      controlSurface: p3Color(1.0, 1.0, 1.0, 0.078),
      controlHoverSurface: p3Color(1.0, 1.0, 1.0, 0.135),
      hairlineBorder: p3Color(1.0, 1.0, 1.0, 0.095),
      strongHairline: p3Color(1.0, 1.0, 1.0, 0.175),
      specularEdge: p3Color(1.0, 1.0, 1.0, 0.26),
      textPrimary: p3Color(0.955, 0.962, 0.978),
      textSecondary: p3Color(0.645, 0.670, 0.728),
      textTertiary: p3Color(0.52, 0.545, 0.61),
      statusGreen: p3Color(0.19, 0.85, 0.36),
      statusAmber: p3Color(1.0, 0.84, 0.08),
      statusRed: p3Color(1.0, 0.28, 0.24),
      badge4kGold: p3Color(1.0, 0.86, 0.18),
      cardShadow: p3Color(0.0, 0.0, 0.0, 0.46),
    );
  }

  static DriveGlassPalette light(Color accent) {
    return DriveGlassPalette(
      brightness: Brightness.light,
      accent: accent,
      accentSoft: accent.withValues(alpha: 0.13),
      accentBorder: accent.withValues(alpha: 0.45),
      windowTint: p3Color(0.945, 0.952, 0.970),
      canvasBackground: p3Color(0.962, 0.968, 0.984),
      cardSurface: p3Color(1.0, 1.0, 1.0),
      cardHoverSurface: p3Color(0.992, 0.996, 1.0),
      cardInsetSurface: p3Color(0.935, 0.946, 0.968),
      controlSurface: p3Color(0.0, 0.0, 0.0, 0.055),
      controlHoverSurface: p3Color(0.0, 0.0, 0.0, 0.095),
      hairlineBorder: p3Color(0.0, 0.0, 0.0, 0.095),
      strongHairline: p3Color(0.0, 0.0, 0.0, 0.17),
      specularEdge: p3Color(1.0, 1.0, 1.0, 0.94),
      textPrimary: p3Color(0.080, 0.088, 0.116),
      textSecondary: p3Color(0.28, 0.31, 0.38),
      textTertiary: p3Color(0.42, 0.45, 0.52),
      statusGreen: p3Color(0.14, 0.56, 0.24),
      statusAmber: p3Color(0.76, 0.36, 0.0),
      statusRed: p3Color(0.88, 0.06, 0.10),
      badge4kGold: p3Color(1.0, 0.84, 0.12),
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
    Color? windowTint,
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
      windowTint: windowTint ?? this.windowTint,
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
      windowTint: Color.lerp(windowTint, other.windowTint, t)!,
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
  static const List<String> fontFallback = <String>[
    '.SF Pro Text',
    '.SF Pro Display',
    '-apple-system',
    'SF Pro',
    'Helvetica Neue',
  ];

  static const TextStyle tabularStyle = TextStyle(
    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
  );

  static ThemeData build({
    required Brightness brightness,
    required Color accentColor,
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
    const buttonText = TextStyle(
      fontFamily: textFont,
      fontSize: GlassType.callout,
      fontWeight: FontWeight.w600,
    );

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
      hoverColor: palette.controlHoverSurface.withValues(
        colorSpace: ColorSpace.sRGB,
      ),
      dividerColor: palette.hairlineBorder.withValues(
        colorSpace: ColorSpace.sRGB,
      ),
      textTheme: baseTextTheme.copyWith(
        headlineSmall: TextStyle(
          fontFamily: displayFont,
          fontFamilyFallback: fontFallback,
          fontSize: GlassType.display,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.45,
          color: palette.textPrimary,
        ),
        titleMedium: TextStyle(
          fontFamily: displayFont,
          fontFamilyFallback: fontFallback,
          fontSize: GlassType.title,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.25,
          color: palette.textPrimary,
        ),
        titleSmall: TextStyle(
          fontFamily: textFont,
          fontFamilyFallback: fontFallback,
          fontSize: GlassType.body,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.1,
          color: palette.textPrimary,
        ),
        bodyMedium: TextStyle(
          fontFamily: textFont,
          fontFamilyFallback: fontFallback,
          fontSize: GlassType.body,
          fontWeight: FontWeight.w400,
          color: palette.textPrimary,
        ),
        bodySmall: TextStyle(
          fontFamily: textFont,
          fontFamilyFallback: fontFallback,
          fontSize: GlassType.caption,
          fontWeight: FontWeight.w400,
          color: palette.textSecondary,
        ),
        labelSmall: TextStyle(
          fontFamily: textFont,
          fontFamilyFallback: fontFallback,
          fontSize: GlassType.caption,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
          color: palette.textTertiary,
        ),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 450),
        padding: const EdgeInsets.symmetric(
          horizontal: GlassSpace.smPlus,
          vertical: GlassSpace.xsPlus,
        ),
        decoration: BoxDecoration(
          color: palette.overlaySurface,
          borderRadius: BorderRadius.circular(GlassRadii.small),
          border: Border.all(
            color: GlassMedia.hairline,
            width: GlassControl.hairline,
          ),
        ),
        textStyle: const TextStyle(
          fontFamily: textFont,
          fontSize: GlassType.caption,
          fontWeight: FontWeight.w500,
          color: Colors.white,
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
            width: GlassControl.hairline,
          ),
        ),
        textStyle: TextStyle(
          fontFamily: textFont,
          fontSize: GlassType.body,
          color: palette.textPrimary,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accentColor,
          foregroundColor: Colors.white,
          shape: controlShape,
          textStyle: buttonText,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: palette.textPrimary,
          side: BorderSide(
            color: palette.strongHairline,
            width: GlassControl.hairline,
          ),
          shape: controlShape,
          textStyle: buttonText,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: accentColor,
          shape: controlShape,
          textStyle: buttonText,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: palette.textSecondary,
          hoverColor: palette.controlHoverSurface,
          shape: controlShape,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accentColor,
        strokeWidth: 2,
        strokeCap: StrokeCap.round,
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 3,
        activeTrackColor: accentColor,
        inactiveTrackColor: palette.strongHairline,
        thumbColor: Colors.white,
        overlayColor: accentColor.withValues(alpha: 0.16),
        thumbShape: const RoundSliderThumbShape(
          enabledThumbRadius: 6.5,
          elevation: 2,
        ),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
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
    return CustomPaint(
      foregroundPainter: _SpecularRimPainter(
        isDark: palette.isDark,
        borderRadius: borderRadius,
        elevated: elevated,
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
  });

  final bool isDark;
  final BorderRadius borderRadius;
  final bool elevated;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final path = RoundedSuperellipseBorder(
      borderRadius: borderRadius,
    ).getOuterPath(rect.deflate(0.5));

    final strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: isDark
            ? <Color>[
                p3Color(1.0, 1.0, 1.0, elevated ? 0.30 : 0.24),
                p3Color(1.0, 1.0, 1.0, elevated ? 0.12 : 0.085),
                p3Color(1.0, 1.0, 1.0, elevated ? 0.085 : 0.055),
              ]
            : <Color>[
                p3Color(1.0, 1.0, 1.0, elevated ? 0.96 : 0.88),
                p3Color(0.0, 0.0, 0.0, 0.08),
                p3Color(0.0, 0.0, 0.0, 0.115),
              ],
        stops: const <double>[0.0, 0.45, 1.0],
      ).createShader(rect);

    canvas.drawPath(path, strokePaint);
  }

  @override
  bool shouldRepaint(covariant _SpecularRimPainter oldDelegate) =>
      oldDelegate.isDark != isDark ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.elevated != elevated;
}
