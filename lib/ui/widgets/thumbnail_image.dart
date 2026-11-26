import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../theme/drive_glass_theme.dart';

/// Memory-bounded, portrait-aware video thumbnail renderer with smooth 180ms
/// fade-in over a subtle animated shimmer placeholder.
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
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded) return child;
        final loaded = frame != null;
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (!loaded)
              _ShimmerPlaceholder(palette: palette, compact: compact),
            AnimatedOpacity(
              opacity: loaded ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              child: child,
            ),
          ],
        );
      },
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

class _ShimmerPlaceholder extends StatefulWidget {
  const _ShimmerPlaceholder({
    required this.palette,
    required this.compact,
  });

  final DriveGlassPalette palette;
  final bool compact;

  @override
  State<_ShimmerPlaceholder> createState() => _ShimmerPlaceholderState();
}

class _ShimmerPlaceholderState extends State<_ShimmerPlaceholder>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void initState() {
    super.initState();
    if (isAmbientMotionEnabled) {
      _controller = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1350),
      )..repeat();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final baseA = palette.isDark
        ? const Color(0xFF161A23)
        : const Color(0xFFE7ECF4);
    final baseB = palette.isDark
        ? const Color(0xFF222836)
        : const Color(0xFFF3F6FB);

    final controller = _controller;
    if (controller == null) {
      return ColoredBox(color: baseA);
    }

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final slide = -1.2 + (controller.value * 2.4);
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment(slide - 0.6, -0.35),
              end: Alignment(slide + 0.6, 0.35),
              colors: <Color>[baseA, baseB, baseA],
              stops: const <double>[0.1, 0.5, 0.9],
            ),
          ),
        );
      },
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
