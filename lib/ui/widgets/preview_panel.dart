import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/glass_environment.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'file_artwork.dart';
import 'glass_controls.dart';
import 'glass_overlay_scrollbar.dart';
import 'native_menu_trigger.dart';
import 'subfolder_card.dart';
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
    // Folders are previewed here like files. They carry no rating, label or
    // tags, so a selection with files in it organises the files.
    final selectedFolders = controller.selectedFolders;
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
                  variant: GlassVariant.inspector,
                  elevated: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      // Lies in the title bar band when docked.
                      GestureDetector(
                        key: const Key('preview_panel_drag_region'),
                        onPanStart: (_) =>
                            unawaited(widget.hostBridge.performWindowDrag()),
                        child: TitlebarDoubleClickRegion(
                          hostBridge: widget.hostBridge,
                          child: _PreviewPanelHeader(
                            selectedCount:
                                selectedFiles.length + selectedFolders.length,
                            palette: palette,
                            onClose: controller.togglePreviewPanel,
                          ),
                        ),
                      ),
                      const GlassDivider(),
                      Expanded(
                        child: selectedFiles.isEmpty && selectedFolders.isEmpty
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
                                  child: selectedFiles.isEmpty
                                      ? _FolderPreviewBody(
                                          folders: selectedFolders,
                                          controller: controller,
                                          palette: palette,
                                        )
                                      : selectedFiles.length == 1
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
                  child: GlassResizeHandle(
                    handleKey: const Key('preview_panel_resize_handle'),
                    palette: palette,
                    currentWidth: panelWidth,
                    label: 'Resize preview panel width',
                    minWidth: GalleryController.minPreviewPanelWidth,
                    // The visible cap, or a drag reversal past it would be
                    // lost to a target the panel can never reach.
                    maxWidth: cap == null
                        ? GalleryController.maxPreviewPanelWidth
                        : math.min(cap, GalleryController.maxPreviewPanelWidth),
                    fromTrailingEdge: true,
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
                duration: GlassEnvironment.motionOf(context).fast,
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
                    width: GlassEnvironment.hairlineOf(context),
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
              NativeMenuTrigger(
                key: const Key('preview_open_with_button'),
                hostBridge: widget.hostBridge,
                semanticLabel: 'Open With',
                semanticHint: 'Opens the application list',
                tooltip: 'Open With',
                // The host builds the application list, with its icons.
                items: const <NativeMenuEntry>[
                  NativeMenuEntry(id: 'open_with', title: 'Open With'),
                ],
                openWithApps: _openWithApps,
                onSelected: (id) {
                  if (!id.startsWith('openWith:')) return;
                  final path = id.substring('openWith:'.length);
                  if (path.isNotEmpty) {
                    unawaited(controller.openWithApp(file, path));
                  }
                },
                child: const GlassPill(
                  chip: true,
                  focusable: false,
                  staticLabel: true,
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
        GlassMetaRow(
          label: 'Size',
          value: file.formattedSize,
          palette: palette,
        ),
        if (dimensions != null)
          GlassMetaRow(
            label: 'Dimensions',
            value: dimensions,
            palette: palette,
          ),
        if (file.isVideo && file.formattedDuration.isNotEmpty)
          GlassMetaRow(
            label: 'Duration',
            value: file.formattedDuration,
            palette: palette,
          ),
        GlassMetaRow(label: 'Type', value: file.mimeType, palette: palette),
        GlassMetaRow(
          label: 'Modified',
          value: formatIsoDateTime(file.modifiedTime),
          palette: palette,
        ),
        if (file.createdTime != null && file.createdTime!.isNotEmpty)
          GlassMetaRow(
            label: 'Created',
            value: formatIsoDateTime(file.createdTime),
            palette: palette,
          ),
        if (file.ownerEmail != null && file.ownerEmail!.isNotEmpty)
          GlassMetaRow(
            label: 'Owner',
            value: file.ownerEmail!,
            palette: palette,
          ),
        if (file.relPath.isNotEmpty)
          GlassMetaRow(label: 'Path', value: file.relPath, palette: palette),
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
                width: GlassEnvironment.hairlineOf(context),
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
            // Clear always holds its place, or rating a file would push the
            // stars down under the pointer.
            Stack(
              alignment: AlignmentDirectional.centerEnd,
              children: <Widget>[
                Visibility.maintain(
                  visible: commonRating > 0,
                  child: GlassPill(
                    key: const Key('preview_rating_clear'),
                    chip: true,
                    borderless: true,
                    action: true,
                    label: 'Clear',
                    tint: palette.accentText,
                    onTap: () => unawaited(controller.setRating(files, 0)),
                  ),
                ),
                if (mixedRating)
                  Text(
                    'Mixed',
                    style: GlassText.micro(color: palette.textTertiary),
                  ),
              ],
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
                    width: GlassEnvironment.hairlineOf(context),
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
          // The icon and title let a double-click through to the title bar.
          IgnorePointer(
            child: ExcludeSemantics(
              child: Icon(
                Icons.info_outline_rounded,
                size: GlassControl.iconLarge,
                color: palette.accentText,
              ),
            ),
          ),
          const SizedBox(width: GlassSpace.sm),
          Expanded(
            child: IgnorePointer(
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

/// One folder: its artwork, name, place and contents. Several: their count
/// and combined size.
class _FolderPreviewBody extends StatelessWidget {
  const _FolderPreviewBody({
    required this.folders,
    required this.controller,
    required this.palette,
  });

  final List<SubfolderCard> folders;
  final GalleryController controller;
  final DriveGlassPalette palette;

  static String _items(int count) => '$count ${count == 1 ? 'item' : 'items'}';

  @override
  Widget build(BuildContext context) {
    final totalBytes = folders.fold<int>(0, (sum, f) => sum + f.totalBytes);
    final totalItems = folders.fold<int>(0, (sum, f) => sum + f.videoCount);
    if (folders.length != 1) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '${folders.length} folders selected',
            key: const Key('preview_panel_folder_count'),
            style: GlassText.title(color: palette.textPrimary, tabular: true),
          ),
          const SizedBox(height: GlassSpace.xs),
          Text(
            // Trash lists folders without their sizes: say nothing rather
            // than "0 B".
            totalBytes > 0
                ? '${_items(totalItems)} · ${formatBytes(totalBytes)} total'
                : _items(totalItems),
            style: GlassText.caption(
              color: palette.textSecondary,
              tabular: true,
            ),
          ),
        ],
      );
    }
    final folder = folders.first;
    final location = parentFolderLabel(folder.relPath);
    final generic =
        controller.folderUsesGenericArt(folder.id) ||
        folder.previewVideoIds.isEmpty;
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
            child: generic
                ? LiquidGlassFolderArt(
                    seed: folder.name.hashCode ^ folder.id.hashCode,
                    folderName: folder.name,
                    palette: palette,
                  )
                : FolderPreviewMosaic(
                    previews: folder.previewVideoIds,
                    thumbsDirPath: controller.libraryService.thumbsDirPath,
                    tileWidth: folder.previewVideoIds.length <= 1
                        ? controller.previewPanelWidth
                        : controller.previewPanelWidth / 2,
                    palette: palette,
                  ),
          ),
        ),
        const SizedBox(height: GlassSpace.md),
        Text(
          folder.name,
          key: const Key('preview_panel_folder_name'),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: GlassText.title(color: palette.textPrimary),
        ),
        const SizedBox(height: GlassSpace.xs),
        Text(
          <String>[
            _items(folder.videoCount),
            if (folder.totalBytes > 0) formatBytes(folder.totalBytes),
          ].join(' · '),
          key: const Key('preview_panel_folder_summary'),
          style: GlassText.caption(color: palette.textSecondary, tabular: true),
        ),
        if (location.isNotEmpty) ...<Widget>[
          const SizedBox(height: GlassSpace.xs),
          Text(
            location,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: GlassText.caption(color: palette.textSecondary),
          ),
        ],
        if (folder.modifiedTime.isNotEmpty) ...<Widget>[
          const SizedBox(height: GlassSpace.xs),
          Text(
            'Modified ${formatIsoDateTime(folder.modifiedTime)}',
            style: GlassText.caption(
              color: palette.textSecondary,
              tabular: true,
            ),
          ),
        ],
        // A trashed folder cannot be opened: navigating would leave Trash
        // and show live files, as the grid and the keyboard already refuse.
        if (controller.query.scope != LibraryScope.trash) ...<Widget>[
          const SizedBox(height: GlassSpace.md),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: GlassPill(
              key: const Key('preview_open_folder_button'),
              chip: true,
              prominent: true,
              icon: Icons.folder_open_rounded,
              label: 'Open',
              onTap: () => controller.navigateToFolder(folder.id),
            ),
          ),
        ],
      ],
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
              'Nothing Selected',
              style: GlassText.title(color: palette.textPrimary),
            ),
            const SizedBox(height: GlassSpace.xs),
            Text(
              'Select a file or folder to preview it. Files can be favorited, rated, labeled and tagged.',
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
    final name = GlassColorLabels.displayName(label);
    return GlassPressable(
      semanticLabel: '$name color label',
      selected: selected,
      excludeChildSemantics: true,
      tooltip: name,
      borderRadius: GlassRadii.pill,
      onTap: onTap,
      pressScale: GlassMotion.pressScaleIcon,
      builder: (context, hovered, _) => AnimatedContainer(
        duration: GlassEnvironment.motionOf(context).fast,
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
        // A selected swatch shows a check; with Differentiate Without Colour
        // the silhouette carries identity, and the ring carries selection.
        child: GlassEnvironment.differentiateWithoutColorOf(context)
            ? Center(
                child: GlassColorLabelCue(
                  label: label,
                  swatch: palette.onFill(swatch),
                  size: GlassControl.iconMicro,
                  glow: false,
                ),
              )
            : selected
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
          width: GlassEnvironment.hairlineOf(context),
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
