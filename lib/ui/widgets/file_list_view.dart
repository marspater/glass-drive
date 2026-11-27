import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../state/file_selection.dart';
import '../theme/drive_glass_theme.dart';
import 'rubber_band.dart';

/// Short kind label for the Kind column: the extension, else the mime subtype.
String fileKindLabel(DriveFile f) {
  if (f.isFolder) return 'Folder';
  final dot = f.name.lastIndexOf('.');
  if (dot > 0 && f.name.length - dot <= 6) {
    return f.name.substring(dot + 1).toUpperCase();
  }
  final sub = f.mimeType.split('/').last;
  return sub.substring(sub.lastIndexOf('.') + 1).toUpperCase();
}

const _months = <String>[
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec', //
];

String _modified(String iso) {
  final t = DateTime.tryParse(iso)?.toLocal();
  return t == null ? '' : '${_months[t.month - 1]} ${t.day}, ${t.year}';
}

IconData _iconFor(DriveFile f) => switch (f) {
  DriveFile(isFolder: true) => Icons.folder_rounded,
  DriveFile(isVideo: true) => Icons.movie_rounded,
  DriveFile(isImage: true) => Icons.image_rounded,
  DriveFile(:final mimeType) when mimeType.startsWith('audio/') =>
    Icons.audiotrack_rounded,
  _ => Icons.description_rounded,
};

/// One row per file, fixed [rowHeight]. Takes plain data and callbacks.
class FileListView extends StatelessWidget {
  const FileListView({
    super.key,
    required this.files,
    required this.selection,
    required this.sort,
    required this.onSortChanged,
    required this.onOpen,
    this.controller,
    this.asSliver = false,
    this.rowExtent = rowHeight,
  });

  static const double rowHeight = 36;
  static const double headerHeight = 28;

  final List<DriveFile> files;
  final FileSelection selection;
  final VideoSort sort;
  final ValueChanged<VideoSort> onSortChanged;
  final ValueChanged<DriveFile> onOpen;
  final ScrollController? controller;

  /// Row height for the display density; [rowHeight] by default.
  final double rowExtent;

  /// Header and rows as slivers, for a [CustomScrollView] that scrolls the
  /// folder cards above them too ([controller] is then unused).
  final bool asSliver;

  Widget _item(BuildContext context, int i) {
    final f = files[i];
    return RubberBandItem(
      key: ValueKey<String>(f.id),
      id: f.id,
      child: _Row(
        file: f,
        height: rowExtent,
        selected: selection.contains(f.id),
        onTap: () => _tap(f),
        onOpen: () => onOpen(f),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final header = _Header(sort: sort, onSortChanged: onSortChanged);
    if (asSliver) {
      return SliverMainAxisGroup(
        slivers: <Widget>[
          SliverToBoxAdapter(child: header),
          ListenableBuilder(
            listenable: selection,
            builder: (context, _) => SliverFixedExtentList(
              itemExtent: rowExtent,
              delegate: SliverChildBuilderDelegate(
                _item,
                childCount: files.length,
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      children: <Widget>[
        header,
        Expanded(
          child: ListenableBuilder(
            listenable: selection,
            builder: (context, _) => ListView.builder(
              controller: controller,
              itemExtent: rowExtent,
              itemCount: files.length,
              itemBuilder: _item,
            ),
          ),
        ),
      ],
    );
  }

  void _tap(DriveFile f) {
    final keys = HardwareKeyboard.instance;
    final cmd = keys.isMetaPressed || keys.isControlPressed;
    if (keys.isShiftPressed) {
      selection.extendTo(f.id, additive: cmd);
    } else if (cmd) {
      selection.toggle(f.id);
    } else {
      selection.click(f.id);
    }
  }
}

const double _kindWidth = 72;
const double _sizeWidth = 88;
const double _modifiedWidth = 120;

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
    final cell = GestureDetector(
      key: Key('list_header_${label.toLowerCase()}'),
      behavior: HitTestBehavior.opaque,
      onTap: () => onSortChanged(sort == first ? second : first),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Row(
          mainAxisAlignment: align == TextAlign.end
              ? MainAxisAlignment.end
              : MainAxisAlignment.start,
          children: <Widget>[
            Text(
              label,
              style: TextStyle(
                fontSize: GlassType.caption,
                fontWeight: FontWeight.w600,
                color: active ? palette.textPrimary : palette.textSecondary,
              ),
            ),
            if (active)
              Icon(
                sort == first
                    ? Icons.arrow_upward_rounded
                    : Icons.arrow_downward_rounded,
                size: 12,
                color: palette.textPrimary,
              ),
          ],
        ),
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
      height: FileListView.headerHeight,
      padding: const EdgeInsets.symmetric(horizontal: GlassSpace.md),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: palette.hairlineBorder)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showModified = constraints.maxWidth >= 460;
          final showKind = constraints.maxWidth >= 340;
          final showSize = constraints.maxWidth >= 240;
          return Row(
            children: <Widget>[
              const SizedBox(width: 16 + GlassSpace.lg),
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
    required this.selected,
    required this.onTap,
    required this.onOpen,
  });

  final DriveFile file;
  final double height;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onOpen;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final f = widget.file;
    final secondary = TextStyle(
      fontSize: GlassType.callout,
      color: palette.textSecondary,
    );
    return Semantics(
      selected: widget.selected,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          key: Key('list_row_${f.id}'),
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => widget.onTap(),
          onDoubleTap: widget.onOpen,
          child: Container(
            height: widget.height,
            padding: const EdgeInsets.symmetric(horizontal: GlassSpace.md),
            decoration: BoxDecoration(
              color: widget.selected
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
                    Icon(_iconFor(f), size: 16, color: palette.textSecondary),
                    const SizedBox(width: GlassSpace.lg),
                    Expanded(
                      child: Text(
                        f.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: GlassType.body,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                    if (showKind)
                      SizedBox(
                        width: _kindWidth,
                        child: Text(fileKindLabel(f), style: secondary),
                      ),
                    if (showSize)
                      SizedBox(
                        width: _sizeWidth,
                        child: Text(
                          f.size > 0 ? f.formattedSize : '—',
                          textAlign: TextAlign.end,
                          style: secondary,
                        ),
                      ),
                    if (showModified) ...<Widget>[
                      const SizedBox(width: GlassSpace.md),
                      SizedBox(
                        width: _modifiedWidth,
                        child: Text(_modified(f.modifiedTime), style: secondary),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
