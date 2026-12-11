import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'file_artwork.dart';
import 'glass_controls.dart';
import 'glass_overlay_scrollbar.dart';
import 'main_pane_header.dart' show PopupTriggerFocusRing;
import 'motion_scope.dart';
import 'thumbnail_image.dart';

/// Collapsible, resizable right-side Liquid Glass Preview & Organize Panel.
///
/// Displays thumbnail preview, file metadata, Drive star toggle, 1–5 star
/// rating control, color label picker, tag editor (with bulk editing when
/// multiple files are selected), and Open With / Quick Look actions.
class PreviewPanel extends StatefulWidget {
  const PreviewPanel({
    super.key,
    required this.controller,
    required this.hostBridge,
    this.onOpenBulkRename,
    this.maxWidth,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final VoidCallback? onOpenBulkRename;

  /// Narrow windows cap the stored width so the grid keeps a column.
  final double? maxWidth;

  @override
  State<PreviewPanel> createState() => _PreviewPanelState();
}

class _PreviewPanelState extends State<PreviewPanel> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _tagInputController = TextEditingController();

  String? _loadedOpenWithFileId;
  List<OpenWithApp> _openWithApps = const <OpenWithApp>[];
  bool _loadingOpenWith = false;
  late String _tagDraftSelection;

  String _selectionKey() =>
      widget.controller.selectedFiles.map((f) => f.id).join('\n');

  @override
  void initState() {
    super.initState();
    _tagDraftSelection = _selectionKey();
    _syncOpenWithApps();
  }

  @override
  void didUpdateWidget(covariant PreviewPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncOpenWithApps();
    // A half-typed tag belongs to the files it was typed for.
    final selection = _selectionKey();
    if (selection != _tagDraftSelection) {
      _tagDraftSelection = selection;
      _tagInputController.clear();
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _tagInputController.dispose();
    super.dispose();
  }

  void _syncOpenWithApps() {
    final files = widget.controller.selectedFiles;
    if (files.length != 1) {
      if (_loadedOpenWithFileId != null || _openWithApps.isNotEmpty) {
        _loadedOpenWithFileId = null;
        _openWithApps = const <OpenWithApp>[];
      }
      return;
    }
    final file = files.first;
    if (_loadedOpenWithFileId == file.id) return;
    _loadedOpenWithFileId = file.id;
    _loadingOpenWith = true;
    unawaited(_loadOpenWithApps(file));
  }

  Future<void> _loadOpenWithApps(DriveFile file) async {
    try {
      final apps = await widget.controller.getOpenWithApps(file);
      if (!mounted || _loadedOpenWithFileId != file.id) return;
      setState(() {
        _openWithApps = apps;
        _loadingOpenWith = false;
      });
    } catch (_) {
      if (!mounted || _loadedOpenWithFileId != file.id) return;
      setState(() {
        _openWithApps = const <OpenWithApp>[];
        _loadingOpenWith = false;
      });
    }
  }

  Future<void> _submitNewTag(List<DriveFile> files) async {
    final name = _tagInputController.text.trim();
    if (name.isEmpty || files.isEmpty) return;
    _tagInputController.clear();
    await widget.controller.addTagToFiles(files, name);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final palette = DriveGlassPalette.of(context);
    final selectedFiles = controller.selectedFiles;
    final cap = widget.maxWidth;
    final panelWidth = cap == null
        ? controller.previewPanelWidth
        : math.min(controller.previewPanelWidth, cap);

    return Semantics(
      container: true,
      label: 'Preview and Organize panel',
      child: FocusTraversalGroup(
        policy: OrderedTraversalPolicy(),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            0,
            GlassSpace.windowInset,
            GlassSpace.windowInset,
            GlassSpace.windowInset,
          ),
          child: SizedBox(
            key: const Key('preview_panel_container'),
            width: panelWidth,
            child: Stack(
              children: <Widget>[
                GlassSurface(
                  key: const Key('preview_panel_surface'),
                  hostBridge: widget.hostBridge,
                  // Floats over the grid like FileDetailsPanel (UI-02/UI-12);
                  // only the window-edge sidebar takes the sidebar variant.
                  variant: GlassVariant.popover,
                  elevated: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      _PreviewPanelHeader(
                        selectedCount: selectedFiles.length,
                        palette: palette,
                        onClose: controller.togglePreviewPanel,
                      ),
                      Divider(
                        height: 1,
                        thickness: GlassControl.hairline,
                        color: palette.hairlineBorder,
                      ),
                      Expanded(
                        child: selectedFiles.isEmpty
                            ? _EmptyPreviewState(palette: palette)
                            : GlassOverlayScrollbar(
                                key: const Key(
                                  'preview_panel_overlay_scrollbar',
                                ),
                                controller: _scrollController,
                                padding: const EdgeInsets.only(
                                  top: GlassSpace.xs,
                                  bottom: GlassSpace.sm,
                                  right: GlassSpace.xs,
                                ),
                                child: SingleChildScrollView(
                                  controller: _scrollController,
                                  padding: const EdgeInsets.all(
                                    GlassSpace.mdPlus,
                                  ),
                                  child: selectedFiles.length == 1
                                      ? _buildSingleFileBody(
                                          context,
                                          selectedFiles.first,
                                          palette,
                                        )
                                      : _buildBulkBody(selectedFiles, palette),
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
                // Left-edge resizable splitter handle.
                Positioned(
                  top: GlassRadii.panel,
                  bottom: GlassRadii.panel,
                  left: 0,
                  width: GlassControl.resizeHandleWidth,
                  child: _PreviewResizeHandle(
                    palette: palette,
                    currentWidth: panelWidth,
                    // From the width shown, not the stored one: a capped
                    // panel would otherwise ignore the first part of a drag.
                    onResizeDelta: (delta) =>
                        controller.setPreviewPanelWidth(panelWidth - delta),
                    onResetWidth: () => controller.setPreviewPanelWidth(
                      GalleryController.defaultPreviewPanelWidth,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSingleFileBody(
    BuildContext context,
    DriveFile file,
    DriveGlassPalette palette,
  ) {
    final controller = widget.controller;
    final reduced = MotionScope.isReduced(context);
    final dimensions = (file.width > 0 && file.height > 0)
        ? '${file.width} × ${file.height}${file.resolutionLabel.isNotEmpty ? ' (${file.resolutionLabel})' : ''}'
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ClipPath(
          clipper: ShapeBorderClipper(
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(GlassRadii.menu),
            ),
          ),
          child: AspectRatio(
            aspectRatio: 16 / 10,
            child: file.isVideo || file.isImage
                ? ThumbnailImage(
                    thumbsDirPath: controller.libraryService.thumbsDirPath,
                    videoId: file.id,
                    hasThumb: file.hasThumb,
                    isPortrait: file.isPortrait,
                    targetLogicalWidth: controller.previewPanelWidth,
                  )
                : ThumbnailImage(
                    thumbsDirPath: controller.libraryService.thumbsDirPath,
                    videoId: file.id,
                    hasThumb: file.hasThumb,
                    targetLogicalWidth: controller.previewPanelWidth,
                    fallback: GlassFileArtwork(file: file, palette: palette),
                  ),
          ),
        ),
        const SizedBox(height: GlassSpace.md),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Text(
                file.name,
                key: const Key('preview_panel_file_name'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: GlassText.title(color: palette.textPrimary),
              ),
            ),
            const SizedBox(width: GlassSpace.xsPlus),
            GlassPressable(
              key: const Key('preview_star_button'),
              semanticLabel: file.starred
                  ? 'Remove from Favorites'
                  : 'Add to Favorites',
              toggled: file.starred,
              excludeChildSemantics: true,
              tooltip: file.starred
                  ? 'Remove from Favorites (Drive Star)'
                  : 'Add to Favorites (Drive Star)',
              borderRadius: GlassRadii.small,
              onTap: () => unawaited(controller.toggleStar(file)),
              builder: (context, hovered, _) => AnimatedContainer(
                duration: reduced ? Duration.zero : GlassMotion.fast,
                width: GlassControl.previewButton,
                height: GlassControl.previewButton,
                decoration: BoxDecoration(
                  color: file.starred
                      ? palette.starredFill
                      : (hovered
                            ? palette.controlHoverSurface
                            : palette.controlSurface),
                  borderRadius: BorderRadius.circular(GlassRadii.small),
                  border: Border.all(
                    color: file.starred
                        ? palette.starredBorder
                        : palette.hairlineBorder,
                    width: GlassControl.hairline,
                  ),
                ),
                child: GlassFavoriteHeart(
                  key: ValueKey<String>('preview_heart_${file.id}'),
                  starred: file.starred,
                  size: GlassControl.iconBody,
                  activeColor: palette.statusRed,
                  inactiveColor: palette.textSecondary,
                  burstColor: palette.statusRed,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: GlassSpace.md),
        // Quick Look + Open + Open With actions.
        Wrap(
          spacing: GlassSpace.xsPlus,
          runSpacing: GlassSpace.xsPlus,
          children: <Widget>[
            GlassPill(
              key: const Key('preview_quick_look_button'),
              chip: true,
              prominent: true,
              icon: Icons.visibility_outlined,
              label: 'Quick Look',
              onTap: () => unawaited(controller.quickLookVideo(file)),
            ),
            GlassPill(
              key: const Key('preview_open_button'),
              chip: true,
              action: true,
              icon: file.isVideo
                  ? Icons.play_arrow_rounded
                  : Icons.open_in_new_rounded,
              label: 'Open',
              onTap: () => unawaited(controller.openFile(file)),
            ),
            if (!_loadingOpenWith && _openWithApps.isNotEmpty)
              PopupTriggerFocusRing(
                child: PopupMenuButton<OpenWithApp>(
                  key: const Key('preview_open_with_button'),
                  tooltip: 'Open With',
                  borderRadius: BorderRadius.circular(GlassRadii.pill),
                  onSelected: (app) =>
                      unawaited(controller.openWithApp(file, app.path)),
                  itemBuilder: (context) => _openWithApps
                      .map(
                        (app) => PopupMenuItem<OpenWithApp>(
                          value: app,
                          height: GlassControl.height,
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  app.isDefault
                                      ? '${app.name} (Default)'
                                      : app.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GlassText.body(
                                    color: palette.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                      .toList(growable: false),
                  child: const GlassPill(
                    chip: true,
                    focusable: false,
                    staticLabel: true,
                    icon: Icons.apps_rounded,
                    label: 'Open With',
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: GlassSpace.lg),
        _buildOrganizeControls(<DriveFile>[file], palette),
        const SizedBox(height: GlassSpace.lg),
        _SectionHeading(label: 'INFORMATION', palette: palette),
        const SizedBox(height: GlassSpace.xsPlus),
        _MetaRow('Size', file.formattedSize, palette),
        if (dimensions != null) _MetaRow('Dimensions', dimensions, palette),
        if (file.isVideo && file.formattedDuration.isNotEmpty)
          _MetaRow('Duration', file.formattedDuration, palette),
        _MetaRow('Type', file.mimeType, palette),
        _MetaRow('Modified', formatIsoDateTime(file.modifiedTime), palette),
        if (file.createdTime != null && file.createdTime!.isNotEmpty)
          _MetaRow('Created', formatIsoDateTime(file.createdTime), palette),
        if (file.ownerEmail != null && file.ownerEmail!.isNotEmpty)
          _MetaRow('Owner', file.ownerEmail!, palette),
        if (file.relPath.isNotEmpty) _MetaRow('Path', file.relPath, palette),
      ],
    );
  }

  Widget _buildBulkBody(List<DriveFile> files, DriveGlassPalette palette) {
    final totalBytes = files.fold<int>(0, (sum, f) => sum + f.size);
    final starredCount = files.where((f) => f.starred).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.all(GlassSpace.md),
          decoration: ShapeDecoration(
            color: palette.controlSurface,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(GlassRadii.menu),
              side: BorderSide(
                color: palette.hairlineBorder,
                width: GlassControl.hairline,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '${files.length} items selected',
                key: const Key('preview_panel_bulk_count'),
                style: GlassText.title(
                  color: palette.textPrimary,
                  tabular: true,
                ),
              ),
              const SizedBox(height: GlassSpace.xs),
              Text(
                '${formatBytes(totalBytes)} total · $starredCount favorited',
                style: GlassText.caption(
                  color: palette.textSecondary,
                  tabular: true,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: GlassSpace.md),
        Wrap(
          spacing: GlassSpace.xsPlus,
          runSpacing: GlassSpace.xsPlus,
          children: <Widget>[
            GlassPill(
              key: const Key('preview_quick_look_button'),
              chip: true,
              prominent: true,
              icon: Icons.visibility_outlined,
              label: 'Quick Look (${files.length})',
              onTap: () => unawaited(widget.controller.quickLookSelection()),
            ),
            if (widget.onOpenBulkRename != null)
              GlassPill(
                key: const Key('preview_bulk_rename_button'),
                chip: true,
                action: true,
                icon: Icons.drive_file_rename_outline_rounded,
                label: 'Bulk Rename…',
                onTap: widget.onOpenBulkRename,
              ),
          ],
        ),
        const SizedBox(height: GlassSpace.lg),
        _buildOrganizeControls(files, palette),
      ],
    );
  }

  Widget _buildOrganizeControls(
    List<DriveFile> files,
    DriveGlassPalette palette,
  ) {
    final controller = widget.controller;
    final ratings = files.map((f) => f.rating).toSet();
    final commonRating = ratings.length == 1 ? ratings.first : 0;
    final mixedRating = ratings.length > 1;

    final labels = files.map((f) => f.colorLabel).toSet();
    final commonLabel = labels.length == 1 ? labels.first : null;

    // Collect union of tags and how many selected files have each tag.
    final tagCounts = <String, int>{};
    for (final file in files) {
      for (final tag in file.tags) {
        tagCounts[tag] = (tagCounts[tag] ?? 0) + 1;
      }
    }
    final appliedTags = tagCounts.keys.toList()..sort();
    final suggestedTags = controller.allTags
        .map((t) => t.name)
        .where((name) => (tagCounts[name] ?? 0) < files.length)
        .take(8)
        .toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // Star Rating control (1-5).
        Row(
          children: <Widget>[
            _SectionHeading(label: 'RATING', palette: palette),
            const Spacer(),
            if (mixedRating)
              Text('Mixed', style: GlassText.micro(color: palette.textTertiary))
            else if (commonRating > 0)
              GlassPill(
                key: const Key('preview_rating_clear'),
                chip: true,
                borderless: true,
                action: true,
                label: 'Clear',
                tint: palette.accentText,
                onTap: () => unawaited(controller.setRating(files, 0)),
              ),
          ],
        ),
        const SizedBox(height: GlassSpace.xsPlus),
        Row(
          children: <Widget>[
            for (var star = 1; star <= 5; star++)
              GlassPressable(
                key: Key('preview_rating_star_$star'),
                semanticLabel: 'Rate $star ${star == 1 ? 'star' : 'stars'}',
                selected: commonRating >= star,
                excludeChildSemantics: true,
                borderRadius: GlassRadii.small,
                tooltip: commonRating == star
                    ? 'Clear rating'
                    : 'Set $star-star rating',
                onTap: () {
                  final next = commonRating == star ? 0 : star;
                  unawaited(controller.setRating(files, next));
                },
                builder: (context, hovered, _) {
                  final filled = commonRating >= star;
                  return Padding(
                    padding: const EdgeInsets.only(right: GlassSpace.xs),
                    child: Icon(
                      filled ? Icons.star_rounded : Icons.star_border_rounded,
                      size: GlassControl.iconStar,
                      color: filled || hovered
                          ? palette.badge4kGoldText
                          : palette.textTertiary,
                    ),
                  );
                },
              ),
          ],
        ),
        const SizedBox(height: GlassSpace.mdPlus),
        // Color Label picker.
        Row(
          children: <Widget>[
            _SectionHeading(label: 'COLOR LABEL', palette: palette),
            const Spacer(),
            if (commonLabel != null)
              Text(
                GlassColorLabels.displayName(commonLabel),
                style: GlassText.caption(color: palette.textSecondary),
              ),
          ],
        ),
        const SizedBox(height: GlassSpace.sm),
        Wrap(
          spacing: GlassSpace.xsPlus,
          runSpacing: GlassSpace.xsPlus,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            for (final label in GlassColorLabels.names)
              _ColorLabelDotButton(
                key: Key('preview_color_label_$label'),
                label: label,
                swatch: GlassColorLabels.swatchFor(
                  label,
                  fallback: palette.textTertiary,
                ),
                selected: commonLabel == label,
                palette: palette,
                onTap: () {
                  final next = commonLabel == label ? null : label;
                  unawaited(controller.setColorLabel(files, next));
                },
              ),
            GlassPressable(
              key: const Key('preview_color_label_clear'),
              semanticLabel: 'Clear color label',
              excludeChildSemantics: true,
              tooltip: 'No color label',
              borderRadius: GlassRadii.pill,
              onTap: () => unawaited(controller.setColorLabel(files, null)),
              builder: (context, hovered, _) => Container(
                width: GlassControl.swatch,
                height: GlassControl.swatch,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: hovered
                      ? palette.controlHoverSurface
                      : palette.controlSurface,
                  border: Border.all(
                    color: palette.strongHairline,
                    width: GlassControl.hairline,
                  ),
                ),
                child: Icon(
                  Icons.block_rounded,
                  size: GlassControl.iconMicro,
                  color: palette.textTertiary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: GlassSpace.mdPlus),
        // Tag Editor (supports bulk editing).
        _SectionHeading(
          label: files.length > 1 ? 'TAGS (BULK EDIT)' : 'TAGS',
          palette: palette,
        ),
        const SizedBox(height: GlassSpace.sm),
        if (appliedTags.isNotEmpty) ...<Widget>[
          Wrap(
            spacing: GlassSpace.xsPlus,
            runSpacing: GlassSpace.xsPlus,
            children: <Widget>[
              for (final tag in appliedTags)
                _RemovableTagChip(
                  key: Key('preview_tag_chip_$tag'),
                  tag: tag,
                  count: files.length > 1 && tagCounts[tag]! < files.length
                      ? tagCounts[tag]
                      : null,
                  total: files.length,
                  palette: palette,
                  onRemove: () =>
                      unawaited(controller.removeTagFromFiles(files, tag)),
                ),
            ],
          ),
          const SizedBox(height: GlassSpace.sm),
        ],
        Row(
          children: <Widget>[
            Expanded(
              child: GlassFieldBox(
                child: Semantics(
                  textField: true,
                  label: 'Add tag',
                  child: TextField(
                    key: const Key('preview_tag_input'),
                    controller: _tagInputController,
                    onSubmitted: (_) => unawaited(_submitNewTag(files)),
                    style: GlassText.body(color: palette.textPrimary),
                    cursorColor: palette.accent,
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText: 'Add tag…',
                      hintStyle: GlassText.body(color: palette.textTertiary),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: GlassSpace.xsPlus),
            GlassPill(
              key: const Key('preview_add_tag_button'),
              chip: true,
              action: true,
              icon: Icons.add_rounded,
              label: 'Add',
              onTap: () => unawaited(_submitNewTag(files)),
            ),
          ],
        ),
        if (suggestedTags.isNotEmpty) ...<Widget>[
          const SizedBox(height: GlassSpace.sm),
          Wrap(
            spacing: GlassSpace.xs,
            runSpacing: GlassSpace.xs,
            children: <Widget>[
              for (final tag in suggestedTags)
                GlassPill(
                  key: Key('preview_suggest_tag_$tag'),
                  chip: true,
                  action: true,
                  icon: Icons.tag_rounded,
                  label: tag,
                  onTap: () => unawaited(controller.addTagToFiles(files, tag)),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _PreviewPanelHeader extends StatelessWidget {
  const _PreviewPanelHeader({
    required this.selectedCount,
    required this.palette,
    required this.onClose,
  });

  final int selectedCount;
  final DriveGlassPalette palette;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        GlassSpace.mdPlus,
        GlassSpace.smPlus,
        GlassSpace.sm,
        GlassSpace.smPlus,
      ),
      child: Row(
        children: <Widget>[
          ExcludeSemantics(
            child: Icon(
              Icons.info_outline_rounded,
              size: GlassControl.iconLarge,
              color: palette.accentText,
            ),
          ),
          const SizedBox(width: GlassSpace.sm),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                selectedCount > 1 ? 'Bulk Organize' : 'Preview & Organize',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GlassText.bodyStrong(color: palette.textPrimary),
              ),
            ),
          ),
          GlassPill(
            key: const Key('preview_panel_close_button'),
            icon: Icons.close_rounded,
            chip: true,
            borderless: true,
            action: true,
            semanticLabel: 'Hide Preview Panel',
            semanticHint: 'Shortcut Option Command I',
            tooltip: 'Hide Preview Panel (⌥⌘I)',
            onTap: onClose,
          ),
        ],
      ),
    );
  }
}

class _EmptyPreviewState extends StatelessWidget {
  const _EmptyPreviewState({required this.palette});

  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(GlassSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ExcludeSemantics(
              child: Icon(
                Icons.view_sidebar_outlined,
                size: GlassControl.iconEmptyState,
                color: palette.textTertiary,
              ),
            ),
            const SizedBox(height: GlassSpace.smPlus),
            Text(
              'No File Selected',
              style: GlassText.title(color: palette.textPrimary),
            ),
            const SizedBox(height: GlassSpace.xs),
            Text(
              'Select one or more files to preview details, favorite, rate, label, or bulk-tag.',
              textAlign: TextAlign.center,
              style: GlassText.callout(
                height: 1.4,
                color: palette.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.label, required this.palette});

  final String label;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: Text(
        label,
        style: GlassText.overline(color: palette.textTertiary),
      ),
    );
  }
}

class _ColorLabelDotButton extends StatelessWidget {
  const _ColorLabelDotButton({
    super.key,
    required this.label,
    required this.swatch,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final String label;
  final Color swatch;
  final bool selected;
  final DriveGlassPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final reduced = MotionScope.isReduced(context);
    final name = GlassColorLabels.displayName(label);
    return GlassPressable(
      semanticLabel: '$name color label',
      selected: selected,
      excludeChildSemantics: true,
      tooltip: name,
      borderRadius: GlassRadii.pill,
      onTap: onTap,
      pressScale: 0.88,
      builder: (context, hovered, _) => AnimatedContainer(
        duration: reduced ? Duration.zero : GlassMotion.fast,
        width: GlassControl.swatch,
        height: GlassControl.swatch,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: swatch,
          border: Border.all(
            color: selected
                ? palette.textPrimary
                : (hovered ? GlassMedia.swatchHoverRim : Colors.transparent),
            width: selected ? GlassControl.focusRing : GlassControl.borderHover,
          ),
          boxShadow: selected || hovered
              ? GlassElevation.dotGlow(swatch)
              : null,
        ),
        child: selected
            ? Icon(
                Icons.check_rounded,
                size: GlassControl.iconMicro,
                color: palette.onFill(swatch),
              )
            : null,
      ),
    );
  }
}

class _RemovableTagChip extends StatelessWidget {
  const _RemovableTagChip({
    super.key,
    required this.tag,
    required this.count,
    required this.total,
    required this.palette,
    required this.onRemove,
  });

  final String tag;
  final int? count;
  final int total;
  final DriveGlassPalette palette;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        GlassSpace.sm,
        GlassSpace.xxs,
        GlassSpace.xxs,
        GlassSpace.xxs,
      ),
      decoration: BoxDecoration(
        color: palette.accentSoft,
        borderRadius: BorderRadius.circular(GlassRadii.pill),
        border: Border.all(
          color: palette.accentBorderSoft,
          width: GlassControl.hairline,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Flexible(
            child: Text(
              count != null ? '$tag ($count/$total)' : tag,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GlassText.caption(
                weight: FontWeight.w500,
                color: palette.textPrimary,
                tabular: true,
              ),
            ),
          ),
          const SizedBox(width: GlassSpace.xs),
          GlassPressable(
            key: Key('preview_remove_tag_$tag'),
            semanticLabel: 'Remove tag $tag',
            excludeChildSemantics: true,
            borderRadius: GlassRadii.pill,
            onTap: onRemove,
            tooltip: 'Remove tag',
            builder: (context, hovered, _) => Padding(
              padding: const EdgeInsets.all(GlassSpace.xs),
              child: Icon(
                Icons.close_rounded,
                size: GlassControl.iconCaption,
                color: hovered ? palette.statusRed : palette.accentText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow(this.label, this.value, this.palette);

  final String label;
  final String value;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: GlassSpace.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              width: GlassControl.previewLabelColumn,
              child: Text(
                label,
                style: GlassText.callout(color: palette.textTertiary),
              ),
            ),
            Expanded(
              child: Text(
                value,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: GlassText.callout(
                  color: palette.textPrimary,
                  tabular: true,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PreviewResizeHandle extends StatefulWidget {
  const _PreviewResizeHandle({
    required this.palette,
    required this.currentWidth,
    required this.onResizeDelta,
    required this.onResetWidth,
  });

  final DriveGlassPalette palette;
  final double currentWidth;
  final ValueChanged<double> onResizeDelta;
  final VoidCallback onResetWidth;

  @override
  State<_PreviewResizeHandle> createState() => _PreviewResizeHandleState();
}

class _PreviewResizeHandleState extends State<_PreviewResizeHandle> {
  bool _hovered = false;
  bool _dragging = false;
  bool _focused = false;
  double _dragStartWidth = 0;
  double _dragDx = 0;

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      widget.onResizeDelta(-GlassControl.resizeKeyStep);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      widget.onResizeDelta(GlassControl.resizeKeyStep);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MotionScope.isReduced(context);
    final active = _hovered || _dragging || _focused;
    final currentPx = widget.currentWidth.round();
    final increasedPx =
        (widget.currentWidth + GlassControl.resizeAccessibilityStep)
            .clamp(
              GalleryController.minPreviewPanelWidth,
              GalleryController.maxPreviewPanelWidth,
            )
            .round();
    final decreasedPx =
        (widget.currentWidth - GlassControl.resizeAccessibilityStep)
            .clamp(
              GalleryController.minPreviewPanelWidth,
              GalleryController.maxPreviewPanelWidth,
            )
            .round();

    return Semantics(
      slider: true,
      label: 'Resize preview panel width',
      value: '$currentPx pixels',
      increasedValue: '$increasedPx pixels',
      decreasedValue: '$decreasedPx pixels',
      hint: 'Drag horizontally or press Left and Right Arrow keys to resize',
      onIncrease: () =>
          widget.onResizeDelta(-GlassControl.resizeAccessibilityStep),
      onDecrease: () =>
          widget.onResizeDelta(GlassControl.resizeAccessibilityStep),
      child: Focus(
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onKeyEvent: _handleKeyEvent,
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeColumn,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            key: const Key('preview_panel_resize_handle'),
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: (_) => setState(() {
              _dragging = true;
              _dragStartWidth = widget.currentWidth;
              _dragDx = 0;
            }),
            // Total drag from the start width: the width shown can lag a
            // rebuild behind fast updates, and tiny steps would be dropped.
            onHorizontalDragUpdate: (details) {
              _dragDx += details.delta.dx;
              widget.onResizeDelta(
                widget.currentWidth - _dragStartWidth + _dragDx,
              );
            },
            onHorizontalDragEnd: (_) => setState(() => _dragging = false),
            onHorizontalDragCancel: () => setState(() => _dragging = false),
            onDoubleTap: widget.onResetWidth,
            child: Align(
              alignment: Alignment.centerLeft,
              child: AnimatedContainer(
                duration: reduced ? Duration.zero : GlassMotion.fast,
                width: _dragging || _focused
                    ? GlassControl.resizeGripActive
                    : GlassControl.resizeGrip,
                height: active ? GlassControl.resizeGripLength : 0.0,
                margin: const EdgeInsets.only(left: GlassSpace.xxs),
                decoration: BoxDecoration(
                  color: _dragging || _focused
                      ? widget.palette.accent
                      : widget.palette.strongHairline,
                  borderRadius: BorderRadius.circular(GlassRadii.pill),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
