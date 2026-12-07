import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/models/drive_models.dart' show formatBytes;
import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'glass_controls.dart';

/// Metadata for one side (Incoming or Existing) of a [ConflictDialog].
@immutable
class ConflictSideMetadata {
  const ConflictSideMetadata({
    this.displayName,
    this.localPath,
    this.thumbnailPath,
    this.fileId,
    this.sizeBytes,
    this.modifiedAt,
    this.widthPx,
    this.heightPx,
    this.durationMs,
    this.isCloudOnly,
    this.isFolder = false,
    this.mimeType,
  });

  final String? displayName;
  final String? localPath;
  final String? thumbnailPath;
  final String? fileId;
  final int? sizeBytes;
  final DateTime? modifiedAt;
  final int? widthPx;
  final int? heightPx;
  final int? durationMs;
  final bool? isCloudOnly;
  final bool isFolder;
  final String? mimeType;
}

/// Computes the selection range for a filename stem before its extension.
/// Folders and dotfiles without a secondary extension select the full name.
TextSelection stemSelectionForFilename(String name, {bool isFolder = false}) {
  if (name.isEmpty) {
    return const TextSelection.collapsed(offset: 0);
  }
  if (isFolder) {
    return TextSelection(baseOffset: 0, extentOffset: name.length);
  }
  final dot = name.lastIndexOf('.');
  if (dot <= 0) {
    return TextSelection(baseOffset: 0, extentOffset: name.length);
  }
  return TextSelection(baseOffset: 0, extentOffset: dot);
}

/// Formats a human-readable relative size difference badge between [subject]
/// and [other].
String? formatSizeDiffBadge(int? subject, int? other) {
  if (subject == null || other == null) return null;
  final diff = subject - other;
  if (diff == 0) return 'Same size';
  final absLabel = formatBytes(diff.abs());
  return diff > 0 ? 'Larger by $absLabel' : 'Smaller by $absLabel';
}

/// Formats a human-readable relative time difference badge between [subject]
/// and [other].
String? formatTimeDiffBadge(DateTime? subject, DateTime? other) {
  if (subject == null || other == null) return null;
  final diff = subject.difference(other);
  final absSec = diff.inSeconds.abs();
  if (absSec < 60) return 'Same date';
  final prefix = diff.isNegative ? 'Older by' : 'Newer by';
  final days = diff.inDays.abs();
  if (days >= 1) {
    return '$prefix $days ${days == 1 ? 'day' : 'days'}';
  }
  final hours = diff.inHours.abs();
  if (hours >= 1) {
    return '$prefix $hours ${hours == 1 ? 'hour' : 'hours'}';
  }
  final mins = diff.inMinutes.abs();
  return '$prefix $mins min';
}

/// Formats media dimensions and/or duration if available.
String? formatMediaSpecs({int? widthPx, int? heightPx, int? durationMs}) {
  final parts = <String>[];
  if (widthPx != null && heightPx != null && widthPx > 0 && heightPx > 0) {
    parts.add('$widthPx×$heightPx');
  }
  if (durationMs != null && durationMs > 0) {
    final totalSec = durationMs ~/ 1000;
    final hours = totalSec ~/ 3600;
    final mins = (totalSec % 3600) ~/ 60;
    final secs = totalSec % 60;
    if (hours > 0) {
      parts.add(
        '$hours:${mins.toString().padLeft(2, '0')}:'
        '${secs.toString().padLeft(2, '0')}',
      );
    } else {
      parts.add(
        '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}',
      );
    }
  }
  return parts.isEmpty ? null : parts.join(' • ');
}

/// Side-by-side (or stacked on narrow viewports) comparison of Incoming vs
/// Existing items with inline thumbnails, Quick Look triggers, and diff badges.
class ConflictComparisonPanel extends StatelessWidget {
  const ConflictComparisonPanel({
    super.key,
    required this.hostBridge,
    required this.fileName,
    required this.incoming,
    required this.existing,
    this.thumbsDirPath,
    this.isIdentical = false,
  });

  final HostPlatformBridge hostBridge;
  final String fileName;
  final ConflictSideMetadata incoming;
  final ConflictSideMetadata existing;
  final String? thumbsDirPath;
  final bool isIdentical;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked = constraints.maxWidth < 460;
        final incomingCard = _ConflictSideCard(
          key: const Key('conflict_side_incoming'),
          label: 'Incoming',
          fileName: incoming.displayName ?? fileName,
          side: incoming,
          other: existing,
          hostBridge: hostBridge,
          thumbsDirPath: thumbsDirPath,
          quickLookKey: const Key('conflict_quick_look_incoming'),
          isIdentical: isIdentical,
        );
        final existingCard = _ConflictSideCard(
          key: const Key('conflict_side_existing'),
          label: 'Existing',
          fileName: existing.displayName ?? fileName,
          side: existing,
          other: incoming,
          hostBridge: hostBridge,
          thumbsDirPath: thumbsDirPath,
          quickLookKey: const Key('conflict_quick_look_existing'),
          isIdentical: isIdentical,
        );
        if (stacked) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              incomingCard,
              const SizedBox(height: GlassSpace.sm),
              existingCard,
            ],
          );
        }
        return _EqualHeightRow(
          spacing: GlassSpace.smPlus,
          children: <Widget>[incomingCard, existingCard],
        );
      },
    );
  }
}

/// Lays out two side-by-side cards at equal width and forces both to the
/// taller card's height without using [IntrinsicHeight].
class _EqualHeightRow extends MultiChildRenderObjectWidget {
  const _EqualHeightRow({required this.spacing, required super.children});

  final double spacing;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderEqualHeightRow(spacing);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderEqualHeightRow renderObject,
  ) {
    renderObject.spacing = spacing;
  }
}

class _EqualHeightRowParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderEqualHeightRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _EqualHeightRowParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _EqualHeightRowParentData> {
  _RenderEqualHeightRow(this._spacing);

  double _spacing;
  double get spacing => _spacing;
  set spacing(double value) {
    if (_spacing == value) return;
    _spacing = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _EqualHeightRowParentData) {
      child.parentData = _EqualHeightRowParentData();
    }
  }

  @override
  void performLayout() {
    final first = firstChild;
    final second = first == null ? null : childAfter(first);
    if (first == null || second == null) {
      size = constraints.smallest;
      return;
    }
    final maxWidth = constraints.maxWidth.isFinite ? constraints.maxWidth : 0.0;
    final colWidth = math.max(0.0, (maxWidth - _spacing) / 2);
    final measureConstraints = BoxConstraints(
      minWidth: colWidth,
      maxWidth: colWidth,
    );
    first.layout(measureConstraints, parentUsesSize: true);
    second.layout(measureConstraints, parentUsesSize: true);
    final rowHeight = math.max(first.size.height, second.size.height);
    final fillConstraints = BoxConstraints.tightFor(
      width: colWidth,
      height: rowHeight,
    );
    if (first.size.height != rowHeight) {
      first.layout(fillConstraints, parentUsesSize: true);
    }
    if (second.size.height != rowHeight) {
      second.layout(fillConstraints, parentUsesSize: true);
    }
    (first.parentData! as _EqualHeightRowParentData).offset = Offset.zero;
    (second.parentData! as _EqualHeightRowParentData).offset = Offset(
      colWidth + _spacing,
      0,
    );
    size = constraints.constrain(Size(maxWidth, rowHeight));
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final first = firstChild;
    final second = first == null ? null : childAfter(first);
    if (first == null || second == null) return 0.0;
    return first.getMinIntrinsicWidth(height) +
        second.getMinIntrinsicWidth(height) +
        _spacing;
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final first = firstChild;
    final second = first == null ? null : childAfter(first);
    if (first == null || second == null) return 0.0;
    return first.getMaxIntrinsicWidth(height) +
        second.getMaxIntrinsicWidth(height) +
        _spacing;
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    final first = firstChild;
    final second = first == null ? null : childAfter(first);
    if (first == null || second == null) return 0.0;
    final colWidth = width.isFinite
        ? math.max(0.0, (width - _spacing) / 2)
        : width;
    return math.max(
      first.getMinIntrinsicHeight(colWidth),
      second.getMinIntrinsicHeight(colWidth),
    );
  }

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeMinIntrinsicHeight(width);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}

class _ConflictSideCard extends StatelessWidget {
  const _ConflictSideCard({
    super.key,
    required this.label,
    required this.fileName,
    required this.side,
    required this.other,
    required this.hostBridge,
    this.thumbsDirPath,
    required this.quickLookKey,
    required this.isIdentical,
  });

  final String label;
  final String fileName;
  final ConflictSideMetadata side;
  final ConflictSideMetadata other;
  final HostPlatformBridge hostBridge;
  final String? thumbsDirPath;
  final Key quickLookKey;
  final bool isIdentical;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final hairline = GlassControl.hairlineOf(context);
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    final sizeDiff = formatSizeDiffBadge(side.sizeBytes, other.sizeBytes);
    final timeDiff = formatTimeDiffBadge(side.modifiedAt, other.modifiedAt);
    final mediaSpecs = formatMediaSpecs(
      widthPx: side.widthPx,
      heightPx: side.heightPx,
      durationMs: side.durationMs,
    );
    final canQuickLook = side.localPath != null && side.localPath!.isNotEmpty;

    final bool? isLarger = side.sizeBytes != null && other.sizeBytes != null
        ? side.sizeBytes! > other.sizeBytes!
        : null;
    final bool? isNewer = side.modifiedAt != null && other.modifiedAt != null
        ? side.modifiedAt!.isAfter(other.modifiedAt!)
        : null;

    return Container(
      padding: const EdgeInsets.all(GlassSpace.smPlus),
      decoration: BoxDecoration(
        color: palette.fieldSurface,
        borderRadius: BorderRadius.circular(GlassRadii.control),
        border: Border.all(
          color: highContrast ? palette.textTertiary : palette.strongHairline,
          width: hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  label,
                  style: GlassText.captionStrong(color: palette.textSecondary),
                ),
              ),
              if (side.isCloudOnly != null)
                _StatusBadge(
                  label: side.isCloudOnly! ? 'Cloud-only' : 'Local',
                  color: side.isCloudOnly!
                      ? palette.textSecondary
                      : palette.accentText,
                ),
            ],
          ),
          const SizedBox(height: GlassSpace.xsPlus),
          Row(
            children: <Widget>[
              _ConflictThumbnail(
                fileName: fileName,
                side: side,
                thumbsDirPath: thumbsDirPath,
              ),
              const SizedBox(width: GlassSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GlassText.callout(color: palette.textPrimary),
                    ),
                    if (side.sizeBytes != null) ...<Widget>[
                      const SizedBox(height: GlassSpace.xxs),
                      Text(
                        '${formatBytes(side.sizeBytes!)} '
                        '(${formatIntWithCommas(side.sizeBytes!)} B)',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GlassText.caption(
                          color: palette.textSecondary,
                          tabular: true,
                        ),
                      ),
                    ],
                    if (side.modifiedAt != null) ...<Widget>[
                      const SizedBox(height: GlassSpace.xxs),
                      Text(
                        formatIsoDateTime(side.modifiedAt!.toIso8601String()),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GlassText.caption(
                          color: palette.textTertiary,
                          tabular: true,
                        ),
                      ),
                    ],
                    if (mediaSpecs != null) ...<Widget>[
                      const SizedBox(height: GlassSpace.xxs),
                      Text(
                        mediaSpecs,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GlassText.caption(
                          color: palette.textTertiary,
                          tabular: true,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (canQuickLook)
                GlassPill(
                  key: quickLookKey,
                  icon: Icons.visibility_rounded,
                  iconOnly: true,
                  chip: true,
                  borderless: true,
                  tooltip: 'Quick Look (Space)',
                  semanticLabel: 'Quick Look $label',
                  onTap: () => hostBridge.showQuickLook(side.localPath!),
                ),
            ],
          ),
          if (!isIdentical &&
              (sizeDiff != null || timeDiff != null)) ...<Widget>[
            const SizedBox(height: GlassSpace.xsPlus),
            Wrap(
              spacing: GlassSpace.xs,
              runSpacing: GlassSpace.xs,
              children: <Widget>[
                if (timeDiff != null)
                  _StatusBadge(
                    label: timeDiff,
                    color: (isNewer ?? false)
                        ? palette.statusGreen
                        : palette.textSecondary,
                  ),
                if (sizeDiff != null)
                  _StatusBadge(
                    label: sizeDiff,
                    color: (isLarger ?? false)
                        ? palette.accentText
                        : palette.textSecondary,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _ConflictThumbnail extends StatelessWidget {
  const _ConflictThumbnail({
    required this.fileName,
    required this.side,
    this.thumbsDirPath,
  });

  final String fileName;
  final ConflictSideMetadata side;
  final String? thumbsDirPath;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final hairline = GlassControl.hairlineOf(context);
    final cachedThumbPath =
        (!side.isFolder &&
            side.fileId != null &&
            side.fileId!.isNotEmpty &&
            thumbsDirPath != null &&
            thumbsDirPath!.isNotEmpty)
        ? p.join(thumbsDirPath!, '${side.fileId!}.jpg')
        : null;
    final imagePath =
        side.thumbnailPath ??
        (_isImageName(fileName) ? side.localPath : null) ??
        cachedThumbPath;
    final hasFileImage = imagePath != null && imagePath.isNotEmpty;

    return Container(
      width: GlassControl.iconPreview,
      height: GlassControl.iconPreview,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: palette.cardInsetSurface,
        borderRadius: BorderRadius.circular(GlassRadii.small),
        border: Border.all(color: palette.hairlineBorder, width: hairline),
      ),
      child: hasFileImage
          ? Image.file(
              File(imagePath),
              fit: BoxFit.cover,
              cacheWidth: 88,
              errorBuilder: (_, _, _) => Icon(
                _iconForItem(fileName, side),
                color: palette.textSecondary,
                size: GlassControl.iconStar,
              ),
            )
          : Icon(
              _iconForItem(fileName, side),
              color: palette.textSecondary,
              size: GlassControl.iconStar,
            ),
    );
  }

  static bool _isImageName(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.heic') ||
        lower.endsWith('.gif');
  }

  static IconData _iconForItem(String name, ConflictSideMetadata side) {
    if (side.isFolder) return Icons.folder_rounded;
    final lower = name.toLowerCase();
    final mime = side.mimeType?.toLowerCase() ?? '';
    if (mime.startsWith('video/') ||
        lower.endsWith('.mp4') ||
        lower.endsWith('.mov') ||
        lower.endsWith('.mkv')) {
      return Icons.movie_rounded;
    }
    if (mime == 'application/pdf' || lower.endsWith('.pdf')) {
      return Icons.picture_as_pdf_rounded;
    }
    if (mime.startsWith('image/') || _isImageName(lower)) {
      return Icons.image_rounded;
    }
    return Icons.insert_drive_file_rounded;
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final hairline = GlassControl.hairlineOf(context);
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.xsPlus,
        vertical: GlassSpace.xxs,
      ),
      decoration: BoxDecoration(
        color: color.withValues(
          alpha: highContrast
              ? GlassAlpha.badgeFillHighContrast
              : GlassAlpha.badgeFill,
        ),
        borderRadius: BorderRadius.circular(GlassRadii.pill),
        border: Border.all(
          color: color.withValues(
            alpha: highContrast
                ? GlassAlpha.badgeRimHighContrast
                : GlassAlpha.badgeRim,
          ),
          width: hairline,
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: GlassText.captionStrong(color: color, tabular: true),
      ),
    );
  }
}
