import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart'
    show
        RenderAbstractViewport,
        RenderSliver,
        RenderSliverFixedExtentList,
        RenderSliverGrid,
        RenderSliverMainAxisGroup,
        RenderSliverSingleBoxAdapter,
        SliverGeometry;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../state/file_selection.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'file_artwork.dart' show FileArtworkSpec;
import 'glass_controls.dart';
import 'motion_scope.dart';
import 'rubber_band.dart';
import '../../core/platform/glass_environment.dart';

/// Short kind label for the Kind column: the badge name of a Google file, else
/// the extension, else the mime subtype when it is short enough to fit.
String fileKindLabel(DriveFile f) {
  if (f.isFolder) return 'Folder';
  final badge = FileArtworkSpec.resolve(
    mimeType: f.mimeType,
    fileName: f.name,
  ).badgeLabel;
  if (f.mimeType.startsWith('application/vnd.google-apps.')) return badge;
  final dot = f.name.lastIndexOf('.');
  if (dot > 0 && f.name.length - dot <= 6) {
    return f.name.substring(dot + 1).toUpperCase();
  }
  final sub = f.mimeType.split('/').last;
  final short = sub.substring(sub.lastIndexOf('.') + 1).toUpperCase();
  if (short.isNotEmpty && short.length <= 5) return short;
  return f.isVideo ? 'VIDEO' : badge;
}

IconData _iconFor(DriveFile f) => switch (f) {
  DriveFile(isFolder: true) => Icons.folder_rounded,
  DriveFile(isVideo: true) => Icons.movie_rounded,
  DriveFile(isImage: true) => Icons.image_rounded,
  DriveFile(:final mimeType) when mimeType.startsWith('audio/') =>
    Icons.audiotrack_rounded,
  _ => Icons.description_rounded,
};

/// Keyboard-navigation state of one gallery, shared by its rows and cards
/// through [KeyboardRevealScope]: moves focus to the item arrow navigation
/// landed on and scrolls it clear of the chrome floating over the viewport.
class KeyboardReveal {
  KeyboardReveal({this.insets = EdgeInsets.zero});

  /// Chrome floating over the viewport's top and bottom edges (toolbar, tab
  /// strip, HUD); a revealed item lands between them.
  EdgeInsets insets;

  /// Navigation epoch whose target the gallery is scrolling in, or 0.
  int _armed = 0;

  /// The gallery is scrolling navigation [epoch]'s target into the cache
  /// extent: the item that mounts for it takes focus.
  void arm(int epoch) => _armed = epoch;

  /// Ends [arm] once the scroll it covered has laid out.
  void disarm(int epoch) {
    if (_armed == epoch) _armed = 0;
  }

  static KeyboardReveal? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<KeyboardRevealScope>()?.reveal;

  /// Whether an item mounting now is the target the gallery is scrolling in
  /// for [epoch]. One item claims it once; an item scrolled in by hand, or
  /// back in later, never takes focus mid-gesture.
  static bool claimMount(
    BuildContext context, {
    required bool isFocusedItem,
    required int epoch,
  }) {
    final reveal = maybeOf(context);
    if (reveal == null || !isFocusedItem || epoch <= 0) return false;
    if (reveal._armed != epoch) return false;
    reveal._armed = 0;
    return true;
  }

  /// Whether a mounted item just became the target of a new navigation. A
  /// click that moves the selection focus bumps no epoch, so it never scrolls.
  static bool navigated({
    required bool isFocusedItem,
    required int epoch,
    required int oldEpoch,
  }) => isFocusedItem && epoch > 0 && epoch != oldEpoch;

  /// Scroll offsets of child [index]'s leading and trailing edges in the
  /// sliver grid or fixed-extent list under [sliverContext], built or not.
  static (double, double)? extentOf(BuildContext sliverContext, int index) {
    RenderSliver? found;
    void visit(RenderObject o) {
      if (found != null) return;
      if (o is RenderSliverGrid || o is RenderSliverFixedExtentList) {
        found = o as RenderSliver;
      } else if (o is RenderSliver) {
        o.visitChildren(visit);
      }
    }

    final root = sliverContext.findRenderObject();
    if (root == null || !root.attached) return null;
    visit(root);
    final sliver = found;
    if (sliver == null) return null;
    final c = sliver.constraints;
    if (sliver is RenderSliverGrid) {
      final g = sliver.gridDelegate
          .getLayout(c)
          .getGeometryForChildIndex(index);
      final start = c.precedingScrollExtent + g.scrollOffset;
      return (start, start + g.mainAxisExtent);
    }
    final extent = (sliver as RenderSliverFixedExtentList).itemExtent;
    final start = c.precedingScrollExtent + extent * index;
    return (start, start + extent);
  }

  /// The scroll offset that brings `[start, end]` clear of [insets] in
  /// [position]: leading edge first when it sits above, trailing edge when
  /// below, null when it is already fully clear.
  static double? offsetToReveal(
    ScrollPosition position,
    EdgeInsets insets,
    double start,
    double end,
  ) {
    final pixels = position.pixels;
    final double target;
    if (start - insets.top < pixels) {
      target = start - insets.top;
    } else if (end + insets.bottom > pixels + position.viewportDimension) {
      target = end + insets.bottom - position.viewportDimension;
    } else {
      return null;
    }
    return target.clamp(position.minScrollExtent, position.maxScrollExtent);
  }

  /// Focuses [node] and reveals [context]'s box clear of the scope's insets;
  /// a fully visible item does not move.
  static void reveal(
    BuildContext context,
    FocusNode node, {
    required VoidCallback beforeFocus,
  }) {
    if (!node.hasFocus) {
      beforeFocus();
      node.requestFocus();
    }
    final box = context.findRenderObject();
    final position = Scrollable.maybeOf(context)?.position;
    if (box == null || !box.attached || position == null) return;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return;
    var insets = maybeOf(context)?.insets ?? EdgeInsets.zero;
    // A list row must also clear the header pinned over the rows.
    final header = context
        .findAncestorRenderObjectOfType<RenderSliverMainAxisGroup>()
        ?.firstChild;
    if (header is _RenderPinnedListHeader) {
      insets = insets.copyWith(
        top: math.max(
          insets.top,
          header.pinInset + (header.geometry?.scrollExtent ?? 0),
        ),
      );
    }
    // The offsets that align the box's leading edge with the viewport's top
    // and its trailing edge with the bottom give its own scroll extent.
    final to = offsetToReveal(
      position,
      insets,
      viewport.getOffsetToReveal(box, 0).offset,
      viewport.getOffsetToReveal(box, 1).offset + position.viewportDimension,
    );
    if (to == null) return;
    if (MotionScope.isReduced(context)) {
      position.jumpTo(to);
    } else {
      unawaited(
        position.animateTo(
          to,
          duration: GlassEnvironment.motionOf(context).fast,
          curve: GlassMotion.standard,
        ),
      );
    }
  }
}

/// Gives a gallery's rows and cards their shared [KeyboardReveal].
class KeyboardRevealScope extends InheritedWidget {
  const KeyboardRevealScope({
    super.key,
    required this.reveal,
    required super.child,
  });

  final KeyboardReveal reveal;

  @override
  bool updateShouldNotify(KeyboardRevealScope oldWidget) =>
      reveal != oldWidget.reveal;
}

/// [rowExtent] plus whatever the text scaler adds to a body line, so the
/// density's height holds exactly at 1.0x and rows grow with larger text.
double scaledRowExtent(BuildContext context, double rowExtent) {
  final scaledLine = MediaQuery.textScalerOf(context).scale(GlassType.body);
  return rowExtent + math.max(0.0, scaledLine - GlassType.body);
}

/// One row per file, scaled to fit the current text scaler.
class FileListView extends StatefulWidget {
  const FileListView({
    super.key,
    required this.files,
    required this.selection,
    required this.sort,
    required this.onSortChanged,
    required this.onOpen,
    this.onContextMenu,
    this.onStartDrag,
    this.controller,
    this.asSliver = false,
    this.rowExtent = rowHeight,
    this.keyboardFocusEpoch = 0,
    this.pinnedHeaderInset,
  });

  static const double rowHeight = 36;
  static const double headerHeight = 28;

  final List<DriveFile> files;
  final FileSelection selection;
  final VideoSort sort;
  final ValueChanged<VideoSort> onSortChanged;
  final ValueChanged<DriveFile> onOpen;

  /// Right-click, or Ctrl+click, on a row (global position).
  final void Function(DriveFile file, Offset globalPosition)? onContextMenu;

  /// A press-and-drag out of a row, to drop into Finder.
  final ValueChanged<DriveFile>? onStartDrag;
  final ScrollController? controller;

  /// Row height for the display density; [rowHeight] by default.
  final double rowExtent;

  /// Header and rows as slivers, for a [CustomScrollView] that scrolls the
  /// folder cards above them too ([controller] is then unused).
  final bool asSliver;

  /// Incremented by the shell on keyboard arrow navigation so the newly
  /// focused item syncs keyboard focus and scrolls into view.
  final int keyboardFocusEpoch;

  /// With [asSliver], how far below the viewport's top the column header stays
  /// while rows scroll under it. Null: clear of the chrome that the enclosing
  /// [KeyboardRevealScope] declares.
  final double? pinnedHeaderInset;

  @override
  State<FileListView> createState() => _FileListViewState();
}

class _FileListViewState extends State<FileListView> {
  late final ValueNotifier<int> _epoch = ValueNotifier<int>(
    widget.keyboardFocusEpoch,
  );

  /// The rows' delegate, kept while the rows stay the same: a sliver given the
  /// identical delegate rebuilds no row, so arrow steps and selection changes
  /// reach only the rows that listen for them.
  SliverChildBuilderDelegate? _rows;
  double? _rowsExtent;

  @override
  void didUpdateWidget(FileListView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.files, widget.files) ||
        oldWidget.selection != widget.selection ||
        (oldWidget.onContextMenu == null) != (widget.onContextMenu == null) ||
        (oldWidget.onStartDrag == null) != (widget.onStartDrag == null)) {
      _rows = null;
    }
    _epoch.value = widget.keyboardFocusEpoch;
  }

  @override
  void dispose() {
    _epoch.dispose();
    super.dispose();
  }

  SliverChildBuilderDelegate _delegate(double extent) {
    if (_rowsExtent != extent) _rows = null;
    _rowsExtent = extent;
    final files = widget.files;
    return _rows ??= SliverChildBuilderDelegate(
      (context, i) => _item(files[i], extent),
      childCount: files.length,
    );
  }

  Widget _item(DriveFile f, double effectiveExtent) {
    return RubberBandItem(
      key: ValueKey<String>(f.id),
      id: f.id,
      child: _Row(
        file: f,
        height: effectiveExtent,
        selection: widget.selection,
        keyboardFocusEpoch: _epoch,
        // Read when called: the row outlives rebuilds that replace them.
        onTap: () => _tap(f),
        onOpen: () => widget.onOpen(f),
        onContextMenu: widget.onContextMenu == null
            ? null
            : (position) => widget.onContextMenu?.call(f, position),
        onStartDrag: widget.onStartDrag == null || !f.inMyDrive
            ? null
            : () => widget.onStartDrag?.call(f),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final effectiveExtent = scaledRowExtent(context, widget.rowExtent);
    final header = _Header(
      sort: widget.sort,
      onSortChanged: widget.onSortChanged,
    );
    if (widget.asSliver) {
      return SliverMainAxisGroup(
        slivers: <Widget>[
          _PinnedListHeader(
            pinInset:
                widget.pinnedHeaderInset ??
                KeyboardReveal.maybeOf(context)?.insets.top ??
                0,
            backing: DriveGlassPalette.of(context).menuSurface
                .withValues(alpha: 1),
            child: header,
          ),
          SliverFixedExtentList(
            itemExtent: effectiveExtent,
            delegate: _delegate(effectiveExtent),
          ),
        ],
      );
    }
    return Column(
      children: <Widget>[
        header,
        Expanded(
          child: ListView.custom(
            controller: widget.controller,
            itemExtent: effectiveExtent,
            childrenDelegate: _delegate(effectiveExtent),
          ),
        ),
      ],
    );
  }

  void _tap(DriveFile f) {
    final selection = widget.selection;
    final keys = HardwareKeyboard.instance;
    // Ctrl+click opens the context menu instead (the row's pointer handler).
    if (keys.isControlPressed) return;
    final cmd = keys.isMetaPressed;
    if (keys.isShiftPressed) {
      selection.extendTo(f.id, additive: cmd);
    } else if (cmd) {
      selection.toggle(f.id);
    } else {
      selection.click(f.id);
    }
  }
}

/// The column header as a sliver: it takes its own height of scroll extent,
/// like any box, but once it would pass [pinInset] below the viewport's top it
/// stays there, over [backing], until the rows after it have gone.
///
/// The framework's pinned headers stop at the viewport's edge, which is under
/// the floating toolbar here.
class _PinnedListHeader extends SingleChildRenderObjectWidget {
  const _PinnedListHeader({
    required this.pinInset,
    required this.backing,
    required super.child,
  });

  final double pinInset;
  final Color backing;

  @override
  _RenderPinnedListHeader createRenderObject(BuildContext context) =>
      _RenderPinnedListHeader(pinInset, backing);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPinnedListHeader renderObject,
  ) => renderObject
    ..pinInset = pinInset
    ..backing = backing;
}

class _RenderPinnedListHeader extends RenderSliverSingleBoxAdapter {
  _RenderPinnedListHeader(this._pinInset, this._backing);

  double _pinInset;
  double get pinInset => _pinInset;
  set pinInset(double value) {
    if (value == _pinInset) return;
    _pinInset = value;
    markNeedsLayout();
  }

  Color _backing;
  set backing(Color value) {
    if (value == _backing) return;
    _backing = value;
    markNeedsPaint();
  }

  @override
  double childMainAxisPosition(RenderBox child) => 0;

  @override
  void performLayout() {
    final c = constraints;
    child!.layout(c.asBoxConstraints(), parentUsesSize: true);
    final height = child!.size.height;
    // Where this sliver starts in the viewport; 0 once it is scrolled past.
    final top = c.viewportMainAxisExtent - c.remainingPaintExtent;
    final origin = math.min(
      math.max(0.0, _pinInset - top),
      c.remainingPaintExtent,
    );
    geometry = SliverGeometry(
      scrollExtent: height,
      paintOrigin: origin,
      paintExtent: math.min(height, c.remainingPaintExtent - origin),
      layoutExtent: (height - c.scrollOffset).clamp(
        0.0,
        math.min(height, c.remainingPaintExtent - origin),
      ),
      maxPaintExtent: height,
      cacheExtent: calculateCacheOffset(c, from: 0, to: height),
      hasVisualOverflow: true,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (geometry!.visible && geometry!.paintOrigin > 0) {
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(
          offset & child!.size,
          const Radius.circular(GlassRadii.small),
        ),
        Paint()..color = _backing,
      );
    }
    super.paint(context, offset);
  }
}

const double _kindWidth = GlassControl.listKindColumn;
const double _sizeWidth = GlassControl.listSizeColumn;
const double _modifiedWidth = GlassControl.listModifiedColumn;

class _Header extends StatelessWidget {
  const _Header({required this.sort, required this.onSortChanged});

  final VideoSort sort;
  final ValueChanged<VideoSort> onSortChanged;

  Widget _cell(
    BuildContext context,
    String label,
    VideoSort first,
    VideoSort second, {
    double? width,
    TextAlign align = TextAlign.start,
  }) {
    final palette = DriveGlassPalette.of(context);
    final active = sort == first || sort == second;
    final cell = GlassPressable(
      key: Key('list_header_${label.toLowerCase()}'),
      tooltip: 'Sort by $label',
      semanticLabel: active
          ? 'Sort by $label, ${sort == first ? 'ascending' : 'descending'}'
          : 'Sort by $label',
      excludeChildSemantics: true,
      onTap: () => onSortChanged(sort == first ? second : first),
      builder: (_, hovered, _) => Row(
        mainAxisAlignment: align == TextAlign.end
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        children: <Widget>[
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GlassText.captionStrong(
                color: active || hovered
                    ? palette.textPrimary
                    : palette.textSecondary,
              ),
            ),
          ),
          if (active)
            Icon(
              sort == first
                  ? Icons.arrow_upward_rounded
                  : Icons.arrow_downward_rounded,
              size: GlassControl.iconMicro,
              color: palette.textPrimary,
            ),
        ],
      ),
    );
    return width == null
        ? Expanded(child: cell)
        : SizedBox(width: width, child: cell);
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: FileListView.headerHeight),
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.md,
        vertical: GlassSpace.xxs,
      ),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: palette.hairlineBorder,
            width: GlassEnvironment.hairlineOf(context),
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showModified = constraints.maxWidth >= 460;
          final showKind = constraints.maxWidth >= 340;
          final showSize = constraints.maxWidth >= 240;
          return Row(
            children: <Widget>[
              const SizedBox(width: GlassControl.iconLarge + GlassSpace.lg),
              _cell(context, 'Name', VideoSort.nameAsc, VideoSort.nameDesc),
              if (showKind)
                _cell(
                  context,
                  'Kind',
                  VideoSort.kindAsc,
                  VideoSort.kindDesc,
                  width: _kindWidth,
                ),
              if (showSize)
                _cell(
                  context,
                  'Size',
                  VideoSort.sizeAsc,
                  VideoSort.sizeDesc,
                  width: _sizeWidth,
                  align: TextAlign.end,
                ),
              if (showModified) ...<Widget>[
                const SizedBox(width: GlassSpace.md),
                _cell(
                  context,
                  'Modified',
                  VideoSort.modifiedAsc,
                  VideoSort.modifiedDesc,
                  width: _modifiedWidth,
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _Row extends StatefulWidget {
  const _Row({
    required this.file,
    required this.height,
    required this.selection,
    required this.keyboardFocusEpoch,
    required this.onTap,
    required this.onOpen,
    this.onContextMenu,
    this.onStartDrag,
  });

  final DriveFile file;
  final double height;
  final FileSelection selection;
  final ValueListenable<int> keyboardFocusEpoch;
  final VoidCallback onTap;
  final VoidCallback onOpen;
  final ValueChanged<Offset>? onContextMenu;
  final VoidCallback? onStartDrag;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  static const double _dragStartDistance = 10.0;

  bool _hovered = false;
  bool _focused = false;
  Offset? _downAt;
  bool _dragged = false;
  bool _selectedOnDown = false;
  final FocusNode _focusNode = FocusNode();
  bool _focusFromPointer = false;

  /// Focus that came from Tab or arrows; a click's focus draws no ring.
  bool _keyboardFocused = false;
  bool _focusFromClick = false;

  late bool _selected;
  late int _epoch;

  bool get _isFocusedItem => widget.selection.focus == widget.file.id;

  @override
  void initState() {
    super.initState();
    _selected = widget.selection.contains(widget.file.id);
    _epoch = widget.keyboardFocusEpoch.value;
    widget.selection.addListener(_onSelection);
    widget.keyboardFocusEpoch.addListener(_onKeyboardNavigate);
    // Arrow navigation to a row outside the cache extent: it mounts later.
    if (KeyboardReveal.claimMount(
      context,
      isFocusedItem: _isFocusedItem,
      epoch: _epoch,
    )) {
      _scheduleReveal();
    }
  }

  @override
  void didUpdateWidget(covariant _Row oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selection != widget.selection) {
      oldWidget.selection.removeListener(_onSelection);
      widget.selection.addListener(_onSelection);
    }
    _selected = widget.selection.contains(widget.file.id);
  }

  void _onSelection() {
    final selected = widget.selection.contains(widget.file.id);
    if (selected != _selected) setState(() => _selected = selected);
  }

  void _onKeyboardNavigate() {
    final old = _epoch;
    _epoch = widget.keyboardFocusEpoch.value;
    if (KeyboardReveal.navigated(
      isFocusedItem: _isFocusedItem,
      epoch: _epoch,
      oldEpoch: old,
    )) {
      _scheduleReveal();
    }
  }

  void _scheduleReveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isFocusedItem) return;
      KeyboardReveal.reveal(
        context,
        _focusNode,
        beforeFocus: () => _focusFromPointer = true,
      );
    });
  }

  @override
  void dispose() {
    widget.selection.removeListener(_onSelection);
    widget.keyboardFocusEpoch.removeListener(_onKeyboardNavigate);
    _focusNode.dispose();
    super.dispose();
  }

  void _pointerDown(PointerDownEvent e) {
    if ((e.buttons & kPrimaryButton) == 0) return;
    // A click moves keyboard focus here, so Return acts on this row and not
    // on a sort header focused earlier.
    // The click's own handlers decide the selection, not the focus change.
    _focusFromPointer = true;
    if (_focusNode.hasFocus) {
      if (_keyboardFocused) setState(() => _keyboardFocused = false);
    } else {
      _focusFromClick = true;
      _focusNode.requestFocus();
    }
    _dragged = false;
    if (HardwareKeyboard.instance.isControlPressed) {
      // A Ctrl+click is a secondary click on macOS.
      _downAt = null;
      widget.onContextMenu?.call(e.position);
      return;
    }
    _downAt = e.position;
    // Select on the press, where the modifiers are still held: the tap
    // callbacks wait out the double-tap window. A plain press on a selected
    // row waits for the tap, so a drag takes the whole selection.
    final keys = HardwareKeyboard.instance;
    _selectedOnDown = !_selected || keys.isShiftPressed || keys.isMetaPressed;
    if (_selectedOnDown) widget.onTap();
  }

  void _pointerMove(PointerMoveEvent e) {
    final start = _downAt;
    final drag = widget.onStartDrag;
    if (start == null || _dragged || drag == null) return;
    if ((e.buttons & kPrimaryButton) == 0) return;
    if ((e.position - start).distance < _dragStartDistance) return;
    _dragged = true;
    if (!_selected) widget.onTap();
    drag();
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final f = widget.file;
    final kind = fileKindLabel(f);
    final sizeText = f.size > 0 ? f.formattedSize : '—';
    final modifiedText = formatIsoDate(f.modifiedTime);
    final secondary = GlassText.callout(
      color: palette.textSecondary,
      tabular: true,
    );
    final semanticSummary = <String>[
      f.name,
      kind,
      if (f.size > 0) f.formattedSize,
      if (modifiedText.isNotEmpty) 'Modified $modifiedText',
    ].join(', ');

    return Semantics(
      button: true,
      selected: _selected,
      focused: _focused,
      label: semanticSummary,
      hint: 'Double-click or press Return to open',
      onTap: widget.onTap,
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        const CustomSemanticsAction(label: 'Open'): widget.onOpen,
      },
      excludeSemantics: true,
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
          final fromPointer = _focusFromPointer;
          _focusFromPointer = false;
          if (focused && !fromPointer) {
            widget.selection.focusItem(f.id);
          }
        },
        child: Listener(
          onPointerDown: _pointerDown,
          onPointerMove: _pointerMove,
          child: ScrollHoverRegion(
            onHoverChanged: (hovered) => setState(() => _hovered = hovered),
            child: GestureDetector(
              key: Key('list_row_${f.id}'),
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (!_dragged && !_selectedOnDown) widget.onTap();
              },
              onDoubleTap: widget.onOpen,
              onSecondaryTapDown: widget.onContextMenu == null
                  ? null
                  : (d) => widget.onContextMenu!(d.globalPosition),
              child: CustomPaint(
                foregroundPainter:
                    _keyboardFocused &&
                        FocusManager.instance.highlightMode ==
                            FocusHighlightMode.traditional
                    ? GlassFocusRingPainter(
                        accent: palette.accent,
                        contrastHalo: palette.focusHalo(
                          highContrast:
                              MediaQuery.maybeHighContrastOf(context) ?? false,
                        ),
                        borderRadius: GlassRadii.small,
                      )
                    : null,
                child: Container(
                  height: widget.height,
                  padding: const EdgeInsets.symmetric(
                    horizontal: GlassSpace.md,
                  ),
                  decoration: BoxDecoration(
                    color: _selected
                        ? palette.accentSoft
                        : _hovered
                        ? palette.controlSurface
                        : null,
                    borderRadius: BorderRadius.circular(GlassRadii.small),
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final showModified = constraints.maxWidth >= 460;
                      final showKind = constraints.maxWidth >= 340;
                      final showSize = constraints.maxWidth >= 240;
                      return Row(
                        children: <Widget>[
                          Icon(
                            _iconFor(f),
                            size: GlassControl.iconLarge,
                            color: palette.textSecondary,
                          ),
                          const SizedBox(width: GlassSpace.lg),
                          Expanded(
                            child: Text(
                              f.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GlassText.body(color: palette.textPrimary),
                            ),
                          ),
                          if (showKind)
                            SizedBox(
                              width: _kindWidth,
                              child: Text(
                                kind,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: secondary,
                              ),
                            ),
                          if (showSize)
                            SizedBox(
                              width: _sizeWidth,
                              child: Text(
                                sizeText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.end,
                                style: secondary,
                              ),
                            ),
                          if (showModified) ...<Widget>[
                            const SizedBox(width: GlassSpace.md),
                            SizedBox(
                              width: _modifiedWidth,
                              child: Text(
                                modifiedText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: secondary,
                              ),
                            ),
                          ],
                        ],
                      );
                    },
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
