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
import 'file_list_view.dart' show KeyboardReveal;
import 'glass_controls.dart' show GlassFocusRingPainter;
import 'motion_scope.dart';
import 'thumbnail_image.dart';
import '../../core/platform/glass_environment.dart';

/// Callbacks and metadata driving the unified native macOS folder context menu
/// (shared across grid folder cards, list view folder rows, and sidebar tree).
class FolderMenuSpec {
  const FolderMenuSpec({
    required this.folder,
    required this.hostBridge,
    required this.onOpen,
    this.onSelect,
    this.onOpenInNewTab,
    this.onGetInfo,
    this.useGenericArt = false,
    this.onToggleGenericArt,
    this.onRevealInFinder,
    this.onCopyPath,
    this.onOpenInDriveWeb,
    this.onMoveTo,
    this.onTrash,
    this.selectedCount = 1,
  });

  final SubfolderCard folder;
  final HostPlatformBridge? hostBridge;
  final VoidCallback onOpen;
  final VoidCallback? onSelect;
  final VoidCallback? onOpenInNewTab;
  final VoidCallback? onGetInfo;
  final bool useGenericArt;
  final VoidCallback? onToggleGenericArt;
  final VoidCallback? onRevealInFinder;
  final VoidCallback? onCopyPath;
  final VoidCallback? onOpenInDriveWeb;
  final VoidCallback? onMoveTo;
  final VoidCallback? onTrash;
  final int selectedCount;
}

/// Presents the native macOS folder contextual menu and dispatches the picked
/// action (`Open Folder`, `Open in New Tab`, `Get Info`, `Move to Trash`, etc.).
Future<void> showFolderContextMenu(
  FolderMenuSpec spec,
  Offset globalPosition, {
  required bool Function() isMounted,
}) async {
  spec.onSelect?.call();
  final bridge = spec.hostBridge;
  if (bridge == null) return;

  final folder = spec.folder;
  final many = spec.selectedCount > 1;
  final items = <NativeMenuEntry>[
    const NativeMenuEntry(id: 'open_folder', title: 'Open Folder'),
    if (spec.onOpenInNewTab != null)
      const NativeMenuEntry(id: 'open_in_new_tab', title: 'Open in New Tab'),
    if (spec.onGetInfo != null)
      const NativeMenuEntry(id: 'get_info', title: 'Get Info', shortcut: '⌘I'),
    if (spec.onToggleGenericArt != null) ...<NativeMenuEntry>[
      const NativeMenuEntry.separator(),
      NativeMenuEntry(
        id: 'toggle_generic_art',
        title: spec.useGenericArt
            ? 'Use Thumbnail Mosaic'
            : 'Use Generic Artwork',
      ),
    ],
    const NativeMenuEntry.separator(),
    NativeMenuEntry(
      id: 'reveal_in_finder',
      title: 'Reveal in Finder',
      enabled: folder.relPath.isNotEmpty && spec.onRevealInFinder != null,
    ),
    NativeMenuEntry(
      id: 'copy_path',
      title: 'Copy Path',
      enabled: spec.onCopyPath != null,
    ),
    NativeMenuEntry(
      id: 'open_in_drive_web',
      title: 'Open in Google Drive Web',
      enabled: spec.onOpenInDriveWeb != null,
    ),
    if (spec.onMoveTo != null || spec.onTrash != null)
      const NativeMenuEntry.separator(),
    if (spec.onMoveTo != null)
      NativeMenuEntry(
        id: 'move_to',
        title: many ? 'Move ${spec.selectedCount} Items…' : 'Move to…',
      ),
    if (spec.onTrash != null)
      NativeMenuEntry(
        id: 'trash',
        title: many
            ? 'Move ${spec.selectedCount} Items to Trash'
            : 'Move to Trash',
        shortcut: '⌘⌫',
      ),
  ];

  final actionId = await bridge.showNativeContextMenu(
    position: globalPosition,
    items: items,
  );
  if (!isMounted() || actionId == null) return;

  switch (actionId) {
    case 'open_folder':
      spec.onOpen();
    case 'open_in_new_tab':
      spec.onOpenInNewTab?.call();
    case 'get_info':
      spec.onGetInfo?.call();
    case 'toggle_generic_art':
      spec.onToggleGenericArt?.call();
    case 'reveal_in_finder':
      spec.onRevealInFinder?.call();
    case 'copy_path':
      spec.onCopyPath?.call();
    case 'open_in_drive_web':
      spec.onOpenInDriveWeb?.call();
    case 'move_to':
      spec.onMoveTo?.call();
    case 'trash':
      spec.onTrash?.call();
  }
}

/// Pure GPU-accelerated Flutter subfolder mosaic card (2x2 thumbnail preview).
///
/// Elevated with subtle hover micro-zoom, frosted item count pill, crisp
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
    this.selectedCount = 1,
    this.isFocusedItem = false,
    this.keyboardFocusEpoch = 0,
    this.onSelect,
    this.onFocusSelect,
    this.density = GlassDensity.comfortable,
    this.useGenericArt = false,
    this.onToggleGenericArt,
    this.hostBridge,
    this.onOpenInNewTab,
    this.onGetInfo,
    this.onRevealInFinder,
    this.onCopyPath,
    this.onOpenInDriveWeb,
    this.onMoveTo,
    this.onTrash,
  });

  final SubfolderCard folder;
  final String thumbsDirPath;
  final double targetCardWidth;

  /// Double-click: opens the folder. A click goes to [onSelect].
  final VoidCallback onTap;
  final bool selected;
  final int selectedCount;
  final bool isFocusedItem;
  final int keyboardFocusEpoch;
  final VoidCallback? onSelect;
  final VoidCallback? onFocusSelect;
  final GlassDensity density;

  /// When true, renders on-theme Liquid Glass folder artwork instead of the
  /// video thumbnail mosaic.
  final bool useGenericArt;

  /// Toggles generic Liquid Glass folder artwork for this individual folder.
  final VoidCallback? onToggleGenericArt;
  final HostPlatformBridge? hostBridge;
  final VoidCallback? onOpenInNewTab;
  final VoidCallback? onGetInfo;
  final VoidCallback? onRevealInFinder;
  final VoidCallback? onCopyPath;
  final VoidCallback? onOpenInDriveWeb;
  final VoidCallback? onMoveTo;
  final VoidCallback? onTrash;

  @override
  State<SubfolderMosaicCard> createState() => _SubfolderMosaicCardState();
}

class _SubfolderMosaicCardState extends State<SubfolderMosaicCard> {
  final FocusNode _focusNode = FocusNode();
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  /// Focus that came from Tab or arrows; a click's focus draws no ring.
  bool _keyboardFocused = false;
  bool _focusFromClick = false;
  bool _focusFromNav = false;

  @override
  void initState() {
    super.initState();
    // Arrow navigation to a card outside the cache extent: it mounts later.
    if (KeyboardReveal.claimMount(
      context,
      isFocusedItem: widget.isFocusedItem,
      epoch: widget.keyboardFocusEpoch,
    )) {
      _scheduleReveal();
    }
  }

  @override
  void didUpdateWidget(covariant SubfolderMosaicCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (KeyboardReveal.navigated(
      isFocusedItem: widget.isFocusedItem,
      epoch: widget.keyboardFocusEpoch,
      oldEpoch: oldWidget.keyboardFocusEpoch,
    )) {
      _scheduleReveal();
    }
  }

  void _scheduleReveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.isFocusedItem) return;
      KeyboardReveal.reveal(
        context,
        _focusNode,
        beforeFocus: () => _focusFromNav = true,
      );
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _showNativeContextMenu(Offset globalPosition) =>
      showFolderContextMenu(
        FolderMenuSpec(
          folder: widget.folder,
          hostBridge: widget.hostBridge,
          // Cmd/Shift must not add it to the selection the menu then acts on.
          onSelect: widget.selected
              ? null
              : (widget.onFocusSelect ?? widget.onSelect),
          onOpen: widget.onTap,
          onOpenInNewTab: widget.onOpenInNewTab,
          onGetInfo: widget.onGetInfo,
          useGenericArt: widget.useGenericArt,
          onToggleGenericArt: widget.onToggleGenericArt,
          onRevealInFinder: widget.onRevealInFinder,
          onCopyPath: widget.onCopyPath,
          onOpenInDriveWeb: widget.onOpenInDriveWeb,
          onMoveTo: widget.onMoveTo,
          onTrash: widget.onTrash,
          selectedCount: widget.selected ? widget.selectedCount : 1,
        ),
        globalPosition,
        isMounted: () => mounted,
      );

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final keys = HardwareKeyboard.instance;
    // Space (Quick Look) and ⌘/⌥Return belong to the shell.
    // So does Return on a folder a ⌘-click deselected: it keeps the focus.
    if (!widget.selected ||
        keys.isMetaPressed ||
        keys.isAltPressed ||
        keys.isControlPressed) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      widget.onTap();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final reduced = MotionScope.isReduced(context);
    final previews = widget.folder.previewVideoIds;
    final scale = reduced ? 1.0 : (_pressed ? 0.985 : (_hovered ? 1.018 : 1.0));
    final liftY = reduced ? 0.0 : (_pressed ? 0.0 : (_hovered ? -2.0 : 0.0));
    final countLabel =
        '${formatIntWithCommas(widget.folder.videoCount)} ${widget.folder.videoCount == 1 ? 'item' : 'items'}';

    final isHighlighted = widget.selected;
    final focusRing =
        _keyboardFocused &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    final customActions = <CustomSemanticsAction, VoidCallback>{
      if (widget.onOpenInNewTab != null)
        const CustomSemanticsAction(label: 'Open in New Tab'):
            widget.onOpenInNewTab!,
      if (widget.onGetInfo != null)
        const CustomSemanticsAction(label: 'Get Info'): widget.onGetInfo!,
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
      if (widget.onMoveTo != null)
        const CustomSemanticsAction(label: 'Move to…'): widget.onMoveTo!,
      if (widget.onTrash != null)
        const CustomSemanticsAction(label: 'Move to Trash'): widget.onTrash!,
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
        focusNode: _focusNode,
        onFocusChange: (focused) {
          final keyboard = focused && !_focusFromClick;
          _focusFromClick = false;
          if (_focused != focused || _keyboardFocused != keyboard) {
            setState(() {
              _focused = focused;
              _keyboardFocused = keyboard;
            });
          }
          final fromNav = _focusFromNav;
          _focusFromNav = false;
          if (keyboard && !fromNav) widget.onFocusSelect?.call();
        },
        onKeyEvent: _handleKeyEvent,
        child: ScrollHoverRegion(
          onHoverChanged: (hovered) => setState(() {
            _hovered = hovered;
            if (!hovered) _pressed = false;
          }),
          // Finder-style: a click selects at once (modifiers read on the press),
          // a double-click opens.
          child: Listener(
            onPointerDown: (e) {
              if (e.buttons == kPrimaryButton) {
                if (_focusNode.hasFocus) {
                  if (_keyboardFocused) {
                    setState(() => _keyboardFocused = false);
                  }
                } else {
                  _focusFromClick = true;
                  _focusNode.requestFocus();
                }
                // Ctrl+click is a secondary click on macOS.
                if (HardwareKeyboard.instance.isControlPressed) {
                  unawaited(_showNativeContextMenu(e.position));
                  return;
                }
                widget.onSelect?.call();
              }
            },
            child: GestureDetector(
              excludeFromSemantics: true,
              onTapDown: (_) => setState(() => _pressed = true),
              onTapUp: (_) => setState(() => _pressed = false),
              onTapCancel: () => setState(() => _pressed = false),
              onDoubleTap: widget.onTap,
              onSecondaryTapDown: (details) =>
                  unawaited(_showNativeContextMenu(details.globalPosition)),
              child: SpringScale(
                scale: scale,
                spring: _pressed ? GlassSprings.press : GlassSprings.release,
                child: AnimatedContainer(
                  duration: GlassEnvironment.motionOf(context).base,
                  curve: GlassMotion.standard,
                  transform: Matrix4.translationValues(0, liftY, 0),
                  decoration: ShapeDecoration(
                    color: _hovered
                        ? palette.cardHoverSurface
                        : palette.cardSurface,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: BorderRadius.circular(GlassRadii.card),
                    ),
                    shadows: isHighlighted
                        ? GlassElevation.cardSelected(
                            palette.accent,
                            palette.cardShadow,
                          )
                        : GlassElevation.card(
                            palette.cardShadow,
                            lifted: _hovered,
                          ),
                  ),
                  // Painted over the content: a border in [decoration] would
                  // become padding and shift it.
                  foregroundDecoration: ShapeDecoration(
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
                        width: isHighlighted
                            ? GlassControl.focusRing
                            : (_hovered
                                  ? GlassControl.borderHover
                                  : GlassEnvironment.hairlineOf(context)),
                      ),
                    ),
                  ),
                  child: ExcludeSemantics(
                    child: CustomPaint(
                      // Keyboard focus only; selection has its own border and shadow.
                      foregroundPainter: focusRing
                          ? GlassFocusRingPainter(
                              accent: palette.accent,
                              contrastHalo: palette.focusHalo(
                                highContrast:
                                    MediaQuery.maybeHighContrastOf(context) ??
                                    false,
                              ),
                              borderRadius:
                                  GlassRadii.card -
                                  GlassEnvironment.hairlineOf(context),
                            )
                          : null,
                      child: ClipRSuperellipse(
                        borderRadius: BorderRadius.circular(GlassRadii.card),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            AspectRatio(
                              aspectRatio: 16 / 9,
                              child: Stack(
                                fit: StackFit.expand,
                                children: <Widget>[
                                  SpringScale(
                                    scale: (!reduced && _hovered) ? 1.05 : 1.0,
                                    child: widget.useGenericArt
                                        ? LiquidGlassFolderArt(
                                            key: Key(
                                              'folder_generic_art_${widget.folder.id}',
                                            ),
                                            seed:
                                                widget.folder.name.hashCode ^
                                                widget.folder.id.hashCode,
                                            folderName: widget.folder.name,
                                            palette: palette,
                                          )
                                        : FolderPreviewMosaic(
                                            previews: previews,
                                            thumbsDirPath: widget.thumbsDirPath,
                                            tileWidth: previews.length <= 1
                                                ? widget.targetCardWidth
                                                : widget.targetCardWidth / 2,
                                            palette: palette,
                                          ),
                                  ),
                                  // Frosted item count pill overlaid bottom-right.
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
                                          width: GlassEnvironment.hairlineOf(
                                            context,
                                          ),
                                        ),
                                      ),
                                      child: Text(
                                        countLabel,
                                        style: GlassText.micro(
                                          color: GlassMedia.onMedia,
                                          tabular: true,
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
                                                GlassMedia.edgeFade,
                                                GlassMedia.highlight,
                                                GlassMedia.edgeFade,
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
                                      size: GlassControl.iconBody,
                                      color: _hovered || isHighlighted
                                          ? palette.accentText
                                          : palette.textSecondary,
                                    ),
                                    const SizedBox(width: GlassSpace.sm),
                                    Expanded(
                                      child: Tooltip(
                                        message: widget.folder.name,
                                        waitDuration:
                                            GlassAmbientMotion.tooltipWait,
                                        child: Text(
                                          widget.folder.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: GlassText.bodyStrong(
                                            color: palette.textPrimary,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: GlassSpace.xs),
                                    Icon(
                                      Icons.chevron_right_rounded,
                                      size: GlassControl.iconBody,
                                      color: _hovered || isHighlighted
                                          ? palette.accentText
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
      ),
    );
  }
}

/// Reusable 1/2/4-tile folder thumbnail mosaic used by both grid cards and the
/// `Folder details` inspector panel.
class FolderPreviewMosaic extends StatelessWidget {
  const FolderPreviewMosaic({
    super.key,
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
            size: GlassControl.iconPlaceholder,
            color: palette.placeholderGlyph,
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

/// Geometric emblem motif painted on the frosted front flap of
/// [LiquidGlassFolderArt].
enum FolderArtMotif {
  prism,
  playLens,
  stackedLayers,
  diamondSpark,
  apertureRings,
  documentSheet,
}

/// On-theme Display P3 Liquid Glass folder artwork used when generic folder
/// artwork is enabled in Settings (or as folder preview art). Pairs 12 Display
/// P3 glass colorways with 6 geometric emblem motifs, layered peeking sheets,
/// and deterministic sheen angles.
class LiquidGlassFolderArt extends StatelessWidget {
  const LiquidGlassFolderArt({
    super.key,
    required this.seed,
    required this.palette,
    this.folderName,
  });

  final int seed;
  final DriveGlassPalette palette;
  final String? folderName;

  static final RegExp _tokenSplit = RegExp(r'[^a-z0-9]+');

  static const Set<String> _videoTokens = <String>{
    'video',
    'videos',
    'film',
    'films',
    'movie',
    'movies',
    'clip',
    'clips',
    'reel',
    'reels',
    'footage',
  };

  static const Set<String> _docTokens = <String>{
    'doc',
    'docs',
    'document',
    'documents',
    'work',
    'note',
    'notes',
    'pdf',
    'pdfs',
    'sheet',
    'sheets',
    'slide',
    'slides',
    'report',
    'reports',
  };

  static const Set<String> _photoTokens = <String>{
    'photo',
    'photos',
    'pic',
    'pics',
    'picture',
    'pictures',
    'cam',
    'camera',
    'shot',
    'shots',
    'img',
    'imgs',
    'image',
    'images',
  };

  static const Set<String> _favTokens = <String>{
    'fav',
    'favs',
    'favorite',
    'favorites',
    'favourite',
    'favourites',
    'best',
    'star',
    'stars',
    'starred',
    'top',
  };

  static const Set<String> _archiveTokens = <String>{
    'archive',
    'archives',
    'archived',
    'backup',
    'backups',
    'old',
    'past',
    'history',
    'historical',
  };

  static FolderArtMotif motifFor({required int seed, String? folderName}) {
    final lower = (folderName ?? '').toLowerCase();
    if (lower.isNotEmpty) {
      final tokens = <String>[
        for (final t in lower.split(_tokenSplit))
          if (t.isNotEmpty) t,
      ];
      if (tokens.any(_videoTokens.contains)) {
        return FolderArtMotif.playLens;
      }
      if (tokens.any(_docTokens.contains)) {
        return FolderArtMotif.documentSheet;
      }
      if (tokens.any(_photoTokens.contains)) {
        return FolderArtMotif.apertureRings;
      }
      if (tokens.any(_favTokens.contains)) {
        return FolderArtMotif.diamondSpark;
      }
      if (tokens.any(_archiveTokens.contains)) {
        return FolderArtMotif.stackedLayers;
      }
    }
    return FolderArtMotif.values[(seed.abs() ~/ 3) %
        FolderArtMotif.values.length];
  }

  @override
  Widget build(BuildContext context) {
    final variantIndex = seed.abs() % GlassFolderArtPalette.tones.length;
    final motif = motifFor(seed: seed, folderName: folderName);
    return CustomPaint(
      painter: _LiquidGlassFolderPainter(
        isDark: palette.isDark,
        accent: palette.accent,
        variantIndex: variantIndex,
        motif: motif,
        sheenVariant: (seed.abs() ~/ 7) % 3,
      ),
    );
  }
}

class _LiquidGlassFolderPainter extends CustomPainter {
  const _LiquidGlassFolderPainter({
    required this.isDark,
    required this.accent,
    required this.variantIndex,
    required this.motif,
    required this.sheenVariant,
  });

  final bool isDark;
  final Color accent;
  final int variantIndex;
  final FolderArtMotif motif;
  final int sheenVariant;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final (primary, secondary, glow) = GlassFolderArtPalette.toneFor(
      variantIndex,
    );

    final a = isDark ? GlassFolderArtPalette.dark : GlassFolderArtPalette.light;
    const specular = GlassFolderArtPalette.specular;

    // 1. Deep Display P3 Liquid Glass backdrop.
    final bgColors = isDark
        ? <Color>[
            Color.lerp(
              GlassFolderArtPalette.darkBaseTop,
              primary,
              a.baseTopMix,
            )!,
            Color.lerp(
              GlassFolderArtPalette.darkBaseBottom,
              secondary,
              a.baseBottomMix,
            )!,
          ]
        : <Color>[
            Color.lerp(
              GlassFolderArtPalette.lightBaseTop,
              primary,
              a.baseTopMix,
            )!,
            Color.lerp(
              GlassFolderArtPalette.lightBaseBottom,
              secondary,
              a.baseBottomMix,
            )!,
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

    // 2. Soft prism radial halo behind the folder (subtle position variation).
    final haloX = switch (sheenVariant) {
      0 => 0.0,
      1 => -0.14,
      _ => 0.14,
    };
    canvas.drawRect(
      rect,
      Paint()
        ..shader = RadialGradient(
          center: Alignment(haloX, -0.06),
          radius: 0.80,
          colors: <Color>[
            glow.withValues(alpha: a.halo),
            Colors.transparent,
          ],
        ).createShader(rect),
    );

    // 3. Subtle refractive glass sheen across the canvas (3 angle variants).
    final sheenPath = switch (sheenVariant) {
      1 =>
        Path()
          ..moveTo(size.width * 0.44, 0)
          ..lineTo(size.width * 0.88, 0)
          ..lineTo(size.width * 0.64, size.height)
          ..lineTo(size.width * 0.24, size.height)
          ..close(),
      2 =>
        Path()
          ..moveTo(0, size.height * 0.14)
          ..lineTo(size.width, 0)
          ..lineTo(size.width, size.height * 0.36)
          ..lineTo(0, size.height * 0.56)
          ..close(),
      _ =>
        Path()
          ..moveTo(size.width * 0.12, 0)
          ..lineTo(size.width * 0.56, 0)
          ..lineTo(size.width * 0.28, size.height)
          ..lineTo(-size.width * 0.08, size.height)
          ..close(),
    };
    canvas.drawPath(
      sheenPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            specular.withValues(alpha: a.sheen),
            specular.withValues(alpha: 0.0),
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
        ..color = GlassFolderArtPalette.shade.withValues(alpha: a.shadow)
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
            primary.withValues(alpha: a.backPrimary),
            secondary.withValues(alpha: a.backSecondary),
          ],
        ).createShader(backRect),
    );

    // Subtle frosted insert sheet peeking between back plate and front flap.
    final sheetRect = Rect.fromLTWH(
      left + fw * 0.09,
      top + tabH + fh * 0.01,
      fw * 0.82,
      fh * 0.24,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(sheetRect, Radius.circular(r * 0.55)),
      Paint()..color = specular.withValues(alpha: isDark ? 0.18 : 0.62),
    );

    // Front frosted glass flap.
    final flapTop = top + tabH + fh * 0.09;
    final flapRect = Rect.fromLTWH(left, flapTop, fw, fh - (flapTop - top));
    final flapRRect = RRect.fromRectAndRadius(flapRect, Radius.circular(r));
    canvas.drawRRect(
      flapRRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            specular.withValues(alpha: a.flapSpecular),
            primary.withValues(alpha: a.flapPrimary),
            secondary.withValues(alpha: a.flapSecondary),
          ],
        ).createShader(flapRect),
    );

    // Specular rim around front glass flap.
    canvas.drawRRect(
      flapRRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = GlassControl.borderHover
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            specular.withValues(alpha: a.rimTop),
            specular.withValues(alpha: a.rimBottom),
          ],
        ).createShader(flapRect),
    );

    // 5. Geometric crystalline emblem centered on the front flap (6 variants).
    _paintMotif(canvas, flapRect, specular.withValues(alpha: a.emblem));
  }

  void _paintMotif(Canvas canvas, Rect flapRect, Color ink) {
    final cx = flapRect.center.dx;
    final cy = flapRect.center.dy + flapRect.height * 0.03;
    final pr = math.min(flapRect.width, flapRect.height) * 0.26;
    final strokeW = math.max(1.2, pr * 0.16);
    final strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeW
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..color = ink;

    switch (motif) {
      case FolderArtMotif.prism:
        final tri = Path()
          ..moveTo(cx, cy - pr)
          ..lineTo(cx + pr * 0.88, cy + pr * 0.64)
          ..lineTo(cx - pr * 0.88, cy + pr * 0.64)
          ..close();
        canvas.drawPath(tri, strokePaint);
      case FolderArtMotif.playLens:
        canvas.drawCircle(Offset(cx, cy), pr * 0.96, strokePaint);
        final play = Path()
          ..moveTo(cx - pr * 0.26, cy - pr * 0.42)
          ..lineTo(cx + pr * 0.46, cy)
          ..lineTo(cx - pr * 0.26, cy + pr * 0.42)
          ..close();
        canvas.drawPath(play, Paint()..color = ink);
      case FolderArtMotif.stackedLayers:
        final topDia = Path()
          ..moveTo(cx, cy - pr * 0.78)
          ..lineTo(cx + pr * 0.92, cy - pr * 0.24)
          ..lineTo(cx, cy + pr * 0.30)
          ..lineTo(cx - pr * 0.92, cy - pr * 0.24)
          ..close();
        canvas.drawPath(topDia, strokePaint);
        final lowerChev = Path()
          ..moveTo(cx - pr * 0.82, cy + pr * 0.26)
          ..lineTo(cx, cy + pr * 0.76)
          ..lineTo(cx + pr * 0.82, cy + pr * 0.26);
        canvas.drawPath(lowerChev, strokePaint);
      case FolderArtMotif.diamondSpark:
        final star = Path()
          ..moveTo(cx, cy - pr)
          ..quadraticBezierTo(cx, cy, cx + pr, cy)
          ..quadraticBezierTo(cx, cy, cx, cy + pr)
          ..quadraticBezierTo(cx, cy, cx - pr, cy)
          ..quadraticBezierTo(cx, cy, cx, cy - pr)
          ..close();
        canvas.drawPath(star, strokePaint);
      case FolderArtMotif.apertureRings:
        canvas.drawCircle(Offset(cx, cy), pr * 0.92, strokePaint);
        canvas.drawCircle(Offset(cx, cy), pr * 0.44, strokePaint);
      case FolderArtMotif.documentSheet:
        final docRect = RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(cx, cy),
            width: pr * 1.48,
            height: pr * 1.78,
          ),
          Radius.circular(pr * 0.25),
        );
        canvas.drawRRect(docRect, strokePaint);
        canvas.drawLine(
          Offset(cx - pr * 0.38, cy - pr * 0.24),
          Offset(cx + pr * 0.38, cy - pr * 0.24),
          strokePaint,
        );
        canvas.drawLine(
          Offset(cx - pr * 0.38, cy + pr * 0.24),
          Offset(cx + pr * 0.18, cy + pr * 0.24),
          strokePaint,
        );
    }
  }

  @override
  bool shouldRepaint(_LiquidGlassFolderPainter old) =>
      old.isDark != isDark ||
      old.accent != accent ||
      old.variantIndex != variantIndex ||
      old.motif != motif ||
      old.sheenVariant != sheenVariant;
}
