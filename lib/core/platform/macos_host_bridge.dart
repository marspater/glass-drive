import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../models/drive_models.dart';
import 'host_platform_bridge.dart';
import 'liquid_glass.dart';

/// Perf-session variant (`--dart-define=GD_PERF_NO_FROST=1`): drops the
/// Impeller BackdropFilter frost so one run can measure its cost.
const bool _perfNoFrost = bool.fromEnvironment('GD_PERF_NO_FROST');

Widget _frost(ImageFilter filter, Widget child) =>
    _perfNoFrost ? child : BackdropFilter(filter: filter, child: child);

class MacosHostBridge implements HostPlatformBridge {
  MacosHostBridge() {
    if (_useNativePlatformViews) {
      _methodChannel.setMethodCallHandler(_handleMethodCall);
    }
  }

  static const MethodChannel _methodChannel = MethodChannel(
    'drive_glass/host_bridge',
  );
  static const EventChannel _accentEventChannel = EventChannel(
    'drive_glass/accent_color',
  );
  static const EventChannel _accentP3EventChannel = EventChannel(
    'drive_glass/accent_color_p3',
  );
  static const String _glassViewType = 'drive_glass/glass_surface';

  final StreamController<List<String>> _droppedFilesController =
      StreamController<List<String>>.broadcast();
  Stream<int>? _accentColorStream;
  Stream<P3ColorData>? _accentColorP3Stream;

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    if (call.method == 'onFilesDropped') {
      final List<Object?>? items = switch (call.arguments) {
        final List<Object?> list => list,
        {'filePaths': final List<Object?> list} => list,
        _ => null,
      };
      if (items != null) {
        final paths = items
            .whereType<String>()
            // Not trimmed: macOS names may end in whitespace.
            .where((s) => s.trim().isNotEmpty)
            .toList(growable: false);
        if (paths.isNotEmpty && !_droppedFilesController.isClosed) {
          _droppedFilesController.add(paths);
        }
      }
    }
    return null;
  }

  bool get _isFlutterTest =>
      Platform.environment.containsKey('FLUTTER_TEST') ||
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  bool get _useNativePlatformViews =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.macOS &&
      !_isFlutterTest;

  @override
  Future<int> getAccentColorArgb() async {
    if (!_useNativePlatformViews) return 0xFF007AFF;
    try {
      final result = await _methodChannel.invokeMethod<int>(
        'getAccentColorArgb',
      );
      return result ?? 0xFF007AFF;
    } on MissingPluginException {
      return 0xFF007AFF;
    } on PlatformException {
      return 0xFF007AFF;
    }
  }

  @override
  Stream<int> get accentColorChanges {
    if (!_useNativePlatformViews) {
      return const Stream<int>.empty();
    }
    _accentColorStream ??= _accentEventChannel
        .receiveBroadcastStream()
        .where((event) => event is num)
        .map((event) => (event as num).toInt())
        .asBroadcastStream();
    return _accentColorStream!;
  }

  @override
  Future<P3ColorData> getAccentColorP3() async {
    if (!_useNativePlatformViews) {
      return P3ColorData.fromArgb(0xFF007AFF);
    }
    try {
      final raw = await _methodChannel.invokeMethod<Map<Object?, Object?>>(
        'getAccentColorP3',
      );
      final parsed = _parseP3Payload(raw);
      if (parsed != null) return parsed;
    } on MissingPluginException {
      return P3ColorData.fromArgb(0xFF007AFF);
    } on PlatformException {
      return P3ColorData.fromArgb(0xFF007AFF);
    }
    final argb = await getAccentColorArgb();
    return P3ColorData.fromArgb(argb);
  }

  @override
  Stream<P3ColorData> get accentColorP3Changes {
    if (!_useNativePlatformViews) {
      return const Stream<P3ColorData>.empty();
    }
    _accentColorP3Stream ??= _accentP3EventChannel
        .receiveBroadcastStream()
        .map(_parseP3Payload)
        .where((color) => color != null)
        .cast<P3ColorData>()
        .asBroadcastStream();
    return _accentColorP3Stream!;
  }

  P3ColorData? _parseP3Payload(Object? raw) {
    if (raw is! Map) return null;
    final r = raw['r'];
    final g = raw['g'];
    final b = raw['b'];
    if (r is! num || g is! num || b is! num) return null;
    final a = raw['a'];
    final isP3 = raw['isDisplayP3'];
    return P3ColorData(
      r: r.toDouble(),
      g: g.toDouble(),
      b: b.toDouble(),
      a: a is num ? a.toDouble() : 1.0,
      isDisplayP3: isP3 is bool ? isP3 : true,
    );
  }

  @override
  Future<bool> supportsLiquidGlass() async {
    if (!_useNativePlatformViews) return false;
    try {
      final supported = await _methodChannel.invokeMethod<bool>(
        'supportsLiquidGlass',
      );
      return supported ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> showQuickLook(String filePath) async {
    if (!_useNativePlatformViews || filePath.isEmpty) return;
    try {
      await _methodChannel.invokeMethod<void>(
        'showQuickLook',
        <String, dynamic>{'filePath': filePath},
      );
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  @override
  Future<void> showQuickLookFiles(
    List<String> filePaths, {
    int initialIndex = 0,
  }) async {
    final clean = filePaths.where((p) => p.isNotEmpty).toList(growable: false);
    if (!_useNativePlatformViews || clean.isEmpty) return;
    final safeIndex = initialIndex.clamp(0, clean.length - 1);
    try {
      await _methodChannel.invokeMethod<void>(
        'showQuickLook',
        <String, dynamic>{'filePaths': clean, 'initialIndex': safeIndex},
      );
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  @override
  Future<List<OpenWithApp>> getOpenWithApps(String filePath) async {
    if (!_useNativePlatformViews || filePath.isEmpty) {
      return const <OpenWithApp>[];
    }
    try {
      final raw = await _methodChannel.invokeMethod<List<Object?>>(
        'getOpenWithApps',
        <String, dynamic>{'filePath': filePath},
      );
      if (raw == null) return const <OpenWithApp>[];
      return raw
          .whereType<Map<Object?, Object?>>()
          .map(OpenWithApp.fromMap)
          .where((app) => app.path.isNotEmpty)
          .toList(growable: false);
    } on MissingPluginException {
      return const <OpenWithApp>[];
    } on PlatformException {
      return const <OpenWithApp>[];
    }
  }

  @override
  Future<bool> openWithApp(String filePath, String appPath) async {
    if (!_useNativePlatformViews || filePath.isEmpty || appPath.isEmpty) {
      return false;
    }
    try {
      final opened = await _methodChannel.invokeMethod<bool>(
        'openWithApp',
        <String, dynamic>{'filePath': filePath, 'appPath': appPath},
      );
      return opened ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<String?> showNativeContextMenu({
    required Offset position,
    required List<NativeMenuEntry> items,
    List<OpenWithApp> openWithApps = const <OpenWithApp>[],
  }) async {
    if (!_useNativePlatformViews) return null;
    try {
      return await _methodChannel.invokeMethod<String>(
        'showContextMenu',
        <String, dynamic>{
          'x': position.dx,
          'y': position.dy,
          'items': items.map((e) => e.toMap()).toList(growable: false),
          'openWithApps': openWithApps
              .map((a) => a.toMap())
              .toList(growable: false),
        },
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<bool> startFileDrag(List<String> filePaths) async {
    final clean = filePaths.where((p) => p.isNotEmpty).toList(growable: false);
    if (!_useNativePlatformViews || clean.isEmpty) return false;
    try {
      final started = await _methodChannel.invokeMethod<bool>(
        'startFileDrag',
        <String, dynamic>{'filePaths': clean},
      );
      return started ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Stream<List<String>> get droppedFilesStream => _droppedFilesController.stream;

  @override
  Future<bool> copyFilesToPasteboard(List<String> filePaths) async {
    final clean = filePaths.where((p) => p.isNotEmpty).toList(growable: false);
    if (!_useNativePlatformViews || clean.isEmpty) return false;
    try {
      final copied = await _methodChannel.invokeMethod<bool>(
        'copyFilesToPasteboard',
        <String, dynamic>{'filePaths': clean},
      );
      return copied ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<List<String>> readFilesFromPasteboard() async {
    if (!_useNativePlatformViews) return const <String>[];
    try {
      final raw = await _methodChannel.invokeMethod<List<Object?>>(
        'readFilesFromPasteboard',
      );
      if (raw == null) return const <String>[];
      return raw
          .whereType<String>()
          .where((p) => p.isNotEmpty)
          .toList(growable: false);
    } on MissingPluginException {
      return const <String>[];
    } on PlatformException {
      return const <String>[];
    }
  }

  @override
  Future<List<String>> pickFilesForUpload({
    bool allowDirectories = false,
    bool allowMultiple = true,
  }) async {
    if (!_useNativePlatformViews) return const <String>[];
    try {
      final raw = await _methodChannel.invokeMethod<List<Object?>>(
        'pickFilesForUpload',
        <String, dynamic>{
          'allowDirectories': allowDirectories,
          'allowMultiple': allowMultiple,
        },
      );
      if (raw == null) return const <String>[];
      return raw
          .whereType<String>()
          .where((p) => p.isNotEmpty)
          .toList(growable: false);
    } on MissingPluginException {
      return const <String>[];
    } on PlatformException {
      return const <String>[];
    }
  }

  @override
  Future<String?> pickDownloadDirectory() async {
    if (!_useNativePlatformViews) return null;
    try {
      final picked = await _methodChannel.invokeMethod<String>(
        'pickDownloadDirectory',
      );
      if (picked == null || picked.isEmpty) return null;
      return picked;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> sendTaskNotification({
    required String title,
    required String body,
    String? identifier,
  }) async {
    if (!_useNativePlatformViews || title.trim().isEmpty) return;
    try {
      await _methodChannel.invokeMethod<void>(
        'sendUserNotification',
        <String, dynamic>{
          'title': title,
          'body': body,
          'identifier': ?identifier,
        },
      );
    } on MissingPluginException {
      return;
    } on PlatformException catch (e) {
      debugPrint('sendUserNotification failed: ${e.code} ${e.message}');
    }
  }

  @override
  Future<bool> openInIina(String filePath) =>
      openInPlayer(filePath, playerAppPath: '/Applications/IINA.app');

  @override
  Future<bool> openInPlayer(String filePath, {String? playerAppPath}) async {
    if (!_useNativePlatformViews || filePath.isEmpty) return false;
    try {
      final opened = await _methodChannel.invokeMethod<bool>(
        'openInPlayer',
        <String, dynamic>{
          'filePath': filePath,
          'playerAppPath': ?playerAppPath,
        },
      );
      return opened ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> openTerminalWithCommand(String command) async {
    if (!_useNativePlatformViews || command.trim().isEmpty) return false;
    try {
      final opened = await _methodChannel.invokeMethod<bool>(
        'openTerminalWithCommand',
        <String, dynamic>{'command': command},
      );
      return opened ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> revealInFinder(String filePath) async {
    if (!_useNativePlatformViews || filePath.isEmpty) return false;
    try {
      final revealed = await _methodChannel.invokeMethod<bool>(
        'revealInFinder',
        <String, dynamic>{'filePath': filePath},
      );
      return revealed ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> openUrl(String url) async {
    if (!_useNativePlatformViews || url.isEmpty) return false;
    try {
      final opened = await _methodChannel.invokeMethod<bool>(
        'openUrl',
        <String, dynamic>{'url': url},
      );
      return opened ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> copyToClipboard(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
  }

  @override
  Future<void> setWindowTitle(String title) async {
    if (!_useNativePlatformViews) return;
    try {
      await _methodChannel.invokeMethod<void>(
        'setWindowTitle',
        <String, dynamic>{'title': title},
      );
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> performWindowDrag() async {
    if (!_useNativePlatformViews) return;
    try {
      await _methodChannel.invokeMethod<void>('performWindowDrag');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  @override
  Future<ThumbnailScoreResult?> scoreThumbnail(String path) async {
    if (!_useNativePlatformViews || path.isEmpty) return null;
    try {
      final raw = await _methodChannel.invokeMethod<Map<Object?, Object?>>(
        'scoreThumbnail',
        <String, dynamic>{'path': path},
      );
      if (raw case {'score': final num score, 'phash': final num phash}
          when raw['reason'] != 'unreadable') {
        return ThumbnailScoreResult(
          score: score.toDouble().clamp(0.0, 1.0),
          isBad: (raw['isBad'] as bool?) ?? score < 0.45,
          phash: phash.toInt(),
          reason: (raw['reason'] as String?) ?? '',
        );
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<VideoFrameSampleResult> sampleVideoFrames({
    required String videoPath,
    required String destPath,
    List<double> positions = const <double>[0.1, 0.25, 0.5, 0.75, 0.9],
  }) async {
    if (!_useNativePlatformViews || videoPath.isEmpty || destPath.isEmpty) {
      return const VideoFrameSampleResult(success: false, unsupported: true);
    }
    try {
      final raw = await _methodChannel.invokeMethod<Map<Object?, Object?>>(
        'sampleVideoFrames',
        <String, dynamic>{
          'videoPath': videoPath,
          'positions': positions,
          'destPath': destPath,
        },
      );
      if (raw == null) {
        return const VideoFrameSampleResult(success: false, unsupported: true);
      }
      return VideoFrameSampleResult(
        success: (raw['success'] as bool?) ?? false,
        bestScore: (raw['bestScore'] as num?)?.toDouble() ?? 0.0,
        phash: (raw['phash'] as num?)?.toInt() ?? 0,
        timestampMs: (raw['timestampMs'] as num?)?.toInt() ?? 0,
        unsupported: (raw['unsupported'] as bool?) ?? false,
      );
    } on MissingPluginException {
      return const VideoFrameSampleResult(success: false, unsupported: true);
    } on PlatformException {
      return const VideoFrameSampleResult(success: false, unsupported: true);
    }
  }

  @override
  Future<bool> extractFrameAt({
    required String videoPath,
    required int timestampMs,
    required String destPath,
  }) async {
    if (!_useNativePlatformViews || videoPath.isEmpty || destPath.isEmpty) {
      return false;
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'extractFrameAt',
        <String, dynamic>{
          'videoPath': videoPath,
          'timestampMs': timestampMs,
          'destPath': destPath,
        },
      );
      if (raw is bool) return raw;
      if (raw is Map) return raw['success'] == true;
      return false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Widget buildGlassSurface({
    required GlassVariant variant,
    required BorderRadius borderRadius,
    Brightness? brightness,
    Widget? child,
  }) {
    final isDark =
        (brightness ?? PlatformDispatcher.instance.platformBrightness) ==
        Brightness.dark;
    if (!_useNativePlatformViews) {
      return _buildFallbackGlassSurface(
        variant: variant,
        borderRadius: borderRadius,
        isDark: isDark,
        child: child,
      );
    }

    final double cornerRadius = borderRadius.topLeft.x;
    final ShapeBorder squircle = RoundedSuperellipseBorder(
      borderRadius: borderRadius,
    );
    // The optical SDF, interior frost and shadow all use rounded rectangles.
    // Keep the native fallback's superellipse, but match the shader's clip
    // to its actual geometry.
    final ShapeBorder opticalShape = RoundedRectangleBorder(
      borderRadius: borderRadius,
    );

    final Widget nativeGlass = AppKitView(
      key: ValueKey<String>(
        'glass_${variant.name}_${isDark ? 'dark' : 'light'}_${cornerRadius.toStringAsFixed(1)}',
      ),
      viewType: _glassViewType,
      hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      creationParams: <String, dynamic>{
        'variant': variant.name,
        'cornerRadius': cornerRadius,
        'brightness': isDark ? 'dark' : 'light',
      },
      creationParamsCodec: const StandardMessageCodec(),
    );

    // Sidebar sits over the desktop backdrop where AppKit's NSGlassEffectView
    // refracts behind-window content directly (in Light mode, add a clean
    // frosted white wash so dark text remains crisp over dark wallpapers).
    // In-window floating chrome (toolbar, HUD, popover) sits above Flutter's
    // Impeller canvas, so layer an Impeller BackdropFilter frost underneath.
    Widget? foreground = child;
    if (child != null && (variant != GlassVariant.sidebar || !isDark)) {
      final Color tintColor = switch (variant) {
        GlassVariant.toolbar =>
          (isDark ? const Color(0xFF17191F) : const Color(0xFFFFFFFF))
              .withValues(alpha: isDark ? 0.58 : 0.80),
        GlassVariant.hud =>
          (isDark ? const Color(0xFF15171D) : const Color(0xFFFFFFFF))
              .withValues(alpha: isDark ? 0.66 : 0.86),
        GlassVariant.popover =>
          (isDark ? const Color(0xFF181A20) : const Color(0xFFFFFFFF))
              .withValues(alpha: isDark ? 0.72 : 0.92),
        GlassVariant.sidebar => const Color(0xFFF6F7FB).withValues(alpha: 0.72),
      };
      final Widget frost = ClipPath(
        clipper: ShapeBorderClipper(shape: squircle),
        child: _frost(
          ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          DecoratedBox(
            decoration: ShapeDecoration(color: tintColor, shape: squircle),
            child: child,
          ),
        ),
      );
      // Refracting glass where the renderer can run it; the frost otherwise.
      // The sidebar keeps its wash: what shows through it is the desktop
      // behind the window, which a backdrop filter cannot sample.
      foreground = _perfNoFrost || variant == GlassVariant.sidebar
          ? frost
          : ValueListenableBuilder<bool>(
              valueListenable: LiquidGlass.ready,
              child: child,
              builder: (context, ready, content) => !ready
                  ? frost
                  : ClipPath(
                      clipper: ShapeBorderClipper(shape: opticalShape),
                      child: LiquidGlassBackdrop(
                        radius: cornerRadius,
                        dark: isDark,
                        style: _glassStyle(variant, isDark),
                        child: content!,
                      ),
                    ),
            );
    }

    // A native view under Flutter content splits that content into a
    // separate layer above it, and a backdrop filter there can only see its
    // own layer: nothing. So where the shader is the glass, the native view
    // must go, or the shader refracts and frosts an empty backdrop while the
    // native material shows through. The sidebar keeps it: its glass is the
    // desktop behind the window, which only AppKit can reach.
    final bool shaderIsGlass =
        child != null && variant != GlassVariant.sidebar && !_perfNoFrost;
    final Widget layered = ValueListenableBuilder<bool>(
      valueListenable: LiquidGlass.ready,
      builder: (context, ready, _) => ClipPath(
        clipper: ShapeBorderClipper(
          shape: ready && shaderIsGlass ? opticalShape : squircle,
        ),
        child: Stack(
          fit: StackFit.passthrough,
          children: <Widget>[
            if (!(ready && shaderIsGlass)) Positioned.fill(child: nativeGlass),
            ?foreground,
          ],
        ),
      ),
    );

    final Widget surface = layered;
    // The sidebar is flush with the window edge and casts nothing in it.
    if (variant == GlassVariant.sidebar || _perfNoFrost) return surface;
    return ValueListenableBuilder<bool>(
      valueListenable: LiquidGlass.ready,
      child: surface,
      builder: (context, _, surface) => LiquidGlassShadow(
        radius: cornerRadius,
        dark: isDark,
        // Sheets, popovers and the HUD rest over content: their shadow
        // reads it. The toolbar and tabs ride over the scrolling grid and
        // keep a plain one, which costs no second pass per frame.
        adaptive:
            variant == GlassVariant.popover || variant == GlassVariant.hud,
        child: surface!,
      ),
    );
  }

  /// Thinner than the frost's tint: the shader adds more over busy content.
  /// Bigger surfaces get a deeper bevel and a thicker slab.
  static LiquidGlassStyle _glassStyle(GlassVariant variant, bool isDark) =>
      switch (variant) {
        GlassVariant.toolbar => LiquidGlassStyle(tint: isDark ? 0.46 : 0.30),
        GlassVariant.hud => LiquidGlassStyle(
          tint: isDark ? 0.56 : 0.40,
          bevel: 11,
          thickness: 24,
        ),
        // Sheets and popovers hold dense text: more scatter, more tint.
        GlassVariant.popover => LiquidGlassStyle(
          tint: isDark ? 0.66 : 0.52,
          blurSigma: 22,
          bevel: 13,
          thickness: 26,
        ),
        GlassVariant.sidebar => const LiquidGlassStyle(tint: 0.72),
      };

  Widget _buildFallbackGlassSurface({
    required GlassVariant variant,
    required BorderRadius borderRadius,
    required bool isDark,
    Widget? child,
  }) {
    final double sigma = switch (variant) {
      GlassVariant.sidebar => 26,
      GlassVariant.toolbar => 24,
      GlassVariant.hud => 22,
      GlassVariant.popover => 28,
    };
    final double opacity = switch (variant) {
      GlassVariant.sidebar => isDark ? 0.68 : 0.82,
      GlassVariant.toolbar => isDark ? 0.72 : 0.86,
      GlassVariant.hud => isDark ? 0.76 : 0.88,
      GlassVariant.popover => isDark ? 0.84 : 0.94,
    };
    final baseColor = isDark
        ? const Color(0xFF1C1C1E)
        : const Color(0xFFFFFFFF);
    final borderColor =
        (isDark ? const Color(0xFFFFFFFF) : const Color(0xFF000000)).withValues(
          alpha: isDark ? 0.12 : 0.08,
        );
    final squircle = RoundedSuperellipseBorder(borderRadius: borderRadius);

    return ClipPath(
      clipper: ShapeBorderClipper(shape: squircle),
      child: _frost(
        ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        DecoratedBox(
          decoration: ShapeDecoration(
            color: baseColor.withValues(alpha: opacity),
            shape: RoundedSuperellipseBorder(
              borderRadius: borderRadius,
              side: BorderSide(color: borderColor, width: 0.75),
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}
