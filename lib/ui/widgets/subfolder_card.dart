import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'thumbnail_image.dart';

/// Pure GPU-accelerated Flutter subfolder mosaic card (2x2 thumbnail preview).
///
/// Elevated with subtle hover micro-zoom, frosted video count pill, crisp
/// concentric borders, specular top rim, native macOS NSMenu right-click
/// context menu, and VoiceOver / keyboard-only navigation — never mounts an
/// AppKitView.
class SubfolderMosaicCard extends StatefulWidget {
  const SubfolderMosaicCard({
    super.key,
    required this.folder,
    required this.thumbsDirPath,
    required this.targetCardWidth,
    required this.onTap,
    this.selected = false,
    this.onSelect,
    this.density = GlassDensity.comfortable,
    this.useGenericArt = false,
    this.onToggleGenericArt,
    this.hostBridge,
    this.onRevealInFinder,
    this.onCopyPath,
    this.onOpenInDriveWeb,
  });

  final SubfolderCard folder;
  final String thumbsDirPath;
  final double targetCardWidth;

  /// Double-click: opens the folder. A click goes to [onSelect].
  final VoidCallback onTap;
  final bool selected;
  final VoidCallback? onSelect;
  final GlassDensity density;

  /// When true, renders on-theme Liquid Glass folder artwork instead of the
  /// video thumbnail mosaic.
  final bool useGenericArt;

  /// Toggles generic Liquid Glass folder artwork for this individual folder.
  final VoidCallback? onToggleGenericArt;

  /// Height below the 16:9 thumbnail: label row plus the density's inset.
  static double metaHeightFor(GlassDensity d) => 22 + 2 * d.metaInset;
  final HostPlatformBridge? hostBridge;
  final VoidCallback? onRevealInFinder;
  final VoidCallback? onCopyPath;
  final VoidCallback? onOpenInDriveWeb;

  @override
  State<SubfolderMosaicCard> createState() => _SubfolderMosaicCardState();
}

class _SubfolderMosaicCardState extends State<SubfolderMosaicCard> {
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  Future<void> _showNativeContextMenu(Offset globalPosition) async {
    final bridge = widget.hostBridge;
    if (bridge == null) return;

    final folder = widget.folder;
    final items = <NativeMenuEntry>[
      const NativeMenuEntry(id: 'open_folder', title: 'Open Folder'),
      if (widget.onToggleGenericArt != null) ...<NativeMenuEntry>[
        const NativeMenuEntry.separator(),
        NativeMenuEntry(
          id: 'toggle_generic_art',
          title: widget.useGenericArt
              ? 'Use Thumbnail Mosaic'
              : 'Use Generic Artwork',
        ),
      ],
      const NativeMenuEntry.separator(),
      NativeMenuEntry(
        id: 'reveal_in_finder',
        title: 'Reveal in Finder',
        enabled: folder.relPath.isNotEmpty && widget.onRevealInFinder != null,
      ),
      NativeMenuEntry(
        id: 'copy_path',
        title: 'Copy Path',
        enabled: widget.onCopyPath != null,
      ),
      NativeMenuEntry(
        id: 'open_in_drive_web',
        title: 'Open in Google Drive Web',
        enabled: widget.onOpenInDriveWeb != null,
      ),
    ];

    final actionId = await bridge.showNativeContextMenu(
      position: globalPosition,
      items: items,
    );
    if (!mounted || actionId == null) return;

    switch (actionId) {
      case 'open_folder':
        widget.onTap();
      case 'toggle_generic_art':
        widget.onToggleGenericArt?.call();
      case 'reveal_in_finder':
        widget.onRevealInFinder?.call();
      case 'copy_path':
        widget.onCopyPath?.call();
      case 'open_in_drive_web':
        widget.onOpenInDriveWeb?.call();
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      widget.onTap();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final previews = widget.folder.previewVideoIds;
    final scale = _pressed ? 0.985 : (_hovered ? 1.018 : 1.0);
    final liftY = _pressed ? 0.0 : (_hovered ? -2.0 : 0.0);
    final countLabel =
        '${formatIntWithCommas(widget.folder.videoCount)} ${widget.folder.videoCount == 1 ? 'video' : 'videos'}';

    final isHighlighted = widget.selected || _focused;
    final customActions = <CustomSemanticsAction, VoidCallback>{
      if (widget.onToggleGenericArt != null)
        CustomSemanticsAction(
          label: widget.useGenericArt
              ? 'Use Thumbnail Mosaic'
              : 'Use Generic Artwork',
        ): widget.onToggleGenericArt!,
      if (widget.onRevealInFinder != null)
        const CustomSemanticsAction(label: 'Reveal in Finder'):
            widget.onRevealInFinder!,
      if (widget.onCopyPath != null)
        const CustomSemanticsAction(label: 'Copy Path'): widget.onCopyPath!,
      if (widget.onOpenInDriveWeb != null)
        const CustomSemanticsAction(label: 'Open in Google Drive Web'):
            widget.onOpenInDriveWeb!,
    };

    return Semantics(
      container: true,
      button: true,
      selected: widget.selected,
      focused: _focused,
      label: 'Folder ${widget.folder.name}, $countLabel',
      hint: 'Double-click or press Enter to open folder, or right-click for folder actions',
      onTap: widget.onTap,
      customSemanticsActions: customActions.isEmpty ? null : customActions,
      child: Focus(
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onKeyEvent: _handleKeyEvent,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() {
            _hovered = false;
            _pressed = false;
          }),
          // Finder-style: a click selects at once (modifiers read on the press),
          // a double-click opens.
          child: Listener(
            onPointerDown: (e) {
              if (e.buttons == kPrimaryButton) widget.onSelect?.call();
            },
            child: GestureDetector(
              onTapDown: (_) => setState(() => _pressed = true),
              onTapUp: (_) => setState(() => _pressed = false),
              onTapCancel: () => setState(() => _pressed = false),
              onDoubleTap: widget.onTap,
              onSecondaryTapDown: (details) =>
                  unawaited(_showNativeContextMenu(details.globalPosition)),
              child: AnimatedScale(
                scale: scale,
                duration: GlassMotion.base,
                curve: _pressed ? GlassMotion.standard : GlassMotion.spring,
                child: AnimatedContainer(
                  duration: GlassMotion.base,
                  curve: GlassMotion.standard,
                  transform: Matrix4.translationValues(0, liftY, 0),
                  decoration: ShapeDecoration(
                    color: _hovered
                        ? palette.cardHoverSurface
                        : palette.cardSurface,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: BorderRadius.circular(GlassRadii.card),
                      side: BorderSide(
                        color: isHighlighted
                            ? palette.accent
                            : (_hovered
                                  ? (palette.isDark
                                        ? palette.specularEdge
                                        : palette.accentBorder)
                                  : palette.hairlineBorder),
                        width: isHighlighted ? 2.0 : (_hovered ? 1.05 : 0.8),
                      ),
                    ),
                    shadows: <BoxShadow>[
                      if (isHighlighted)
                        BoxShadow(
                          color: palette.accent.withValues(alpha: 0.30),
                          blurRadius: 14,
                          spreadRadius: 0.8,
                        ),
                      ...GlassElevation.card(
                        palette.cardShadow,
                        lifted: _hovered,
                      ),
                    ],
                  ),
                  child: ExcludeSemantics(
                    child: ClipPath(
                      clipper: ShapeBorderClipper(
                        shape: RoundedSuperellipseBorder(
                          borderRadius: BorderRadius.circular(
                            GlassRadii.card - 0.8,
                          ),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          AspectRatio(
                            aspectRatio: 16 / 9,
                            child: Stack(
                              fit: StackFit.expand,
                              children: <Widget>[
                                AnimatedScale(
                                  scale: _hovered ? 1.04 : 1.0,
                                  duration: GlassMotion.slow,
                                  curve: GlassMotion.spring,
                                  child: widget.useGenericArt
                                      ? LiquidGlassFolderArt(
                                          key: Key(
                                            'folder_generic_art_${widget.folder.id}',
                                          ),
                                          seed:
                                              widget.folder.name.hashCode ^
                                              widget.folder.id.hashCode,
                                          palette: palette,
                                        )
                                      : _FolderMosaicGrid(
                                          previews: previews,
                                          thumbsDirPath: widget.thumbsDirPath,
                                          tileWidth: previews.length <= 1
                                              ? widget.targetCardWidth
                                              : widget.targetCardWidth / 2,
                                          palette: palette,
                                        ),
                                ),
                                // Frosted video count pill overlaid bottom-right.
                                Positioned(
                                  right: GlassSpace.sm,
                                  bottom: GlassSpace.sm,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: GlassSpace.sm,
                                      vertical: GlassSpace.xxs,
                                    ),
                                    decoration: BoxDecoration(
                                      color: GlassMedia.scrimStrong,
                                      borderRadius: BorderRadius.circular(
                                        GlassRadii.pill,
                                      ),
                                      border: Border.all(
                                        color: GlassMedia.highlight,
                                        width: GlassControl.hairline,
                                      ),
                                    ),
                                    child: Text(
                                      countLabel,
                                      style: DriveGlassTheme.tabularStyle
                                          .copyWith(
                                            fontSize: GlassType.micro,
                                            fontWeight: FontWeight.w600,
                                            color: GlassMedia.onMedia,
                                          ),
                                    ),
                                  ),
                                ),
                                if (_hovered)
                                  IgnorePointer(
                                    child: Align(
                                      alignment: Alignment.topCenter,
                                      child: Container(
                                        height: 1,
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            colors: <Color>[
                                              GlassMedia.onMedia.withValues(
                                                alpha: 0.04,
                                              ),
                                              GlassMedia.highlight,
                                              GlassMedia.onMedia.withValues(
                                                alpha: 0.04,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: GlassSpace.md,
                                vertical: widget.density.metaInset,
                              ),
                              child: Row(
                                children: <Widget>[
                                  Icon(
                                    Icons.folder_rounded,
                                    size: 15,
                                    color: _hovered || isHighlighted
                                        ? palette.accent
                                        : palette.textSecondary,
                                  ),
                                  const SizedBox(width: GlassSpace.sm),
                                  Expanded(
                                    child: Tooltip(
                                      message: widget.folder.name,
                                      waitDuration: const Duration(
                                        milliseconds: 600,
                                      ),
                                      child: Text(
                                        widget.folder.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: GlassType.body,
                                          fontWeight: FontWeight.w600,
                                          letterSpacing: -0.1,
                                          color: palette.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: GlassSpace.xs),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 15,
                                    color: _hovered || isHighlighted
                                        ? palette.accent
                                        : palette.textTertiary,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FolderMosaicGrid extends StatelessWidget {
  const _FolderMosaicGrid({
    required this.previews,
    required this.thumbsDirPath,
    required this.tileWidth,
    required this.palette,
  });

  final List<String> previews;
  final String thumbsDirPath;
  final double tileWidth;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    final gutterColor = palette.wellSurface;

    if (previews.isEmpty) {
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[palette.cardInsetSurface, palette.wellSurface],
          ),
        ),
        child: Center(
          child: Icon(
            Icons.folder_rounded,
            size: 28,
            color: palette.textTertiary.withValues(alpha: 0.65),
          ),
        ),
      );
    }

    if (previews.length == 1) {
      return ThumbnailImage(
        thumbsDirPath: thumbsDirPath,
        videoId: previews[0],
        hasThumb: true,
        targetLogicalWidth: tileWidth,
      );
    }

    Widget buildSlot(int index) {
      if (index < previews.length) {
        return ThumbnailImage(
          thumbsDirPath: thumbsDirPath,
          videoId: previews[index],
          hasThumb: true,
          targetLogicalWidth: tileWidth,
          compact: true,
        );
      }
      return ColoredBox(color: palette.cardInsetSurface);
    }

    if (previews.length == 2) {
      return ColoredBox(
        color: gutterColor,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(child: buildSlot(0)),
            const SizedBox(width: GlassSpace.xxs),
            Expanded(child: buildSlot(1)),
          ],
        ),
      );
    }

    return ColoredBox(
      color: gutterColor,
      child: Column(
        children: <Widget>[
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(child: buildSlot(0)),
                const SizedBox(width: GlassSpace.xxs),
                Expanded(child: buildSlot(1)),
              ],
            ),
          ),
          const SizedBox(height: GlassSpace.xxs),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(child: buildSlot(2)),
                const SizedBox(width: GlassSpace.xxs),
                Expanded(child: buildSlot(3)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// On-theme Display P3 Liquid Glass folder artwork used when generic folder
/// artwork is enabled in Settings. Mirrors [DrivePrismEmblem]'s layered glass
/// facets and specular rims with subtle deterministic accent tinting.
class LiquidGlassFolderArt extends StatelessWidget {
  const LiquidGlassFolderArt({
    super.key,
    required this.seed,
    required this.palette,
  });

  final int seed;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _LiquidGlassFolderPainter(
        isDark: palette.isDark,
        accent: palette.accent,
        variantIndex: seed.abs() % 5,
      ),
    );
  }
}

class _LiquidGlassFolderPainter extends CustomPainter {
  const _LiquidGlassFolderPainter({
    required this.isDark,
    required this.accent,
    required this.variantIndex,
  });

  final bool isDark;
  final Color accent;
  final int variantIndex;

  (Color primary, Color secondary, Color glow) _tones() =>
      switch (variantIndex) {
        0 => (
          p3Color(0.22, 0.56, 1.0),
          p3Color(0.12, 0.78, 0.62),
          p3Color(0.32, 0.72, 1.0),
        ),
        1 => (
          p3Color(0.16, 0.78, 0.56),
          p3Color(0.24, 0.60, 1.0),
          p3Color(0.26, 0.88, 0.66),
        ),
        2 => (
          p3Color(0.56, 0.42, 0.98),
          p3Color(0.24, 0.62, 1.0),
          p3Color(0.68, 0.54, 1.0),
        ),
        3 => (
          p3Color(0.96, 0.68, 0.18),
          p3Color(0.96, 0.38, 0.32),
          p3Color(1.0, 0.78, 0.32),
        ),
        _ => (
          p3Color(0.20, 0.66, 0.94),
          p3Color(0.46, 0.48, 0.96),
          p3Color(0.38, 0.76, 1.0),
        ),
      };

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final (primary, secondary, glow) = _tones();

    // 1. Deep Display P3 Liquid Glass backdrop.
    final bgColors = isDark
        ? <Color>[
            Color.lerp(p3Color(0.06, 0.09, 0.17), primary, 0.16)!,
            Color.lerp(p3Color(0.03, 0.045, 0.095), secondary, 0.10)!,
          ]
        : <Color>[
            Color.lerp(p3Color(0.92, 0.95, 0.99), primary, 0.14)!,
            Color.lerp(p3Color(0.86, 0.90, 0.97), secondary, 0.12)!,
          ];
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: bgColors,
        ).createShader(rect),
    );

    // 2. Soft prism radial halo behind the folder.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(0, -0.05),
          radius: 0.78,
          colors: <Color>[
            glow.withValues(alpha: isDark ? 0.28 : 0.24),
            Colors.transparent,
          ],
        ).createShader(rect),
    );

    // 3. Subtle diagonal refractive glass sheen across the canvas.
    final sheenPath = Path()
      ..moveTo(size.width * 0.12, 0)
      ..lineTo(size.width * 0.56, 0)
      ..lineTo(size.width * 0.28, size.height)
      ..lineTo(-size.width * 0.08, size.height)
      ..close();
    canvas.drawPath(
      sheenPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Colors.white.withValues(alpha: isDark ? 0.06 : 0.26),
            Colors.white.withValues(alpha: 0.0),
          ],
        ).createShader(rect),
    );

    // 4. Layered frosted Liquid Glass folder silhouette.
    final fw = math.min(size.width * 0.44, size.height * 0.74);
    final fh = fw * 0.76;
    final left = (size.width - fw) / 2;
    final top = (size.height - fh) / 2 + size.height * 0.02;
    final r = fw * 0.11;

    // Back folder plate with tab.
    final tabW = fw * 0.40;
    final tabH = fh * 0.17;
    final backPath = Path()
      ..moveTo(left + r, top)
      ..lineTo(left + tabW - r * 0.6, top)
      ..quadraticBezierTo(
        left + tabW,
        top,
        left + tabW + r * 0.45,
        top + tabH * 0.55,
      )
      ..quadraticBezierTo(
        left + tabW + r * 0.85,
        top + tabH,
        left + tabW + r * 1.4,
        top + tabH,
      )
      ..lineTo(left + fw - r, top + tabH)
      ..quadraticBezierTo(left + fw, top + tabH, left + fw, top + tabH + r)
      ..lineTo(left + fw, top + fh - r)
      ..quadraticBezierTo(left + fw, top + fh, left + fw - r, top + fh)
      ..lineTo(left + r, top + fh)
      ..quadraticBezierTo(left, top + fh, left, top + fh - r)
      ..lineTo(left, top + r)
      ..quadraticBezierTo(left, top, left + r, top)
      ..close();

    // Soft drop shadow under folder.
    canvas.drawPath(
      backPath.shift(Offset(0, fh * 0.08)),
      Paint()
        ..color = Colors.black.withValues(alpha: isDark ? 0.34 : 0.14)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, fw * 0.10),
    );

    final backRect = Rect.fromLTWH(left, top, fw, fh);
    canvas.drawPath(
      backPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            primary.withValues(alpha: isDark ? 0.78 : 0.85),
            secondary.withValues(alpha: isDark ? 0.66 : 0.75),
          ],
        ).createShader(backRect),
    );

    // Front frosted glass flap.
    final flapTop = top + tabH + fh * 0.08;
    final flapRect = Rect.fromLTWH(left, flapTop, fw, fh - (flapTop - top));
    final flapRRect = RRect.fromRectAndRadius(flapRect, Radius.circular(r));
    canvas.drawRRect(
      flapRRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark
              ? <Color>[
                  Colors.white.withValues(alpha: 0.24),
                  primary.withValues(alpha: 0.34),
                  secondary.withValues(alpha: 0.24),
                ]
              : <Color>[
                  Colors.white.withValues(alpha: 0.62),
                  primary.withValues(alpha: 0.26),
                  secondary.withValues(alpha: 0.22),
                ],
        ).createShader(flapRect),
    );

    // Specular rim around front glass flap.
    canvas.drawRRect(
      flapRRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Colors.white.withValues(alpha: isDark ? 0.48 : 0.78),
            Colors.white.withValues(alpha: isDark ? 0.10 : 0.24),
          ],
        ).createShader(flapRect),
    );

    // Subtle crystalline prism triangle emblem centered on the front flap.
    final cx = flapRect.center.dx;
    final cy = flapRect.center.dy + flapRect.height * 0.04;
    final pr = math.min(flapRect.width, flapRect.height) * 0.26;
    final tri = Path()
      ..moveTo(cx, cy - pr)
      ..lineTo(cx + pr * 0.88, cy + pr * 0.64)
      ..lineTo(cx - pr * 0.88, cy + pr * 0.64)
      ..close();
    canvas.drawPath(
      tri,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.2, pr * 0.16)
        ..strokeJoin = StrokeJoin.round
        ..color = Colors.white.withValues(alpha: isDark ? 0.56 : 0.72),
    );
  }

  @override
  bool shouldRepaint(_LiquidGlassFolderPainter old) =>
      old.isDark != isDark ||
      old.accent != accent ||
      old.variantIndex != variantIndex;
}
