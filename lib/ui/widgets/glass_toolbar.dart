import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'glass_controls.dart';
import 'motion_scope.dart';
import '../../core/platform/glass_environment.dart';

/// Floating Liquid Glass top toolbar (`GlassVariant.toolbar`).
///
/// Aligned on the same top margin (`10pt`) as [GlassSidebar] for unified window
/// header rhythm. Supports native window dragging on empty space, Back/Forward
/// folder history navigation (`⌘[` / `⌘]`), the smart search capsule opening
/// [SearchPopover] on focus (`⌘F`), Include Subfolders toggle, [VideoSort]
/// options, thumbnail size slider, grid/list toggle, New Folder, Sync (`⌘R`),
/// primary Upload button, and full VoiceOver / keyboard-only traversal.
class GlassToolbar extends StatelessWidget {
  const GlassToolbar({
    super.key,
    required this.controller,
    required this.hostBridge,
    required this.searchController,
    required this.searchFocusNode,
    required this.onClearSearch,
    required this.onSubmitSearch,
    this.onOpenCommandPalette,
    this.searchBarLink,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final VoidCallback onClearSearch;
  final ValueChanged<String> onSubmitSearch;
  final VoidCallback? onOpenCommandPalette;
  final LayerLink? searchBarLink;

  static const double height = 56.0;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final uploadRefusal = controller.uploadRefusal;
    final folderRefusal = controller.newFolderRefusal;
    final listMode = controller.viewMode == GalleryViewMode.list;

    return Semantics(
      container: true,
      label: 'Toolbar',
      child: FocusTraversalGroup(
        policy: OrderedTraversalPolicy(),
        child: GlassSurface(
          hostBridge: hostBridge,
          variant: GlassVariant.toolbar,
          elevated: true,
          child: GestureDetector(
            key: const Key('toolbar_drag_region'),
            behavior: HitTestBehavior.translucent,
            onPanStart: (_) => unawaited(hostBridge.performWindowDrag()),
            // The transparent title bar band is Flutter's, so AppKit never sees
            // the double-click that zooms a macOS window.
            child: TitlebarDoubleClickRegion(
              hostBridge: hostBridge,
              detectorKey: const Key('toolbar_double_click_region'),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: height),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: GlassSpace.md,
                    vertical: GlassSpace.xs,
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // Upload, New Folder and the view toggle need room: labels go first.
                      final maxWidth = constraints.maxWidth;
                      final compact =
                          maxWidth < GlassWindow.toolbarCompactWidth;
                      final ultraCompact =
                          maxWidth < GlassWindow.toolbarUltraCompactWidth;
                      final narrow = maxWidth < GlassWindow.toolbarNarrowWidth;
                      final tightDesktop =
                          maxWidth < GlassWindow.toolbarTightWidth;
                      final showRecursiveLabel =
                          maxWidth >= GlassWindow.toolbarRecursiveLabelWidth;
                      final showFoldersFirstLabel =
                          maxWidth >= GlassWindow.toolbarFoldersFirstLabelWidth;
                      final gap = ultraCompact
                          ? GlassSpace.xs
                          : (tightDesktop ? GlassSpace.xsPlus : GlassSpace.sm);
                      const rest = GlassControl.searchWidth;
                      const focused = GlassControl.searchFocusedWidth;
                      final searchBaseWidth = narrow
                          ? (maxWidth < GlassControl.searchTinyBreakpoint
                                ? rest.tiny
                                : (maxWidth <
                                          GlassControl.searchNarrowBreakpoint
                                      ? rest.narrow
                                      : rest.small))
                          : (ultraCompact
                                ? rest.compact
                                : (tightDesktop ? rest.tight : rest.wide));
                      final searchFocusedWidth = narrow
                          ? (maxWidth < GlassControl.searchTinyBreakpoint
                                ? focused.tiny
                                : (maxWidth <
                                          GlassControl.searchNarrowBreakpoint
                                      ? focused.narrow
                                      : focused.small))
                          : (ultraCompact
                                ? focused.compact
                                : (tightDesktop
                                      ? focused.tight
                                      : focused.wide));
                      return Row(
                        children: <Widget>[
                          GlassPill(
                            key: const Key('toolbar_sidebar_toggle'),
                            icon: controller.sidebarCollapsed
                                ? Icons.view_sidebar_outlined
                                : Icons.view_sidebar_rounded,
                            semanticLabel: controller.sidebarCollapsed
                                ? 'Show Sidebar'
                                : 'Hide Sidebar',
                            semanticHint: 'Toggle Sidebar, Option Command S',
                            tooltip: 'Toggle Sidebar (⌥⌘S)',
                            active: !controller.sidebarCollapsed,
                            toggled: !controller.sidebarCollapsed,
                            action: true,
                            onTap: controller.toggleSidebarCollapsed,
                          ),
                          SizedBox(width: gap),
                          if (maxWidth >=
                              GlassWindow.toolbarHistoryWidth) ...<Widget>[
                            GlassPill(
                              key: const Key('toolbar_back_button'),
                              icon: Icons.chevron_left_rounded,
                              semanticLabel: 'Back',
                              semanticHint: 'Shortcut Command Left Bracket',
                              tooltip: 'Back (⌘[)',
                              action: true,
                              onTap: controller.canGoBack
                                  ? controller.goBack
                                  : null,
                            ),
                            const SizedBox(width: GlassSpace.xxs),
                            GlassPill(
                              key: const Key('toolbar_forward_button'),
                              icon: Icons.chevron_right_rounded,
                              semanticLabel: 'Forward',
                              semanticHint: 'Shortcut Command Right Bracket',
                              tooltip: 'Forward (⌘])',
                              action: true,
                              onTap: controller.canGoForward
                                  ? controller.goForward
                                  : null,
                            ),
                            SizedBox(width: gap),
                          ],
                          // The breadcrumb lives in the main pane header; this
                          // space stays a window drag region.
                          const Spacer(),
                          _SearchPill(
                            controller: searchController,
                            focusNode: searchFocusNode,
                            palette: palette,
                            baseWidth: searchBaseWidth,
                            focusedWidth: searchFocusedWidth,
                            popoverLink: searchBarLink,
                            onFocusOpen: controller.openSearchPopover,
                            onChanged: controller.setSearchQueryDebounced,
                            onSubmitted: onSubmitSearch,
                            onClear: onClearSearch,
                            onOpenCommandPalette: onOpenCommandPalette,
                            hint: isVideoScope(controller.query.scope)
                                ? 'Search videos, 4k, >10m…'
                                : 'Search files',
                          ),
                          if (controller.query.scope == LibraryScope.myDrive &&
                              maxWidth >= 540) ...<Widget>[
                            SizedBox(width: gap),
                            GlassPill(
                              key: const Key('toolbar_recursive_toggle'),
                              semanticLabel: 'Include Subfolders',
                              semanticHint:
                                  'Toggle videos from nested subfolders',
                              tooltip: 'Include videos from nested subfolders',
                              icon: controller.query.recursive
                                  ? Icons.layers_rounded
                                  : Icons.layers_outlined,
                              label: showRecursiveLabel
                                  ? 'Include Subfolders'
                                  : null,
                              active: controller.query.recursive,
                              toggled: controller.query.recursive,
                              action: true,
                              onTap: controller.toggleRecursive,
                            ),
                          ],
                          if (maxWidth >= 760) ...<Widget>[
                            SizedBox(width: gap),
                            GlassPill(
                              key: const Key('toolbar_folders_first_toggle'),
                              semanticLabel: 'Keep Folders First',
                              semanticHint:
                                  'Toggle showing folders before files',
                              tooltip: 'Keep Folders First',
                              icon: controller.foldersFirst
                                  ? Icons.create_new_folder_rounded
                                  : Icons.folder_off_outlined,
                              label: showFoldersFirstLabel
                                  ? 'Folders First'
                                  : null,
                              active: controller.foldersFirst,
                              toggled: controller.foldersFirst,
                              action: true,
                              onTap: controller.toggleFoldersFirst,
                            ),
                          ],
                          if (maxWidth >= 380) ...<Widget>[
                            SizedBox(width: gap),
                            _SortDropdownButton(
                              currentSort: controller.query.sort,
                              foldersFirst: controller.foldersFirst,
                              compact: ultraCompact || compact,
                              palette: palette,
                              onSelected: controller.setSort,
                              onToggleFoldersFirst:
                                  controller.toggleFoldersFirst,
                            ),
                          ],
                          if (maxWidth >=
                              GlassWindow.toolbarNarrowWidth) ...<Widget>[
                            SizedBox(width: gap),
                            ValueListenableBuilder<double>(
                              valueListenable: controller.browser.cardMinWidth,
                              builder: (context, width, _) =>
                                  _ThumbnailSizeSlider(
                                    value: width,
                                    palette: palette,
                                    width: ultraCompact
                                        ? GlassControl.sliderCompact
                                        : (tightDesktop
                                              ? GlassControl.sliderTight
                                              : GlassControl.sliderWide),
                                    onChanged: controller.setCardMinWidth,
                                  ),
                            ),
                          ],
                          if (maxWidth >= 260) ...<Widget>[
                            SizedBox(width: gap),
                            GlassPill(
                              key: const Key('toolbar_preview_toggle'),
                              icon: controller.previewPanelOpen
                                  ? Icons.vertical_split_rounded
                                  : Icons.vertical_split_outlined,
                              semanticLabel: controller.previewPanelOpen
                                  ? 'Hide Preview Panel'
                                  : 'Show Preview Panel',
                              semanticHint: 'Shortcut Option Command I',
                              tooltip: 'Toggle Preview Panel (⌥⌘I)',
                              active: controller.previewPanelOpen,
                              toggled: controller.previewPanelOpen,
                              action: true,
                              onTap: controller.togglePreviewPanel,
                            ),
                          ],
                          // Below this the view toggle yields to the search
                          // capsule's floor with a query (CodeRabbit D).
                          if (maxWidth >=
                              GlassControl.viewToggleBreakpoint) ...<Widget>[
                            SizedBox(width: gap),
                            GlassPill(
                              key: const Key('toolbar_view_toggle'),
                              semanticLabel: listMode
                                  ? 'Show as icons'
                                  : 'Show as list',
                              tooltip: listMode
                                  ? 'Show as icons'
                                  : 'Show as list',
                              icon: listMode
                                  ? Icons.grid_view_rounded
                                  : Icons.view_list_rounded,
                              action: true,
                              onTap: controller.toggleViewMode,
                            ),
                          ],
                          if (maxWidth >= 540) ...<Widget>[
                            SizedBox(width: gap),
                            GlassPill(
                              key: const Key('toolbar_new_folder'),
                              semanticLabel: 'New Folder',
                              semanticHint: folderRefusal,
                              tooltip: folderRefusal ?? 'New Folder',
                              icon: Icons.create_new_folder_rounded,
                              action: true,
                              onTap: folderRefusal == null
                                  ? () => unawaited(controller.newFolder())
                                  : null,
                            ),
                          ],
                          if (maxWidth >= 320) ...<Widget>[
                            SizedBox(width: gap),
                            _SyncButton(
                              status: controller.syncStatus,
                              compact: ultraCompact,
                              palette: palette,
                              onPressed: () =>
                                  unawaited(controller.triggerSync()),
                            ),
                          ],
                          SizedBox(width: gap),
                          GlassPill(
                            key: const Key('toolbar_upload_button'),
                            semanticLabel: 'Upload',
                            semanticHint: uploadRefusal,
                            prominent: true,
                            tooltip: uploadRefusal ?? 'Upload files or folders',
                            icon: Icons.upload_rounded,
                            label: compact ? null : 'Upload',
                            onTap: uploadRefusal == null
                                ? () => unawaited(controller.uploadItems())
                                : null,
                          ),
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
    required this.hint,
    this.onOpenCommandPalette,
    this.popoverLink,
  });

  /// Anchors the search popover; see [_SearchPillState.build].
  final LayerLink? popoverLink;
  final String hint;
  final TextEditingController controller;
  final FocusNode focusNode;
  final DriveGlassPalette palette;
  final double baseWidth;
  final double focusedWidth;
  final VoidCallback onFocusOpen;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onClear;
  final VoidCallback? onOpenCommandPalette;

  @override
  State<_SearchPill> createState() => _SearchPillState();
}

class _SearchPillState extends State<_SearchPill> {
  static const double _iconSize = GlassControl.iconBody;

  /// Narrowest capsule that still fits the icon, a typing area and the
  /// Clear target (each at least the minimum hit target) inside its
  /// padding and focused border. Narrow toolbar breakpoints go below it, so
  /// it floors the width whenever the field is focused or holds a query.
  static const double _minInnerWithClear =
      _iconSize +
      GlassSpace.xsPlus +
      GlassControl.minHitTarget + // typing area
      GlassControl.chipHeight; // Clear, an icon-only chip pill
  static const double _minWithClear =
      2 * (GlassSpace.smPlus + GlassControl.focusedField) + _minInnerWithClear;

  bool _hovered = false;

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
        ? palette.fieldFocusedSurface
        : (_hovered ? palette.fieldHoverSurface : palette.fieldSurface);

    final pill = MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: GlassEnvironment.motionOf(context).base,
        curve: GlassMotion.standard,
        width: math.max(
          focused ? widget.focusedWidth : widget.baseWidth,
          focused || hasText ? _minWithClear : 0,
        ),
        constraints: const BoxConstraints(minHeight: GlassControl.height),
        padding: const EdgeInsets.symmetric(
          horizontal: GlassSpace.smPlus,
          vertical: GlassSpace.xxs,
        ),
        decoration: BoxDecoration(
          color: capsuleFill,
          borderRadius: BorderRadius.circular(GlassRadii.pill),
          border: Border.all(
            color: focused ? palette.accent : palette.strongHairline,
            width: focused
                ? GlassControl.focusedField
                : (_hovered
                      ? GlassControl.borderHoverOf(context)
                      : GlassEnvironment.hairlineOf(context)),
          ),
          boxShadow: focused
              ? GlassElevation.focusGlow(palette.accent)
              : const <BoxShadow>[],
        ),
        child: LayoutBuilder(
          builder: (context, innerConstraints) {
            final innerWidth = innerConstraints.maxWidth;
            final showFullShortcut = innerWidth >= 166;
            final showCompactShortcut = !showFullShortcut && innerWidth >= 96;
            // Keep the field itself usable: in a narrow capsule the magnifier
            // yields before the query renders into a sliver.
            final showLeadingIcon =
                innerWidth - _iconSize - GlassSpace.xsPlus >=
                GlassWindow.searchFieldMinWidth;
            return Row(
              children: <Widget>[
                if (showLeadingIcon) ...<Widget>[
                  ExcludeSemantics(
                    child: Icon(
                      Icons.search_rounded,
                      size: _iconSize,
                      color: focused
                          ? palette.accentText
                          : palette.textSecondary,
                    ),
                  ),
                  const SizedBox(width: GlassSpace.xsPlus),
                ],
                Expanded(
                  child: Semantics(
                    textField: true,
                    label: 'Search library',
                    hint: 'Shortcut Command F',
                    child: TextField(
                      key: const Key('toolbar_search_field'),
                      controller: widget.controller,
                      focusNode: widget.focusNode,
                      onTap: widget.onFocusOpen,
                      onChanged: widget.onChanged,
                      onSubmitted: widget.onSubmitted,
                      style: GlassText.body(color: palette.textPrimary),
                      cursorColor: palette.accent,
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                        hintText: widget.hint,
                        hintStyle: GlassText.body(color: palette.textTertiary),
                      ),
                    ),
                  ),
                ),
                // Hidden while the capsule is still widening to fit it.
                if (hasText && innerWidth >= _minInnerWithClear)
                  GlassPill(
                    key: const Key('toolbar_search_clear'),
                    icon: Icons.cancel_rounded,
                    chip: true,
                    borderless: true,
                    action: true,
                    semanticLabel: 'Clear search',
                    tooltip: 'Clear search',
                    onTap: widget.onClear,
                  )
                else if (!hasText &&
                    !focused &&
                    widget.onOpenCommandPalette != null &&
                    (showFullShortcut || showCompactShortcut))
                  GlassPressable(
                    key: const ValueKey<String>('shortcut'),
                    onTap: widget.onOpenCommandPalette,
                    semanticLabel: 'Open Command Palette',
                    semanticHint: 'Shortcut Command K',
                    excludeChildSemantics: true,
                    tooltip: 'Command Palette (⌘K)',
                    borderRadius: GlassRadii.badge,
                    builder: (context, hovered, _) => Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: GlassSpace.xsPlus,
                        vertical: GlassSpace.xxs,
                      ),
                      decoration: BoxDecoration(
                        color: hovered
                            ? palette.controlHoverSurface
                            : palette.controlSurface,
                        borderRadius: BorderRadius.circular(GlassRadii.badge),
                        border: Border.all(
                          color: hovered
                              ? palette.strongHairline
                              : palette.hairlineBorder,
                          width: GlassEnvironment.hairlineOf(context),
                        ),
                      ),
                      child: Text(
                        showFullShortcut ? '⌘F / ⌘K' : '⌘K',
                        maxLines: 1,
                        softWrap: false,
                        style: GlassText.micro(
                          weight: FontWeight.w500,
                          color: hovered
                              ? palette.textPrimary
                              : palette.textTertiary,
                          tabular: true,
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
    final link = widget.popoverLink;
    if (link == null) return pill;
    // The popover hangs from where the capsule's left edge will be once it
    // has widened, so it does not chase the capsule while that animates.
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        pill,
        Positioned(
          right: math.max(widget.focusedWidth, _minWithClear),
          bottom: 0,
          child: CompositedTransformTarget(
            link: link,
            child: const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }
}

class _SortDropdownButton extends StatefulWidget {
  const _SortDropdownButton({
    required this.currentSort,
    required this.foldersFirst,
    required this.compact,
    required this.palette,
    required this.onSelected,
    required this.onToggleFoldersFirst,
  });

  final VideoSort currentSort;
  final bool foldersFirst;
  final bool compact;
  final DriveGlassPalette palette;
  final ValueChanged<VideoSort> onSelected;
  final VoidCallback onToggleFoldersFirst;

  @override
  State<_SortDropdownButton> createState() => _SortDropdownButtonState();
}

class _SortDropdownButtonState extends State<_SortDropdownButton> {
  static const String _foldersFirstAction = '__folders_first__';

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return Semantics(
      button: true,
      label: 'Sort by ${widget.currentSort.label}',
      hint: 'Opens sort order menu',
      child: PopupMenuButton<Object>(
        key: const Key('toolbar_sort_button'),
        tooltip: 'Sort files',
        borderRadius: BorderRadius.circular(GlassRadii.pill),
        onSelected: (value) {
          if (value == _foldersFirstAction) {
            widget.onToggleFoldersFirst();
          } else if (value is VideoSort) {
            widget.onSelected(value);
          }
        },
        position: PopupMenuPosition.under,
        offset: const Offset(0, GlassSpace.xsPlus),
        itemBuilder: (context) => <PopupMenuEntry<Object>>[
          ...VideoSort.values.map(
            (option) => PopupMenuItem<Object>(
              value: option,
              height: GlassControl.height,
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: GlassControl.menuCheckColumn,
                    child: option == widget.currentSort
                        ? Icon(
                            Icons.check_rounded,
                            size: GlassControl.iconSmall,
                            color: palette.accentText,
                          )
                        : null,
                  ),
                  Flexible(
                    child: Text(
                      option.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GlassText.body(
                        weight: option == widget.currentSort
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const PopupMenuDivider(height: GlassSpace.sm),
          PopupMenuItem<Object>(
            key: const Key('toolbar_folders_first_menu_item'),
            value: _foldersFirstAction,
            height: GlassControl.height,
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: GlassControl.menuCheckColumn,
                  child: widget.foldersFirst
                      ? Icon(
                          Icons.check_rounded,
                          size: GlassControl.iconSmall,
                          color: palette.accentText,
                        )
                      : null,
                ),
                Flexible(
                  child: Text(
                    'Keep Folders First',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GlassText.body(
                      weight: widget.foldersFirst
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: palette.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        child: GlassPill(
          focusable: false,
          staticLabel: true,
          child: ExcludeSemantics(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.swap_vert_rounded,
                  size: GlassControl.iconSmall,
                  color: palette.textSecondary,
                ),
                if (!widget.compact) ...<Widget>[
                  const SizedBox(width: GlassSpace.xsPlus),
                  Text(
                    widget.currentSort.label,
                    style: GlassText.callout(
                      weight: FontWeight.w500,
                      color: palette.textPrimary,
                    ),
                  ),
                ],
                const SizedBox(width: GlassSpace.xs),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: GlassControl.iconSmall,
                  color: palette.textTertiary,
                ),
              ],
            ),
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
    return Semantics(
      container: true,
      label: 'Thumbnail size',
      child: Tooltip(
        message: 'Thumbnail size (${value.round()}px)',
        child: Container(
          constraints: const BoxConstraints(minHeight: GlassControl.height),
          padding: const EdgeInsets.symmetric(horizontal: GlassSpace.sm),
          decoration: BoxDecoration(
            color: palette.controlSurface,
            borderRadius: BorderRadius.circular(GlassRadii.pill),
            border: Border.all(
              color: palette.hairlineBorder,
              width: GlassEnvironment.hairlineOf(context),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ExcludeSemantics(
                child: Icon(
                  Icons.grid_on_rounded,
                  size: GlassControl.iconMicro,
                  color: palette.textTertiary,
                ),
              ),
              SizedBox(
                width: width,
                child: Slider(
                  key: const Key('toolbar_size_slider'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: GlassSpace.sm,
                  ),
                  min: GalleryController.minCardWidth,
                  max: GalleryController.maxCardWidth,
                  value: value.clamp(
                    GalleryController.minCardWidth,
                    GalleryController.maxCardWidth,
                  ),
                  semanticFormatterCallback: (v) => '${v.round()} pixels',
                  onChanged: onChanged,
                ),
              ),
              ExcludeSemantics(
                child: Icon(
                  Icons.grid_view_rounded,
                  size: GlassControl.iconSmall,
                  color: palette.textTertiary,
                ),
              ),
            ],
          ),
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
  AnimationController? _spinController;
  bool _ambientEnabled = false;

  /// Looping, as opposed to idle or finishing its last turn.
  bool _repeating = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = MotionScope.isAmbientEnabled(context);
    if (next != _ambientEnabled) {
      _ambientEnabled = next;
    }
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
    if (widget.status.running && _ambientEnabled) {
      _spinController ??= AnimationController(
        vsync: this,
        duration: GlassAmbientMotion.spin,
      );
      // Also replaces a last turn still finishing when a sync starts again.
      if (!_repeating) {
        _repeating = true;
        unawaited(_spinController!.repeat());
      }
    } else if (_spinController != null) {
      _repeating = false;
      final remaining = (1.0 - _spinController!.value).clamp(0.0, 1.0);
      if (_ambientEnabled && remaining > 0.02 && _spinController!.isAnimating) {
        final ms = (remaining * GlassAmbientMotion.spin.inMilliseconds)
            .round()
            .clamp(90, 520);
        unawaited(
          _spinController!
              .animateTo(
                1.0,
                duration: Duration(milliseconds: ms),
                curve: Curves.easeOutCubic,
              )
              .then((_) {
                if (mounted && !_repeating) _spinController?.value = 0.0;
              }),
        );
      } else {
        _spinController!
          ..stop()
          ..reset();
      }
    }
  }

  @override
  void dispose() {
    _spinController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final running = widget.status.running;
    final pct = (widget.status.progress * 100).round();

    Widget syncIcon = const Icon(Icons.sync_rounded);
    if (_spinController != null && _ambientEnabled) {
      syncIcon = RotationTransition(turns: _spinController!, child: syncIcon);
    }

    return GlassPill(
      key: const Key('toolbar_sync_button'),
      semanticLabel: running
          ? (widget.status.totalToFetch > 0
                ? 'Syncing Google Drive, $pct percent'
                : 'Syncing Google Drive')
          : 'Incremental Sync',
      semanticHint: running ? 'Sync in progress' : 'Shortcut Command R',
      tooltip: running
          ? (widget.status.message.isNotEmpty
                ? widget.status.message
                : 'Syncing Google Drive…')
          : 'Incremental Sync (⌘R)',
      cursor: running ? SystemMouseCursors.progress : null,
      // Busy is an accent tint, not `active`, which announces a selection.
      tint: running ? DriveGlassPalette.of(context).accentText : null,
      action: true,
      onTap: running ? null : widget.onPressed,
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            syncIcon,
            if (!widget.compact) ...<Widget>[
              const SizedBox(width: GlassSpace.xsPlus),
              Stack(
                alignment: Alignment.centerLeft,
                children: <Widget>[
                  // Reserves the widest label so the toolbar never shifts.
                  const Visibility.maintain(
                    visible: false,
                    child: Text('100%'),
                  ),
                  Text(
                    running && widget.status.totalToFetch > 0
                        ? '$pct%'
                        : 'Sync',
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
