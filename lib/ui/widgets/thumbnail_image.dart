import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../theme/drive_glass_theme.dart';

/// Lets cards ask for a thumbnail that is still pending: the request jumps
/// the background backlog. Absent when nothing fetches thumbnails.
class ThumbnailRequests extends InheritedWidget {
  const ThumbnailRequests({
    super.key,
    required this.request,
    required super.child,
  });

  final void Function(String fileId) request;

  static void Function(String fileId)? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ThumbnailRequests>()?.request;

  @override
  bool updateShouldNotify(ThumbnailRequests oldWidget) => false;
}

/// Memory-bounded, portrait-aware video thumbnail renderer with smooth 180ms
/// fade-in over a subtle animated shimmer placeholder.
///
/// Always uses [ResizeImage] over [FileImage] at a [decodeBuckets] width
/// covering `targetLogicalWidth * dpr`, so Impeller can scroll 3,700+
/// thumbnails at 120Hz within the 180 MiB cache budget.
class ThumbnailImage extends StatefulWidget {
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

  /// Landings this session, by video ID: shows a JPEG fetched after the
  /// [hasThumb] snapshot, and keys the [Image] so a replaced JPEG reloads.
  static final Map<String, int> _landed = <String, int>{};
  static final Map<String, Set<VoidCallback>> _landedListeners =
      <String, Set<VoidCallback>>{};

  /// Decode widths: few sizes share cache entries, and 480 is the source
  /// JPEG width, so decoding larger is wasted.
  static const List<int> decodeBuckets = <int>[160, 240, 360, 480];

  /// Decode width of the soft fill behind a portrait thumbnail.
  static const int backdropWidth = 24;

  /// The smallest bucket covering [logicalWidth] at [dpr] (480 at most).
  static int decodeWidthFor(double logicalWidth, double dpr) {
    final px = logicalWidth * dpr;
    return decodeBuckets.firstWhere((b) => b >= px, orElse: () => 480);
  }

  /// Whether [videoId]'s JPEG was fetched since launch.
  static bool hasLanded(String videoId) => _landed.containsKey(videoId);

  /// Call when `<videoId>.jpg` was written: evicts the old image and
  /// rebuilds only the thumbnails showing [videoId].
  static void thumbnailLanded({
    required String thumbsDirPath,
    required String videoId,
  }) {
    evictFromCache(thumbsDirPath: thumbsDirPath, videoId: videoId);
    _landed[videoId] = (_landed[videoId] ?? 0) + 1;
    for (final cb in [...?_landedListeners[videoId]]) {
      cb();
    }
  }

  /// Evicts [videoId]'s image at every [decodeBuckets] width, the keys
  /// `build` loads through, from Flutter's [ImageCache].
  static void evictFromCache({
    required String thumbsDirPath,
    required String videoId,
  }) {
    if (thumbsDirPath.isEmpty) return;
    final file = FileImage(File(p.join(thumbsDirPath, '$videoId.jpg')));
    for (final width in <int>[...decodeBuckets, backdropWidth]) {
      unawaited(ResizeImage(file, width: width).evict());
    }
  }

  @override
  State<ThumbnailImage> createState() => _ThumbnailImageState();
}

class _ThumbnailImageState extends State<ThumbnailImage> {
  void _onLanded() => setState(() {});

  void _listen(String id) =>
      ThumbnailImage._landedListeners.putIfAbsent(id, () => {}).add(_onLanded);

  void _unlisten(String id) {
    final set = ThumbnailImage._landedListeners[id];
    if (set == null) return;
    set.remove(_onLanded);
    if (set.isEmpty) ThumbnailImage._landedListeners.remove(id);
  }

  @override
  void initState() {
    super.initState();
    _listen(widget.videoId);
  }

  @override
  void didUpdateWidget(ThumbnailImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoId != widget.videoId) {
      _unlisten(oldWidget.videoId);
      _listen(widget.videoId);
    }
  }

  @override
  void dispose() {
    _unlisten(widget.videoId);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThumbnailImage(
      :thumbsDirPath,
      :videoId,
      :targetLogicalWidth,
      :isPortrait,
      :compact,
    ) = widget;
    final palette = DriveGlassPalette.of(context);
    final landed = ThumbnailImage._landed[videoId];
    final hasThumb = widget.hasThumb || landed != null;
    if (!hasThumb || thumbsDirPath.isEmpty || videoId.isEmpty) {
      return _PlaceholderThumb(palette: palette, compact: compact);
    }

    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cacheWidth = ThumbnailImage.decodeWidthFor(targetLogicalWidth, dpr);
    final file = File(p.join(thumbsDirPath, '$videoId.jpg'));
    final provider = ResizeImage(FileImage(file), width: cacheWidth);

    final image = Image(
      key: ValueKey<int>(landed ?? 0),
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
              duration: GlassMotion.base,
              curve: GlassMotion.standard,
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
      return ColoredBox(color: palette.wellSurface, child: image);
    }

    // Portrait clips: the side bars show the same frame, stretched and soft.
    // A tiny decode scaled up is the blur, so painting it costs no filter.
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        const ColoredBox(color: GlassMedia.matte),
        Image(
          key: ValueKey<String>('backdrop:${landed ?? 0}'),
          image: ResizeImage(
            FileImage(file),
            width: ThumbnailImage.backdropWidth,
          ),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          excludeFromSemantics: true,
          color: GlassMedia.scrimSoft,
          colorBlendMode: BlendMode.srcOver,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
        image,
      ],
    );
  }
}

/// Perf-session variant (`--dart-define=GD_PERF_NO_SHIMMER=1`): static
/// placeholder, no shimmer controllers.
const bool _perfNoShimmer = bool.fromEnvironment('GD_PERF_NO_SHIMMER');

class _ShimmerPlaceholder extends StatefulWidget {
  const _ShimmerPlaceholder({required this.palette, required this.compact});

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
    if (isAmbientMotionEnabled && !_perfNoShimmer) {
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
    final baseA = palette.cardInsetSurface;
    final baseB = palette.cardHoverSurface;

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
  const _PlaceholderThumb({required this.palette, required this.compact});

  final DriveGlassPalette palette;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[palette.cardSurface, palette.cardInsetSurface],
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
