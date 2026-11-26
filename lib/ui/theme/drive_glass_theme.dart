import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// Enables continuous ambient motion (breathing mount pulse, loading shimmer,
/// progress sheen) in the live app while keeping `flutter test` deterministic
/// under `tester.pumpAndSettle()`.
bool get isAmbientMotionEnabled =>
    !Platform.environment.containsKey('FLUTTER_TEST');

/// Concentric corner radii following Apple macOS 27 Liquid Glass geometry.
abstract final class GlassRadii {
  static const double panel = 18.0;
  static const double popover = 20.0;
  static const double toolbar = 16.0;
  static const double hud = 18.0;
  static const double card = 14.0;
  static const double cardInner = 10.0;
  static const double control = 10.0;
  static const double pill = 999.0;
  static const double badge = 6.0;
}

/// Semantic color and elevation tokens for Drive Glass in Light & Dark modes.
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
  final Color cardShadow;

  bool get isDark => brightness == Brightness.dark;

  static DriveGlassPalette dark(Color accent) {
    return DriveGlassPalette(
      brightness: Brightness.dark,
      accent: accent,
      accentSoft: accent.withValues(alpha: 0.20),
      accentBorder: accent.withValues(alpha: 0.56),
      windowTint: const Color(0xFF0A0B0F),
      canvasBackground: const Color(0xFF0E1015),
      cardSurface: const Color(0xFF171A22),
      cardHoverSurface: const Color(0xFF1F232D),
      cardInsetSurface: const Color(0xFF111319),
      controlSurface: Colors.white.withValues(alpha: 0.075),
      controlHoverSurface: Colors.white.withValues(alpha: 0.13),
      hairlineBorder: Colors.white.withValues(alpha: 0.09),
      strongHairline: Colors.white.withValues(alpha: 0.17),
      specularEdge: Colors.white.withValues(alpha: 0.24),
      textPrimary: const Color(0xFFF3F5F9),
      textSecondary: const Color(0xFFA4AAB9),
      textTertiary: const Color(0xFF707688),
      statusGreen: const Color(0xFF30D158),
      statusAmber: const Color(0xFFFFD60A),
      statusRed: const Color(0xFFFF453A),
      cardShadow: Colors.black.withValues(alpha: 0.46),
    );
  }

  static DriveGlassPalette light(Color accent) {
    return DriveGlassPalette(
      brightness: Brightness.light,
      accent: accent,
      accentSoft: accent.withValues(alpha: 0.14),
      accentBorder: accent.withValues(alpha: 0.48),
      windowTint: const Color(0xFFECEEF3),
      canvasBackground: const Color(0xFFF4F6FA),
      cardSurface: const Color(0xFFFFFFFF),
      cardHoverSurface: const Color(0xFFFDFEFF),
      cardInsetSurface: const Color(0xFFEBEFF5),
      controlSurface: Colors.black.withValues(alpha: 0.048),
      controlHoverSurface: Colors.black.withValues(alpha: 0.085),
      hairlineBorder: Colors.black.withValues(alpha: 0.075),
      strongHairline: Colors.black.withValues(alpha: 0.14),
      specularEdge: Colors.white.withValues(alpha: 0.90),
      textPrimary: const Color(0xFF14161D),
      textSecondary: const Color(0xFF555C6D),
      textTertiary: const Color(0xFF838A9B),
      statusGreen: const Color(0xFF248A3D),
      statusAmber: const Color(0xFFB25000),
      statusRed: const Color(0xFFD70015),
      cardShadow: const Color(0xFF1B2436).withValues(alpha: 0.11),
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
      canvasBackground:
          Color.lerp(canvasBackground, other.canvasBackground, t)!,
      cardSurface: Color.lerp(cardSurface, other.cardSurface, t)!,
      cardHoverSurface:
          Color.lerp(cardHoverSurface, other.cardHoverSurface, t)!,
      cardInsetSurface:
          Color.lerp(cardInsetSurface, other.cardInsetSurface, t)!,
      controlSurface: Color.lerp(controlSurface, other.controlSurface, t)!,
      controlHoverSurface:
          Color.lerp(controlHoverSurface, other.controlHoverSurface, t)!,
      hairlineBorder: Color.lerp(hairlineBorder, other.hairlineBorder, t)!,
      strongHairline: Color.lerp(strongHairline, other.strongHairline, t)!,
      specularEdge: Color.lerp(specularEdge, other.specularEdge, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textTertiary: Color.lerp(textTertiary, other.textTertiary, t)!,
      statusGreen: Color.lerp(statusGreen, other.statusGreen, t)!,
      statusAmber: Color.lerp(statusAmber, other.statusAmber, t)!,
      statusRed: Color.lerp(statusRed, other.statusRed, t)!,
      cardShadow: Color.lerp(cardShadow, other.cardShadow, t)!,
    );
  }
}

/// Builds Light and Dark [ThemeData] calibrated for macOS 27 Liquid Glass.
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

    final colorScheme = ColorScheme.fromSeed(
      seedColor: accentColor,
      brightness: brightness,
      primary: accentColor,
      surface: palette.canvasBackground,
    );

    final baseTextTheme = ThemeData(brightness: brightness).textTheme.apply(
          fontFamily: textFont,
          fontFamilyFallback: fontFallback,
          bodyColor: palette.textPrimary,
          displayColor: palette.textPrimary,
        );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: Colors.transparent,
      canvasColor: palette.cardSurface,
      fontFamily: textFont,
      fontFamilyFallback: fontFallback,
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      hoverColor: palette.controlHoverSurface,
      dividerColor: palette.hairlineBorder,
      textTheme: baseTextTheme.copyWith(
        headlineSmall: TextStyle(
          fontFamily: displayFont,
          fontFamilyFallback: fontFallback,
          fontSize: 20,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.45,
          color: palette.textPrimary,
        ),
        titleMedium: TextStyle(
          fontFamily: displayFont,
          fontFamilyFallback: fontFallback,
          fontSize: 15,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.25,
          color: palette.textPrimary,
        ),
        titleSmall: TextStyle(
          fontFamily: textFont,
          fontFamilyFallback: fontFallback,
          fontSize: 13,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.1,
          color: palette.textPrimary,
        ),
        bodyMedium: TextStyle(
          fontFamily: textFont,
          fontFamilyFallback: fontFallback,
          fontSize: 13,
          fontWeight: FontWeight.w400,
          color: palette.textPrimary,
        ),
        bodySmall: TextStyle(
          fontFamily: textFont,
          fontFamilyFallback: fontFallback,
          fontSize: 11.5,
          fontWeight: FontWeight.w400,
          color: palette.textSecondary,
        ),
        labelSmall: TextStyle(
          fontFamily: textFont,
          fontFamilyFallback: fontFallback,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
          color: palette.textTertiary,
        ),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 450),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: palette.isDark
              ? const Color(0xFF242832).withValues(alpha: 0.96)
              : const Color(0xFF1A1D24).withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.14),
            width: 0.75,
          ),
        ),
        textStyle: const TextStyle(
          fontFamily: textFont,
          fontSize: 11.5,
          fontWeight: FontWeight.w500,
          color: Colors.white,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: palette.isDark
            ? const Color(0xFF1F222C).withValues(alpha: 0.97)
            : const Color(0xFFFCFDFF).withValues(alpha: 0.98),
        elevation: 16,
        shadowColor:
            Colors.black.withValues(alpha: palette.isDark ? 0.55 : 0.18),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: palette.strongHairline, width: 0.8),
        ),
        textStyle: TextStyle(
          fontFamily: textFont,
          fontSize: 13,
          color: palette.textPrimary,
        ),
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
      scrollbarTheme: ScrollbarThemeData(
        thickness: WidgetStateProperty.resolveWith((states) {
          final active = states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.dragged);
          return active ? 7.0 : 5.0;
        }),
        radius: const Radius.circular(99),
        crossAxisMargin: 3,
        mainAxisMargin: 8,
        thumbColor: WidgetStateProperty.resolveWith((states) {
          final hovered = states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.dragged);
          if (palette.isDark) {
            return Colors.white.withValues(alpha: hovered ? 0.42 : 0.20);
          }
          return Colors.black.withValues(alpha: hovered ? 0.36 : 0.16);
        }),
      ),
      extensions: <ThemeExtension<dynamic>>[palette],
    );
  }
}

/// Paints a top-lit Liquid Glass specular hairline border and inner luminance
/// sheen around major glass surfaces (sidebar, toolbar, HUD, popover).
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
    return CustomPaint(
      foregroundPainter: _SpecularRimPainter(
        isDark: palette.isDark,
        borderRadius: borderRadius,
        elevated: elevated,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: palette.isDark
                ? <Color>[
                    Colors.white.withValues(alpha: elevated ? 0.09 : 0.06),
                    Colors.white.withValues(alpha: 0.015),
                    Colors.black.withValues(alpha: 0.04),
                  ]
                : <Color>[
                    Colors.white.withValues(alpha: elevated ? 0.52 : 0.36),
                    Colors.white.withValues(alpha: 0.10),
                    Colors.white.withValues(alpha: 0.02),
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
    final rRect = borderRadius.toRRect(rect).deflate(0.5);

    final strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: isDark
            ? <Color>[
                Colors.white.withValues(alpha: elevated ? 0.28 : 0.22),
                Colors.white.withValues(alpha: elevated ? 0.11 : 0.08),
                Colors.white.withValues(alpha: elevated ? 0.08 : 0.05),
              ]
            : <Color>[
                Colors.white.withValues(alpha: elevated ? 0.95 : 0.85),
                Colors.black.withValues(alpha: 0.08),
                Colors.black.withValues(alpha: 0.11),
              ],
        stops: const <double>[0.0, 0.45, 1.0],
      ).createShader(rect);

    canvas.drawRRect(rRect, strokePaint);
  }

  @override
  bool shouldRepaint(covariant _SpecularRimPainter oldDelegate) =>
      oldDelegate.isDark != isDark ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.elevated != elevated;
}

/// Subtle specular top-edge & hairline decoration layered inside glass chrome.
BoxDecoration glassChromeDecoration({
  required DriveGlassPalette palette,
  required BorderRadius borderRadius,
  bool elevated = false,
}) {
  return BoxDecoration(
    borderRadius: borderRadius,
    border: Border.all(
      color: palette.isDark
          ? Colors.white.withValues(alpha: elevated ? 0.16 : 0.11)
          : Colors.white.withValues(alpha: elevated ? 0.82 : 0.68),
      width: 0.85,
    ),
    gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: palette.isDark
          ? <Color>[
              Colors.white.withValues(alpha: elevated ? 0.085 : 0.055),
              Colors.white.withValues(alpha: 0.01),
            ]
          : <Color>[
              Colors.white.withValues(alpha: elevated ? 0.46 : 0.30),
              Colors.white.withValues(alpha: 0.08),
            ],
    ),
  );
}
