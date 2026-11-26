import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';

/// Floating Liquid Glass top toolbar (`GlassVariant.toolbar`).
///
/// Aligned on the same top margin (`10pt`) as [GlassSidebar] for unified window
/// header rhythm. Supports native window dragging on empty space, breadcrumbs,
/// smart search capsule opening [SearchPopover] on focus (`⌘F`), Include
/// Subfolders toggle, all 10 [VideoSort] options, smooth thumbnail size slider,
/// and tactile Sync button (`⌘R`).
class GlassToolbar extends StatelessWidget {
  const GlassToolbar({
    super.key,
    required this.controller,
    required this.hostBridge,
    required this.searchController,
    required this.searchFocusNode,
    required this.onClearSearch,
    required this.onSubmitSearch,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final VoidCallback onClearSearch;
  final ValueChanged<String> onSubmitSearch;

  static const double height = 56.0;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final borderRadius = BorderRadius.circular(GlassRadii.toolbar);
    final crumbs = controller.breadcrumbs.isNotEmpty
        ? controller.breadcrumbs
        : <BreadcrumbItem>[
            BreadcrumbItem(
              id: '',
              name: scopeDisplayName(controller.query.scope),
            ),
          ];

    return hostBridge.buildGlassSurface(
      variant: GlassVariant.toolbar,
      borderRadius: borderRadius,
      child: SpecularGlassFrame(
        palette: palette,
        borderRadius: borderRadius,
        elevated: true,
        child: GestureDetector(
          key: const Key('toolbar_drag_region'),
          behavior: HitTestBehavior.translucent,
          onPanStart: (_) => unawaited(hostBridge.performWindowDrag()),
          child: SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxWidth < 860;
                  return Row(
                    children: <Widget>[
                      Expanded(
                        child: _BreadcrumbBar(
                          crumbs: crumbs,
                          palette: palette,
                          onSelectCrumb: controller.navigateToFolder,
                        ),
                      ),
                      const SizedBox(width: 10),
                      _SearchPill(
                        controller: searchController,
                        focusNode: searchFocusNode,
                        palette: palette,
                        baseWidth: compact ? 155 : 210,
                        focusedWidth: compact ? 176 : 244,
                        onFocusOpen: controller.openSearchPopover,
                        onChanged: controller.setSearchQueryDebounced,
                        onSubmitted: onSubmitSearch,
                        onClear: onClearSearch,
                      ),
                      if (controller.query.scope ==
                          LibraryScope.myDrive) ...<Widget>[
                        const SizedBox(width: 8),
                        _SubfoldersTogglePill(
                          active: controller.query.recursive,
                          compact: compact,
                          palette: palette,
                          onTap: controller.toggleRecursive,
                        ),
                      ],
                      const SizedBox(width: 8),
                      _SortDropdownButton(
                        currentSort: controller.query.sort,
                        compact: compact,
                        palette: palette,
                        onSelected: controller.setSort,
                      ),
                      if (constraints.maxWidth >= 540) ...<Widget>[
                        const SizedBox(width: 8),
                        _ThumbnailSizeSlider(
                          value: controller.cardMinWidth,
                          palette: palette,
                          width: compact ? 64 : 84,
                          onChanged: controller.setCardMinWidth,
                        ),
                      ],
                      const SizedBox(width: 8),
                      _SyncButton(
                        status: controller.syncStatus,
                        compact: compact,
                        palette: palette,
                        onPressed: () => unawaited(controller.triggerSync()),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BreadcrumbBar extends StatelessWidget {
  const _BreadcrumbBar({
    required this.crumbs,
    required this.palette,
    required this.onSelectCrumb,
  });

  final List<BreadcrumbItem> crumbs;
  final DriveGlassPalette palette;
  final ValueChanged<String> onSelectCrumb;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        key: const Key('toolbar_breadcrumbs'),
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (var i = 0; i < crumbs.length; i++) ...<Widget>[
            if (i > 0)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 14,
                  color: palette.textTertiary,
                ),
              ),
            _BreadcrumbChip(
              crumb: crumbs[i],
              isCurrent: i == crumbs.length - 1,
              palette: palette,
              onTap: i < crumbs.length - 1
                  ? () => onSelectCrumb(crumbs[i].id)
                  : null,
            ),
          ],
        ],
      ),
    );
  }
}

class _BreadcrumbChip extends StatefulWidget {
  const _BreadcrumbChip({
    required this.crumb,
    required this.isCurrent,
    required this.palette,
    required this.onTap,
  });

  final BreadcrumbItem crumb;
  final bool isCurrent;
  final DriveGlassPalette palette;
  final VoidCallback? onTap;

  @override
  State<_BreadcrumbChip> createState() => _BreadcrumbChipState();
}

class _BreadcrumbChipState extends State<_BreadcrumbChip> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final interactive = widget.onTap != null;
    return MouseRegion(
      cursor: interactive ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        onTapDown: interactive ? (_) => setState(() => _pressed = true) : null,
        onTapUp: interactive ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: interactive ? () => setState(() => _pressed = false) : null,
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? 0.96 : 1.0,
          duration: const Duration(milliseconds: 110),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: (!widget.isCurrent && _hovered)
                  ? palette.controlHoverSurface
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(GlassRadii.pill),
              border: Border.all(
                color: (!widget.isCurrent && _hovered)
                    ? palette.hairlineBorder
                    : Colors.transparent,
                width: 0.7,
              ),
            ),
            child: Text(
              widget.crumb.name,
              style: TextStyle(
                fontFamily: DriveGlassTheme.displayFont,
                fontSize: 13.5,
                fontWeight:
                    widget.isCurrent ? FontWeight.w600 : FontWeight.w500,
                letterSpacing: -0.2,
                color: widget.isCurrent
                    ? palette.textPrimary
                    : (_hovered ? palette.textPrimary : palette.textSecondary),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchPill extends StatefulWidget {
  const _SearchPill({
    required this.controller,
    required this.focusNode,
    required this.palette,
    required this.baseWidth,
    required this.focusedWidth,
    required this.onFocusOpen,
    required this.onChanged,
    required this.onSubmitted,
    required this.onClear,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final DriveGlassPalette palette;
  final double baseWidth;
  final double focusedWidth;
  final VoidCallback onFocusOpen;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onClear;

  @override
  State<_SearchPill> createState() => _SearchPillState();
}

class _SearchPillState extends State<_SearchPill> {
  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocusChanged);
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant _SearchPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChanged);
      widget.focusNode.addListener(_onFocusChanged);
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChanged);
    widget.controller.removeListener(_onTextChanged);
    super.dispose();
  }

  void _onFocusChanged() {
    if (widget.focusNode.hasFocus) {
      widget.onFocusOpen();
    }
    if (mounted) setState(() {});
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final focused = widget.focusNode.hasFocus;
    final hasText = widget.controller.text.isNotEmpty;
    final capsuleFill = focused
        ? (palette.isDark
            ? p3Color(0.04, 0.048, 0.072, 0.80)
            : p3Color(1.0, 1.0, 1.0, 0.94))
        : (palette.isDark
            ? p3Color(0.055, 0.065, 0.095, 0.56)
            : p3Color(1.0, 1.0, 1.0, 0.70));

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      width: focused ? widget.focusedWidth : widget.baseWidth,
      height: 33,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: capsuleFill,
        borderRadius: BorderRadius.circular(GlassRadii.pill),
        border: Border.all(
          color: focused ? palette.accentBorder : palette.strongHairline,
          width: focused ? 1.2 : 0.75,
        ),
        boxShadow: focused
            ? <BoxShadow>[
                BoxShadow(
                  color: palette.accent.withValues(alpha: 0.24),
                  blurRadius: 12,
                  spreadRadius: 0.5,
                ),
              ]
            : const <BoxShadow>[],
      ),
      child: Row(
        children: <Widget>[
          Icon(
            Icons.search_rounded,
            size: 15,
            color: focused ? palette.accent : palette.textSecondary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: TextField(
              key: const Key('toolbar_search_field'),
              controller: widget.controller,
              focusNode: widget.focusNode,
              onTap: widget.onFocusOpen,
              onChanged: widget.onChanged,
              onSubmitted: widget.onSubmitted,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w400,
                color: palette.textPrimary,
              ),
              cursorColor: palette.accent,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: 'Search videos, 4k, >10m…',
                hintStyle: TextStyle(
                  fontSize: 12.5,
                  color: palette.textTertiary,
                ),
              ),
            ),
          ),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 150),
            transitionBuilder: (child, anim) => ScaleTransition(
              scale: anim,
              child: FadeTransition(opacity: anim, child: child),
            ),
            child: hasText
                ? MouseRegion(
                    key: const ValueKey<String>('clear'),
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: const Key('toolbar_search_clear'),
                      onTap: widget.onClear,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: Icon(
                          Icons.cancel_rounded,
                          size: 15,
                          color: palette.textSecondary,
                        ),
                      ),
                    ),
                  )
                : (!focused
                    ? Container(
                        key: const ValueKey<String>('shortcut'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5.5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: palette.controlSurface,
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(
                            color: palette.hairlineBorder,
                            width: 0.65,
                          ),
                        ),
                        child: Text(
                          '⌘F',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w500,
                            color: palette.textTertiary,
                          ),
                        ),
                      )
                    : const SizedBox.shrink(key: ValueKey<String>('empty'))),
          ),
        ],
      ),
    );
  }
}

class _SubfoldersTogglePill extends StatefulWidget {
  const _SubfoldersTogglePill({
    required this.active,
    required this.compact,
    required this.palette,
    required this.onTap,
  });

  final bool active;
  final bool compact;
  final DriveGlassPalette palette;
  final VoidCallback onTap;

  @override
  State<_SubfoldersTogglePill> createState() => _SubfoldersTogglePillState();
}

class _SubfoldersTogglePillState extends State<_SubfoldersTogglePill> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return Tooltip(
      message: 'Include videos from nested subfolders',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: GestureDetector(
          key: const Key('toolbar_recursive_toggle'),
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: AnimatedScale(
            scale: _pressed ? 0.95 : 1.0,
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOutBack,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: widget.active
                    ? palette.accentSoft
                    : (_hovered
                        ? palette.controlHoverSurface
                        : palette.controlSurface),
                borderRadius: BorderRadius.circular(GlassRadii.pill),
                border: Border.all(
                  color: widget.active
                      ? palette.accentBorder
                      : (_hovered
                          ? palette.strongHairline
                          : palette.hairlineBorder),
                  width: 0.9,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 160),
                    child: Icon(
                      widget.active
                          ? Icons.layers_rounded
                          : Icons.layers_outlined,
                      key: ValueKey<bool>(widget.active),
                      size: 14.5,
                      color: widget.active
                          ? palette.accent
                          : palette.textSecondary,
                    ),
                  ),
                  if (!widget.compact) ...<Widget>[
                    const SizedBox(width: 6),
                    Text(
                      'Include Subfolders',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight:
                            widget.active ? FontWeight.w600 : FontWeight.w500,
                        color: widget.active
                            ? palette.textPrimary
                            : palette.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SortDropdownButton extends StatefulWidget {
  const _SortDropdownButton({
    required this.currentSort,
    required this.compact,
    required this.palette,
    required this.onSelected,
  });

  final VideoSort currentSort;
  final bool compact;
  final DriveGlassPalette palette;
  final ValueChanged<VideoSort> onSelected;

  @override
  State<_SortDropdownButton> createState() => _SortDropdownButtonState();
}

class _SortDropdownButtonState extends State<_SortDropdownButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: PopupMenuButton<VideoSort>(
        key: const Key('toolbar_sort_button'),
        tooltip: 'Sort videos',
        initialValue: widget.currentSort,
        onSelected: widget.onSelected,
        position: PopupMenuPosition.under,
        offset: const Offset(0, 6),
        itemBuilder: (context) => VideoSort.values
            .map(
              (option) => PopupMenuItem<VideoSort>(
                value: option,
                height: 32,
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: 18,
                      child: option == widget.currentSort
                          ? Icon(
                              Icons.check_rounded,
                              size: 14,
                              color: palette.accent,
                            )
                          : null,
                    ),
                    Text(
                      option.label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: option == widget.currentSort
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: palette.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            )
            .toList(growable: false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: _hovered
                ? palette.controlHoverSurface
                : palette.controlSurface,
            borderRadius: BorderRadius.circular(GlassRadii.pill),
            border: Border.all(
              color:
                  _hovered ? palette.strongHairline : palette.hairlineBorder,
              width: 0.75,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.swap_vert_rounded,
                size: 14,
                color: palette.textSecondary,
              ),
              if (!widget.compact) ...<Widget>[
                const SizedBox(width: 6),
                Text(
                  widget.currentSort.label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: palette.textPrimary,
                  ),
                ),
              ],
              const SizedBox(width: 3),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 14,
                color: palette.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ThumbnailSizeSlider extends StatelessWidget {
  const _ThumbnailSizeSlider({
    required this.value,
    required this.palette,
    required this.width,
    required this.onChanged,
  });

  final double value;
  final DriveGlassPalette palette;
  final double width;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Thumbnail size (${value.round()}px)',
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: palette.controlSurface,
          borderRadius: BorderRadius.circular(GlassRadii.pill),
          border: Border.all(color: palette.hairlineBorder, width: 0.75),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.grid_on_rounded,
              size: 12,
              color: palette.textTertiary,
            ),
            SizedBox(
              width: width,
              child: Slider(
                key: const Key('toolbar_size_slider'),
                min: GalleryController.minCardWidth,
                max: GalleryController.maxCardWidth,
                value: value.clamp(
                  GalleryController.minCardWidth,
                  GalleryController.maxCardWidth,
                ),
                onChanged: onChanged,
              ),
            ),
            Icon(
              Icons.grid_view_rounded,
              size: 14,
              color: palette.textTertiary,
            ),
          ],
        ),
      ),
    );
  }
}

class _SyncButton extends StatefulWidget {
  const _SyncButton({
    required this.status,
    required this.compact,
    required this.palette,
    required this.onPressed,
  });

  final SyncStatus status;
  final bool compact;
  final DriveGlassPalette palette;
  final VoidCallback onPressed;

  @override
  State<_SyncButton> createState() => _SyncButtonState();
}

class _SyncButtonState extends State<_SyncButton>
    with SingleTickerProviderStateMixin {
  bool _hovered = false;
  bool _pressed = false;
  AnimationController? _spinController;

  @override
  void initState() {
    super.initState();
    _syncSpin();
  }

  @override
  void didUpdateWidget(covariant _SyncButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.status.running != widget.status.running) {
      _syncSpin();
    }
  }

  void _syncSpin() {
    if (widget.status.running && isAmbientMotionEnabled) {
      _spinController ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1100),
      );
      if (!_spinController!.isAnimating) {
        unawaited(_spinController!.repeat());
      }
    } else {
      _spinController?.stop();
      _spinController?.reset();
    }
  }

  @override
  void dispose() {
    _spinController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final running = widget.status.running;
    final pct = (widget.status.progress * 100).round();

    Widget syncIcon = Icon(
      Icons.sync_rounded,
      size: 14.5,
      color: running ? palette.accent : Colors.white,
    );
    if (running && _spinController != null) {
      syncIcon = RotationTransition(
        turns: _spinController!,
        child: syncIcon,
      );
    }

    return Tooltip(
      message: running
          ? (widget.status.message.isNotEmpty
              ? widget.status.message
              : 'Syncing Google Drive…')
          : 'Incremental Sync (⌘R)',
      child: MouseRegion(
        cursor: running ? SystemMouseCursors.progress : SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: GestureDetector(
          key: const Key('toolbar_sync_button'),
          onTapDown: running ? null : (_) => setState(() => _pressed = true),
          onTapUp: running ? null : (_) => setState(() => _pressed = false),
          onTapCancel: running ? null : () => setState(() => _pressed = false),
          onTap: running ? null : widget.onPressed,
          child: AnimatedScale(
            scale: _pressed ? 0.96 : 1.0,
            duration: const Duration(milliseconds: 110),
            curve: Curves.easeOutCubic,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 11),
              decoration: BoxDecoration(
                color: running
                    ? palette.accentSoft
                    : (_hovered
                        ? Color.lerp(palette.accent, Colors.white, 0.08)!
                        : palette.accent),
                borderRadius: BorderRadius.circular(GlassRadii.pill),
                border: Border.all(
                  color: running
                      ? palette.accentBorder
                      : Colors.white.withValues(alpha: 0.22),
                  width: 0.85,
                ),
                boxShadow: (!running && _hovered)
                    ? <BoxShadow>[
                        BoxShadow(
                          color: palette.accent.withValues(alpha: 0.36),
                          blurRadius: 12,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : const <BoxShadow>[],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  syncIcon,
                  if (!widget.compact || running) ...<Widget>[
                    const SizedBox(width: 6),
                    Text(
                      running
                          ? (widget.status.totalToFetch > 0
                              ? '$pct%'
                              : 'Syncing')
                          : 'Sync',
                      style: DriveGlassTheme.tabularStyle.copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: running ? palette.accent : Colors.white,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
