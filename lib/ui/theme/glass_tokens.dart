import 'package:material_ui/material_ui.dart';

/// 2pt spacing grid for every gap and padding. `*Plus` steps sit 2pt above
/// their base, matching AppKit's 6/10/14pt control insets.
abstract final class GlassSpace {
  static const double xxs = 2.0;
  static const double xs = 4.0;
  static const double xsPlus = 6.0;
  static const double sm = 8.0;
  static const double smPlus = 10.0;
  static const double md = 12.0;
  static const double mdPlus = 14.0;
  static const double lg = 16.0;
  static const double lgPlus = 18.0;
  static const double xl = 24.0;
  static const double xxl = 32.0;

  /// Outer margin between the window edge and floating glass chrome.
  static const double windowInset = 10.0;
}

/// Concentric corner radii following Apple macOS 27 Liquid Glass geometry.
abstract final class GlassRadii {
  static const double panel = 18.0;
  static const double popover = 20.0;
  static const double toolbar = 16.0;
  static const double hud = 18.0;
  static const double card = 14.0;
  static const double menu = 12.0;
  static const double cardInner = 10.0;
  static const double control = 10.0;
  static const double small = 8.0;
  static const double badge = 6.0;
  static const double pill = 999.0;
}

/// macOS type scale (points). Body is 13, as in AppKit.
abstract final class GlassType {
  static const double micro = 10.0;
  static const double caption = 11.0;
  static const double callout = 12.0;
  static const double body = 13.0;
  static const double title = 15.0;
  static const double headline = 17.0;
  static const double display = 22.0;
}

/// Interaction motion. Ambient loops (shimmer, breathing, spin) keep their own
/// periods next to the animation they drive.
abstract final class GlassMotion {
  /// True when the system asks for reduced motion; set by `MotionScope`.
  static bool reduced = false;

  /// Hover and press feedback.
  static Duration get fast =>
      reduced ? Duration.zero : const Duration(milliseconds: 120);

  /// Selection and state changes.
  static Duration get base =>
      reduced ? Duration.zero : const Duration(milliseconds: 180);

  /// Surfaces entering or leaving.
  static Duration get slow =>
      reduced ? Duration.zero : const Duration(milliseconds: 240);

  static const Curve standard = Curves.easeOutCubic;

  /// Fluid Apple-style spring overshoot for scale and slide transforms.
  static const Curve spring = Cubic(0.22, 1.16, 0.36, 1.0);
  static const Curve exit = Curves.easeInCubic;

  static const double pressScale = 0.955;
}

/// Control metrics shared by toolbar pills, chips and icon buttons.
abstract final class GlassControl {
  static const double height = 32.0;
  static const double chipHeight = 26.0;
  static const double hairline = 0.75;
}

/// Shadow tiers. Pass the palette's `cardShadow` so light and dark stay tuned.
abstract final class GlassElevation {
  /// Grid cards: resting, or lifted on hover.
  static List<BoxShadow> card(Color shadow, {bool lifted = false}) =>
      <BoxShadow>[
        BoxShadow(
          color: shadow.withValues(alpha: lifted ? 0.52 : 0.21),
          blurRadius: lifted ? 22 : 10,
          offset: Offset(0, lifted ? 10 : 3),
        ),
      ];

  /// Toasts and other small floating layers.
  static const List<BoxShadow> floating = <BoxShadow>[
    BoxShadow(color: Color(0x59000000), blurRadius: 16, offset: Offset(0, 6)),
  ];

  /// Accent glow under a hovered prominent control.
  static List<BoxShadow> glow(Color accent) => <BoxShadow>[
    BoxShadow(
      color: accent.withValues(alpha: 0.32),
      blurRadius: 12,
      offset: const Offset(0, 3),
    ),
  ];
}

/// Colours drawn over thumbnails and video frames. Media is dark-agnostic, so
/// these do not flip with the theme.
abstract final class GlassMedia {
  /// Badges and labels that must read over any frame.
  static const Color scrimStrong = Color(0xB3000000); // 70%
  /// Duration, resolution and progress chips.
  static const Color scrim = Color(0x8A000000); // 54%
  /// Gradients and dimming behind hover controls.
  static const Color scrimSoft = Color(0x52000000); // 32%
  /// Inner shade and subtle vignettes.
  static const Color scrimFaint = Color(0x29000000); // 16%
  static const Color onMedia = Color(0xFFFFFFFF);
  static const Color onMediaSecondary = Color(0xC7FFFFFF); // 78%
  /// Hairline around chips sitting on media.
  static const Color hairline = Color(0x33FFFFFF); // 20%
  /// Opaque backdrop behind letterboxed or pillarboxed frames.
  static const Color matte = Color(0xFF0B0C0E);

  /// Specular highlight on media.
  static const Color highlight = Color(0x3DFFFFFF); // 24%
}

/// Display density: grid card meta height, grid gaps and list rows.
enum GlassDensity {
  comfortable(
    metaHeight: 76,
    metaHeightWithPath: 92,
    metaInset: GlassSpace.smPlus,
    titleLines: 2,
    gridSpacing: GlassSpace.mdPlus,
    listRowHeight: 36,
  ),
  compact(
    metaHeight: 56,
    metaHeightWithPath: 72,
    metaInset: GlassSpace.sm,
    titleLines: 1,
    gridSpacing: GlassSpace.sm,
    listRowHeight: 28,
  );

  const GlassDensity({
    required this.metaHeight,
    required this.metaHeightWithPath,
    required this.metaInset,
    required this.titleLines,
    required this.gridSpacing,
    required this.listRowHeight,
  });

  /// Card height below the thumbnail, without and with the folder path line.
  final double metaHeight;
  final double metaHeightWithPath;

  /// Vertical padding inside the card's meta area.
  final double metaInset;
  final int titleLines;
  final double gridSpacing;
  final double listRowHeight;
}
