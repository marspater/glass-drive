import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../theme/drive_glass_theme.dart';

/// Memory-bounded, portrait-aware video thumbnail renderer.
///
/// Always uses [ResizeImage] over [FileImage] sized to `targetLogicalWidth * dpr`
/// so Impeller can scroll 3,700+ thumbnails at 120Hz within the 180 MiB cache budget.
class ThumbnailImage extends StatelessWidget {
  const ThumbnailImage({
    super.key,
    required this.thumbsDirPath,
    required this.videoId,
    required this.hasThumb,
    required this.targetLogicalWidth,
    this.isPortrait = false,
    this.compact = false,
  });

  final String thumbsDirPath;
  final String videoId;
  final bool hasThumb;
  final double targetLogicalWidth;
  final bool isPortrait;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    if (!hasThumb || thumbsDirPath.isEmpty || videoId.isEmpty) {
      return _PlaceholderThumb(palette: palette, compact: compact);
    }

    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cacheWidth = (targetLogicalWidth * dpr).round().clamp(140, 960);
    final file = File(p.join(thumbsDirPath, '$videoId.jpg'));
    final provider = ResizeImage(
      FileImage(file),
      width: cacheWidth,
      policy: ResizeImagePolicy.fit,
    );

    final image = Image(
      image: provider,
      fit: isPortrait ? BoxFit.contain : BoxFit.cover,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
      errorBuilder: (context, error, stackTrace) {
        return _PlaceholderThumb(palette: palette, compact: compact);
      },
    );

    if (!isPortrait) {
      return ColoredBox(
        color: palette.isDark
            ? const Color(0xFF0A0C10)
            : const Color(0xFFE2E6EE),
        child: image,
      );
    }

    // Editorial matte framing for vertical/portrait video clips.
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: Alignment.center,
          radius: 0.95,
          colors: palette.isDark
              ? const <Color>[Color(0xFF1F2430), Color(0xFF090A0E)]
              : const <Color>[Color(0xFF282D38), Color(0xFF14171F)],
        ),
      ),
      child: Center(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(compact ? 2 : 5),
          child: image,
        ),
      ),
    );
  }
}

class _PlaceholderThumb extends StatelessWidget {
  const _PlaceholderThumb({
    required this.palette,
    required this.compact,
  });

  final DriveGlassPalette palette;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: palette.isDark
              ? const <Color>[Color(0xFF181C26), Color(0xFF0D1017)]
              : const <Color>[Color(0xFFE7EBF3), Color(0xFFD6DCE8)],
        ),
      ),
      child: Center(
        child: Icon(
          Icons.movie_creation_outlined,
          size: compact ? 16 : 26,
          color: palette.textTertiary.withValues(alpha: 0.65),
        ),
      ),
    );
  }
}
