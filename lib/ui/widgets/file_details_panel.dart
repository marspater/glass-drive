import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart' show formatBytes;
import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';

enum FileSyncState { synced, saving, uploading, webOnly, inTrash }

/// Plain data for one selected file or folder.
class FileDetailsData {
  const FileDetailsData({
    required this.id,
    required this.name,
    required this.location,
    required this.modified,
    this.sizeBytes,
    this.itemCount,
    this.sync = FileSyncState.synced,
    this.uploadPercent,
    this.isFolder = false,
    this.thumbnailScore,
    this.thumbnailScoreReason,
  });

  final String id;
  final String name;
  final String location;
  final String modified;
  final int? sizeBytes;
  final int? itemCount;
  final FileSyncState sync;
  final int? uploadPercent;
  final bool isFolder;
  final double? thumbnailScore;
  final String? thumbnailScoreReason;
}

/// Floating inspector panel (`GlassVariant.inspector`, `elevated: true`).
/// One item shows its details; [count] > 1 shows "N items · total size".
/// There is deliberately no permanent-delete action.
class FileDetailsPanel extends StatefulWidget {
  const FileDetailsPanel({
    super.key,
    required this.hostBridge,
    required this.preview,
    this.item,
    this.count = 1,
    this.totalBytes = 0,
    this.inTrash = false,
    this.onRename,
    this.onShare,
    this.onDownload,
    this.onMoveTo,
    this.onCopy,
    this.onTrash,
    this.onRestore,
    this.onChooseThumbnail,
    this.onOpenInNewTab,
    this.useGenericFolderArt = false,
    this.onToggleGenericFolderArt,
    this.onClose,
  });

  final HostPlatformBridge hostBridge;

  /// Large preview (thumbnail or type icon), already sized by the caller.
  final Widget preview;
  final FileDetailsData? item;
  final int count;
  final int totalBytes;

  /// True when every selected item is in Trash: Restore replaces Move to Trash.
  final bool inTrash;
  final ValueChanged<String>? onRename;
  final VoidCallback? onShare;
  final VoidCallback? onDownload;
  final VoidCallback? onMoveTo;
  final VoidCallback? onCopy;
  final VoidCallback? onTrash;
  final VoidCallback? onRestore;
  final VoidCallback? onChooseThumbnail;
  final VoidCallback? onOpenInNewTab;
  final bool useGenericFolderArt;
  final VoidCallback? onToggleGenericFolderArt;
  final VoidCallback? onClose;

  /// Panel width; the shell reserves it (plus gutters) when docked.
  static const double width = 300;

  /// Width of the label column in the detail rows.
  static const double _labelWidth = 88;

  /// Preview aspect: a little taller than 16:9 so portrait art reads.
  static const double _previewAspect = 16 / 10;

  @override
  State<FileDetailsPanel> createState() => _FileDetailsPanelState();
}

class _FileDetailsPanelState extends State<FileDetailsPanel> {
  final TextEditingController _name = TextEditingController();
  bool _editing = false;

  bool get _single => widget.count == 1 && widget.item != null;

  @override
  void didUpdateWidget(FileDetailsPanel old) {
    super.didUpdateWidget(old);
    if (old.item?.id != widget.item?.id) _editing = false;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _startRename() {
    final name = widget.item!.name;
    final dot = name.lastIndexOf('.');
    _name.value = TextEditingValue(
      text: name,
      selection: TextSelection(
        baseOffset: 0,
        extentOffset: dot > 0 ? dot : name.length,
      ),
    );
    setState(() => _editing = true);
  }

  void _commit() {
    final value = _name.text.trim();
    setState(() => _editing = false);
    if (value.isNotEmpty && value != widget.item!.name) {
      widget.onRename?.call(value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final item = widget.item;
    return SizedBox(
      width: FileDetailsPanel.width,
      child: GlassSurface(
        key: const Key('file_details_panel'),
        hostBridge: widget.hostBridge,
        variant: GlassVariant.inspector,
        elevated: true,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(GlassSpace.mdPlus),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  ExcludeSemantics(
                    child: Icon(
                      _single && item!.isFolder
                          ? Icons.folder_outlined
                          : Icons.info_outline_rounded,
                      size: GlassControl.iconLarge,
                      color: palette.accentText,
                    ),
                  ),
                  const SizedBox(width: GlassSpace.sm),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        _single && item!.isFolder
                            ? 'Folder details'
                            : 'File details',
                        style: GlassText.bodyStrong(color: palette.textPrimary),
                      ),
                    ),
                  ),
                  if (widget.onClose != null)
                    GlassPill(
                      key: const Key('file_details_close'),
                      icon: Icons.close_rounded,
                      chip: true,
                      borderless: true,
                      action: true,
                      tooltip: 'Close file details',
                      onTap: widget.onClose,
                    ),
                ],
              ),
              const SizedBox(height: GlassSpace.md),
              // The panel stays docked with nothing selected, so selecting
              // never changes the grid's width under the pointer.
              if (widget.count == 0)
                Padding(
                  padding: const EdgeInsets.only(top: GlassSpace.lg),
                  child: Text(
                    'Select a file or folder to see its details.',
                    key: const Key('file_details_empty'),
                    style: GlassText.body(color: palette.textTertiary),
                  ),
                )
              else ...<Widget>[
                ClipPath(
                  clipper: ShapeBorderClipper(
                    shape: RoundedSuperellipseBorder(
                      borderRadius: BorderRadius.circular(GlassRadii.menu),
                    ),
                  ),
                  child: AspectRatio(
                    aspectRatio: FileDetailsPanel._previewAspect,
                    child: widget.preview,
                  ),
                ),
                const SizedBox(height: GlassSpace.md),
                if (_single) ...<Widget>[
                  _nameView(palette, item!),
                  const SizedBox(height: GlassSpace.sm),
                  if (item.isFolder && item.itemCount != null)
                    _row(
                      palette,
                      'Items',
                      '${item.itemCount} ${item.itemCount == 1 ? 'item' : 'items'}',
                    ),
                  if (!item.isFolder || (item.sizeBytes ?? 0) > 0)
                    _row(
                      palette,
                      'Size',
                      // Google Docs report no byte size.
                      (item.sizeBytes ?? 0) > 0
                          ? formatBytes(item.sizeBytes!)
                          : '—',
                    ),
                  _row(palette, 'Location', item.location),
                  _row(palette, 'Modified', item.modified),
                  _row(palette, 'Sync status', _syncLabel(item)),
                  if (!item.isFolder && item.thumbnailScore != null)
                    _row(
                      palette,
                      'Thumbnail',
                      '${(item.thumbnailScore!.clamp(0.0, 1.0) * 100).round()}%${item.thumbnailScoreReason != null && item.thumbnailScoreReason!.isNotEmpty ? ' · ${item.thumbnailScoreReason}' : ''}',
                    ),
                ] else
                  Text(
                    '${widget.count} items · ${formatBytes(widget.totalBytes)}',
                    key: const Key('file_details_summary'),
                    style: GlassText.bodyStrong(
                      color: palette.textPrimary,
                      tabular: true,
                    ),
                  ),
                const SizedBox(height: GlassSpace.lg),
                Wrap(
                  spacing: GlassSpace.sm,
                  runSpacing: GlassSpace.sm,
                  children: <Widget>[
                    if (_single) ...<Widget>[
                      GlassPill(
                        key: const Key('details_share'),
                        icon: Icons.person_add_alt_1_rounded,
                        label: 'Share',
                        prominent: true,
                        onTap: widget.onShare,
                      ),
                      GlassPill(
                        key: const Key('details_download'),
                        icon: Icons.download_rounded,
                        label: 'Download',
                        action: true,
                        onTap: widget.onDownload,
                      ),
                      GlassPill(
                        key: const Key('details_rename'),
                        icon: Icons.edit_rounded,
                        label: 'Rename',
                        action: true,
                        onTap: widget.onRename == null || _editing
                            ? null
                            : _startRename,
                      ),
                      if (widget.onChooseThumbnail != null)
                        GlassPill(
                          key: const Key('details_choose_thumbnail'),
                          icon: Icons.photo_camera_back_rounded,
                          label: 'Choose Thumbnail…',
                          action: true,
                          onTap: widget.onChooseThumbnail,
                        ),
                      if (item!.isFolder && widget.onOpenInNewTab != null)
                        GlassPill(
                          key: const Key('details_open_new_tab'),
                          icon: Icons.open_in_new_rounded,
                          label: 'Open in New Tab',
                          action: true,
                          onTap: widget.onOpenInNewTab,
                        ),
                      if (item.isFolder &&
                          widget.onToggleGenericFolderArt != null)
                        GlassPill(
                          key: const Key('details_toggle_generic_art'),
                          icon: widget.useGenericFolderArt
                              ? Icons.grid_view_rounded
                              : Icons.auto_awesome_rounded,
                          label: widget.useGenericFolderArt
                              ? 'Use Thumbnail Mosaic'
                              : 'Use Generic Artwork',
                          // An action whose label names the other mode, not a
                          // selection: `active` would announce "not selected".
                          onTap: widget.onToggleGenericFolderArt,
                        ),
                    ],
                    GlassPill(
                      key: const Key('details_move'),
                      icon: Icons.drive_file_move_rounded,
                      label: 'Move to…',
                      action: true,
                      onTap: widget.onMoveTo,
                    ),
                    GlassPill(
                      key: const Key('details_copy'),
                      icon: Icons.copy_rounded,
                      label: 'Make a copy',
                      action: true,
                      onTap: widget.onCopy,
                    ),
                    if (widget.inTrash)
                      GlassPill(
                        key: const Key('details_restore'),
                        icon: Icons.restore_from_trash_rounded,
                        label: 'Restore',
                        action: true,
                        onTap: widget.onRestore,
                      )
                    else
                      GlassPill(
                        key: const Key('details_trash'),
                        icon: Icons.delete_rounded,
                        label: 'Move to Trash',
                        tint: palette.statusRed,
                        action: true,
                        onTap: widget.onTrash,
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

  Widget _nameView(DriveGlassPalette palette, FileDetailsData item) {
    final style = GlassText.headline(color: palette.textPrimary);
    if (!_editing) {
      return StaticTextSemantics(
        text: item.name,
        child: SelectableText(
          item.name,
          key: const Key('details_name'),
          style: style,
        ),
      );
    }
    return Focus(
      // Clicking away commits, as in Finder; Esc and Return already left
      // editing by the time focus goes. Leaving the app (Cmd-Tab, another
      // app's window) also takes focus, but must not rename: the field gets
      // its focus back on return.
      onFocusChange: (focused) {
        if (focused || !_editing || !mounted) return;
        final state = WidgetsBinding.instance.lifecycleState;
        if (state == null || state == AppLifecycleState.resumed) _commit();
      },
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          setState(() => _editing = false);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Semantics(
        label: 'Rename file',
        textField: true,
        child: GlassFieldBox(
          padding: const EdgeInsets.symmetric(
            horizontal: GlassSpace.smPlus,
            vertical: GlassSpace.xs,
          ),
          child: TextField(
            key: const Key('details_name_field'),
            controller: _name,
            autofocus: true,
            style: GlassText.title(color: palette.textPrimary),
            cursorColor: palette.accent,
            decoration: const InputDecoration(
              isDense: true,
              hintText: 'File name',
              border: InputBorder.none,
            ),
            onSubmitted: (_) => _commit(),
          ),
        ),
      ),
    );
  }

  String _syncLabel(FileDetailsData item) => switch (item.sync) {
    FileSyncState.synced => 'Synced',
    FileSyncState.saving => 'Saving…',
    FileSyncState.uploading => 'Uploading ${item.uploadPercent ?? 0}%',
    FileSyncState.webOnly => 'Web only',
    FileSyncState.inTrash => 'In Trash',
  };

  Widget _row(DriveGlassPalette palette, String label, String value) =>
      MergeSemantics(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: GlassSpace.xs),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(
                width: FileDetailsPanel._labelWidth,
                child: Text(
                  label,
                  style: GlassText.callout(color: palette.textTertiary),
                ),
              ),
              Expanded(
                child: StaticTextSemantics(
                  text: value,
                  child: SelectableText(
                    value,
                    key: Key('details_value_$label'),
                    style: GlassText.callout(
                      color: palette.textPrimary,
                      tabular: true,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
}
