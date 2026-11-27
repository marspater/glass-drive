import 'dart:async';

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
          cursor: SystemMouseCursors.click,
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
                curve: GlassMotion.standard,
                child: AnimatedContainer(
                  duration: GlassMotion.base,
                  curve: GlassMotion.standard,
                  transform: Matrix4.translationValues(0, liftY, 0),
                  decoration: BoxDecoration(
                    color: _hovered
                        ? palette.cardHoverSurface
                        : palette.cardSurface,
                    borderRadius: BorderRadius.circular(GlassRadii.card),
                    border: Border.all(
                      color: isHighlighted
                          ? palette.accent
                          : (_hovered
                                ? (palette.isDark
                                      ? palette.specularEdge
                                      : palette.accentBorder)
                                : palette.hairlineBorder),
                      width: isHighlighted ? 2.0 : (_hovered ? 1.05 : 0.8),
                    ),
                    boxShadow: <BoxShadow>[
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
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(GlassRadii.card - 0.8),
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
                                  curve: GlassMotion.standard,
                                  child: _FolderMosaicGrid(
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
                                        width: 0.65,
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
