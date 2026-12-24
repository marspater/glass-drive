import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'glass_environment.dart';
import 'glass_tokens.dart';
import '../logging/app_logger.dart';
import '../models/drive_models.dart';
import 'host_platform_bridge.dart';
import 'liquid_glass.dart';

/// Perf-session variant (`--dart-define=GD_PERF_NO_FROST=true`): drops the
/// Impeller BackdropFilter frost so one run can measure its cost.
const bool _perfNoFrost = bool.fromEnvironment('GD_PERF_NO_FROST');

class _StaticFalseListenable implements ValueListenable<bool> {
  const _StaticFalseListenable();

  @override
  bool get value => false;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}
}

const ValueListenable<bool> _alwaysFalseListenable = _StaticFalseListenable();

Widget _frost(ImageFilter filter, Widget child, {bool enabled = true}) =>
    _perfNoFrost
    ? child
    : BackdropFilter(
        enabled: enabled,
        filter: filter,
        blendMode: BlendMode.src,
        child: child,
      );

class MacosHostBridge implements HostPlatformBridge {
  MacosHostBridge() {
    if (_useNativePlatformViews) {
      _methodChannel.setMethodCallHandler(_handleMethodCall);
      _hasMethodCallHandler = true;
      _windowActiveSub = windowActiveChanges.listen(
        (active) {
          _windowActiveNotifier.value = active;
        },
        onError: (Object error) {
          AppLogger.instance.warn(
            'MacosHostBridge',
            'windowActiveChanges stream error',
            error.toString(),
          );
        },
      );
      _accessibilitySub = _accessibilityEventChannel
          .receiveBroadcastStream()
          .listen(
            _onAccessibilityPayload,
            onError: (Object error) {
              AppLogger.instance.warn(
                'MacosHostBridge',
                'accessibility stream error',
                error.toString(),
              );
            },
          );
      _windowChromeSub = _windowStateEventChannel
          .receiveBroadcastStream()
          .map(WindowChromeState.fromMap)
          .listen(
            (WindowChromeState state) {
              _windowChromeNotifier.value = state;
            },
            onError: (Object error) {
              AppLogger.instance.warn(
                'MacosHostBridge',
                'window_state stream error',
                error.toString(),
              );
            },
          );
    }
  }

  void _onAccessibilityPayload(Object? payload) {
    final parsed = HostAccessibility.tryParse(payload);
    if (parsed == null) {
      AppLogger.instance.warn(
        'MacosHostBridge',
        'unexpected accessibility payload',
        payload.toString(),
      );
      return;
    }
    _accessibilityNotifier.value = parsed;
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
  static const EventChannel _windowActiveEventChannel = EventChannel(
    'drive_glass/window_active',
  );
  static const EventChannel _accessibilityEventChannel = EventChannel(
    'drive_glass/accessibility',
  );
  static const EventChannel _windowStateEventChannel = EventChannel(
    'drive_glass/window_state',
  );
  static const String _glassViewType = 'drive_glass/glass_surface';

  final StreamController<DroppedFilesEvent> _droppedFilesEventController =
      StreamController<DroppedFilesEvent>.broadcast();
  final ValueNotifier<bool> _windowActiveNotifier = ValueNotifier<bool>(true);
  final ValueNotifier<WindowChromeState> _windowChromeNotifier =
      ValueNotifier<WindowChromeState>(WindowChromeState.unknown);
  StreamSubscription<bool>? _windowActiveSub;
  final ValueNotifier<HostAccessibility> _accessibilityNotifier =
      ValueNotifier<HostAccessibility>(HostAccessibility.none);
  StreamSubscription<Object?>? _accessibilitySub;
  StreamSubscription<WindowChromeState>? _windowChromeSub;
  Stream<int>? _accentColorStream;
  Stream<P3ColorData>? _accentColorP3Stream;
  Stream<bool>? _windowActiveStream;
  bool _hasMethodCallHandler = false;
  bool _backgroundWorkActive = false;

  Future<void> dispose() async {
    if (_hasMethodCallHandler) {
      _methodChannel.setMethodCallHandler(null);
      _hasMethodCallHandler = false;
    }
    await _windowActiveSub?.cancel();
    _windowActiveSub = null;
    await _accessibilitySub?.cancel();
    _accessibilitySub = null;
    await _windowChromeSub?.cancel();
    _windowChromeSub = null;
    _windowChromeNotifier.dispose();
    await _droppedFilesEventController.close();
    _hoveringFileCount.dispose();
    _windowActiveNotifier.dispose();
    _accessibilityNotifier.dispose();
  }

  final ValueNotifier<int> _hoveringFileCount = ValueNotifier<int>(0);

  @override
  ValueListenable<int> get hoveringFileCount => _hoveringFileCount;

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    if (call.method == 'onFilesHovering') {
      if (call.arguments case final int count) _hoveringFileCount.value = count;
      return null;
    }
    if (call.method == 'onFilesDropped') {
      final (List<Object?>? items, String? opName) = switch (call.arguments) {
        final List<Object?> list => (list, null),
        {'filePaths': final List<Object?> list, 'operation': final String op} =>
          (list, op),
        {'filePaths': final List<Object?> list} => (list, null),
        _ => (null, null),
      };
      if (items != null) {
        final paths = items
            .whereType<String>()
            // Not trimmed: macOS names may end in whitespace.
            .where((s) => s.trim().isNotEmpty)
            .toList(growable: false);
        if (paths.isNotEmpty) {
          if (!_droppedFilesEventController.isClosed) {
            final operation = opName == 'move'
                ? DropOperation.move
                : DropOperation.copy;
            _droppedFilesEventController.add(
              DroppedFilesEvent(filePaths: paths, operation: operation),
            );
          }
        }
      }
    }
    return null;
  }

  bool get _isFlutterTest =>
      Platform.environment.containsKey('FLUTTER_TEST') ||
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  /// Lets a widget test build the native views (their creation params
  /// travel over the platform-views channel, which the test can stub).
  @visibleForTesting
  static bool debugForceNativePlatformViews = false;

  bool get _useNativePlatformViews =>
      debugForceNativePlatformViews ||
      (!kIsWeb &&
          defaultTargetPlatform == TargetPlatform.macOS &&
          !_isFlutterTest);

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
  Future<List<OpenWithApp>> getOpenWithAppsForExtension(
    String extension,
  ) async {
    final cleaned = extension.trim().replaceFirst(RegExp(r'^\.'), '');
    if (!_useNativePlatformViews || cleaned.isEmpty) {
      return const <OpenWithApp>[];
    }
    try {
      final raw = await _methodChannel.invokeMethod<List<Object?>>(
        'getOpenWithAppsForExtension',
        <String, dynamic>{'extension': cleaned},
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
  Future<bool> openWithApp(
    String filePath,
    String appPath, {
    bool alreadyVerified = false,
  }) async {
    if (!_useNativePlatformViews || filePath.isEmpty || appPath.isEmpty) {
      return false;
    }
    try {
      final opened = await _methodChannel.invokeMethod<bool>(
        'openWithApp',
        <String, dynamic>{
          'filePath': filePath,
          'appPath': appPath,
          if (alreadyVerified) 'alreadyVerified': true,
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
  Stream<DroppedFilesEvent> get droppedFilesEvents =>
      _droppedFilesEventController.stream;

  @override
  ValueListenable<bool> get windowActive => _windowActiveNotifier;

  @override
  ValueListenable<WindowChromeState> get windowChrome => _windowChromeNotifier;

  @override
  Future<void> arrangeWindow(WindowArrangement arrangement) async {
    if (!_useNativePlatformViews) return;
    try {
      await _methodChannel.invokeMethod<void>(
        'arrangeWindow',
        <String, dynamic>{'arrangement': arrangement.bridgeName},
      );
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  @override
  Future<void> zoomWindow() async {
    if (!_useNativePlatformViews) return;
    await _invokeWindowCommand('zoomWindow');
  }

  @override
  Future<void> restoreWindowSize() async {
    if (!_useNativePlatformViews) return;
    await _invokeWindowCommand('restoreWindowSize');
  }

  @override
  Future<void> toggleWindowFullScreen() async {
    if (!_useNativePlatformViews) return;
    await _invokeWindowCommand('toggleWindowFullScreen');
  }

  @override
  Future<void> performTitlebarDoubleClick() async {
    if (!_useNativePlatformViews) return;
    await _invokeWindowCommand('performTitlebarDoubleClick');
  }

  Future<void> _invokeWindowCommand(String method) async {
    try {
      await _methodChannel.invokeMethod<void>(method);
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  @override
  Stream<bool> get windowActiveChanges {
    if (!_useNativePlatformViews) {
      return const Stream<bool>.empty();
    }
    _windowActiveStream ??= _windowActiveEventChannel
        .receiveBroadcastStream()
        .where((event) => event is bool)
        .cast<bool>()
        .asBroadcastStream();
    return _windowActiveStream!;
  }

  @override
  ValueListenable<HostAccessibility> get accessibility =>
      _accessibilityNotifier;

  @override
  Future<void> closeWindow() async {
    if (!_useNativePlatformViews) return;
    try {
      await _methodChannel.invokeMethod<void>('closeWindow');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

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
      AppLogger.instance.warn(
        'MacosHostBridge',
        'sendUserNotification failed (${e.code})',
        e.message,
      );
    }
  }

  @override
  Future<bool> openInPlayer(
    String filePath, {
    String? playerAppPath,
    bool alreadyVerified = false,
  }) async {
    if (!_useNativePlatformViews || filePath.isEmpty) return false;
    try {
      final opened = await _methodChannel.invokeMethod<bool>(
        'openInPlayer',
        <String, dynamic>{
          'filePath': filePath,
          'playerAppPath': ?playerAppPath,
          if (alreadyVerified) 'alreadyVerified': true,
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
  Future<bool> moveToTrash(String path) async {
    if (!_useNativePlatformViews || path.isEmpty) return false;
    try {
      return await _methodChannel.invokeMethod<bool>(
            'moveToTrash',
            <String, dynamic>{'path': path},
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> atomicWriteBytes({
    required String destinationPath,
    required Uint8List bytes,
    bool trashExisting = false,
  }) async {
    if (!_useNativePlatformViews || destinationPath.isEmpty) return false;
    try {
      return await _methodChannel.invokeMethod<bool>(
            'atomicWriteBytes',
            <String, Object>{
              'destinationPath': destinationPath,
              'bytes': bytes,
              'trashExisting': trashExisting,
            },
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<ReplaceOutcome> recoverableReplace({
    required String sourcePath,
    required String destinationPath,
    bool moveSource = false,
  }) async {
    if (!_useNativePlatformViews ||
        sourcePath.isEmpty ||
        destinationPath.isEmpty) {
      return ReplaceOutcome.failed;
    }
    try {
      final outcome = await _methodChannel.invokeMethod<Object?>(
        'recoverableReplace',
        <String, Object>{
          'sourcePath': sourcePath,
          'destinationPath': destinationPath,
          'moveSource': moveSource,
        },
      );
      return switch (outcome) {
        'replaced' => ReplaceOutcome.replaced,
        'replacedSourceKept' => ReplaceOutcome.replacedSourceKept,
        _ => ReplaceOutcome.failed,
      };
    } on MissingPluginException {
      return ReplaceOutcome.failed;
    } on PlatformException {
      return ReplaceOutcome.failed;
    }
  }

  @override
  Future<DestinationCapabilities> inspectPathCapabilities(
    String destinationPath,
  ) async {
    const fallback = DestinationCapabilities(
      exists: false,
      isWritable: true,
      isCaseSensitiveVolume: false,
      hasCaseOnlyCollision: false,
    );
    if (!_useNativePlatformViews || destinationPath.isEmpty) return fallback;
    try {
      final raw = await _methodChannel.invokeMethod<Map<Object?, Object?>>(
        'inspectPathCapabilities',
        <String, Object>{'destinationPath': destinationPath},
      );
      if (raw == null) return fallback;
      return DestinationCapabilities(
        exists: (raw['exists'] as bool?) ?? false,
        isWritable: (raw['isWritable'] as bool?) ?? true,
        isCaseSensitiveVolume: (raw['isCaseSensitiveVolume'] as bool?) ?? false,
        hasCaseOnlyCollision: (raw['hasCaseOnlyCollision'] as bool?) ?? false,
        collidingName: raw['collidingName'] as String?,
        availableBytes: (raw['availableBytes'] as num?)?.toInt(),
      );
    } on MissingPluginException {
      return fallback;
    } on PlatformException {
      return fallback;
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
    } on PlatformException {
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
  Future<void> setWindowMovable(bool movable) async {
    if (!_useNativePlatformViews) return;
    try {
      await _methodChannel.invokeMethod<void>('setWindowMovable', movable);
    } on PlatformException catch (e) {
      AppLogger.instance.warn('HostBridge', 'setWindowMovable failed', e);
    }
  }

  @override
  Future<void> setBackgroundWorkActive(bool active) async {
    if (!_useNativePlatformViews || _backgroundWorkActive == active) return;
    _backgroundWorkActive = active;
    try {
      await _methodChannel.invokeMethod<void>(
        'setBackgroundWorkActive',
        <String, bool>{'active': active},
      );
    } on MissingPluginException {
      _backgroundWorkActive = false;
      return;
    } on PlatformException {
      _backgroundWorkActive = !active;
      return;
    }
  }

  @override
  Future<ThumbnailScoreResult?> scoreThumbnail(
    String path, {
    bool waitForTextModel = false,
  }) async {
    if (!_useNativePlatformViews || path.isEmpty) return null;
    try {
      final raw = await _methodChannel.invokeMethod<Map<Object?, Object?>>(
        'scoreThumbnail',
        <String, dynamic>{
          'path': path,
          if (waitForTextModel) 'waitForTextModel': true,
        },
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
    bool mountBacked = false,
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
          'mountBacked': mountBacked,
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
    bool mountBacked = false,
  }) async {
    if (!_useNativePlatformViews || videoPath.isEmpty || destPath.isEmpty) {
      return false;
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'extractFrameAt',
        <String, dynamic>{
          'videoPath': videoPath,
          'mountBacked': mountBacked,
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
    bool elevated = false,
    Widget? child,
  }) => Builder(
    builder: (context) {
      final resolvedBrightness =
          brightness ?? PlatformDispatcher.instance.platformBrightness;
      final isDark = resolvedBrightness == Brightness.dark;
      final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
      final spec = GlassMaterialSpec.resolve(
        variant: variant,
        brightness: resolvedBrightness,
        elevated: elevated,
        highContrast: highContrast,
        hairline: GlassEnvironment.hairlineOf(context),
      );
      final reduceTransparency = GlassEnvironment.reduceTransparencyOf(context);
      if (!_useNativePlatformViews) {
        return _buildFallbackGlassSurface(
          borderRadius: borderRadius,
          spec: spec,
          reduceTransparency: reduceTransparency,
          child: child,
        );
      }

      final double cornerRadius = borderRadius.topLeft.x;
      // One corner for every renderer: the superellipse is the silhouette
      // whether the native material, the frost or the shader paints it, so the
      // `LiquidGlass.ready` flip no longer changes the curve. The optical
      // shader's SDF is a rounded rectangle; at the same radius its boundary
      // encloses the superellipse (they meet on the 45 degree corner diagonal
      // and the superellipse is inside elsewhere), so the shader never sees a
      // face outside its own shape and the visible corner stays the
      // superellipse.
      final ShapeBorder squircle = RoundedSuperellipseBorder(
        borderRadius: borderRadius,
      );
      // Reduce Transparency paints the tint at full opacity with the spec
      // border, so the same widgets carry either material: the chrome inside
      // keeps its element (and its focus) when the setting changes.
      final ShapeDecoration fill = ShapeDecoration(
        color: reduceTransparency
            ? spec.tintColor
            : spec.tintColor.withValues(alpha: spec.fallbackTintOpacity),
        shape: reduceTransparency
            ? RoundedSuperellipseBorder(
                borderRadius: borderRadius,
                side: BorderSide(
                  color: spec.borderColor,
                  width: spec.borderWidth,
                ),
              )
            : RoundedSuperellipseBorder(borderRadius: borderRadius),
      );

      // The content layer (sheets, inspectors) is frost only: no shader, no
      // Apple material, no refraction under long text.
      final bool frostOnly = !spec.shaderEligible;
      final bool needsForegroundWash =
          child != null &&
          (frostOnly ||
              reduceTransparency ||
              variant != GlassVariant.sidebar ||
              !isDark ||
              highContrast);

      Widget buildNativeGlass() => AppKitView(
        key: ValueKey<String>(
          'glass_${variant.name}_${isDark ? 'dark' : 'light'}_${elevated ? 'elev' : 'base'}_${highContrast ? 'hc' : 'std'}_${cornerRadius.toStringAsFixed(1)}',
        ),
        viewType: _glassViewType,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        creationParams: <String, Object>{
          'variant': variant.name,
          'cornerRadius': cornerRadius,
          'brightness': isDark ? 'dark' : 'light',
          'elevated': elevated,
          'highContrast': highContrast,
          'tintR': spec.tintColor.r,
          'tintG': spec.tintColor.g,
          'tintB': spec.tintColor.b,
          'tintA': spec.nativeTintOpacity,
        },
        creationParamsCodec: const StandardMessageCodec(),
      );

      // A native view under Flutter content splits that content into a
      // separate layer above it, and a backdrop filter there can only see its
      // own layer: nothing. So where the shader is the glass, the native view
      // must go, or the shader refracts and frosts an empty backdrop while the
      // native material shows through. The sidebar keeps it: its glass is the
      // desktop behind the window, which only AppKit can reach.
      final bool shaderIsGlass =
          !reduceTransparency &&
          child != null &&
          spec.shaderEligible &&
          variant != GlassVariant.sidebar &&
          !_perfNoFrost;
      final bool adaptiveShadow =
          (variant == GlassVariant.popover || variant == GlassVariant.hud) &&
          !reduceTransparency;

      Widget buildSurface(bool ready, Widget? content) {
        // Sidebar sits over the desktop backdrop where AppKit's
        // NSGlassEffectView refracts behind-window content directly (in Light
        // or High Contrast mode, add a clean frosted wash so text remains
        // crisp). In-window floating chrome (toolbar, HUD, popover) sits above
        // Flutter's Impeller canvas, so layer an Impeller BackdropFilter frost
        // underneath. Reduce Transparency needs a wash even over the desktop:
        // there is no material behind it to carry the tint.
        // The content goes in as it is unless a wash replaces it: the dark
        // sidebar over the desktop material has neither, so its widgets must
        // still be painted or the panel comes up empty.
        Widget? foreground = content;
        if (content == null) {
          if (reduceTransparency) {
            foreground = DecoratedBox(decoration: fill);
          }
        } else if (needsForegroundWash) {
          if (ready && shaderIsGlass) {
            foreground = LiquidGlassBackdrop(
              radius: cornerRadius,
              dark: isDark,
              reduced: GlassEnvironment.motionOf(context).reduced,
              style: LiquidGlassStyle(
                tint: spec.tintOpacity,
                tintColor: spec.tintColor,
                blurSigma: spec.blurSigma,
                scatterSigma: spec.scatterSigma,
                bevel: spec.bevel,
                thickness: spec.thickness,
                ior: spec.ior,
                specularAmbient: spec.specularAmbient,
              ),
              // High contrast keeps the spec border; the shader draws only its
              // own bevel. The box stays either way so a contrast change
              // doesn't remount the content, and paints over it so a focused
              // tab can't cover it.
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: ShapeDecoration(
                  shape: RoundedSuperellipseBorder(
                    borderRadius: borderRadius,
                    side: highContrast
                        ? BorderSide(
                            color: spec.borderColor,
                            width: spec.borderWidth,
                          )
                        : BorderSide.none,
                  ),
                ),
                child: content,
              ),
            );
          } else {
            foreground = _frost(
              ImageFilter.blur(
                sigmaX: spec.fallbackBlurSigma,
                sigmaY: spec.fallbackBlurSigma,
                tileMode: TileMode.clamp,
              ),
              DecoratedBox(decoration: fill, child: content),
              enabled: !reduceTransparency,
            );
          }
        }

        final Widget surface = ClipPath(
          clipper: ShapeBorderClipper(shape: squircle),
          child: Stack(
            fit: StackFit.passthrough,
            children: <Widget>[
              // Kept in the same slot in both modes: the opaque path has no
              // AppKit material behind it, and shifting the content would
              // remount it.
              if (!reduceTransparency &&
                  !frostOnly &&
                  !(ready && shaderIsGlass))
                Positioned.fill(child: buildNativeGlass())
              else
                const SizedBox.shrink(),
              ?foreground,
            ],
          ),
        );
        // The sidebar is flush with the window edge and casts nothing in it.
        if (variant == GlassVariant.sidebar || _perfNoFrost) return surface;
        return LiquidGlassShadow(
          radius: cornerRadius,
          dark: isDark,
          // Sheets, popovers and the HUD rest over content: their shadow
          // reads it. The toolbar and tabs ride over the scrolling grid and
          // keep a plain one, which costs no second pass per frame.
          adaptive: adaptiveShadow,
          extent: spec.shadowExtent,
          drop: spec.shadowDrop,
          strength: spec.shadowStrength,
          child: surface,
        );
      }

      if (frostOnly || variant == GlassVariant.sidebar || _perfNoFrost) {
        return buildSurface(false, child);
      }
      // Keep the builder element in the tree when Reduce Transparency toggles
      // so focused chrome keeps its Element; pass a no-op listenable so no
      // listener is registered on LiquidGlass.ready while transparency is off.
      return ValueListenableBuilder<bool>(
        valueListenable: reduceTransparency
            ? _alwaysFalseListenable
            : LiquidGlass.ready,
        child: child,
        builder: (context, ready, content) => buildSurface(ready, content),
      );
    },
  );

  Widget _buildFallbackGlassSurface({
    required BorderRadius borderRadius,
    required GlassMaterialSpec spec,
    required bool reduceTransparency,
    Widget? child,
  }) {
    return ClipPath(
      clipper: ShapeBorderClipper(
        shape: RoundedSuperellipseBorder(borderRadius: borderRadius),
      ),
      child: _frost(
        ImageFilter.blur(
          sigmaX: spec.fallbackBlurSigma,
          sigmaY: spec.fallbackBlurSigma,
          tileMode: TileMode.clamp,
        ),
        DecoratedBox(
          decoration: ShapeDecoration(
            color: reduceTransparency
                ? spec.tintColor
                : spec.tintColor.withValues(alpha: spec.fallbackTintOpacity),
            shape: RoundedSuperellipseBorder(
              borderRadius: borderRadius,
              side: BorderSide(
                color: spec.borderColor,
                width: spec.borderWidth,
              ),
            ),
          ),
          child: child,
        ),
        enabled: !reduceTransparency,
      ),
    );
  }
}
