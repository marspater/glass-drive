import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'thumbnail_image.dart';

/// Fallback metadata inspector sheet shown on `Space` Quick Look when a video
/// is Shared (Web Only) or offline / unavailable on RcloneDrive.
class VideoInspectorSheet extends StatelessWidget {
  const VideoInspectorSheet({
    super.key,
    required this.video,
    required this.controller,
    required this.hostBridge,
  });

  final DriveVideo video;
  final GalleryController controller;
  final HostPlatformBridge hostBridge;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final borderRadius = BorderRadius.circular(GlassRadii.popover);
    final dimensions = (video.width > 0 && video.height > 0)
        ? '${video.width} × ${video.height} (${video.resolutionLabel}${video.isPortrait ? ', Portrait' : ''})'
        : 'Unknown';

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 500),
      child: hostBridge.buildGlassSurface(
        variant: GlassVariant.popover,
        borderRadius: borderRadius,
        child: DecoratedBox(
          key: const Key('video_inspector_sheet'),
          decoration: glassChromeDecoration(
            palette: palette,
            borderRadius: borderRadius,
            elevated: true,
          ),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        'Video Inspector',
                        style: TextStyle(
                          fontFamily: DriveGlassTheme.displayFont,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const Key('inspector_close_button'),
                      onPressed: controller.closeInspector,
                      icon: Icon(
                        Icons.cancel_rounded,
                        size: 19,
                        color: palette.textTertiary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: ThumbnailImage(
                      thumbsDirPath: controller.libraryService.thumbsDirPath,
                      videoId: video.id,
                      hasThumb: video.hasThumb,
                      isPortrait: video.isPortrait,
                      targetLogicalWidth: 420,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  video.name,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  video.inMyDrive
                      ? 'Local Quick Look unavailable while RcloneDrive is offline.'
                      : 'Shared (Web Only) — streams via Google Drive Web.',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: palette.statusAmber,
                  ),
                ),
                const SizedBox(height: 12),
                _MetaRow('Resolution', dimensions, palette),
                _MetaRow(
                  'Duration',
                  video.formattedDuration.isNotEmpty
                      ? video.formattedDuration
                      : '—',
                  palette,
                ),
                _MetaRow('Size', video.formattedSize, palette),
                _MetaRow(
                  'Modified',
                  formatIsoDateTime(video.modifiedTime),
                  palette,
                ),
                _MetaRow('MIME Type', video.mimeType, palette),
                if (video.relPath.isNotEmpty)
                  _MetaRow('Path', video.relPath, palette),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    FilledButton.icon(
                      onPressed: () {
                        controller.closeInspector();
                        controller.openInDriveWeb(video);
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: palette.accent,
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.public_rounded, size: 15),
                      label: const Text(
                        'Open in Drive Web',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => controller.copyVideoPath(video),
                      icon: const Icon(Icons.content_copy_rounded, size: 14),
                      label: const Text(
                        'Copy Path',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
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
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 84,
            child: Text(
              label,
              style: TextStyle(fontSize: 11.5, color: palette.textTertiary),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: DriveGlassTheme.tabularStyle.copyWith(
                fontSize: 12,
                color: palette.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
