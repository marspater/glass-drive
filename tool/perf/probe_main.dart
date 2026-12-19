// Release-mode perf probe for on-screen measurement, per
// references/perf-probe-method.md.
//
// Built once per revision and variant:
//   flutter build macos --release -t tool/perf/probe_main.dart
// and run with the scenario chosen at launch:
//   GD_PROBE_SCENARIO=scroll GD_PROBE_LABEL=b GD_PROBE_OUT=/abs/out.json \
//     <build>/macos/Build/Products/Release/glass_drive.app/Contents/MacOS/glass_drive
//
// Unlike the integration harness this needs no VM service, so the numbers come
// from a real release build. It writes one JSON report and exits.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drive_glass/core/perf/span_probe.dart';
import 'package:drive_glass/core/platform/liquid_glass.dart';
import 'package:drive_glass/core/platform/macos_host_bridge.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:drive_glass/ui/pan_smoother.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../integration_test/support/frame_stats.dart';
import '../../integration_test/support/synthetic_library.dart';
import '../../test/ui/fakes.dart';

const int _flingsPerDirection = 3;
const int _scrollCycles = 5;

String get _scenario => Platform.environment['GD_PROBE_SCENARIO'] ?? 'scroll';
String get _label => Platform.environment['GD_PROBE_LABEL'] ?? 'probe';
String? get _outPath => Platform.environment['GD_PROBE_OUT'];

final _Frames _frames = _Frames();
final _Stalls _stalls = _Stalls();

Future<void> main() async {
  SmoothPanBinding.ensureInitialized();
  configureDriveGlassImageCache();
  unawaited(LiquidGlass.load());
  final real = _scenario == 'mount' || _scenario == 'settings';
  if (real) {
    runApp(const DriveGlassApp());
  } else {
    final lib = buildSyntheticLibrary();
    final thumbs = await ensureSyntheticThumbs(lib.videos);
    runApp(
      DriveGlassApp(
        libraryService: FakeDriveLibraryService(
          videos: lib.videos,
          folders: lib.folders,
          thumbsDirPath: thumbs,
        ),
        hostBridge: MacosHostBridge(),
        mountController: FakeMountController(),
        themeMode: ThemeMode.dark,
      ),
    );
  }
  if (Platform.environment['GD_PROBE_ACTIVATE'] == '1') {
    final bundle = runningBundlePath;
    if (bundle != null) {
      await Process.run('/usr/bin/open', <String>['-a', bundle]);
    }
    await _sleep(600);
  }
  _stalls.start();
  try {
    final report = await _runScenario(real);
    await _finish(report);
  } catch (e, st) {
    await _finish(<String, Object?>{
      'error': '$e',
      'stack': '$st'.split('\n').take(6).toList(),
    });
  }
}

Future<Map<String, Object?>> _runScenario(bool real) async {
  _frames.attach();
  final ready = Stopwatch()..start();
  final controller = await _awaitController();
  final shellMs = ready.elapsedMicroseconds / 1000;
  switch (_scenario) {
    case 'mount':
      return _mountScenario(controller, shellMs);
    case 'settings':
      return _settingsScenario(controller, shellMs);
    case 'look':
      return _lookScenario(controller, shellMs, modal: false, popover: false);
    case 'look-modal':
      return _lookScenario(controller, shellMs, modal: true, popover: false);
    case 'details':
      return _detailsScenario(controller, shellMs);
    case 'select':
      return _selectScenario(controller, shellMs);
    case 'modal':
      return _modalScenario(controller, shellMs);
    case 'look-popover':
      return _lookScenario(controller, shellMs, modal: false, popover: true);
    default:
      return _scrollScenario(controller, shellMs);
  }
}

Future<GalleryController> _awaitController() async {
  final sw = Stopwatch()..start();
  while (true) {
    final c = _findShellController();
    if (c != null && !c.isInitializing && !c.isLoadingVideos) return c;
    if (sw.elapsed > const Duration(seconds: 60)) {
      throw StateError('app did not become ready');
    }
    await _sleep(16);
  }
}

GalleryController? _findShellController() {
  GalleryController? found;
  void visit(Element e) {
    if (found != null) return;
    final w = e.widget;
    if (w is DriveGlassShell) {
      found = w.controller;
      return;
    }
    e.visitChildren(visit);
  }

  final root = WidgetsBinding.instance.rootElement;
  if (root != null) visit(root);
  return found;
}

ScrollPosition? _mainScrollPosition() {
  ScrollPosition? best;
  void visit(Element e) {
    if (e is StatefulElement) {
      final state = e.state;
      if (state is ScrollableState) {
        final p = state.position;
        if (p.hasContentDimensions &&
            (best == null || p.maxScrollExtent > best!.maxScrollExtent)) {
          best = p;
        }
      }
    }
    e.visitChildren(visit);
  }

  final root = WidgetsBinding.instance.rootElement;
  if (root != null) visit(root);
  return best;
}

Future<Map<String, Object?>> _scrollScenario(
  GalleryController controller,
  double shellMs,
) async {
  if (controller.sidebarCollapsed) controller.toggleSidebarCollapsed();
  controller.navigateToFolder(kLargeFolderId);
  await _until(
    () =>
        controller.query.folderId == kLargeFolderId &&
        !controller.isLoadingVideos,
  );
  final videos = controller.videos;
  if (videos.isEmpty) throw StateError('large folder is empty');
  // Opens the preview panel: the grid scrolls between sidebar and panel.
  controller.selectItem(videos.first.id);
  await _sleep(400);

  final position = _mainScrollPosition();
  if (position == null) throw StateError('no scroll position');
  final size = _logicalSize(_implicitView());
  // Inside the grid: right of the sidebar, left of the preview panel.
  final origin = Offset(size.width * 0.45, size.height * 0.6);
  final travel = size.height * 0.5;

  Future<void> fling(double sign) async {
    final start = origin;
    await _drag(
      start,
      Offset(0, -sign * travel),
      const Duration(milliseconds: 120),
    );
    await _until(() => !position.isScrollingNotifier.value);
    await _sleep(80);
  }

  // Warm-up: first decode of the rows the timed cycles visit.
  for (var i = 0; i < _flingsPerDirection; i++) {
    await fling(1);
  }
  for (var i = 0; i < _flingsPerDirection; i++) {
    await fling(-1);
  }
  position.jumpTo(0);
  await _sleep(300);

  await _frames.take();
  _stalls.reset();
  final sw = Stopwatch()..start();
  for (var c = 0; c < _scrollCycles; c++) {
    for (var i = 0; i < _flingsPerDirection; i++) {
      await fling(1);
    }
    for (var i = 0; i < _flingsPerDirection; i++) {
      await fling(-1);
    }
  }
  final scrollMs = sw.elapsedMicroseconds / 1000;
  final stamps = _frames.stamps();
  final timings = await _frames.take();
  final stalls = _stalls.take();
  final spans = SpanProbe.dump();
  SpanProbe.reset();
  // The per-name totals go with the frame numbers above them.
  assert(spans.isNotEmpty || !SpanProbe.enabled);
  await _sleep(200);

  return _base(
    report: <String, Object?>{
      'shell_ready_ms': shellMs,
      'scroll_ms': scrollMs,
      'items': videos.length,
      'scroll_max_extent': position.maxScrollExtent,
      'sidebar_collapsed': controller.sidebarCollapsed,
      'preview_open': controller.browser.selectedFileCount > 0,
      'frames': _summarize(timings),
      'stalls': stalls,
      'spans': spans,
      'fps': _fps(timings, scrollMs, stamps),
    },
    size: size,
  );
}

Future<Map<String, Object?>> _mountScenario(
  GalleryController controller,
  double shellMs,
) async {
  // Same controller call the toolbar and Settings Remount button make.
  await _sleep(600);
  final before = controller.mountStatus;
  _stalls.reset();
  await _frames.take();
  final sw = Stopwatch()..start();
  final done = controller.startOrRestartMount();
  var firstFrameMs = -1.0;
  final settled = done.then((_) => sw.elapsedMicroseconds / 1000);
  SchedulerBinding.instance.addPostFrameCallback((_) {
    if (firstFrameMs < 0) firstFrameMs = sw.elapsedMicroseconds / 1000;
  });
  final totalMs = await settled;
  final timings = await _frames.take();
  return _base(
    report: <String, Object?>{
      'shell_ready_ms': shellMs,
      'first_frame_ms': firstFrameMs,
      'total_ms': totalMs,
      'was_mounted': before?.mounted,
      'is_mounted': controller.mountStatus?.mounted,
      'frames': _summarize(timings),
      'stalls': _stalls.take(),
    },
  );
}

Future<Map<String, Object?>> _settingsScenario(
  GalleryController controller,
  double shellMs,
) async {
  await _sleep(600);
  final settings = controller.backendSettings;
  _stalls.reset();
  await _frames.take();
  final sw = Stopwatch()..start();
  final done = controller.applyBackendSettingsAndRemount(settings);
  var firstFrameMs = -1.0;
  SchedulerBinding.instance.addPostFrameCallback((_) {
    if (firstFrameMs < 0) firstFrameMs = sw.elapsedMicroseconds / 1000;
  });
  final result = await done;
  final totalMs = sw.elapsedMicroseconds / 1000;
  // The UI preference write the Settings toggles make, click to write done.
  final writeSw = Stopwatch()..start();
  // One Settings toggle: the same write a click makes.
  controller.setFoldersFirst(!controller.foldersFirst);
  controller.setFoldersFirst(!controller.foldersFirst);
  final writeMs = writeSw.elapsedMicroseconds / 1000;
  final timings = await _frames.take();
  return _base(
    report: <String, Object?>{
      'shell_ready_ms': shellMs,
      'first_frame_ms': firstFrameMs,
      'total_ms': totalMs,
      'success': result?.success,
      'remounted': result?.remounted,
      'ui_prefs_write_ms': writeMs,
      'frames': _summarize(timings),
      'stalls': _stalls.take(),
    },
  );
}

/// Opens and closes the details panel three times: the switch a user makes
/// when they pick a file.
Future<Map<String, Object?>> _detailsScenario(
  GalleryController controller,
  double shellMs,
) async {
  controller.navigateToFolder(kLargeFolderId);
  await _until(
    () =>
        controller.query.folderId == kLargeFolderId &&
        !controller.isLoadingVideos,
  );
  final videos = controller.videos;
  _frames.attach();
  await _frames.take();
  _stalls.reset();
  SpanProbe.reset();
  final sw = Stopwatch()..start();
  for (var i = 0; i < 3; i++) {
    controller.selectItem(videos[i].id);
    await _sleep(500);
    controller.clearSelection();
    await _sleep(500);
  }
  final totalMs = sw.elapsedMicroseconds / 1000;
  final stamps = _frames.stamps();
  final timings = await _frames.take();
  return _base(
    report: <String, Object?>{
      'shell_ready_ms': shellMs,
      'total_ms': totalMs,
      'frames': _summarize(timings),
      'fps': _fps(timings, totalMs, stamps),
      'stalls': _stalls.take(),
      'spans': SpanProbe.dump(),
    },
  );
}

/// Moves a single selection through 40 cards of the large folder with the
/// details panel already open, at key-repeat pace.
Future<Map<String, Object?>> _selectScenario(
  GalleryController controller,
  double shellMs,
) async {
  if (controller.sidebarCollapsed) controller.toggleSidebarCollapsed();
  controller.navigateToFolder(kLargeFolderId);
  await _until(
    () =>
        controller.query.folderId == kLargeFolderId &&
        !controller.isLoadingVideos,
  );
  final videos = controller.videos;
  controller.selectItem(videos.first.id);
  await _sleep(600);
  _frames.attach();
  await _frames.take();
  _stalls.reset();
  SpanProbe.reset();
  final sw = Stopwatch()..start();
  for (var i = 1; i <= 40; i++) {
    controller.selectItem(videos[i].id);
    await _sleep(80);
  }
  final totalMs = sw.elapsedMicroseconds / 1000;
  final stamps = _frames.stamps();
  final timings = await _frames.take();
  return _base(
    report: <String, Object?>{
      'shell_ready_ms': shellMs,
      'items': videos.length,
      'total_ms': totalMs,
      'frames': _summarize(timings),
      'fps': _fps(timings, totalMs, stamps),
      'stalls': _stalls.take(),
      'spans': SpanProbe.dump(),
    },
  );
}

/// Opens and closes the Settings sheet three times.
Future<Map<String, Object?>> _modalScenario(
  GalleryController controller,
  double shellMs,
) async {
  await _until(() => !controller.isInitializing && !controller.isLoadingVideos);
  _frames.attach();
  await _frames.take();
  _stalls.reset();
  SpanProbe.reset();
  final sw = Stopwatch()..start();
  for (var i = 0; i < 3; i++) {
    controller.openSettings();
    await _sleep(700);
    controller.closeSettings();
    await _sleep(700);
  }
  final totalMs = sw.elapsedMicroseconds / 1000;
  final stamps = _frames.stamps();
  final timings = await _frames.take();
  return _base(
    report: <String, Object?>{
      'shell_ready_ms': shellMs,
      'total_ms': totalMs,
      'frames': _summarize(timings),
      'fps': _fps(timings, totalMs, stamps),
      'stalls': _stalls.take(),
      'spans': SpanProbe.dump(),
    },
  );
}

/// Holds one scene still on screen so a capture can be taken of it, and of the
/// other variant of the same scene.
Future<Map<String, Object?>> _lookScenario(
  GalleryController controller,
  double shellMs, {
  required bool modal,
  required bool popover,
}) async {
  if (controller.sidebarCollapsed) controller.toggleSidebarCollapsed();
  controller.navigateToFolder(kLargeFolderId);
  await _until(
    () =>
        controller.query.folderId == kLargeFolderId &&
        !controller.isLoadingVideos,
  );
  if (controller.videos.isNotEmpty) {
    controller.selectItem(controller.videos.first.id);
  }
  await _sleep(500);
  if (popover) controller.openSearchPopover();
  if (modal) controller.openSettings();
  await _sleep(1200);
  final report = _base(
    report: <String, Object?>{
      'shell_ready_ms': shellMs,
      'modal': modal,
      'popover': popover,
      'items': controller.videos.length,
    },
  );
  // Written before the hold so the runner knows the scene is up.
  await _writeReport(<String, Object?>{...report, 'ready': true});
  final holdMs = int.tryParse(Platform.environment['GD_PROBE_HOLD_MS'] ?? '');
  await _sleep(holdMs ?? 15000);
  return report;
}

Map<String, Object?> _base({required Map<String, Object?> report, Size? size}) {
  final s = size ?? _logicalSize(_implicitView());
  return <String, Object?>{
    'label': _label,
    'scenario': _scenario,
    'captured_at': DateTime.now().toUtc().toIso8601String(),
    'window': <String, Object?>{
      'logical_width': s.width,
      'logical_height': s.height,
      'dpr': _implicitView().devicePixelRatio,
    },
    'report': report,
    'spans': SpanProbe.dump(),
  };
}

ui.FlutterView _implicitView() => ui.PlatformDispatcher.instance.implicitView!;

Size _logicalSize(ui.FlutterView view) {
  final v = view;
  final s = v.physicalSize;
  return Size(s.width / v.devicePixelRatio, s.height / v.devicePixelRatio);
}

/// A drag whose release velocity drives a real fling: the released pointer's
/// speed decides the ballistic distance, exactly as a trackpad fling does.
Future<void> _drag(Offset start, Offset delta, Duration duration) async {
  final binding = GestureBinding.instance;
  const pointer = 7;
  final steps = (duration.inMilliseconds / 8).round().clamp(2, 40);
  final step = Offset(delta.dx / steps, delta.dy / steps);
  var position = start;
  var stamp = Duration.zero;
  binding.handlePointerEvent(
    PointerDownEvent(pointer: pointer, position: position, timeStamp: stamp),
  );
  for (var i = 0; i < steps; i++) {
    await _sleep(8);
    stamp += const Duration(milliseconds: 8);
    position += step;
    binding.handlePointerEvent(
      PointerMoveEvent(
        pointer: pointer,
        position: position,
        delta: step,
        timeStamp: stamp,
      ),
    );
  }
  binding.handlePointerEvent(
    PointerUpEvent(
      pointer: pointer,
      position: position,
      timeStamp: stamp + const Duration(milliseconds: 8),
    ),
  );
}

Map<String, Object?> _summarize(List<FrameTiming> t) => summarizeFrames(
  <double>[for (final f in t) f.buildDuration.inMicroseconds / 1000],
  <double>[for (final f in t) f.rasterDuration.inMicroseconds / 1000],
);

/// Frames per second over the timed phase, from raster finishes.
Map<String, Object?> _fps(
  List<FrameTiming> t,
  double windowMs,
  List<double> stamps,
) {
  if (t.length < 2 || windowMs <= 0) {
    return <String, Object?>{'frames': t.length, 'fps': 0};
  }
  // Pacing: the gap between consecutive build starts, in ms.
  final gaps = <double>[
    for (var i = 1; i < stamps.length; i++) stamps[i] - stamps[i - 1],
  ];
  return <String, Object?>{
    'frames': t.length,
    'fps': t.length / (windowMs / 1000),
    'gap_p50': percentile(gaps, 50),
    'gap_p90': percentile(gaps, 90),
    'gap_p99': percentile(gaps, 99),
    'gap_max': gaps.isEmpty ? 0 : (gaps..sort()).last,
  };
}

Future<void> _until(
  bool Function() done, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final sw = Stopwatch()..start();
  while (!done()) {
    if (sw.elapsed > timeout) throw TimeoutException('probe wait timed out');
    await _sleep(8);
  }
}

Future<void> _sleep(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

Future<void> _writeReport(Map<String, Object?> report) async {
  final json = const JsonEncoder.withIndent('  ').convert(report);
  final path = _outPath;
  if (path != null) {
    await File(path).writeAsString(json);
  } else {
    stdout.writeln(json);
  }
}

Future<void> _finish(Map<String, Object?> report) async {
  await _writeReport(report);
  if (_outPath != null) stdout.writeln('PROBE_JSON=$_outPath');
  _stalls.stop();
  await stdout.flush();
  exit(0);
}

class _Frames {
  final List<FrameTiming> _timings = <FrameTiming>[];
  final List<double> _stamps = <double>[];
  final Stopwatch _clock = Stopwatch()..start();

  bool _attached = false;

  void attach() {
    if (_attached) return;
    _attached = true;
    _stamps.clear();
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    SchedulerBinding.instance.addPersistentFrameCallback(_onFrame);
  }

  void _onFrame(Duration _) => _stamps.add(_clock.elapsedMicroseconds / 1000);

  void _onTimings(List<FrameTiming> t) => _timings.addAll(t);

  /// Build-start instants in ms, for frame pacing.
  List<double> stamps() => List<double>.of(_stamps);

  /// Release builds batch timings; wait a batch out before reading.
  Future<List<FrameTiming>> take() async {
    await _sleep(250);
    final out = List<FrameTiming>.of(_timings);
    _timings.clear();
    _stamps.clear();
    return out;
  }
}

/// Event-loop lag on the UI isolate: a sync call that blocks it shows up as a
/// late timer tick. Turns "it lags" into a millisecond figure per operation.
class _Stalls {
  static const _period = Duration(milliseconds: 4);
  Timer? _timer;
  Stopwatch? _since;
  double _max = 0;
  double _total = 0;
  int _count = 0;

  void start() => reset();

  void reset() {
    _timer?.cancel();
    _max = 0;
    _total = 0;
    _count = 0;
    _since = Stopwatch()..start();
    _timer = Timer.periodic(_period, (_) {
      final sw = _since!;
      final over = sw.elapsedMilliseconds - _period.inMilliseconds;
      if (over > 1) {
        _max = over > _max ? over.toDouble() : _max;
        _total += over;
        _count++;
      }
      sw.reset();
    });
  }

  Map<String, Object?> take() {
    final snap = <String, Object?>{
      'max_ms': _max,
      'count': _count,
      'total_ms': _total,
    };
    _max = 0;
    _total = 0;
    _count = 0;
    return snap;
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }
}
