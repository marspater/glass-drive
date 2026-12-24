import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../../core/perf/span_probe.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'file_artwork.dart';
import 'file_list_view.dart' show KeyboardReveal;
import 'glass_controls.dart';
import 'motion_scope.dart';
import 'thumbnail_image.dart';
import '../../core/platform/glass_environment.dart';

/// Pure GPU-accelerated Flutter (Impeller) video/file grid card.
///
/// Features physics-driven hover/press choreography, luminous frosted glass play
/// pill, bottom contrast vignette, Display P3 tiered resolution badges, watched
/// status indicator, highlighted search match spans, concentric macOS accent
/// focus/selection ring, native macOS NSMenu right-click context menu with Open
/// With submenu, drag-out to Finder for mounted files, and full VoiceOver /
/// keyboard-only accessibility.
/// Perf-session variant (`--dart-define=GD_PERF_NO_SHADOW=true`): no card shadows.
const bool _perfNoShadow = bool.fromEnvironment('GD_PERF_NO_SHADOW');

/// Perf-session variant (`--dart-define=GD_PERF_NO_FROST=true`): skips backdrop
/// shader/frost filters so runs can isolate their cost.

const _openInDriveWeb = 'Open in Google Drive Web';

/// What a file's context menu needs. [VideoGridCard] implements it, and the
/// list view builds one per row, so both show the same menu.
class FileMenuSpec {
  const FileMenuSpec({
    required this.video,
    required this.selected,
    required this.selectedCount,
    required this.onSelect,
    required this.onPlay,
    required this.onDownload,
    required this.onQuickLook,
    required this.onRevealInFinder,
    required this.onCopyPath,
    required this.onOpenInDriveWeb,
    this.hostBridge,
    this.onLoadOpenWithApps,
    this.onOpenWithApp,
    this.onGetInfo,
    this.onCopyFile,
    this.onBulkRename,
    this.onChooseThumbnail,
    this.onFixThumbnail,
    this.onMoveTo,
    this.onTrash,
    this.onContextSelect,
    this.selectedItemCount,
    this.selectedVideoCount,
  });

  final DriveFile video;
  final bool selected;
  final int selectedCount;

  /// Selected videos, which Fix Thumbnail acts on; null means [selectedCount].
  final int? selectedVideoCount;

  /// Selected files and folders, which Move and Trash act on; null means
  /// [selectedCount].
  final int? selectedItemCount;
  final VoidCallback onSelect;
  final VoidCallback onPlay;
  final VoidCallback onDownload;
  final VoidCallback onQuickLook;
  final VoidCallback onRevealInFinder;
  final VoidCallback onCopyPath;
  final VoidCallback onOpenInDriveWeb;
  final HostPlatformBridge? hostBridge;
  final Future<List<OpenWithApp>> Function()? onLoadOpenWithApps;
  final ValueChanged<String>? onOpenWithApp;
  final VoidCallback? onGetInfo;
  final VoidCallback? onCopyFile;
  final VoidCallback? onBulkRename;
  final VoidCallback? onChooseThumbnail;
  final VoidCallback? onFixThumbnail;
  final VoidCallback? onMoveTo;
  final VoidCallback? onTrash;

  /// Selects only this item, ignoring held modifiers, before the menu opens
  /// on an unselected one; null uses [onSelect].
  final VoidCallback? onContextSelect;
}

/// Selects the item if needed, shows the native file menu and runs the pick.
Future<void> showFileContextMenu(
  FileMenuSpec widget,
  Offset globalPosition, {
  required bool Function() isMounted,
}) async {
  if (!widget.selected) {
    // Cmd/Shift must not add it to the selection the menu then acts on.
    (widget.onContextSelect ?? widget.onSelect)();
  }
  final bridge = widget.hostBridge;
  if (bridge == null) return;

  final video = widget.video;
  var openWithApps = const <OpenWithApp>[];
  if (widget.onLoadOpenWithApps != null) {
    try {
      openWithApps = await widget.onLoadOpenWithApps!();
    } catch (_) {
      openWithApps = const <OpenWithApp>[];
    }
  }
  if (!isMounted()) return;

  final openLabel = video.isVideo && !video.inMyDrive
      ? _openInDriveWeb
      : 'Open';

  // An unselected item's menu replaced the selection with just this item.
  final count = widget.selected ? widget.selectedCount : 1;
  final many = count > 1;
  final itemCount = widget.selected ? (widget.selectedItemCount ?? count) : 1;
  final ownVideoCount = video.isVideo ? 1 : 0;
  final videoCount = widget.selected
      ? (widget.selectedVideoCount ?? count)
      : ownVideoCount;
  final manyItems = itemCount > 1;
  final items = <NativeMenuEntry>[
    NativeMenuEntry(id: 'open', title: openLabel, shortcut: '⌘O'),
    const NativeMenuEntry(
      id: 'quick_look',
      title: 'Quick Look',
      shortcut: 'Space',
    ),
    const NativeMenuEntry(id: 'get_info', title: 'Get Info', shortcut: '⌘I'),
    if (widget.onChooseThumbnail != null && (video.isVideo || video.isImage))
      const NativeMenuEntry(id: 'choose_thumbnail', title: 'Choose Thumbnail…'),
    if (widget.onFixThumbnail != null && videoCount > 0)
      NativeMenuEntry(
        id: 'fix_thumbnail',
        title: videoCount > 1
            ? 'Fix Thumbnails ($videoCount items)'
            : 'Fix Thumbnail',
      ),
    const NativeMenuEntry.separator(),
    NativeMenuEntry(
      id: 'fast_download',
      title: many
          ? 'Fast Download $count Files to ~/Downloads'
          : 'Fast Download to ~/Downloads',
      enabled: video.inMyDrive,
      shortcut: '⌘D',
    ),
    const NativeMenuEntry.separator(),
    NativeMenuEntry(
      id: 'copy_file',
      title: 'Copy File',
      enabled: video.inMyDrive,
      shortcut: '⌘C',
    ),
    const NativeMenuEntry(id: 'copy_path', title: 'Copy Path'),
    const NativeMenuEntry.separator(),
    NativeMenuEntry(
      id: 'reveal_in_finder',
      title: 'Reveal in Finder',
      enabled: video.inMyDrive,
    ),
    const NativeMenuEntry(id: 'open_in_drive_web', title: _openInDriveWeb),
    if (widget.onBulkRename != null) ...<NativeMenuEntry>[
      const NativeMenuEntry.separator(),
      NativeMenuEntry(
        id: 'bulk_rename',
        title: many ? 'Bulk Rename ($count items)…' : 'Rename…',
      ),
    ],
    if (widget.onMoveTo != null || widget.onTrash != null)
      const NativeMenuEntry.separator(),
    if (widget.onMoveTo != null)
      NativeMenuEntry(
        id: 'move_to',
        title: manyItems ? 'Move $itemCount Items…' : 'Move to…',
      ),
    if (widget.onTrash != null)
      NativeMenuEntry(
        id: 'trash',
        title: manyItems ? 'Move $itemCount Items to Trash' : 'Move to Trash',
        shortcut: '⌘⌫',
      ),
  ];

  final actionId = await bridge.showNativeContextMenu(
    position: globalPosition,
    items: items,
    openWithApps: openWithApps,
  );
  if (!isMounted() || actionId == null) return;

  if (actionId.startsWith('openWith:')) {
    final appPath = actionId.substring('openWith:'.length);
    if (appPath.isNotEmpty) {
      widget.onOpenWithApp?.call(appPath);
    }
    return;
  }

  switch (actionId) {
    case 'open':
      widget.onPlay();
    case 'quick_look':
      widget.onQuickLook();
    case 'choose_thumbnail':
      widget.onChooseThumbnail?.call();
    case 'get_info':
      widget.onGetInfo?.call();
    case 'fast_download':
      widget.onDownload();
    case 'copy_file':
      widget.onCopyFile?.call();
    case 'copy_path':
      widget.onCopyPath();
    case 'reveal_in_finder':
      widget.onRevealInFinder();
    case 'open_in_drive_web':
      widget.onOpenInDriveWeb();
    case 'bulk_rename':
      widget.onBulkRename?.call();
    case 'fix_thumbnail':
      widget.onFixThumbnail?.call();
    case 'move_to':
      widget.onMoveTo?.call();
    case 'trash':
      widget.onTrash?.call();
  }
}

class VideoGridCard extends StatefulWidget implements FileMenuSpec {
  const VideoGridCard({
    super.key,
    required this.video,
    required this.thumbsDirPath,
    required this.targetCardWidth,
    required this.selected,
    required this.showFolderPath,
    this.isFocusedItem = false,
    this.keyboardFocusEpoch = 0,
    this.matchedTerms = const <String>[],
    this.hostBridge,
    this.onLoadOpenWithApps,
    this.onOpenWithApp,
    this.onGetInfo,
    this.onCopyFile,
    this.onStartDrag,
    this.onToggleSelect,
    this.onRangeSelect,
    this.onToggleStar,
    this.onBulkRename,
    this.selectedCount = 1,
    this.selectedItemCount,
    this.selectedVideoCount,
    required this.onPlay,
    required this.onDownload,
    required this.onQuickLook,
    required this.onRevealInFinder,
    required this.onCopyPath,
    required this.onOpenInDriveWeb,
    required this.onSelect,
    this.onFocusSelect,
    this.onChooseThumbnail,
    this.onFixThumbnail,
    this.onMoveTo,
    this.onTrash,
    this.density = GlassDensity.comfortable,
  });

  @override
  final DriveFile video;
  final GlassDensity density;
  final String thumbsDirPath;
  final double targetCardWidth;
  @override
  final bool selected;
  final bool isFocusedItem;
  final int keyboardFocusEpoch;
  final bool showFolderPath;
  final List<String> matchedTerms;
  @override
  final HostPlatformBridge? hostBridge;
  @override
  final Future<List<OpenWithApp>> Function()? onLoadOpenWithApps;
  @override
  final ValueChanged<String>? onOpenWithApp;
  @override
  final VoidCallback? onGetInfo;
  @override
  final VoidCallback? onCopyFile;
  final VoidCallback? onStartDrag;
  final VoidCallback? onToggleSelect;
  final VoidCallback? onRangeSelect;
  final VoidCallback? onToggleStar;
  @override
  final VoidCallback? onBulkRename;
  @override
  final int selectedCount;
  @override
  final int? selectedItemCount;
  @override
  final int? selectedVideoCount;
  @override
  final VoidCallback onPlay;
  @override
  final VoidCallback onDownload;
  @override
  final VoidCallback onQuickLook;
  @override
  final VoidCallback onRevealInFinder;
  @override
  final VoidCallback onCopyPath;
  @override
  final VoidCallback onOpenInDriveWeb;
  @override
  final VoidCallback onSelect;

  /// Selects only this card, ignoring held modifiers; used when focus lands.
  final VoidCallback? onFocusSelect;
  @override
  VoidCallback? get onContextSelect => onFocusSelect;
  @override
  final VoidCallback? onChooseThumbnail;

  /// These three act on the whole selection, which includes this card once
  /// its menu is open. Null hides the entry.
  @override
  final VoidCallback? onFixThumbnail;
  @override
  final VoidCallback? onMoveTo;
  @override
  final VoidCallback? onTrash;

  @override
  State<VideoGridCard> createState() => _VideoGridCardState();
}

class _VideoGridCardState extends State<VideoGridCard> {
  static const double _dragStartDistance = 10.0;

  final FocusNode _focusNode = FocusNode();
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;
  Offset? _pointerDownPosition;
  bool _dragTriggered = false;
  bool _selectedOnPointerDown = false;
  bool _focusFromNav = false;

  /// Focus that came from Tab or arrows; a click's focus draws no ring.
  bool _keyboardFocused = false;
  bool _focusFromClick = false;

  @override
  void initState() {
    super.initState();
    _askForThumbnail();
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
  void didUpdateWidget(VideoGridCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final v = widget.video, old = oldWidget.video;
    if (v.id != old.id || v.thumbStatus != old.thumbStatus) {
      _askForThumbnail();
    }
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
    _doubleClickWindow?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  /// A card built without its JPEG asks for it ahead of the backlog.
  void _askForThumbnail() {
    final v = widget.video;
    if (v.thumbStatus != 'pending' ||
        !(v.isVideo || v.isImage) ||
        ThumbnailImage.hasLanded(v.id)) {
      return;
    }
    // Enqueueing notifies listeners, which must not happen during build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ThumbnailRequests.of(context)?.call(v.id);
    });
  }

  Future<void> _showNativeContextMenu(Offset globalPosition) =>
      showFileContextMenu(widget, globalPosition, isMounted: () => mounted);

  /// Runs while a second press still counts as a double-click.
  Timer? _doubleClickWindow;
  Offset _lastDownPosition = Offset.zero;
  bool _pressOnButton = false;

  /// The second press of a double-click is down: its release opens the file,
  /// unless it became a drag.
  bool _playOnRelease = false;

  void _handlePointerDown(PointerDownEvent event) {
    // The inner listener runs first: this press belongs to a card button.
    if (_pressOnButton) {
      _pressOnButton = false;
      _pointerDownPosition = null;
      return;
    }
    _playOnRelease = false;
    if ((event.buttons & kPrimaryButton) != 0) {
      final keys = HardwareKeyboard.instance;
      final again =
          !keys.isControlPressed &&
          (_doubleClickWindow?.isActive ?? false) &&
          (event.position - _lastDownPosition).distance < kDoubleTapSlop;
      _doubleClickWindow?.cancel();
      _doubleClickWindow = again || keys.isControlPressed
          ? null
          : Timer(kDoubleTapTimeout, () {});
      _lastDownPosition = event.position;
      if (again && !_dragTriggered) {
        _playOnRelease = true;
        _selectedOnPointerDown = true;
        _pointerDownPosition = event.position;
        return;
      }
      _focusFromNav = true;
      if (_focusNode.hasFocus) {
        if (_keyboardFocused) setState(() => _keyboardFocused = false);
      } else {
        _focusFromClick = true;
        _focusNode.requestFocus();
      }
      _pointerDownPosition = event.position;
      _dragTriggered = false;
      // Ctrl+click is a secondary click on macOS, not a selection toggle.
      if (keys.isControlPressed) {
        _pointerDownPosition = null; // this press is a menu, not a drag
        _selectedOnPointerDown = true;
        unawaited(_showNativeContextMenu(event.position));
        return;
      }
      final hasModifier = keys.isShiftPressed || keys.isMetaPressed;
      if (!widget.selected || hasModifier) {
        _selectedOnPointerDown = true;
        widget.onSelect();
      } else {
        _selectedOnPointerDown = false;
      }
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (_dragTriggered || _pointerDownPosition == null) return;
    if ((event.buttons & kPrimaryButton) == 0) return;
    if (!widget.video.inMyDrive || widget.onStartDrag == null) return;

    if ((event.position - _pointerDownPosition!).distance >=
        _dragStartDistance) {
      _dragTriggered = true;
      if (_pressed) {
        setState(() => _pressed = false);
      }
      if (!widget.selected) {
        widget.onSelect();
      }
      widget.onStartDrag!();
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    final play =
        _playOnRelease &&
        !_dragTriggered &&
        (event.position - _lastDownPosition).distance < kDoubleTapTouchSlop;
    _playOnRelease = false;
    if (play) widget.onPlay();
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    _playOnRelease = false;
    _pointerDownPosition = null;
    _dragTriggered = false;
  }

  static final Map<String, RegExp> _highlightRegexCache = <String, RegExp>{};

  static RegExp? _highlightRegexFor(List<String> terms) {
    if (terms.isEmpty) return null;
    final rawKey = terms.join('\u0000');
    final cached = _highlightRegexCache[rawKey];
    if (cached != null) return cached;

    final cleaned = terms
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toSet()
        .toList();
    if (cleaned.isEmpty) return null;

    cleaned.sort((a, b) => b.length.compareTo(a.length));
    final pattern = RegExp(
      cleaned.map(RegExp.escape).join('|'),
      caseSensitive: false,
    );
    if (_highlightRegexCache.length >= 16) {
      _highlightRegexCache.remove(_highlightRegexCache.keys.first);
    }
    _highlightRegexCache[rawKey] = pattern;
    return pattern;
  }

  TextSpan _buildHighlightedSpan({
    required String text,
    required List<String> terms,
    required TextStyle baseStyle,
    required DriveGlassPalette palette,
  }) {
    final pattern = _highlightRegexFor(terms);
    if (pattern == null) {
      return TextSpan(text: text, style: baseStyle);
    }
    final matches = pattern.allMatches(text);
    if (matches.isEmpty) {
      return TextSpan(text: text, style: baseStyle);
    }

    final highlightStyle = baseStyle.copyWith(
      fontWeight: FontWeight.w700,
      color: palette.accentText,
      backgroundColor: palette.accentSoft,
    );

    final spans = <TextSpan>[];
    var cursor = 0;
    for (final m in matches) {
      if (m.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, m.start)));
      }
      spans.add(
        TextSpan(text: text.substring(m.start, m.end), style: highlightStyle),
      );
      cursor = m.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return TextSpan(style: baseStyle, children: spans);
  }

  String _semanticLabel({
    required String resLabel,
    required String duration,
    required String formattedDate,
    required bool watched,
  }) {
    final video = widget.video;
    final parts = <String>[
      video.name,
      if (video.isVideo) 'video' else 'file',
      if (resLabel.isNotEmpty)
        video.isPortrait ? '$resLabel portrait' : resLabel,
      if (duration.isNotEmpty) 'duration $duration',
      video.formattedSize,
      if (formattedDate.isNotEmpty) 'modified $formattedDate',
      if (watched) 'recently watched',
      if (video.starred) 'favorited',
      if (video.rating > 0) 'rated ${video.rating} of 5 stars',
      if (video.colorLabel != null && video.colorLabel!.isNotEmpty)
        'label ${GlassColorLabels.displayName(video.colorLabel!)}',
      if (video.tags.isNotEmpty) 'tags ${video.tags.join(', ')}',
      if (!video.inMyDrive) 'web only',
    ];
    return parts.join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final span = SpanProbe.begin('card.build');
    try {
      return _build(context);
    } finally {
      span?.end();
    }
  }

  Widget _build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final reduced = MotionScope.isReduced(context);
    final video = widget.video;
    final isHighlighted = widget.selected;
    final focusRing =
        _keyboardFocused &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    final showOverlays = _hovered || isHighlighted || focusRing;
    final showStar = video.starred || showOverlays;
    final resLabel = video.isVideo ? video.resolutionLabel : '';
    final duration = video.isVideo ? video.formattedDuration : '';
    final formattedDate = formatIsoDate(video.modifiedTime);
    final watched = video.lastOpened > 0;

    final scale = reduced ? 1.0 : (_pressed ? 0.972 : (_hovered ? 1.022 : 1.0));
    final liftY = reduced ? 0.0 : (_pressed ? 0.0 : (_hovered ? -2.0 : 0.0));
    final metadataLine = formattedDate.isNotEmpty
        ? '${video.formattedSize} · $formattedDate'
        : video.formattedSize;

    final titleStyle = GlassText.bodyMedium(
      color: palette.textPrimary,
      height: 1.28,
    );
    final folderPathStyle = GlassText.caption(color: palette.textTertiary);
    final quickActionRadius = GlassRadii.inner(GlassRadii.card, GlassSpace.sm);

    final customActions = <CustomSemanticsAction, VoidCallback>{
      const CustomSemanticsAction(label: 'Quick Look'): widget.onQuickLook,
      if (widget.onGetInfo != null)
        const CustomSemanticsAction(label: 'Get Info'): widget.onGetInfo!,
      if (video.inMyDrive)
        const CustomSemanticsAction(label: 'Fast Download'): widget.onDownload,
      if (video.inMyDrive && widget.onCopyFile != null)
        const CustomSemanticsAction(label: 'Copy File'): widget.onCopyFile!,
      const CustomSemanticsAction(label: 'Copy Path'): widget.onCopyPath,
      if (video.inMyDrive)
        const CustomSemanticsAction(label: 'Reveal in Finder'):
            widget.onRevealInFinder,
      const CustomSemanticsAction(label: _openInDriveWeb):
          widget.onOpenInDriveWeb,
      if (widget.onToggleStar != null)
        CustomSemanticsAction(
          label: video.starred ? 'Remove from Favorites' : 'Add to Favorites',
        ): widget.onToggleStar!,
      if (widget.onBulkRename != null)
        const CustomSemanticsAction(label: 'Bulk Rename'): widget.onBulkRename!,
    };

    return Semantics(
      container: true,
      button: true,
      selected: widget.selected,
      focused: _focused,
      label: _semanticLabel(
        resLabel: resLabel,
        duration: duration,
        formattedDate: formattedDate,
        watched: watched,
      ),
      hint: 'Double-click or press Enter to open, Space for Quick Look, or right-click for actions',
      onTap: () {
        widget.onSelect();
        widget.onPlay();
      },
      customSemanticsActions: customActions,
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
          if (keyboard && !fromNav) {
            final focusSelect = widget.onFocusSelect;
            final keys = HardwareKeyboard.instance;
            if (focusSelect != null) {
              focusSelect();
            } else if (!widget.selected &&
                !keys.isShiftPressed &&
                !keys.isMetaPressed &&
                !keys.isControlPressed) {
              // onSelect reads live modifiers; Shift-Tab must not range-select.
              widget.onSelect();
            }
          }
        },
        // No own Return/Space: a click focuses the card, and the shell's
        // workspace handler acts on the whole selection (⌘-click sets).
        child: Listener(
          onPointerDown: _handlePointerDown,
          onPointerMove: _handlePointerMove,
          onPointerUp: _handlePointerUp,
          onPointerCancel: _handlePointerCancel,
          child: ScrollHoverRegion(
            onHoverChanged: (hovered) {
              setState(() {
                _hovered = hovered;
                if (!hovered) _pressed = false;
              });
            },
            child: GestureDetector(
              excludeFromSemantics: true,
              onTapDown: (_) => setState(() => _pressed = true),
              onTapUp: (_) => setState(() => _pressed = false),
              onTapCancel: () => setState(() => _pressed = false),
              onTap: () {
                if (!_dragTriggered && !_selectedOnPointerDown) {
                  widget.onSelect();
                }
              },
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
                    shadows: _perfNoShadow
                        ? const <BoxShadow>[]
                        : (isHighlighted
                              ? GlassElevation.cardSelected(
                                  palette.accent,
                                  palette.cardShadow,
                                )
                              : GlassElevation.card(
                                  palette.cardShadow,
                                  lifted: _hovered,
                                )),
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
                                ExcludeSemantics(
                                  child: SpringScale(
                                    scale: (!reduced && _hovered) ? 1.05 : 1.0,
                                    child: video.isVideo || video.isImage
                                        ? ThumbnailImage(
                                            thumbsDirPath: widget.thumbsDirPath,
                                            videoId: video.id,
                                            hasThumb: video.hasThumb,
                                            isPortrait: video.isPortrait,
                                            targetLogicalWidth:
                                                widget.targetCardWidth,
                                          )
                                        // Always mounted: it hears the
                                        // thumbnail land later.
                                        : ThumbnailImage(
                                            thumbsDirPath: widget.thumbsDirPath,
                                            videoId: video.id,
                                            hasThumb: video.hasThumb,
                                            targetLogicalWidth:
                                                widget.targetCardWidth,
                                            fallback: GlassFileArtwork(
                                              key: Key(
                                                'file_glyph_${video.id}',
                                              ),
                                              file: video,
                                              palette: palette,
                                            ),
                                            loadedOverlay: Positioned(
                                              right: GlassSpace.sm,
                                              bottom: GlassSpace.sm,
                                              child: GlassFileTypeBadge(
                                                spec: FileArtworkSpec.resolve(
                                                  mimeType: video.mimeType,
                                                  fileName: video.name,
                                                ),
                                                palette: palette,
                                              ),
                                            ),
                                          ),
                                  ),
                                ),
                                // Gentle bottom vignette for duration & Web Only readability.
                                const IgnorePointer(
                                  child: Align(
                                    alignment: Alignment.bottomCenter,
                                    child: FractionallySizedBox(
                                      heightFactor: 0.45,
                                      widthFactor: 1.0,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                            colors: <Color>[
                                              Colors.transparent,
                                              GlassMedia.scrim,
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                // Top specular hairline highlight on card hover.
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
                                // Luminous frosted glass circular play pill on hover/select.
                                if (video.isVideo)
                                  ExcludeSemantics(
                                    child: IgnorePointer(
                                      child: RevealOnDemand(
                                        shown: showOverlays,
                                        builder: (context, shown) =>
                                            AnimatedOpacity(
                                              opacity: shown ? 1.0 : 0.0,
                                              duration:
                                                  GlassEnvironment.motionOf(
                                                    context,
                                                  ).base,
                                              curve: GlassMotion.standard,
                                              child: DecoratedBox(
                                                decoration: const BoxDecoration(
                                                  color: GlassMedia.scrimFaint,
                                                ),
                                                child: Center(
                                                  child: SpringScale(
                                                    scale: (shown || reduced)
                                                        ? 1.0
                                                        : 0.7,
                                                    spring:
                                                        GlassSprings.release,
                                                    child: _FrostedPlayPill(
                                                      inMyDrive:
                                                          video.inMyDrive,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                      ),
                                    ),
                                  ),
                                // Top-left Display P3 tiered resolution & portrait badge.
                                if (resLabel.isNotEmpty)
                                  Positioned(
                                    top: GlassSpace.sm,
                                    left: GlassSpace.sm,
                                    child: ExcludeSemantics(
                                      child: _ResolutionBadge(
                                        label: resLabel,
                                        portrait: video.isPortrait,
                                        goldColor: palette.badge4kGoldOnMedia,
                                        goldSurface: palette.badge4kSurface,
                                      ),
                                    ),
                                  ),
                                // Bottom-left Web Only pill for shared videos.
                                if (!video.inMyDrive)
                                  const Positioned(
                                    bottom: GlassSpace.sm,
                                    left: GlassSpace.sm,
                                    child: ExcludeSemantics(
                                      child: _TranslucentOverlayPill(
                                        text: 'Web Only',
                                        icon: Icons.public_rounded,
                                      ),
                                    ),
                                  ),
                                // Bottom-right duration pill.
                                if (duration.isNotEmpty)
                                  Positioned(
                                    bottom: GlassSpace.sm,
                                    right: GlassSpace.sm,
                                    child: ExcludeSemantics(
                                      child: _TranslucentOverlayPill(
                                        text: duration,
                                        tabular: true,
                                      ),
                                    ),
                                  ),
                                // Top-right hover quick actions + Favorites heart.
                                Positioned(
                                  top: GlassSpace.sm,
                                  right: GlassSpace.sm,
                                  child: Listener(
                                    onPointerDown: (_) => _pressOnButton = true,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        ExcludeSemantics(
                                          excluding: !showOverlays,
                                          child: RevealOnDemand(
                                            shown: showOverlays,
                                            builder: (context, shown) => AnimatedOpacity(
                                              opacity: shown ? 1.0 : 0.0,
                                              duration:
                                                  GlassEnvironment.motionOf(
                                                    context,
                                                  ).fast,
                                              child: IgnorePointer(
                                                ignoring: !showOverlays,
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: <Widget>[
                                                    if (video
                                                        .inMyDrive) ...<Widget>[
                                                      _CardQuickActionButton(
                                                        key: Key(
                                                          'video_download_${video.id}',
                                                        ),
                                                        semanticLabel:
                                                            widget.selected &&
                                                                widget.selectedCount >
                                                                    1
                                                            ? 'Fast download ${widget.selectedCount} files'
                                                            : 'Fast download ${video.name}',
                                                        tooltip:
                                                            widget.selected &&
                                                                widget.selectedCount >
                                                                    1
                                                            ? 'Fast download ${widget.selectedCount} files to ~/Downloads'
                                                            : 'Fast multi-stream download to ~/Downloads',
                                                        icon: Icons
                                                            .download_rounded,
                                                        accentColor:
                                                            palette.accent,
                                                        borderRadius:
                                                            quickActionRadius,
                                                        onTap:
                                                            widget.onDownload,
                                                      ),
                                                      const SizedBox(
                                                        width:
                                                            GlassSpace.xsPlus,
                                                      ),
                                                    ],
                                                    _CardQuickActionButton(
                                                      key: Key(
                                                        'video_quicklook_${video.id}',
                                                      ),
                                                      semanticLabel:
                                                          'Quick Look ${video.name}',
                                                      tooltip:
                                                          'Quick Look (Space)',
                                                      icon: Icons
                                                          .visibility_outlined,
                                                      accentColor:
                                                          palette.accent,
                                                      borderRadius:
                                                          quickActionRadius,
                                                      onTap: widget.onQuickLook,
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                        if (widget.onToggleStar != null ||
                                            video.starred) ...<Widget>[
                                          if (showOverlays)
                                            const SizedBox(
                                              width: GlassSpace.xsPlus,
                                            ),
                                          ExcludeSemantics(
                                            excluding: !showStar,
                                            child: RevealOnDemand(
                                              shown: showStar,
                                              builder: (context, shown) =>
                                                  AnimatedOpacity(
                                                    opacity: shown ? 1.0 : 0.0,
                                                    duration:
                                                        GlassEnvironment.motionOf(
                                                          context,
                                                        ).fast,
                                                    child: IgnorePointer(
                                                      ignoring: !showStar,
                                                      child: _CardStarButton(
                                                        key: Key(
                                                          'video_star_${video.id}',
                                                        ),
                                                        starred: video.starred,
                                                        videoName: video.name,
                                                        heartColor:
                                                            palette.statusRed,
                                                        borderRadius:
                                                            quickActionRadius,
                                                        onTap:
                                                            widget.onToggleStar,
                                                      ),
                                                    ),
                                                  ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: ExcludeSemantics(
                              child: Padding(
                                padding: EdgeInsets.fromLTRB(
                                  GlassSpace.md,
                                  widget.density.metaInset,
                                  GlassSpace.md,
                                  widget.density.metaInset,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: <Widget>[
                                    Tooltip(
                                      message: video.name,
                                      waitDuration:
                                          GlassAmbientMotion.tooltipWait,
                                      child: Text.rich(
                                        _buildHighlightedSpan(
                                          text: video.name,
                                          terms: widget.matchedTerms,
                                          baseStyle: titleStyle,
                                          palette: palette,
                                        ),
                                        key: Key('video_title_${video.id}'),
                                        maxLines: widget.density.titleLines,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        Row(
                                          children: <Widget>[
                                            if (video.colorLabel != null &&
                                                video
                                                    .colorLabel!
                                                    .isNotEmpty) ...<Widget>[
                                              Tooltip(
                                                message:
                                                    GlassColorLabels.displayName(
                                                      video.colorLabel!,
                                                    ),
                                                child: Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                        right: GlassSpace.xs,
                                                      ),
                                                  child: GlassColorLabelCue(
                                                    key: Key(
                                                      'video_color_label_${video.id}',
                                                    ),
                                                    label: video.colorLabel,
                                                    swatch:
                                                        GlassColorLabels.swatchFor(
                                                          video.colorLabel,
                                                          fallback: palette
                                                              .textTertiary,
                                                        ),
                                                    size: GlassControl.iconTiny,
                                                  ),
                                                ),
                                              ),
                                            ],
                                            if (watched) ...<Widget>[
                                              Tooltip(
                                                message: 'Recently watched',
                                                child: Padding(
                                                  key: Key(
                                                    'video_watched_dot_${video.id}',
                                                  ),
                                                  padding:
                                                      const EdgeInsets.only(
                                                        right: GlassSpace.xs,
                                                      ),
                                                  child: Icon(
                                                    Icons.visibility_rounded,
                                                    size: GlassControl.iconTiny,
                                                    color: palette.accentText,
                                                  ),
                                                ),
                                              ),
                                            ],
                                            Expanded(
                                              child: Text(
                                                metadataLine,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: GlassText.caption(
                                                  color: palette.textSecondary,
                                                  tabular: true,
                                                ),
                                              ),
                                            ),
                                            if (video.rating > 0) ...<Widget>[
                                              const SizedBox(
                                                width: GlassSpace.xs,
                                              ),
                                              Container(
                                                key: Key(
                                                  'video_rating_${video.id}',
                                                ),
                                                // No vertical padding: the badge
                                                // must stay shorter than the
                                                // caption line, or it moves the row.
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal:
                                                          GlassSpace.xsPlus,
                                                    ),
                                                decoration: BoxDecoration(
                                                  color:
                                                      palette.badge4kGoldFill,
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                        GlassRadii.badge,
                                                      ),
                                                ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: <Widget>[
                                                    Icon(
                                                      Icons.star_rounded,
                                                      size: GlassControl
                                                          .iconBadge,
                                                      color: palette
                                                          .badge4kGoldText,
                                                    ),
                                                    const SizedBox(
                                                      width: GlassSpace.xxs,
                                                    ),
                                                    Text(
                                                      '${video.rating}',
                                                      style: GlassText.micro(
                                                        weight: FontWeight.w700,
                                                        color: palette
                                                            .badge4kGoldText,
                                                        tabular: true,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        if (video.tags.isNotEmpty) ...<Widget>[
                                          const SizedBox(height: GlassSpace.xs),
                                          _CardTagChipsRow(
                                            key: Key('video_tags_${video.id}'),
                                            videoId: video.id,
                                            tags: video.tags,
                                            palette: palette,
                                          ),
                                        ],
                                        if (widget.showFolderPath &&
                                            video
                                                .relPath
                                                .isNotEmpty) ...<Widget>[
                                          const SizedBox(
                                            height: GlassSpace.xxs,
                                          ),
                                          Text.rich(
                                            _buildHighlightedSpan(
                                              text: parentFolderLabel(
                                                video.relPath,
                                              ),
                                              terms: widget.matchedTerms,
                                              baseStyle: folderPathStyle,
                                              palette: palette,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ],
                                    ),
                                  ],
                                ),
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

/// Luminous frosted circular play pill.
///
/// Painted from [GlassMedia] tokens, never from the refraction shader: a grid
/// card runs a live backdrop lens for this one glyph otherwise, which is a
/// full extra backdrop pass per hovered card, re-taken every frame while the
/// grid scrolls (P1-4). The real lens stays available for a single, docked
/// play button.
class _FrostedPlayPill extends StatelessWidget {
  const _FrostedPlayPill({required this.inMyDrive});

  final bool inMyDrive;

  @override
  Widget build(BuildContext context) {
    const shadows = _perfNoShadow ? <BoxShadow>[] : GlassElevation.floating;
    final glyph = Center(
      child: Icon(
        inMyDrive ? Icons.play_arrow_rounded : Icons.public_rounded,
        size: inMyDrive
            ? GlassControl.playGlyphIcon
            : GlassControl.webGlyphIcon,
        color: GlassMedia.onMedia,
      ),
    );
    return Container(
      width: GlassControl.playGlyph,
      height: GlassControl.playGlyph,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            GlassMedia.highlight,
            GlassMedia.glassMid,
            GlassMedia.scrimSoft,
          ],
        ),
        border: Border.all(
          color: GlassMedia.glassRim,
          width: GlassEnvironment.hairlineOf(context),
        ),
        boxShadow: shadows,
      ),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          color: GlassMedia.scrimSoft,
        ),
        child: glyph,
      ),
    );
  }
}

/// Display P3 tiered resolution badge.
class _ResolutionBadge extends StatelessWidget {
  const _ResolutionBadge({
    required this.label,
    required this.portrait,
    required this.goldColor,
    required this.goldSurface,
  });

  final String label;
  final bool portrait;
  final Color goldColor;
  final Color goldSurface;

  @override
  Widget build(BuildContext context) {
    final is4k = label == '4K';
    final isHd = label == '1440p' || label == '1080p';

    final Color bgColor;
    final Color borderColor;
    final Color textColor;

    if (is4k) {
      bgColor = goldSurface;
      borderColor = goldColor.withValues(alpha: GlassMedia.goldRimAlpha);
      textColor = goldColor;
    } else if (isHd) {
      bgColor = GlassMedia.scrimStrong;
      borderColor = GlassMedia.highlight;
      textColor = GlassMedia.onMedia;
    } else {
      bgColor = GlassMedia.scrim;
      borderColor = GlassMedia.hairline;
      textColor = GlassMedia.onMediaSecondary;
    }

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.xsPlus,
        vertical: GlassSpace.xxs,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(GlassRadii.badge),
        border: Border.all(
          color: borderColor,
          width: GlassEnvironment.hairlineOf(context),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            label,
            style: GlassText.micro(
              weight: is4k ? FontWeight.w700 : FontWeight.w600,
              color: textColor,
              tabular: true,
            ).copyWith(letterSpacing: GlassType.badgeTracking),
          ),
          if (portrait) ...<Widget>[
            const SizedBox(width: GlassSpace.xxs),
            Icon(
              Icons.crop_portrait_rounded,
              size: GlassControl.iconBadge,
              color: textColor,
            ),
          ],
        ],
      ),
    );
  }
}

class _TranslucentOverlayPill extends StatelessWidget {
  const _TranslucentOverlayPill({
    required this.text,
    this.icon,
    this.tabular = false,
  });

  final String text;
  final IconData? icon;
  final bool tabular;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.xsPlus,
        vertical: GlassSpace.xxs,
      ),
      decoration: BoxDecoration(
        color: GlassMedia.scrimStrong,
        borderRadius: BorderRadius.circular(GlassRadii.badge),
        border: Border.all(
          color: GlassMedia.hairline,
          width: GlassEnvironment.hairlineOf(context),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: GlassControl.iconBadge, color: GlassMedia.onMedia),
            const SizedBox(width: GlassSpace.xs),
          ],
          Text(
            text,
            style: GlassText.captionStrong(
              color: GlassMedia.onMedia,
              tabular: tabular,
            ).copyWith(letterSpacing: GlassType.chipTracking),
          ),
        ],
      ),
    );
  }
}

class _CardQuickActionButton extends StatelessWidget {
  const _CardQuickActionButton({
    super.key,
    required this.semanticLabel,
    required this.tooltip,
    required this.icon,
    required this.accentColor,
    required this.borderRadius,
    required this.onTap,
  });

  final String semanticLabel;
  final String tooltip;
  final IconData icon;
  final Color accentColor;
  final double borderRadius;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GlassPressable(
      focusable: false, // inside the card's own tab stop
      semanticLabel: semanticLabel,
      excludeChildSemantics: true,
      tooltip: tooltip,
      borderRadius: borderRadius,
      onTap: onTap,
      pressScale: GlassMotion.pressScaleIcon,
      builder: (context, hovered, _) => AnimatedContainer(
        duration: GlassEnvironment.motionOf(context).fast,
        width: GlassControl.mediaButton,
        height: GlassControl.mediaButton,
        decoration: BoxDecoration(
          color: hovered ? accentColor : GlassMedia.scrimStrong,
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(
            color: hovered ? GlassMedia.hoverRim : GlassMedia.highlight,
            width: GlassEnvironment.hairlineOf(context),
          ),
        ),
        child: Icon(
          icon,
          size: GlassControl.iconSmall,
          color: GlassMedia.onMedia,
        ),
      ),
    );
  }
}

class _CardStarButton extends StatelessWidget {
  const _CardStarButton({
    super.key,
    required this.starred,
    required this.videoName,
    required this.heartColor,
    required this.borderRadius,
    required this.onTap,
  });

  final bool starred;
  final String videoName;
  final Color heartColor;
  final double borderRadius;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final label = starred
        ? 'Remove $videoName from Favorites'
        : 'Add $videoName to Favorites';
    return GlassPressable(
      focusable: false, // inside the card's own tab stop
      semanticLabel: label,
      toggled: starred,
      excludeChildSemantics: true,
      tooltip: starred ? 'Remove from Favorites' : 'Add to Favorites',
      borderRadius: borderRadius,
      onTap: onTap,
      pressScale: GlassMotion.pressScaleIcon,
      builder: (context, hovered, _) => AnimatedContainer(
        duration: GlassEnvironment.motionOf(context).fast,
        width: GlassControl.mediaButton,
        height: GlassControl.mediaButton,
        decoration: BoxDecoration(
          color: hovered
              ? heartColor.withValues(alpha: GlassMedia.statusFillAlpha)
              : GlassMedia.scrimStrong,
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(
            color: starred
                ? heartColor.withValues(alpha: GlassMedia.statusRimAlpha)
                : (hovered ? GlassMedia.hoverRim : GlassMedia.highlight),
            width: GlassEnvironment.hairlineOf(context),
          ),
        ),
        child: GlassFavoriteHeart(
          starred: starred,
          size: GlassControl.iconSmall,
          activeColor: hovered ? GlassMedia.onMedia : heartColor,
          inactiveColor: GlassMedia.onMedia,
          burstColor: heartColor,
        ),
      ),
    );
  }
}

class _CardTagChipsRow extends StatelessWidget {
  const _CardTagChipsRow({
    super.key,
    required this.videoId,
    required this.tags,
    required this.palette,
  });

  final String videoId;
  final List<String> tags;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    final visible = tags.take(2).toList(growable: false);
    final overflow = tags.length - visible.length;
    return Row(
      children: <Widget>[
        for (final tag in visible) ...<Widget>[
          Flexible(
            child: Container(
              key: Key('video_tag_${videoId}_$tag'),
              margin: const EdgeInsets.only(right: GlassSpace.xs),
              padding: const EdgeInsets.symmetric(
                horizontal: GlassSpace.xsPlus,
                vertical: GlassSpace.xxs,
              ),
              decoration: BoxDecoration(
                color: palette.controlSurface,
                borderRadius: BorderRadius.circular(GlassRadii.pill),
                border: Border.all(
                  color: palette.hairlineBorder,
                  width: GlassEnvironment.hairlineOf(context),
                ),
              ),
              child: Text(
                tag,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GlassText.micro(
                  weight: FontWeight.w500,
                  color: palette.textSecondary,
                ),
              ),
            ),
          ),
        ],
        if (overflow > 0)
          Text(
            '+$overflow',
            style: GlassText.micro(color: palette.textTertiary, tabular: true),
          ),
      ],
    );
  }
}
