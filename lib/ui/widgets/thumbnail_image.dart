import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/perf/span_probe.dart';
import '../theme/drive_glass_theme.dart';
import 'motion_scope.dart';
import '../../core/platform/glass_environment.dart';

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

/// Memory-bounded, portrait-aware video thumbnail renderer with smooth fade-in
/// over a synchronized shimmer placeholder.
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
    this.fallback,
    this.loadedOverlay,
  });

  final String thumbsDirPath;
  final String videoId;
  final bool hasThumb;
  final double targetLogicalWidth;
  final bool isPortrait;
  final bool compact;

  /// Optional custom placeholder/error widget (e.g. [GlassFileArtwork] for
  /// documents, sheets, slides, and PDFs) when the thumbnail JPEG is absent.
  final Widget? fallback;

  /// A [Stack] child drawn over the JPEG only, never over [fallback] (which
  /// carries its own type badge).
  final Widget? loadedOverlay;

  /// Landings this session, by video ID: shows a JPEG fetched after the
  /// [hasThumb] snapshot, and keys the [Image] so a replaced JPEG reloads.
  static final Map<String, int> _landed = <String, int>{};
  static final Map<String, Set<VoidCallback>> _landedListeners =
      <String, Set<VoidCallback>>{};

  /// Decode widths: few sizes share cache entries, and 480 is the source
  /// JPEG width, so decoding larger is wasted.
  static const List<int> decodeBuckets = <int>[160, 240, 360, 480];

  /// The smallest bucket covering [logicalWidth] at [dpr] (480 at most).
  static int decodeWidthFor(double logicalWidth, double dpr) {
    final px = logicalWidth * dpr;
    return decodeBuckets.firstWhere((b) => b >= px, orElse: () => 480);
  }

  /// Whether [videoId]'s JPEG was fetched since launch.
  static bool hasLanded(String videoId) => _landed.containsKey(videoId);

  /// Clears session landing tracking (called when clearing the thumbnail cache)
  /// and notifies mounted thumbnail widgets to re-evaluate their state.
  static void clearLandedCache() {
    if (_landed.isEmpty) return;
    final affectedIds = _landed.keys.toList(growable: false);
    _landed.clear();
    for (final id in affectedIds) {
      for (final cb in [...?_landedListeners[id]]) {
        cb();
      }
    }
  }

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
    for (final width in decodeBuckets) {
      unawaited(ResizeImage(file, width: width).evict());
    }
    unawaited(BlurredBackdropImage(file.file).evict());
  }

  @override
  State<ThumbnailImage> createState() => _ThumbnailImageState();
}

class _ThumbnailImageState extends State<ThumbnailImage> {
  /// A picture has been shown: a new decode size must not fade it out.
  bool _shown = false;

  void _onLanded() => setState(() => _shown = false);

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
      _shown = false;
      _unlisten(oldWidget.videoId);
      _listen(widget.videoId);
    }
  }

  @override
  void dispose() {
    _unlisten(widget.videoId);
    super.dispose();
  }

  /// Fades the JPEG in over a shimmer, then adds the loaded overlay.
  Widget _buildFrame(
    BuildContext context,
    Widget child,
    int? frame,
    bool wasSynchronouslyLoaded,
  ) {
    final overlay = widget.loadedOverlay;
    if (wasSynchronouslyLoaded && overlay == null) return child;
    final loaded = wasSynchronouslyLoaded || frame != null || _shown;
    if (loaded) _shown = true;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        if (!loaded) const GlassShimmerBox(),
        if (wasSynchronouslyLoaded)
          child
        else
          AnimatedOpacity(
            opacity: loaded ? 1.0 : 0.0,
            // A card crossing the window in a fling would never finish fading.
            duration:
                MotionScope.isReduced(context) ||
                    ScrollMotionScope.isMoving(context)
                ? Duration.zero
                : GlassEnvironment.motionOf(context).base,
            curve: GlassMotion.standard,
            child: child,
          ),
        if (loaded && overlay != null) overlay,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final span = SpanProbe.begin('thumb.build');
    try {
      return _build(context);
    } finally {
      span?.end();
    }
  }

  Widget _build(BuildContext context) {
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
    Widget buildFallback() =>
        widget.fallback ??
        _PlaceholderThumb(palette: palette, compact: compact);
    if (!hasThumb || thumbsDirPath.isEmpty || videoId.isEmpty) {
      return buildFallback();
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
      frameBuilder: _buildFrame,
      errorBuilder: (context, error, stackTrace) {
        return buildFallback();
      },
    );

    if (!isPortrait) {
      return ColoredBox(color: palette.wellSurface, child: image);
    }

    // Portrait clips: the side bars show the same frame, stretched and soft.
    // The blur is baked into the cached image, so painting costs no filter.
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        const ColoredBox(color: GlassMedia.matte),
        Image(
          key: ValueKey<String>('backdrop:${landed ?? 0}'),
          image: BlurredBackdropImage(file),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
        image,
      ],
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
        child: ExcludeSemantics(
          child: Icon(
            Icons.movie_creation_outlined,
            size: compact ? 16 : 26,
            color: palette.textTertiary.withValues(alpha: 0.65),
          ),
        ),
      ),
    );
  }
}

/// A thumbnail decoded small, Gaussian-blurred and dimmed once, then cached:
/// drawing it is a plain image draw, with no filter on the scroll path.
@immutable
class BlurredBackdropImage extends ImageProvider<BlurredBackdropImage> {
  const BlurredBackdropImage(this.file);

  final File file;

  static const int _width = 128;
  static const double _sigma = 4.2;

  @override
  Future<BlurredBackdropImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<BlurredBackdropImage>(this);

  @override
  ImageStreamCompleter loadImage(
    BlurredBackdropImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(_load(decode));

  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    ui.Codec? codec;
    ui.Image? src;
    ui.Picture? picture;
    try {
      // decode takes ownership of the buffer and disposes it itself, so it
      // is not disposed again below (that double dispose asserted).
      final buffer = await ui.ImmutableBuffer.fromUint8List(
        await file.readAsBytes(),
      );
      codec = await decode(
        buffer,
        getTargetSize: (w, h) =>
            ui.TargetImageSize(width: w > _width ? _width : w),
      );
      src = (await codec.getNextFrame()).image;
      final rect = Rect.fromLTWH(
        0,
        0,
        src.width.toDouble(),
        src.height.toDouble(),
      );
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..clipRect(rect)
        ..drawImage(
          src,
          Offset.zero,
          Paint()
            ..imageFilter = ui.ImageFilter.blur(
              sigmaX: _sigma,
              sigmaY: _sigma,
              tileMode: TileMode.clamp,
            ),
        )
        ..drawRect(rect, Paint()..color = GlassMedia.scrimSoft);
      picture = recorder.endRecording();
      final out = await picture.toImage(src.width, src.height);
      return ImageInfo(image: out);
    } finally {
      picture?.dispose();
      src?.dispose();
      codec?.dispose();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is BlurredBackdropImage && other.file.path == file.path;

  @override
  int get hashCode => Object.hash(BlurredBackdropImage, file.path);
}
