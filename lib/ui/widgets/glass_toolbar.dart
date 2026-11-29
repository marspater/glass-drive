import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'glass_controls.dart';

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
            child: SizedBox(
              height: height,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: GlassSpace.md),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // Upload, New Folder and the view toggle need room: labels go first.
                    final maxWidth = constraints.maxWidth;
                    final compact = maxWidth < 960;
                    final ultraCompact = maxWidth < 740;
                    final narrow = maxWidth < 540;
                    final tightDesktop = maxWidth < 1140;
                    final showRecursiveLabel = maxWidth >= 1240;
                    final showFoldersFirstLabel = maxWidth >= 1280;
                    final gap = ultraCompact
                        ? GlassSpace.xs
                        : (tightDesktop ? GlassSpace.xsPlus : GlassSpace.sm);
                    final searchBaseWidth = narrow
                        ? (maxWidth < 280
                              ? 52.0
                              : (maxWidth < 420 ? 72.0 : 86.0))
                        : (ultraCompact
                              ? 112.0
                              : (tightDesktop ? 140.0 : 172.0));
                    final searchFocusedWidth = narrow
                        ? (maxWidth < 280
                              ? 60.0
                              : (maxWidth < 420 ? 84.0 : 98.0))
                        : (ultraCompact
                              ? 128.0
                              : (tightDesktop ? 158.0 : 200.0));
                    return Row(
                      children: <Widget>[
                        _ToolbarIconToggleButton(
                          buttonKey: const Key('toolbar_sidebar_toggle'),
                          icon: controller.sidebarCollapsed
                              ? Icons.view_sidebar_outlined
                              : Icons.view_sidebar_rounded,
                          label: controller.sidebarCollapsed
                              ? 'Show Sidebar'
                              : 'Hide Sidebar',
                          tooltip: 'Toggle Sidebar (⌥⌘S)',
                          active: !controller.sidebarCollapsed,
                          palette: palette,
                          onTap: controller.toggleSidebarCollapsed,
                        ),
                        SizedBox(width: gap),
                        if (maxWidth >= 600) ...<Widget>[
                          _HistoryNavButton(
                            buttonKey: const Key('toolbar_back_button'),
                            icon: Icons.chevron_left_rounded,
                            label: 'Back',
                            tooltip: 'Back (⌘[)',
                            enabled: controller.canGoBack,
                            palette: palette,
                            onTap: controller.canGoBack
                                ? controller.goBack
                                : null,
                          ),
                          const SizedBox(width: GlassSpace.xxs),
                          _HistoryNavButton(
                            buttonKey: const Key('toolbar_forward_button'),
                            icon: Icons.chevron_right_rounded,
                            label: 'Forward',
                            tooltip: 'Forward (⌘])',
                            enabled: controller.canGoForward,
                            palette: palette,
                            onTap: controller.canGoForward
                                ? controller.goForward
                                : null,
                          ),
                          SizedBox(width: gap),
                        ],
                        // The breadcrumb lives in the main pane header; this
                        // space stays a window drag region.
                        const Spacer(),
                        if (searchBarLink != null)
                          CompositedTransformTarget(
                            link: searchBarLink!,
                            child: _SearchPill(
                              controller: searchController,
                              focusNode: searchFocusNode,
                              palette: palette,
                              baseWidth: searchBaseWidth,
                              focusedWidth: searchFocusedWidth,
                              onFocusOpen: controller.openSearchPopover,
                              onChanged: controller.setSearchQueryDebounced,
                              onSubmitted: onSubmitSearch,
                              onClear: onClearSearch,
                              onOpenCommandPalette: onOpenCommandPalette,
                              hint: isVideoScope(controller.query.scope)
                                  ? 'Search videos, 4k, >10m…'
                                  : 'Search files',
                            ),
                          )
                        else
                          _SearchPill(
                            controller: searchController,
                            focusNode: searchFocusNode,
                            palette: palette,
                            baseWidth: searchBaseWidth,
                            focusedWidth: searchFocusedWidth,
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
                          _FocusableToolbarControl(
                            semanticLabel: 'Include Subfolders',
                            semanticHint:
                                'Toggle videos from nested subfolders',
                            toggled: controller.query.recursive,
                            borderRadius: GlassRadii.pill,
                            palette: palette,
                            onActivate: controller.toggleRecursive,
                            child: Semantics(
                              label: 'Include Subfolders',
                              child: GlassPill(
                                key: const Key('toolbar_recursive_toggle'),
                                tooltip:
                                    'Include videos from nested subfolders',
                                icon: controller.query.recursive
                                    ? Icons.layers_rounded
                                    : Icons.layers_outlined,
                                label: showRecursiveLabel
                                    ? 'Include Subfolders'
                                    : null,
                                active: controller.query.recursive,
                                onTap: controller.toggleRecursive,
                              ),
                            ),
                          ),
                        ],
                        if (maxWidth >= 760) ...<Widget>[
                          SizedBox(width: gap),
                          _FocusableToolbarControl(
                            semanticLabel: 'Keep Folders First',
                            semanticHint: 'Toggle showing folders before files',
                            toggled: controller.foldersFirst,
                            borderRadius: GlassRadii.pill,
                            palette: palette,
                            onActivate: controller.toggleFoldersFirst,
                            child: Semantics(
                              label: 'Keep Folders First',
                              child: GlassPill(
                                key: const Key('toolbar_folders_first_toggle'),
                                tooltip: 'Keep Folders First',
                                icon: controller.foldersFirst
                                    ? Icons.create_new_folder_rounded
                                    : Icons.folder_off_outlined,
                                label: showFoldersFirstLabel
                                    ? 'Folders First'
                                    : null,
                                active: controller.foldersFirst,
                                onTap: controller.toggleFoldersFirst,
                              ),
                            ),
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
                            onToggleFoldersFirst: controller.toggleFoldersFirst,
                          ),
                        ],
                        if (maxWidth >= 540) ...<Widget>[
                          SizedBox(width: gap),
                          ValueListenableBuilder<double>(
                            valueListenable: controller.browser.cardMinWidth,
                            builder: (context, width, _) =>
                                _ThumbnailSizeSlider(
                                  value: width,
                                  palette: palette,
                                  width: ultraCompact
                                      ? 42
                                      : (tightDesktop ? 52 : 72),
                                  onChanged: controller.setCardMinWidth,
                                ),
                          ),
                        ],
                        if (maxWidth >= 260) ...<Widget>[
                          SizedBox(width: gap),
                          _ToolbarIconToggleButton(
                            buttonKey: const Key('toolbar_preview_toggle'),
                            icon: controller.previewPanelOpen
                                ? Icons.vertical_split_rounded
                                : Icons.vertical_split_outlined,
                            label: controller.previewPanelOpen
                                ? 'Hide Preview Panel'
                                : 'Show Preview Panel',
                            tooltip: 'Toggle Preview Panel (⌥⌘I)',
                            active: controller.previewPanelOpen,
                            palette: palette,
                            onTap: controller.togglePreviewPanel,
                          ),
                        ],
                        if (maxWidth >= 200) ...<Widget>[
                          SizedBox(width: gap),
                          _FocusableToolbarControl(
                            semanticLabel: listMode
                                ? 'Show as icons'
                                : 'Show as list',
                            borderRadius: GlassRadii.pill,
                            palette: palette,
                            onActivate: controller.toggleViewMode,
                            child: GlassPill(
                              key: const Key('toolbar_view_toggle'),
                              tooltip: listMode
                                  ? 'Show as icons'
                                  : 'Show as list',
                              icon: listMode
                                  ? Icons.grid_view_rounded
                                  : Icons.view_list_rounded,
                              onTap: controller.toggleViewMode,
                            ),
                          ),
                        ],
                        if (maxWidth >= 540) ...<Widget>[
                          SizedBox(width: gap),
                          _FocusableToolbarControl(
                            semanticLabel: 'New Folder',
                            semanticHint: folderRefusal,
                            enabled: folderRefusal == null,
                            borderRadius: GlassRadii.pill,
                            palette: palette,
                            onActivate: folderRefusal == null
                                ? () => unawaited(controller.newFolder())
                                : null,
                            child: GlassPill(
                              key: const Key('toolbar_new_folder'),
                              tooltip: folderRefusal ?? 'New Folder',
                              icon: Icons.create_new_folder_rounded,
                              action: true,
                              onTap: folderRefusal == null
                                  ? () => unawaited(controller.newFolder())
                                  : null,
                            ),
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
                        _FocusableToolbarControl(
                          semanticLabel: 'Upload',
                          semanticHint: uploadRefusal,
                          enabled: uploadRefusal == null,
                          borderRadius: GlassRadii.pill,
                          palette: palette,
                          onActivate: uploadRefusal == null
                              ? () => unawaited(controller.uploadItems())
                              : null,
                          child: GlassPill(
                            key: const Key('toolbar_upload_button'),
                            prominent: true,
                            tooltip: uploadRefusal ?? 'Upload files or folders',
                            icon: Icons.upload_rounded,
                            label: compact ? null : 'Upload',
                            onTap: uploadRefusal == null
                                ? () => unawaited(controller.uploadItems())
                                : null,
                          ),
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
    );
  }
}

class _HistoryNavButton extends StatefulWidget {
  const _HistoryNavButton({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.enabled,
    required this.palette,
    required this.onTap,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final String tooltip;
  final bool enabled;
  final DriveGlassPalette palette;
  final VoidCallback? onTap;

  @override
  State<_HistoryNavButton> createState() => _HistoryNavButtonState();
}

class _HistoryNavButtonState extends State<_HistoryNavButton> {
  bool _focused = false;

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (!widget.enabled || widget.onTap == null) return KeyEventResult.ignored;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter ||
        event.logicalKey == LogicalKeyboardKey.space) {
      widget.onTap!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return Semantics(
      button: true,
      enabled: widget.enabled,
      focused: _focused,
      label: widget.label,
      hint: widget.tooltip,
      onTap: widget.onTap,
      child: Focus(
        canRequestFocus: widget.enabled,
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onKeyEvent: _handleKeyEvent,
        child: GlassPressable(
          focusable: false, // the Focus above is the tab stop
          key: widget.buttonKey,
          tooltip: widget.tooltip,
          onTap: widget.onTap,
          hoverScale: 1.08,
          builder: (context, hovered, _) => AnimatedContainer(
            duration: GlassMotion.fast,
            width: GlassControl.height,
            height: GlassControl.height,
            decoration: BoxDecoration(
              color: (widget.enabled && hovered)
                  ? palette.controlHoverSurface
                  // Scale the token's own alpha: setting it makes solid white.
                  : palette.controlSurface.withValues(
                      alpha:
                          palette.controlSurface.a *
                          (widget.enabled ? 1.0 : 0.45),
                    ),
              borderRadius: BorderRadius.circular(GlassRadii.pill),
              border: Border.all(
                color: _focused
                    ? palette.accent
                    : (widget.enabled && hovered
                          ? palette.strongHairline
                          : palette.hairlineBorder),
                width: _focused ? 2 : GlassControl.hairline,
              ),
            ),
            child: Icon(
              widget.icon,
              size: 16,
              color: widget.enabled
                  ? (hovered ? palette.textPrimary : palette.textSecondary)
                  : palette.textTertiary.withValues(alpha: 0.5),
            ),
          ),
        ),
      ),
    );
  }
}

class _FocusableToolbarControl extends StatefulWidget {
  const _FocusableToolbarControl({
    required this.semanticLabel,
    required this.borderRadius,
    required this.palette,
    required this.child,
    this.semanticHint,
    this.toggled,
    this.enabled = true,
    this.onActivate,
  });

  final String semanticLabel;
  final String? semanticHint;
  final bool? toggled;
  final bool enabled;
  final double borderRadius;
  final DriveGlassPalette palette;
  final VoidCallback? onActivate;
  final Widget child;

  @override
  State<_FocusableToolbarControl> createState() =>
      _FocusableToolbarControlState();
}

class _FocusableToolbarControlState extends State<_FocusableToolbarControl> {
  bool _focused = false;

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (!widget.enabled || widget.onActivate == null) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter ||
        event.logicalKey == LogicalKeyboardKey.space) {
      widget.onActivate!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: widget.enabled,
      toggled: widget.toggled,
      focused: _focused,
      label: widget.semanticLabel,
      hint: widget.semanticHint,
      onTap: widget.enabled ? widget.onActivate : null,
      child: Focus(
        canRequestFocus: widget.enabled,
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onKeyEvent: _handleKeyEvent,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.borderRadius),
            border: _focused
                ? Border.all(color: widget.palette.accent, width: 2)
                : null,
          ),
          // This wrapper is the tab stop; the pill inside must not be another.
          child: ExcludeFocus(child: widget.child),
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
  });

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
      duration: GlassMotion.base,
      curve: GlassMotion.standard,
      width: focused ? widget.focusedWidth : widget.baseWidth,
      height: GlassControl.height,
      padding: const EdgeInsets.symmetric(horizontal: GlassSpace.smPlus),
      decoration: BoxDecoration(
        color: capsuleFill,
        borderRadius: BorderRadius.circular(GlassRadii.pill),
        border: Border.all(
          color: focused ? palette.accentBorder : palette.strongHairline,
          width: focused ? 1.2 : GlassControl.hairline,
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
      child: LayoutBuilder(
        builder: (context, innerConstraints) {
          final innerWidth = innerConstraints.maxWidth;
          final showFullShortcut = innerWidth >= 166;
          final showCompactShortcut = !showFullShortcut && innerWidth >= 96;
          return Row(
            children: <Widget>[
              ExcludeSemantics(
                child: Icon(
                  Icons.search_rounded,
                  size: 15,
                  color: focused ? palette.accent : palette.textSecondary,
                ),
              ),
              const SizedBox(width: GlassSpace.xsPlus),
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
                    style: TextStyle(
                      fontSize: GlassType.body,
                      fontWeight: FontWeight.w400,
                      color: palette.textPrimary,
                    ),
                    cursorColor: palette.accent,
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText: widget.hint,
                      hintStyle: TextStyle(
                        fontSize: GlassType.body,
                        color: palette.textTertiary,
                      ),
                    ),
                  ),
                ),
              ),
              if (hasText)
                Semantics(
                  key: const ValueKey<String>('clear'),
                  button: true,
                  label: 'Clear search',
                  onTap: widget.onClear,
                  child: GlassPill(
                    key: const Key('toolbar_search_clear'),
                    icon: Icons.cancel_rounded,
                    chip: true,
                    borderless: true,
                    tooltip: 'Clear search',
                    onTap: widget.onClear,
                  ),
                )
              else if (!focused && (showFullShortcut || showCompactShortcut))
                ExcludeSemantics(
                  key: const ValueKey<String>('shortcut'),
                  child: GestureDetector(
                    onTap: widget.onOpenCommandPalette,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: GlassSpace.xsPlus,
                        vertical: GlassSpace.xxs,
                      ),
                      decoration: BoxDecoration(
                        color: palette.controlSurface,
                        borderRadius: BorderRadius.circular(GlassRadii.badge),
                        border: Border.all(
                          color: palette.hairlineBorder,
                          width: GlassControl.hairline,
                        ),
                      ),
                      child: Text(
                        showFullShortcut ? '⌘F / ⌘K' : '⌘K',
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: GlassType.micro,
                          fontWeight: FontWeight.w500,
                          color: palette.textTertiary,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _ToolbarIconToggleButton extends StatefulWidget {
  const _ToolbarIconToggleButton({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.active,
    required this.palette,
    required this.onTap,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final String tooltip;
  final bool active;
  final DriveGlassPalette palette;
  final VoidCallback onTap;

  @override
  State<_ToolbarIconToggleButton> createState() =>
      _ToolbarIconToggleButtonState();
}

class _ToolbarIconToggleButtonState extends State<_ToolbarIconToggleButton> {
  bool _focused = false;

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter ||
        event.logicalKey == LogicalKeyboardKey.space) {
      widget.onTap();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return Semantics(
      button: true,
      toggled: widget.active,
      focused: _focused,
      label: widget.label,
      hint: widget.tooltip,
      onTap: widget.onTap,
      child: Focus(
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onKeyEvent: _handleKeyEvent,
        child: GlassPressable(
          focusable: false, // the Focus above is the tab stop
          key: widget.buttonKey,
          tooltip: widget.tooltip,
          onTap: widget.onTap,
          hoverScale: 1.08,
          builder: (context, hovered, _) => AnimatedContainer(
            duration: GlassMotion.fast,
            width: GlassControl.height,
            height: GlassControl.height,
            decoration: BoxDecoration(
              color: widget.active
                  ? palette.accentSoft
                  : (hovered
                        ? palette.controlHoverSurface
                        : palette.controlSurface),
              borderRadius: BorderRadius.circular(GlassRadii.pill),
              border: Border.all(
                color: _focused
                    ? palette.accent
                    : (widget.active
                          ? palette.accentBorder.withValues(alpha: 0.55)
                          : (hovered
                                ? palette.strongHairline
                                : palette.hairlineBorder)),
                width: _focused ? 2 : GlassControl.hairline,
              ),
            ),
            child: Icon(
              widget.icon,
              size: 15,
              color: widget.active
                  ? palette.accent
                  : (hovered ? palette.textPrimary : palette.textSecondary),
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
        offset: const Offset(0, 6),
        itemBuilder: (context) => <PopupMenuEntry<Object>>[
          ...VideoSort.values.map(
            (option) => PopupMenuItem<Object>(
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
                      fontSize: GlassType.body,
                      fontWeight: option == widget.currentSort
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: palette.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const PopupMenuDivider(height: 8),
          PopupMenuItem<Object>(
            key: const Key('toolbar_folders_first_menu_item'),
            value: _foldersFirstAction,
            height: 32,
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: 18,
                  child: widget.foldersFirst
                      ? Icon(
                          Icons.check_rounded,
                          size: 14,
                          color: palette.accent,
                        )
                      : null,
                ),
                Text(
                  'Keep Folders First',
                  style: TextStyle(
                    fontSize: GlassType.body,
                    fontWeight: widget.foldersFirst
                        ? FontWeight.w600
                        : FontWeight.w400,
                    color: palette.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ],
        child: GlassPill(
          child: ExcludeSemantics(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.swap_vert_rounded,
                  size: 14,
                  color: palette.textSecondary,
                ),
                if (!widget.compact) ...<Widget>[
                  const SizedBox(width: GlassSpace.xsPlus),
                  Text(
                    widget.currentSort.label,
                    style: TextStyle(
                      fontSize: GlassType.callout,
                      fontWeight: FontWeight.w500,
                      color: palette.textPrimary,
                    ),
                  ),
                ],
                const SizedBox(width: GlassSpace.xs),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 14,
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
          height: GlassControl.height,
          padding: const EdgeInsets.symmetric(horizontal: 7),
          decoration: BoxDecoration(
            color: palette.controlSurface,
            borderRadius: BorderRadius.circular(GlassRadii.pill),
            border: Border.all(color: palette.hairlineBorder, width: 0.75),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ExcludeSemantics(
                child: Icon(
                  Icons.grid_on_rounded,
                  size: 12,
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
                  size: 14,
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
    final running = widget.status.running;
    final pct = (widget.status.progress * 100).round();

    Widget syncIcon = const Icon(Icons.sync_rounded);
    if (running && _spinController != null) {
      syncIcon = RotationTransition(turns: _spinController!, child: syncIcon);
    }

    return _FocusableToolbarControl(
      semanticLabel: running
          ? (widget.status.totalToFetch > 0
                ? 'Syncing Google Drive, $pct percent'
                : 'Syncing Google Drive')
          : 'Incremental Sync',
      semanticHint: running ? 'Sync in progress' : 'Shortcut Command R',
      enabled: !running,
      borderRadius: GlassRadii.pill,
      palette: widget.palette,
      onActivate: running ? null : widget.onPressed,
      child: GlassPill(
        key: const Key('toolbar_sync_button'),
        tooltip: running
            ? (widget.status.message.isNotEmpty
                  ? widget.status.message
                  : 'Syncing Google Drive…')
            : 'Incremental Sync (⌘R)',
        cursor: running ? SystemMouseCursors.progress : null,
        active: running,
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
      ),
    );
  }
}
