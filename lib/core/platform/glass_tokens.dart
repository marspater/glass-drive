import 'dart:math' as math;
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import 'host_platform_bridge.dart';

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

/// Computes the WCAG 2.1 contrast ratio between two opaque colors (1.0 to 21.0).
double wcagContrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = math.max(la, lb);
  final darker = math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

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
  static const double section = 20.0;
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
  static const double control = 10.0;
  static const double small = 8.0;
  static const double badge = 6.0;
  static const double pill = 999.0;

  /// Concentric inner radius for a child inset by [inset] inside an [outer]
  /// rounded surface: `max(badge, outer - inset)` (pills remain pills).
  static double inner(double outer, double inset) =>
      outer >= pill ? pill : math.max(badge, outer - inset);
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

  /// Letter spacing of the resolution badge and of media chips.
  static const double badgeTracking = 0.25;
  static const double chipTracking = 0.15;

  /// Line height of multi-line body copy and caption detail.
  static const double lineBody = 1.35;

  /// Line height of dense one-or-two-line labels, such as toast messages.
  static const double lineTight = 1.32;

  /// Line height of a centred lede under a title, where the copy breathes.
  static const double lineAiry = 1.4;
}

/// Interaction motion. Ambient loops (shimmer, breathing, spin) use
/// [GlassAmbientMotion].
///
/// Transforms (scale, slide) use springs so they overshoot and settle;
/// colour, opacity and size use [standard], which cannot leave its range.
abstract final class GlassMotion {
  /// The interaction durations at full motion. `GlassEnvironment` resolves
  /// them against Reduce Motion and hands them down as `GlassMotionData`.
  static const Duration fastDuration = Duration(milliseconds: 140);
  static const Duration baseDuration = Duration(milliseconds: 220);
  static const Duration slowDuration = Duration(milliseconds: 320);
  static const Duration surfaceDuration = Duration(milliseconds: 560);

  // There is no process-wide Reduce Motion flag: `GlassEnvironment.motionOf`
  // resolves these against the platform preference, once, above MaterialApp.

  static const Curve standard = Curves.easeOutCubic;

  /// Bouncy spring for scale and slide transforms: overshoots, then settles.
  static const Curve spring = SpringCurve(bounce: 0.42);

  /// The same spring with a gentler overshoot, for large panels.
  static const Curve springSoft = SpringCurve(bounce: 0.32);

  /// Opacity of a surface entering over [surface]: done before the bounce.
  static const Curve surfaceFade = Interval(0.0, 0.45, curve: Curves.easeOut);
  static const Curve exit = Curves.easeInCubic;

  /// Scale a surface grows from as it enters.
  static const double enterScale = 0.86;

  /// Scale a surface shrinks to as it leaves on [exit].
  static const double exitScale = 0.94;

  /// Press scale. 1.0: macOS controls darken rather than shrink, and a scaled
  /// label blurs for the whole spring settle. Icon-only controls take
  /// [pressScaleIcon].
  static const double pressScale = 1.0;

  /// Press scale for icon-only controls, which have no glyphs to blur.
  static const double pressScaleIcon = 0.96;

  /// Share of an exit during which the glass itself fades. The content is
  /// nearly gone by then, so no visible frame paints tint-only glass.
  static const double surfaceExitShare = 0.35;

  /// Opacity of the content inside a glass surface that is entering
  /// ([exiting] false) or leaving. Never above 1: it drives an `Opacity`.
  static double contentOpacity(double t, {required bool exiting}) {
    final value = exiting
        ? exit.flipped.transform(t)
        : surfaceFade.transform(t);
    return value.clamp(0.0, 1.0);
  }

  /// Opacity of the surface itself. Held at 1.0 while entering, because a fade
  /// drops the Liquid Glass shader to its flat tint and pops back to
  /// refraction on the last frame; released only in the closing
  /// [surfaceExitShare] of an exit, when the content has almost gone.
  static double glassOpacity(double content, {required bool exiting}) =>
      exiting ? (content / surfaceExitShare).clamp(0.0, 1.0) : 1.0;

  /// Hover lift of an icon-only control (text would blur when scaled).
  static const double iconHoverScale = 1.08;

  /// Peak of the checkbox tick pop.
  static const double checkPopScale = 1.18;

  /// Vertical slide, as a share of its height, of the HUD entering.
  static const double hudSlideOffset = 0.22;
}

/// Canonical periods and holds for ambient and timed UI motion.
abstract final class GlassAmbientMotion {
  static const Duration shimmer = Duration(milliseconds: 1350);
  static const Duration sheen = Duration(milliseconds: 1450);
  static const Duration spin = Duration(milliseconds: 1100);
  static const Duration pulse = Duration(milliseconds: 2200);
  static const Duration tooltipWait = Duration(milliseconds: 550);
  static const Duration feedbackHold = Duration(milliseconds: 1800);
  static const Duration scrollbarFade = Duration(milliseconds: 1100);

  /// Wait after the last keystroke before a live preview recomputes.
  static const Duration debounce = Duration(milliseconds: 150);

  /// Wait before the open tab session is written back.
  static const Duration tabsSessionDebounce = Duration(milliseconds: 400);

  /// A scroll changes nothing but offsets, so its write waits for the session
  /// to settle: the pauses inside one fling are not places to persist.
  static const Duration tabsSessionSettle = Duration(seconds: 2);

  /// How long an informational toast stays.
  static const Duration toastDwell = Duration(milliseconds: 3400);

  /// How long a toast with an action button stays, so it can be read and used.
  static const Duration toastDwellWithAction = Duration(milliseconds: 6000);

  /// How long an error toast stays before auto-fading so failures do not
  /// accumulate indefinitely on screen.
  static const Duration toastDwellError = Duration(seconds: 9);
}

/// Springs for velocity-carrying animations (`SpringScale`, `GlassPressable`):
/// retargeting mid-flight keeps the motion continuous instead of restarting.
abstract final class GlassSprings {
  /// Finger down: quick, no bounce.
  static final SpringDescription press =
      SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 160),
      );

  /// Finger up: springs back past rest and settles. Tight, as AppKit does it:
  /// the control dips on press and is home again before the click reads.
  static final SpringDescription release =
      SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 320),
        bounce: 0.2,
      );

  /// Hover lift and zoom.
  static final SpringDescription hover =
      SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 380),
        bounce: 0.3,
      );

  /// Toggles, favorite stars, segmented controls, and tab clicks.
  static final SpringDescription snappy =
      SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 300),
        bounce: 0.35,
      );

  /// The favourite heart's pop. Retargeted, never restarted: a second toggle
  /// while it settles keeps the flight it is already in.
  static final SpringDescription favorite =
      SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 320),
        bounce: 0.5,
      );

  /// Peak scale of the favourite heart's pop.
  static const double favoritePeak = 1.3;

  /// The impulse that carries [favorite] to [favoritePeak] from rest: a pop
  /// adds energy, so it overshoots the target rather than approaching it.
  /// Derived from the spring rather than tuned by hand, so changing [favorite]
  /// keeps the peak.
  static double get favoriteKick {
    final spring = favorite;
    final omega = math.sqrt(spring.stiffness / spring.mass);
    final zeta =
        spring.damping / (2 * math.sqrt(spring.stiffness * spring.mass));
    final omegaD = omega * math.sqrt(1 - zeta * zeta);
    // First peak of a kicked spring: solve dx/dt = 0 for t, then invert the
    // amplitude at that time for the velocity that reaches [favoritePeak].
    final peakTime = math.atan(omegaD / (zeta * omega)) / omegaD;
    return (favoritePeak - 1.0) *
        omegaD *
        math.exp(zeta * omega * peakTime) /
        math.sin(omegaD * peakTime);
  }
}

/// A damped spring from 0 to 1 as a [Curve], for transforms driven by a
/// fixed-length animation. The whole settle fits the animation's duration,
/// so longer durations read as a softer spring. [bounce] 0 is critically
/// damped; higher values overshoot more.
class SpringCurve extends Curve {
  const SpringCurve({this.bounce = 0.3}) : assert(bounce >= 0 && bounce < 0.95);

  final double bounce;

  @override
  double transformInternal(double t) {
    final zeta = 1.0 - bounce;
    // Natural frequency 1; the envelope has decayed to 0.1% at t = 1.
    final tau = t * 6.9 / zeta;
    final decay = math.exp(-zeta * tau);
    if (bounce == 0) return 1.0 - decay * (1.0 + tau);
    final wd = math.sqrt(1.0 - zeta * zeta);
    return 1.0 - decay * (math.cos(wd * tau) + zeta / wd * math.sin(wd * tau));
  }
}

/// Control metrics and border widths shared across all interactive controls.
abstract final class GlassControl {
  static const double height = 32.0;
  static const double chipHeight = 26.0;

  /// One physical pixel at 1x, for code that has no device pixel ratio: the
  /// material spec's border, and the fallback when the ratio is unusable.
  /// Widgets take `GlassEnvironment.hairlineOf(context)` instead.
  static const double hairline = 1.0;

  /// One physical pixel in logical points for [devicePixelRatio] (falls back to
  /// [hairline] for non-positive or non-finite values).
  static double hairlineForDpr(double devicePixelRatio) {
    if (!devicePixelRatio.isFinite || devicePixelRatio <= 0) {
      return hairline;
    }
    return 1.0 / devicePixelRatio;
  }

  /// One physical pixel in logical points for [context]'s device pixel ratio.
  static double hairlineOf(BuildContext context) =>
      hairlineForDpr(MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0);

  static const double borderHover = 1.0;
  static const double focusedField = 1.8;

  /// Hover border width for [context]: two physical pixels, which is thicker
  /// than the one-pixel [hairlineOf] at every scale. At 1× it is the two
  /// points a width change needs to show at all.
  static double borderHoverOf(BuildContext context) {
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    if (!dpr.isFinite || dpr <= 0) return borderHover;
    return 2.0 / dpr;
  }

  static const double focusRing = 2.0;

  /// Minimum interactive hit area for compact macOS desktop chrome (meets
  /// WCAG 2.2 SC 2.5.8 AA 24×24pt pointer target minimum).
  static const double minHitTarget = 24.0;

  /// Opt-in 44×44pt hit area for controls targeting HIG / WCAG 2.5.5 comfort
  /// benchmarks without inflating visual chip chrome.
  static const double minExpandedHitTarget = 44.0;
  static const double minIconTarget = 26.0;

  /// One command-palette row: a label plus an optional subtitle. The list
  /// paints at this extent and the keyboard scroll math moves by it, so the
  /// highlight never drifts away from the row it selects.
  static const double paletteRowHeight = 56.0;

  /// Inner separator stroke of the dual-tone focus ring, and the insets of
  /// its outer and inner strokes from the control edge.
  static const double focusRingSeparator = 1.25;
  static const double focusRingOuterInset = 1.0;
  static const double focusRingInnerInset = 2.5;

  /// How far an outside focus ring sits beyond an accent-filled control:
  /// the halo hugs the edge and the accent ring sits beyond it.
  static const double focusRingOutset = 3.25;

  /// Opacity of a real action that is currently unavailable.
  static const double disabledOpacity = 0.45;

  /// Glyph sizes inside pills: toolbar height and chip height.
  static const double pillIcon = 14.5;
  static const double chipIcon = 12.5;

  /// Free-standing glyph sizes, smallest to largest.
  static const double iconBadge = 10.5;
  static const double iconTiny = 11.0;
  static const double iconMicro = 12.0;
  static const double iconCaption = 13.0;
  static const double iconSmall = 14.0;
  static const double iconBody = 15.0;
  static const double iconLarge = 16.0;
  static const double iconRow = 18.0;
  static const double iconStar = 22.0;
  static const double iconPlaceholder = 28.0;
  static const double iconEmptyState = 30.0;

  /// Glyph inside a 40pt empty-state mark.
  static const double iconEmptyStateLarge = 40.0;
  static const double iconPreview = 44.0;

  /// Colour-label swatches and the tab close glyph.
  static const double swatch = 20.0;

  /// Status and colour-label dots; the pulse ring and its box.
  static const double dot = 7.0;
  static const double pulseDot = 8.0;
  static const double pulseDotBox = 12.0;

  /// Square buttons over media and in the preview header.
  static const double mediaButton = 28.0;
  static const double previewButton = 30.0;

  /// Round play glyph over a video thumbnail.
  static const double playGlyph = 46.0;
  static const double playGlyphIcon = 25.0;
  static const double webGlyphIcon = 19.0;

  /// Label column of the preview panel's metadata rows.
  static const double previewLabelColumn = 88.0;

  /// Panel resize handles: hit strip, grip length and grip thickness.
  static const double resizeHandleWidth = 8.0;
  static const double resizeGripLength = 56.0;
  static const double resizeGrip = 2.0;
  static const double resizeGripActive = 3.0;

  /// Width steps of a resize handle: arrow keys and VoiceOver.
  static const double resizeKeyStep = 12.0;
  static const double resizeAccessibilityStep = 16.0;

  /// Folder list kept visible in the sidebar when large text grows the
  /// footer; clamped to half the space when even that does not fit.
  static const double sidebarListMinHeight = 96.0;

  /// Browser tab pills share one width; longer titles end in an ellipsis.
  static const double tabWidth = 160.0;

  /// Horizontal gap between a tab pill and the bar's edge, and between two
  /// pills. Small, so the pill's corner nests into the bar's corner.
  static const double tabInset = GlassSpace.xxs;

  /// Vertical gap between a tab pill and the bar. Zero: a tab is a slice of
  /// the bar, top edge to bottom edge.
  static const double tabInsetVertical = 0.0;

  /// Activity HUD card width.
  static const double hudMaxWidth = 384.0;

  /// List view column widths.
  static const double listKindColumn = 72.0;
  static const double listSizeColumn = 88.0;
  static const double listModifiedColumn = 120.0;

  /// Toolbar search capsule widths at rest and focused, narrowest window
  /// first; the toolbar picks one by its content width.
  static const ({
    double tiny,
    double narrow,
    double small,
    double compact,
    double tight,
    double wide,
  })
  searchWidth = (
    tiny: 52.0,
    narrow: 72.0,
    small: 86.0,
    compact: 112.0,
    tight: 140.0,
    wide: 172.0,
  );
  static const ({
    double tiny,
    double narrow,
    double small,
    double compact,
    double tight,
    double wide,
  })
  searchFocusedWidth = (
    tiny: 60.0,
    narrow: 84.0,
    small: 98.0,
    compact: 128.0,
    tight: 158.0,
    wide: 200.0,
  );

  /// Toolbar content widths below which the search capsule steps down.
  static const double searchTinyBreakpoint = 280.0;
  static const double searchNarrowBreakpoint = 420.0;

  /// Toolbar content width the view toggle needs.
  static const double viewToggleBreakpoint = 210.0;

  /// Thumbnail-size slider widths: ultra-compact, tight, wide toolbar.
  static const double sliderCompact = 42.0;
  static const double sliderTight = 52.0;
  static const double sliderWide = 72.0;

  static const double checkboxSize = 18.0;
  static const double checkboxGlyph = 13.0;

  /// Switch track and the inset of its thumb.
  static const double switchWidth = 32.0;
  static const double switchHeight = 18.0;
  static const double switchThumbInset = 2.0;

  static const double progressBarHeight = 4.5;

  /// Backdrop blur behind a modal scrim.
  static const double scrimBlurSigma = 8.0;

  /// Slider track, thumb radius, thumb shadow and focus/press halo radius.
  static const double sliderTrack = 3.0;
  static const double sliderThumbRadius = 6.5;
  static const double sliderThumbElevation = 2.0;
  static const double sliderOverlayRadius = 12.0;

  /// Stroke and box of a small inline activity spinner.
  static const double spinnerStroke = 1.6;
  static const double spinnerSize = 11.0;

  /// Fixed widths of dialog control columns: Bulk Rename's number sub-fields,
  /// Smart Folder's field and operator menus, and Choose Thumbnail's frame
  /// preview beside its quality card.
  static const double numberFieldWidth = 82.0;
  static const double ruleFieldWidth = 142.0;
  static const double ruleOperatorWidth = 152.0;
  static const double thumbnailPreviewWidth = 216.0;

  /// Widest an empty-state callout grows inside the gallery or duplicates view.
  static const double emptyStateMaxWidth = 380.0;

  /// Search popover bounds and max width of each recent-search chip.
  static const double searchPopoverMinWidth = 280.0;
  static const double searchPopoverMaxWidth = 480.0;
  static const double searchRecentChipMaxWidth = 200.0;

  /// Room a scroll tail leaves below the empty gallery state for the HUD.
  static const double emptyStateHudClearance = 112.0;
}

/// Sheet sizes. Each sheet keeps the geometry it shipped with, so routing
/// them through these tokens moves nothing on screen.
abstract final class GlassSheet {
  /// Move To: the narrow prompt.
  static const Size prompt = Size(420, 520);

  /// Share.
  static const Size sharing = Size(460, 600);

  /// Duplicates review.
  static const Size duplicates = Size(480, 500);

  /// Task centre panel.
  static const Size tasks = Size(520, 560);

  /// Custom thumbnail picker, square.
  static const Size thumbnail = Size(580, 580);

  /// Smart Folders editor.
  static const Size smartFolder = Size(680, 640);

  /// Conflict review.
  static const Size conflictReview = Size(720, 680);

  /// Settings, the tallest.
  static const Size settings = Size(740, 740);

  /// Bulk rename: the widest.
  static const Size bulkRename = Size(780, 680);

  /// Conflict dialog widths with and without side-by-side comparison.
  static const double conflictCompactWidth = 440;
  static const double conflictComparisonWidth = 580;

  /// Scrolling list inside a sheet (share, duplicates, move to).
  static const double listMaxHeight = 240;

  /// Nested list inside the Settings sheet and its sub-panels.
  static const double shortListMaxHeight = 200;
}

/// Window and chrome breakpoints. Each one names the width at which the shell
/// changes how it arranges itself, so narrow windows degrade by rule instead of
/// by truncation.
abstract final class GlassWindow {
  /// Below this the preview and details panels float over the grid instead of
  /// taking a column of their own: docking them at the minimum width leaves
  /// the grid ~290 pt, below one card.
  static const double panelDockMinWidth = 1200;

  /// Below this the sidebar collapses itself while a side panel is open, so
  /// the grid keeps a card column instead of losing both.
  static const double sidebarAutoCollapseWidth = 1200;

  /// Toolbar ladder, measured on the toolbar's own content width.
  static const double toolbarPreviewToggleWidth = 260;
  static const double toolbarSyncButtonWidth = 320;
  static const double toolbarSortButtonWidth = 380;
  static const double toolbarNarrowWidth = 540;
  static const double toolbarHistoryWidth = 600;
  static const double toolbarUltraCompactWidth = 740;
  static const double toolbarFoldersFirstToggleWidth = 760;
  static const double toolbarCompactWidth = 960;
  static const double toolbarTightWidth = 1140;
  static const double toolbarRecursiveLabelWidth = 1240;
  static const double toolbarFoldersFirstLabelWidth = 1280;

  /// Narrowest the search field itself may get before the capsule drops its
  /// leading glyph, so a query never renders into a 9 pt sliver.
  static const double searchFieldMinWidth = 56;
}

/// Command palette metrics.
abstract final class GlassPalette {
  /// Height of one result row, and the extent the list scrolls by.
  static const double itemExtent = 44;

  /// Width bounds of the command palette.
  static const double minWidth = 320;
  static const double maxWidth = 580;

  /// Tallest the palette grows before it scrolls.
  static const double maxHeight = 460;
}

/// Overlay scrollbar metrics.
abstract final class GlassScrollbar {
  /// Hit strip width; the visible thumb narrows inside it.
  static const double hitStrip = 14;

  /// Thumb width at rest and while hovered or dragged.
  static const double thumbWidth = 5.5;
  static const double thumbWidthExpanded = 8;

  /// Shortest thumb, so a long list keeps a grabbable pill.
  static const double minThumbLength = 34;

  /// Thumb opacity at rest, hovered and while dragged.
  static const double thumbAlpha = 0.22;
  static const double thumbAlphaHover = 0.40;
  static const double thumbAlphaDrag = 0.54;
}

/// Alphas a colour takes in a role, for tints and rims built from a palette
/// or status colour.
abstract final class GlassAlpha {
  /// The canvas-coloured scrim under the floating chrome, top to bottom.
  static const ({double top, double upper, double lower}) chromeScrim = (
    top: 0.96,
    upper: 0.78,
    lower: 0.30,
  );

  /// The accent wash over a drop target.
  static const double dropTargetFill = 0.24;

  /// A status banner or strip: its tint, and its rim (stronger on banners
  /// that ask for an action).
  static const double statusFill = 0.12;
  static const double statusRim = 0.35;
  static const double statusBannerRim = 0.42;
  static const double statusFillHighContrast = 0.22;
  static const double statusRimHighContrast = 0.72;

  /// Fill of an icon tile's rounded plate behind its glyph.
  static const double tileFill = 0.14;

  /// Compact status/diff badge tint and rim (normal and High Contrast).
  static const double badgeFill = 0.14;
  static const double badgeRim = 0.38;
  static const double badgeFillHighContrast = 0.24;
  static const double badgeRimHighContrast = 0.72;

  /// A toast's severity rim: error and warning, info, success.
  static const double toastRimStrong = 0.72;
  static const double toastRimInfo = 0.55;
  static const double toastRimSuccess = 0.45;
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

  /// Selected grid card elevation combining depth shadow and accent halo.
  static List<BoxShadow> cardSelected(Color accent, Color shadow) =>
      <BoxShadow>[
        BoxShadow(
          color: accent.withValues(alpha: 0.24),
          blurRadius: 16,
          offset: const Offset(0, 4),
        ),
        BoxShadow(
          color: shadow.withValues(alpha: 0.26),
          blurRadius: 12,
          offset: const Offset(0, 4),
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

  /// Soft focus ring glow around focused search/input pills.
  static List<BoxShadow> focusGlow(Color accent) => <BoxShadow>[
    BoxShadow(
      color: accent.withValues(alpha: 0.24),
      blurRadius: 12,
      spreadRadius: 0.5,
    ),
  ];

  /// Subtle luminous halo behind status indicator dots.
  static List<BoxShadow> dotGlow(Color color) => <BoxShadow>[
    BoxShadow(color: color.withValues(alpha: 0.45), blurRadius: 6),
  ];
}

/// Single source of truth for Liquid Glass optical, shader, native AppKit,
/// and Impeller/test fallback material parameters.
@immutable
class GlassMaterialSpec {
  const GlassMaterialSpec({
    required this.tintColor,
    required this.tintOpacity,
    required this.blurSigma,
    required this.scatterSigma,
    required this.bevel,
    required this.thickness,
    required this.ior,
    required this.specularAmbient,
    required this.shadowExtent,
    required this.shadowDrop,
    required this.shadowStrength,
    required this.fallbackTintOpacity,
    required this.nativeTintOpacity,
    required this.fallbackBlurSigma,
    required this.borderColor,
    required this.borderWidth,
    required this.shaderEligible,
  });

  final Color tintColor;
  final double tintOpacity;
  final double blurSigma;

  /// Extra scatter the shader adds at the rim, easing to none on the face.
  final double scatterSigma;
  final double bevel;
  final double thickness;
  final double ior;
  final double specularAmbient;
  final double shadowExtent;
  final double shadowDrop;
  final double shadowStrength;
  final double fallbackTintOpacity;

  /// Wash the native AppKit glass view adds over its own material. The
  /// material carries most of the tint, so the wash is a share of
  /// [tintOpacity]; the sidebar shows the bare material.
  final double nativeTintOpacity;
  final double fallbackBlurSigma;
  final Color borderColor;
  final double borderWidth;

  /// Whether this surface may refract with the Liquid Glass shader (or Apple's
  /// native material). False for the content layer ([GlassVariant.sheet],
  /// [GlassVariant.inspector]), which is frost only.
  final bool shaderEligible;

  /// Resolves the canonical material parameters for a glass surface.
  ///
  /// When [highContrast] is true (e.g. `MediaQuery.highContrastOf(context)`),
  /// glass tint opacity is raised to at least `0.90` and the border is
  /// strengthened to `strongHairline` for WCAG legibility.
  static GlassMaterialSpec resolve({
    required GlassVariant variant,
    required Brightness brightness,
    bool elevated = false,
    bool highContrast = false,
    double hairline = GlassControl.hairline,
  }) {
    final isDark = brightness == Brightness.dark;
    final tintBoost = elevated ? 0.06 : 0.0;
    final bevelBoost = elevated ? 2.0 : 0.0;
    final thicknessBoost = elevated ? 2.0 : 0.0;

    final Color tintColor = switch (variant) {
      GlassVariant.sidebar =>
        isDark ? p3Color(0.075, 0.085, 0.112) : p3Color(0.960, 0.968, 0.985),
      GlassVariant.toolbar =>
        isDark ? p3Color(0.085, 0.095, 0.122) : p3Color(0.985, 0.990, 1.0),
      GlassVariant.hud =>
        isDark ? p3Color(0.078, 0.088, 0.115) : p3Color(0.985, 0.990, 1.0),
      GlassVariant.popover || GlassVariant.sheet || GlassVariant.inspector =>
        isDark ? p3Color(0.092, 0.104, 0.134) : p3Color(0.990, 0.994, 1.0),
    };

    final double rawTintOpacity = switch (variant) {
      GlassVariant.toolbar => (isDark ? 0.30 : 0.20) + tintBoost,
      GlassVariant.hud => (isDark ? 0.38 : 0.28) + tintBoost,
      GlassVariant.popover => (isDark ? 0.46 : 0.36) + tintBoost,
      // The content layer reads over busy thumbnails: dense text needs the
      // frost to carry it, so the tint starts where a popover's would end.
      GlassVariant.sheet => isDark ? 0.82 : 0.88,
      GlassVariant.inspector => isDark ? 0.84 : 0.90,
      GlassVariant.sidebar => isDark ? 0.72 : 0.76,
    };

    final double tintOpacity = highContrast
        ? math.max(rawTintOpacity, 0.90).clamp(0.0, 0.98)
        : rawTintOpacity.clamp(0.0, 0.95);

    final double blurSigma = switch (variant) {
      GlassVariant.toolbar => 10.0 + (elevated ? 2.0 : 0.0),
      GlassVariant.hud => 12.0 + (elevated ? 2.0 : 0.0),
      GlassVariant.popover => 14.0 + (elevated ? 2.0 : 0.0),
      GlassVariant.sheet || GlassVariant.inspector => 24.0,
      GlassVariant.sidebar => 22.0,
    };

    // No bevel means no refraction: the frost variants carry the glass.
    final double bevel = switch (variant) {
      GlassVariant.toolbar => 9.0 + bevelBoost,
      GlassVariant.hud => 11.0 + bevelBoost,
      GlassVariant.popover => 13.0 + bevelBoost,
      GlassVariant.sheet || GlassVariant.inspector => 0.0,
      GlassVariant.sidebar => 10.0,
    };

    final double thickness = switch (variant) {
      GlassVariant.toolbar => 20.0 + thicknessBoost,
      GlassVariant.hud => 24.0 + thicknessBoost,
      GlassVariant.popover => 26.0 + thicknessBoost,
      GlassVariant.sheet || GlassVariant.inspector => 0.0,
      GlassVariant.sidebar => 22.0,
    };

    final double rawFallbackTintOpacity = switch (variant) {
      GlassVariant.sidebar => isDark ? 0.68 : 0.82,
      GlassVariant.toolbar => (isDark ? 0.72 : 0.86) + (elevated ? 0.04 : 0.0),
      GlassVariant.hud => (isDark ? 0.76 : 0.88) + (elevated ? 0.04 : 0.0),
      GlassVariant.popover => (isDark ? 0.84 : 0.94) + (elevated ? 0.03 : 0.0),
      GlassVariant.sheet => isDark ? 0.94 : 0.96,
      GlassVariant.inspector => isDark ? 0.88 : 0.94,
    };

    final double fallbackTintOpacity = highContrast
        ? math
              .max(
                rawFallbackTintOpacity,
                variant == GlassVariant.sheet ? 0.97 : 0.94,
              )
              .clamp(0.0, 0.98)
        : rawFallbackTintOpacity.clamp(0.0, 0.97);

    final bool shaderEligible = switch (variant) {
      GlassVariant.sheet || GlassVariant.inspector => false,
      GlassVariant.sidebar ||
      GlassVariant.toolbar ||
      GlassVariant.hud ||
      GlassVariant.popover => true,
    };

    final double nativeTintOpacity = highContrast
        ? tintOpacity
        : (variant == GlassVariant.sidebar || !shaderEligible
              ? 0.0
              : (tintOpacity * 0.42).clamp(0.0, 0.95));

    final double fallbackBlurSigma = switch (variant) {
      GlassVariant.sidebar => 26.0,
      GlassVariant.toolbar => 24.0,
      GlassVariant.hud => 22.0,
      GlassVariant.popover => 28.0,
      GlassVariant.sheet || GlassVariant.inspector => 24.0,
    };

    final Color borderColor = highContrast
        ? (isDark ? p3Color(1.0, 1.0, 1.0, 0.32) : p3Color(0.0, 0.0, 0.0, 0.28))
        : (isDark
              ? p3Color(1.0, 1.0, 1.0, elevated ? 0.175 : 0.12)
              : p3Color(0.0, 0.0, 0.0, elevated ? 0.15 : 0.095));

    return GlassMaterialSpec(
      tintColor: tintColor,
      tintOpacity: tintOpacity,
      blurSigma: blurSigma,
      scatterSigma: 3.0,
      bevel: bevel,
      thickness: thickness,
      ior: 1.45,
      specularAmbient: isDark ? 0.14 : 0.55,
      shadowExtent: elevated ? 30.0 : 26.0,
      shadowDrop: elevated ? 10.0 : 8.0,
      shadowStrength: (isDark ? 0.55 : 0.30) + (elevated ? 0.08 : 0.0),
      fallbackTintOpacity: fallbackTintOpacity,
      nativeTintOpacity: nativeTintOpacity,
      fallbackBlurSigma: fallbackBlurSigma,
      borderColor: borderColor,
      // High contrast keeps a rim twice the standard weight.
      borderWidth: highContrast ? hairline * 2 : hairline,
      shaderEligible: shaderEligible,
    );
  }
}

/// Colours drawn over thumbnails and video frames. Media is dark-agnostic, so
/// these do not flip with the theme.
abstract final class GlassMedia {
  /// Badges and labels that must read over any frame.
  static const Color scrimStrong = Color(0xBD000000); // 74%
  /// Duration, resolution and progress chips (≥6:1 with onMediaSecondary).
  static const Color scrim = Color(0xA6000000); // 65%
  /// Gradients and dimming behind hover controls.
  static const Color scrimSoft = Color(0x52000000); // 32%
  /// Inner shade and subtle vignettes.
  static const Color scrimFaint = Color(0x29000000); // 16%
  static const Color onMedia = Color(0xFFFFFFFF);
  static const Color onMediaSecondary = Color(0xEBFFFFFF); // 92%
  /// Hairline around chips sitting on media.
  static const Color hairline = Color(0x38FFFFFF); // 22%
  /// Opaque backdrop behind letterboxed or pillarboxed frames.
  static const Color matte = Color(0xFF0B0C0E);

  /// Specular highlight on media.
  static const Color highlight = Color(0x3DFFFFFF); // 24%

  /// Ends of the hover highlight line along a thumbnail's top edge.
  static final Color edgeFade = onMedia.withValues(alpha: 0.04);

  /// Middle stop of the play glyph's glass gradient, and its rim.
  static final Color glassMid = onMedia.withValues(alpha: 0.14);
  static final Color glassRim = onMedia.withValues(alpha: 0.58);

  /// Rim of a hovered button over media.
  static final Color hoverRim = onMedia.withValues(alpha: 0.55);

  /// Rim of a hovered colour-label swatch.
  static final Color swatchHoverRim = onMedia.withValues(alpha: 0.7);

  /// Alphas applied to a status colour (heart, 4K gold) over media: the
  /// hovered fill, the set state's rim and the 4K badge rim.
  static const double statusFillAlpha = 0.90;
  static const double statusRimAlpha = 0.72;
  static const double goldRimAlpha = 0.62;
}

/// Canonical macOS Finder-style Display P3 color label swatches.
abstract final class GlassColorLabels {
  static const List<String> names = <String>[
    'red',
    'orange',
    'yellow',
    'green',
    'blue',
    'purple',
    'gray',
  ];

  static final Color red = p3Color(1.0, 0.27, 0.23);
  static final Color orange = p3Color(1.0, 0.58, 0.0);
  static final Color yellow = p3Color(1.0, 0.84, 0.04);
  static final Color green = p3Color(0.20, 0.84, 0.35);
  static final Color blue = p3Color(0.06, 0.52, 1.0);
  static final Color purple = p3Color(0.75, 0.35, 0.95);
  static final Color gray = p3Color(0.56, 0.58, 0.63);

  static Color swatchFor(String? label, {required Color fallback}) {
    return switch (label?.trim().toLowerCase()) {
      'red' => red,
      'orange' => orange,
      'yellow' => yellow,
      'green' => green,
      'blue' => blue,
      'purple' => purple,
      'gray' || 'grey' => gray,
      _ => fallback,
    };
  }

  /// The shape that stands in for [label]'s hue.
  ///
  /// System Settings › Accessibility › Display › Differentiate without colour
  /// exists because a hue is not a cue for everyone, and a colour label is
  /// exactly that: the swatch's only meaning. Each label gets a distinct
  /// silhouette rather than another tint, so the cue survives at icon sizes.
  static IconData? glyphFor(String? label) {
    return switch (label?.trim().toLowerCase()) {
      'red' => Icons.square_rounded,
      'orange' => Icons.change_history_rounded,
      'yellow' => Icons.star_rounded,
      'green' => Icons.circle_rounded,
      'blue' => Icons.pentagon_rounded,
      'purple' => Icons.hexagon_rounded,
      'gray' || 'grey' => Icons.remove_rounded,
      _ => null,
    };
  }

  static String displayName(String label) {
    if (label.isEmpty) return '';
    return label[0].toUpperCase() + label.substring(1).toLowerCase();
  }
}

/// Deterministic Display P3 palette triplets for Liquid Glass folder art.
abstract final class GlassFolderArtPalette {
  static final List<(Color primary, Color secondary, Color glow)> tones =
      <(Color, Color, Color)>[
        // 0: Cobalt / Teal
        (
          p3Color(0.22, 0.56, 1.0),
          p3Color(0.12, 0.78, 0.62),
          p3Color(0.32, 0.72, 1.0),
        ),
        // 1: Emerald / Azure
        (
          p3Color(0.16, 0.78, 0.56),
          p3Color(0.24, 0.60, 1.0),
          p3Color(0.26, 0.88, 0.66),
        ),
        // 2: Iris / Sapphire
        (
          p3Color(0.56, 0.42, 0.98),
          p3Color(0.24, 0.62, 1.0),
          p3Color(0.68, 0.54, 1.0),
        ),
        // 3: Amber / Coral
        (
          p3Color(0.96, 0.68, 0.18),
          p3Color(0.96, 0.38, 0.32),
          p3Color(1.0, 0.78, 0.32),
        ),
        // 4: Sky / Indigo
        (
          p3Color(0.20, 0.66, 0.94),
          p3Color(0.46, 0.48, 0.96),
          p3Color(0.38, 0.76, 1.0),
        ),
        // 5: Rose / Plum
        (
          p3Color(0.94, 0.34, 0.56),
          p3Color(0.62, 0.26, 0.88),
          p3Color(1.0, 0.50, 0.68),
        ),
        // 6: Mint / Cyan
        (
          p3Color(0.10, 0.82, 0.78),
          p3Color(0.14, 0.58, 0.86),
          p3Color(0.30, 0.92, 0.88),
        ),
        // 7: Ruby / Sunset
        (
          p3Color(0.96, 0.32, 0.34),
          p3Color(0.98, 0.60, 0.22),
          p3Color(1.0, 0.48, 0.46),
        ),
        // 8: Violet / Magenta
        (
          p3Color(0.74, 0.34, 0.98),
          p3Color(0.94, 0.32, 0.68),
          p3Color(0.84, 0.52, 1.0),
        ),
        // 9: Gold / Ochre
        (
          p3Color(0.98, 0.80, 0.20),
          p3Color(0.82, 0.52, 0.16),
          p3Color(1.0, 0.88, 0.42),
        ),
        // 10: Glacier / Steel
        (
          p3Color(0.46, 0.64, 0.84),
          p3Color(0.28, 0.42, 0.66),
          p3Color(0.64, 0.80, 0.96),
        ),
        // 11: Jade / Lime
        (
          p3Color(0.36, 0.82, 0.38),
          p3Color(0.12, 0.68, 0.58),
          p3Color(0.52, 0.92, 0.48),
        ),
      ];

  static final Color darkBaseTop = p3Color(0.06, 0.09, 0.17);
  static final Color darkBaseBottom = p3Color(0.03, 0.045, 0.095);
  static final Color lightBaseTop = p3Color(0.92, 0.95, 0.99);
  static final Color lightBaseBottom = p3Color(0.86, 0.90, 0.97);

  static (Color primary, Color secondary, Color glow) toneFor(int index) =>
      tones[index.abs() % tones.length];

  /// Light and shade the folder art paints over its tones.
  static const Color specular = Color(0xFFFFFFFF);
  static const Color shade = Color(0xFF000000);

  /// Artwork line and emblem: paper on dark tones, ink on light ones.
  static const Color docPaper = Color(0xFFFFFFFF);
  static const Color docInk = Color(0xFF1A2030);

  /// File-type badge and card base tones used by `file_artwork.dart`.
  static const Color fileBadgeDarkBase = Color(0xFF10131C);
  static const Color fileBadgeLightBase = Color(0xFFF6F8FC);
  static const Color fileBadgeInk = Color(0xFF0A0C12);
  static const Color fileCardDarkTop = Color(0xFF1E2433);
  static const Color fileCardDarkBottom = Color(0xFF131722);
  static const Color fileCardLightBottom = Color(0xFFF2F5FA);

  /// [docPaper] on a dark surface, [docInk] on a light one.
  static Color docMarkFor(bool isDark) => isDark ? docPaper : docInk;

  /// Opacities of the folder art layers in dark mode.
  static const FolderArtAlphas dark = (
    baseTopMix: 0.16,
    baseBottomMix: 0.10,
    halo: 0.28,
    sheen: 0.06,
    shadow: 0.34,
    backPrimary: 0.78,
    backSecondary: 0.66,
    flapSpecular: 0.24,
    flapPrimary: 0.34,
    flapSecondary: 0.24,
    rimTop: 0.48,
    rimBottom: 0.10,
    emblem: 0.56,
  );

  /// Opacities of the folder art layers in light mode.
  static const FolderArtAlphas light = (
    baseTopMix: 0.14,
    baseBottomMix: 0.12,
    halo: 0.24,
    sheen: 0.26,
    shadow: 0.14,
    backPrimary: 0.85,
    backSecondary: 0.75,
    flapSpecular: 0.62,
    flapPrimary: 0.26,
    flapSecondary: 0.22,
    rimTop: 0.78,
    rimBottom: 0.24,
    emblem: 0.72,
  );
}

/// Per-layer opacities of the folder art; `*Mix` are lerp amounts of the
/// tone into the base gradient.
typedef FolderArtAlphas = ({
  double baseTopMix,
  double baseBottomMix,
  double halo,
  double sheen,
  double shadow,
  double backPrimary,
  double backSecondary,
  double flapSpecular,
  double flapPrimary,
  double flapSecondary,
  double rimTop,
  double rimBottom,
  double emblem,
});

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
