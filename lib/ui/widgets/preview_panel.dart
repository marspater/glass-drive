import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'glass_controls.dart';
import 'glass_overlay_scrollbar.dart';
import 'smart_folder_dialog.dart'
    show colorLabelDisplayName, colorLabelSwatch, kColorLabelNames;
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
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final VoidCallback? onOpenBulkRename;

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
    final panelWidth = controller.previewPanelWidth;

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
                  variant: GlassVariant.sidebar,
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
                  width: 8,
                  child: _PreviewResizeHandle(
                    palette: palette,
                    currentWidth: panelWidth,
                    onResizeDelta: (delta) => controller.setPreviewPanelWidth(
                      controller.previewPanelWidth - delta,
                    ),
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

  Widget _buildSingleFileBody(DriveFile file, DriveGlassPalette palette) {
    final controller = widget.controller;
    final dimensions = (file.width > 0 && file.height > 0)
        ? '${file.width} × ${file.height}${file.resolutionLabel.isNotEmpty ? ' (${file.resolutionLabel})' : ''}'
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ClipRRect(
          borderRadius: BorderRadius.circular(GlassRadii.menu),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: file.isVideo || file.isImage
                ? ThumbnailImage(
                    thumbsDirPath: controller.libraryService.thumbsDirPath,
                    videoId: file.id,
                    hasThumb: file.hasThumb,
                    isPortrait: file.isPortrait,
                    targetLogicalWidth: controller.previewPanelWidth,
                  )
                : ColoredBox(
                    color: palette.cardInsetSurface,
                    child: Center(
                      child: Icon(
                        fileTypeIcon(file.mimeType),
                        size: 44,
                        color: palette.textTertiary,
                      ),
                    ),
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
                style: TextStyle(
                  fontFamily: DriveGlassTheme.displayFont,
                  fontSize: GlassType.title,
                  fontWeight: FontWeight.w600,
                  color: palette.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: GlassSpace.xsPlus),
            Semantics(
              button: true,
              toggled: file.starred,
              label: file.starred
                  ? 'Remove from Favorites'
                  : 'Add to Favorites',
              child: GlassPressable(
                key: const Key('preview_star_button'),
                tooltip: file.starred
                    ? 'Remove from Favorites (Drive Star)'
                    : 'Add to Favorites (Drive Star)',
                onTap: () => unawaited(controller.toggleStar(file)),
                builder: (context, hovered, _) => AnimatedContainer(
                  duration: GlassMotion.fast,
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: file.starred
                        ? palette.statusRed.withValues(alpha: 0.16)
                        : (hovered
                              ? palette.controlHoverSurface
                              : palette.controlSurface),
                    borderRadius: BorderRadius.circular(GlassRadii.small),
                    border: Border.all(
                      color: file.starred
                          ? palette.statusRed.withValues(alpha: 0.55)
                          : palette.hairlineBorder,
                      width: GlassControl.hairline,
                    ),
                  ),
                  child: Icon(
                    file.starred
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    size: 15,
                    color: file.starred
                        ? palette.statusRed
                        : palette.textSecondary,
                  ),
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
              icon: file.isVideo
                  ? Icons.play_arrow_rounded
                  : Icons.open_in_new_rounded,
              label: 'Open',
              onTap: () => unawaited(controller.openFile(file)),
            ),
            if (!_loadingOpenWith && _openWithApps.isNotEmpty)
              PopupMenuButton<OpenWithApp>(
                key: const Key('preview_open_with_button'),
                tooltip: 'Open With',
                borderRadius: BorderRadius.circular(GlassRadii.pill),
                onSelected: (app) =>
                    unawaited(controller.openWithApp(file, app.path)),
                itemBuilder: (context) => _openWithApps
                    .map(
                      (app) => PopupMenuItem<OpenWithApp>(
                        value: app,
                        height: 32,
                        child: Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                app.isDefault
                                    ? '${app.name} (Default)'
                                    : app.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                    .toList(growable: false),
                child: const GlassPill(
                  chip: true,
                  icon: Icons.apps_rounded,
                  label: 'Open With',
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
          decoration: BoxDecoration(
            color: palette.controlSurface,
            borderRadius: BorderRadius.circular(GlassRadii.menu),
            border: Border.all(
              color: palette.hairlineBorder,
              width: GlassControl.hairline,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '${files.length} items selected',
                key: const Key('preview_panel_bulk_count'),
                style: TextStyle(
                  fontFamily: DriveGlassTheme.displayFont,
                  fontSize: GlassType.title,
                  fontWeight: FontWeight.w600,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: GlassSpace.xs),
              Text(
                '${formatBytes(totalBytes)} total · $starredCount favorited',
                style: DriveGlassTheme.tabularStyle.copyWith(
                  fontSize: GlassType.caption,
                  color: palette.textSecondary,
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
              Text(
                'Mixed',
                style: TextStyle(
                  fontSize: GlassType.micro,
                  color: palette.textTertiary,
                ),
              )
            else if (commonRating > 0)
              GlassPressable(
                key: const Key('preview_rating_clear'),
                onTap: () => unawaited(controller.setRating(files, 0)),
                builder: (context, hovered, _) => Text(
                  'Clear',
                  style: TextStyle(
                    fontSize: GlassType.micro,
                    color: hovered ? palette.accent : palette.textTertiary,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: GlassSpace.xsPlus),
        Row(
          children: <Widget>[
            for (var star = 1; star <= 5; star++)
              Semantics(
                button: true,
                selected: commonRating >= star,
                label: 'Rate $star ${star == 1 ? 'star' : 'stars'}',
                child: GlassPressable(
                  key: Key('preview_rating_star_$star'),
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
                        size: 22,
                        color: filled || hovered
                            ? palette.badge4kGold
                            : palette.textTertiary,
                      ),
                    );
                  },
                ),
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
                colorLabelDisplayName(commonLabel),
                style: TextStyle(
                  fontSize: GlassType.caption,
                  color: palette.textSecondary,
                ),
              ),
          ],
        ),
        const SizedBox(height: GlassSpace.sm),
        Wrap(
          spacing: GlassSpace.sm,
          runSpacing: GlassSpace.xsPlus,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            for (final label in kColorLabelNames)
              _ColorLabelDotButton(
                key: Key('preview_color_label_$label'),
                label: label,
                swatch: colorLabelSwatch(label, palette),
                selected: commonLabel == label,
                palette: palette,
                onTap: () {
                  final next = commonLabel == label ? null : label;
                  unawaited(controller.setColorLabel(files, next));
                },
              ),
            Semantics(
              button: true,
              label: 'Clear color label',
              child: GlassPressable(
                key: const Key('preview_color_label_clear'),
                tooltip: 'No color label',
                onTap: () => unawaited(controller.setColorLabel(files, null)),
                builder: (context, hovered, _) => Container(
                  width: 20,
                  height: 20,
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
                    size: 12,
                    color: palette.textTertiary,
                  ),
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
              child: Container(
                height: 30,
                alignment: Alignment.centerLeft,
                padding: const EdgeInsets.symmetric(horizontal: GlassSpace.sm),
                decoration: BoxDecoration(
                  color: palette.isDark
                      ? p3Color(0.045, 0.055, 0.08, 0.72)
                      : p3Color(1.0, 1.0, 1.0, 0.85),
                  borderRadius: BorderRadius.circular(GlassRadii.control),
                  border: Border.all(
                    color: palette.strongHairline,
                    width: GlassControl.hairline,
                  ),
                ),
                child: Semantics(
                  textField: true,
                  label: 'Add tag',
                  child: TextField(
                    key: const Key('preview_tag_input'),
                    controller: _tagInputController,
                    onSubmitted: (_) => unawaited(_submitNewTag(files)),
                    style: TextStyle(
                      fontSize: GlassType.callout,
                      color: palette.textPrimary,
                    ),
                    cursorColor: palette.accent,
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText: 'Add tag…',
                      hintStyle: TextStyle(
                        fontSize: GlassType.callout,
                        color: palette.textTertiary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: GlassSpace.xsPlus),
            GlassPill(
              key: const Key('preview_add_tag_button'),
              chip: true,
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
          Icon(
            Icons.info_outline_rounded,
            size: 16,
            color: palette.accent,
          ),
          const SizedBox(width: GlassSpace.sm),
          Expanded(
            child: Text(
              selectedCount > 1 ? 'Bulk Organize' : 'Preview & Organize',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: DriveGlassTheme.displayFont,
                fontSize: GlassType.body,
                fontWeight: FontWeight.w600,
                color: palette.textPrimary,
              ),
            ),
          ),
          Semantics(
            button: true,
            label: 'Hide Preview Panel',
            hint: 'Shortcut Option Command I',
            child: GlassPressable(
              key: const Key('preview_panel_close_button'),
              tooltip: 'Hide Preview Panel (⌥⌘I)',
              onTap: onClose,
              builder: (context, hovered, _) => Padding(
                padding: const EdgeInsets.all(GlassSpace.xs),
                child: Icon(
                  Icons.close_rounded,
                  size: 15,
                  color: hovered ? palette.textPrimary : palette.textTertiary,
                ),
              ),
            ),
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
            Icon(
              Icons.view_sidebar_outlined,
              size: 30,
              color: palette.textTertiary,
            ),
            const SizedBox(height: GlassSpace.smPlus),
            Text(
              'No File Selected',
              style: TextStyle(
                fontFamily: DriveGlassTheme.displayFont,
                fontSize: GlassType.title,
                fontWeight: FontWeight.w600,
                color: palette.textPrimary,
              ),
            ),
            const SizedBox(height: GlassSpace.xs),
            Text(
              'Select one or more files to preview details, favorite, rate, label, or bulk-tag.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: GlassType.callout,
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
        style: TextStyle(
          fontSize: GlassType.micro,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.7,
          color: palette.textTertiary,
        ),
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
    final name = colorLabelDisplayName(label);
    return Semantics(
      button: true,
      selected: selected,
      label: '$name color label',
      child: GlassPressable(
        tooltip: name,
        onTap: onTap,
        pressScale: 0.88,
        builder: (context, hovered, _) => AnimatedContainer(
          duration: GlassMotion.fast,
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: swatch,
            border: Border.all(
              color: selected
                  ? palette.textPrimary
                  : (hovered
                        ? GlassMedia.onMedia.withValues(alpha: 0.7)
                        : Colors.transparent),
              width: selected ? 2.0 : 1.2,
            ),
            boxShadow: selected || hovered
                ? <BoxShadow>[
                    BoxShadow(
                      color: swatch.withValues(alpha: 0.48),
                      blurRadius: 6,
                    ),
                  ]
                : null,
          ),
          child: selected
              ? const Icon(
                  Icons.check_rounded,
                  size: 12,
                  color: GlassMedia.onMedia,
                )
              : null,
        ),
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
        GlassSpace.xs,
        GlassSpace.xs,
        GlassSpace.xs,
      ),
      decoration: BoxDecoration(
        color: palette.accentSoft,
        borderRadius: BorderRadius.circular(GlassRadii.pill),
        border: Border.all(
          color: palette.accentBorder.withValues(alpha: 0.55),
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
              style: TextStyle(
              fontSize: GlassType.caption,
              fontWeight: FontWeight.w500,
              color: palette.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: GlassSpace.xs),
          Semantics(
            button: true,
            label: 'Remove tag $tag',
            child: GlassPressable(
              key: Key('preview_remove_tag_$tag'),
              onTap: onRemove,
              builder: (context, hovered, _) => Icon(
                Icons.close_rounded,
                size: 13,
                color: hovered ? palette.statusRed : palette.accent,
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
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: GlassSpace.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 76,
            child: Text(
              label,
              style: TextStyle(
                fontSize: GlassType.caption,
                color: palette.textTertiary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: DriveGlassTheme.tabularStyle.copyWith(
                fontSize: GlassType.callout,
                color: palette.textPrimary,
              ),
            ),
          ),
        ],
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
      widget.onResizeDelta(-12);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      widget.onResizeDelta(12);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final active = _hovered || _dragging || _focused;
    final currentPx = widget.currentWidth.round();
    final increasedPx = (widget.currentWidth + 16)
        .clamp(
          GalleryController.minPreviewPanelWidth,
          GalleryController.maxPreviewPanelWidth,
        )
        .round();
    final decreasedPx = (widget.currentWidth - 16)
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
      onIncrease: () => widget.onResizeDelta(-16),
      onDecrease: () => widget.onResizeDelta(16),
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
            onHorizontalDragStart: (_) => setState(() => _dragging = true),
            onHorizontalDragUpdate: (details) =>
                widget.onResizeDelta(details.delta.dx),
            onHorizontalDragEnd: (_) => setState(() => _dragging = false),
            onHorizontalDragCancel: () => setState(() => _dragging = false),
            onDoubleTap: widget.onResetWidth,
            child: Align(
              alignment: Alignment.centerLeft,
              child: AnimatedContainer(
                duration: GlassMotion.fast,
                width: _dragging || _focused ? 3.0 : 2.0,
                height: active ? 56.0 : 0.0,
                margin: const EdgeInsets.only(left: 1.5),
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
