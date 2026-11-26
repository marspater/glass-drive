import 'dart:async';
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

  /// Tracks recent [ResizeImage] providers by video ID so refreshed thumbnails
  /// emitted by `SyncStatus.updatedThumbVideoIds` can be evicted cleanly.
  static final Map<String, Set<ImageProvider<Object>>> _activeProviders =
      <String, Set<ImageProvider<Object>>>{};

  static void _registerProvider(
    String videoId,
    ImageProvider<Object> provider,
  ) {
    if (_activeProviders.length > 900 && !_activeProviders.containsKey(videoId)) {
      _activeProviders.remove(_activeProviders.keys.first);
    }
    final set = _activeProviders.putIfAbsent(
      videoId,
      () => <ImageProvider<Object>>{},
    );
    if (set.length > 4) {
      set.remove(set.first);
    }
    set.add(provider);
  }

  /// Evicts both the base [FileImage] and any active [ResizeImage] keys for
  /// [videoId] from Flutter's [ImageCache].
  static void evictFromCache({
    required String thumbsDirPath,
    required String videoId,
  }) {
    final cache = PaintingBinding.instance.imageCache;
    if (thumbsDirPath.isNotEmpty) {
      final file = File(p.join(thumbsDirPath, '$videoId.jpg'));
      cache.evict(FileImage(file));
    }
    final providers = _activeProviders.remove(videoId);
    if (providers != null) {
      for (final provider in providers) {
        cache.evict(provider);
      }
    }
  }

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
    );
    _registerProvider(videoId, provider);

    final image = Image(
      image: provider,
      fit: isPortrait ? BoxFit.contain : BoxFit.cover,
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
            ? p3Color(0.04, 0.048, 0.065)
            : p3Color(0.885, 0.902, 0.935),
        child: image,
      );
    }

    // Editorial matte framing for vertical/portrait video clips.
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          radius: 0.95,
          colors: palette.isDark
              ? <Color>[
                  p3Color(0.12, 0.14, 0.19),
                  p3Color(0.035, 0.04, 0.055),
                ]
              : <Color>[
                  p3Color(0.16, 0.18, 0.22),
                  p3Color(0.08, 0.09, 0.12),
                ],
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
      );
      unawaited(_controller!.repeat());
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
        ? p3Color(0.085, 0.10, 0.135)
        : p3Color(0.905, 0.925, 0.955);
    final baseB = palette.isDark
        ? p3Color(0.135, 0.155, 0.21)
        : p3Color(0.955, 0.968, 0.985);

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
              ? <Color>[
                  p3Color(0.095, 0.11, 0.15),
                  p3Color(0.05, 0.06, 0.09),
                ]
              : <Color>[
                  p3Color(0.905, 0.922, 0.952),
                  p3Color(0.84, 0.865, 0.91),
                ],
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
