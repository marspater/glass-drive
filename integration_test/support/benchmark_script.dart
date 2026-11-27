import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'frame_stats.dart';

/// Fixed fling: 3 down then 3 up per cycle, identical synthetic pointer
/// timestamps every run so the ballistic distance is deterministic.
const Offset _flingDown = Offset(0, -900);
const double _flingSpeed = 3000;
const int _scrollCycles = 5;
const int _flingsPerDirection = 3;

/// Runs the shared Glass Drive perf script against [app] and returns a
/// JSON-ready report (per-scenario frame stats, latencies, memory).
///
/// [openFolderId] picks the folder to open from the loaded folder tree.
Future<Map<String, Object?>> runGalleryBenchmark(
  WidgetTester tester,
  IntegrationTestWidgetsFlutterBinding binding, {
  required String name,
  required Widget app,
  required String searchTerm,
  required String Function(FolderTreeResult tree) openFolderId,
}) async {
  // Frames come from the engine's vsync, not from tester.pump().
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;
  // macOS stops producing frames for a hidden window and flutter drive's own
  // foregrounding sometimes fails. Opt-in (it steals focus): GD_PERF_ACTIVATE=1.
  var activated = false;
  if (const String.fromEnvironment('GD_PERF_ACTIVATE') == '1') {
    final r = await Process.run('/usr/bin/open', <String>[
      '-a',
      Platform.resolvedExecutable.split('/Contents/MacOS/').first,
    ]);
    activated = r.exitCode == 0;
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  final frames = _FrameCollector()..attach();
  final scenarios = <String, Object>{};
  final latencies = <String, double>{};

  Future<List<FrameTiming>> scenario(
    String key,
    Future<void> Function() body,
  ) async {
    await frames.take();
    await body();
    final taken = await frames.take();
    scenarios[key] = _summarize(taken);
    return taken;
  }

  // 1. Cold-ish boot to the first painted root grid.
  late GalleryController controller;
  await scenario('boot', () async {
    final sw = Stopwatch()..start();
    await tester.pumpWidget(app);
    await _until(() => find.byType(DriveGlassShell).evaluate().isNotEmpty);
    controller = tester
        .widget<DriveGlassShell>(find.byType(DriveGlassShell))
        .controller;
    await _until(
      () => !controller.isInitializing && !controller.isLoadingVideos,
    );
    await _frame();
    latencies['first_grid_ms'] = _ms(sw);
  });

  final tree = controller.folderTree!;
  final folderId = openFolderId(tree);

  // 2. Open the large folder: card tap when it is a root card, else the same
  // controller call the sidebar makes.
  await scenario('folder_open', () async {
    final card = find.byKey(Key('subfolder_card_$folderId'));
    final sw = Stopwatch()..start();
    if (card.evaluate().isNotEmpty) {
      await tester.tap(card);
    } else {
      controller.navigateToFolder(folderId);
    }
    await _until(
      () =>
          controller.query.folderId == folderId && !controller.isLoadingVideos,
    );
    await _frame();
    latencies['folder_open_ms'] = _ms(sw);
    latencies['folder_items'] = controller.videos.length.toDouble();
  });

  final scrollable = find.descendant(
    of: find.byKey(const Key('gallery_scroll_view')),
    matching: find.byType(Scrollable),
  );
  ScrollPosition position() =>
      tester.state<ScrollableState>(scrollable.first).position;

  Future<void> fling(Offset delta) async {
    await tester.fling(scrollable.first, delta, _flingSpeed);
    await _until(() => !position().isScrollingNotifier.value);
  }

  // Untimed warm-up cycle: first decode of the rows the timed cycles visit.
  for (var i = 0; i < _flingsPerDirection; i++) {
    await fling(_flingDown);
  }
  for (var i = 0; i < _flingsPerDirection; i++) {
    await fling(-_flingDown);
  }
  position().jumpTo(0);
  await _until(() => true, settle: true);

  // 3. Timed fling scroll down/up; cycle boundaries kept for a
  // within-run stability diagnostic.
  final cycleEnds = <int>[];
  final scrolled = await scenario('scroll', () async {
    for (var c = 0; c < _scrollCycles; c++) {
      for (var i = 0; i < _flingsPerDirection; i++) {
        await fling(_flingDown);
      }
      for (var i = 0; i < _flingsPerDirection; i++) {
        await fling(-_flingDown);
      }
      cycleEnds.add(await frames.pending());
    }
  });
  latencies['scroll_max_offset_px'] = position().maxScrollExtent;
  final cycleP90 = <double>[
    for (var c = 0; c < cycleEnds.length; c++)
      percentile([
        for (final f in scrolled.sublist(
          c == 0 ? 0 : cycleEnds[c - 1],
          cycleEnds[c],
        ))
          math.max(
                f.buildDuration.inMicroseconds,
                f.rasterDuration.inMicroseconds,
              ) /
              1000,
      ], 90),
  ];

  // 4. Back to the root via the "My Drive" breadcrumb.
  await scenario('back', () async {
    final crumb = find.descendant(
      of: find.byKey(const Key('toolbar_breadcrumbs')),
      matching: find.text('My Drive'),
    );
    final sw = Stopwatch()..start();
    await tester.tap(crumb.first);
    await _until(
      () => controller.query.folderId.isEmpty && !controller.isLoadingVideos,
    );
    await _frame();
    latencies['back_ms'] = _ms(sw);
  });

  // 5. Typed search (debounced path; never submitted, so no history write).
  await scenario('search', () async {
    final field = find.byKey(const Key('toolbar_search_field'));
    // The integration binding leaves keyboard input to the OS; route
    // enterText through the test text-input channel instead.
    tester.testTextInput.register();
    await tester.tap(field);
    final sw = Stopwatch()..start();
    await tester.enterText(field, searchTerm);
    await _until(
      () =>
          controller.query.searchQuery == searchTerm &&
          !controller.isLoadingVideos,
    );
    await _frame();
    latencies['search_ms'] = _ms(sw);
    latencies['search_results'] = (controller.queryResult?.total ?? 0)
        .toDouble();
    latencies['search_db_query_ms'] = controller.queryElapsedMs.toDouble();
    tester.testTextInput.unregister();
  });

  // Close the popover so the slider is reachable.
  FocusManager.instance.primaryFocus?.unfocus();
  controller.closeSearchPopover();
  await _frame();

  // 6. Thumbnail size slider through its full range and back.
  await scenario('slider', () async {
    final slider = tester.getRect(find.byKey(const Key('toolbar_size_slider')));
    final left = slider.centerLeft + const Offset(4, 0);
    final span = Offset(slider.width - 8, 0);
    await tester.timedDragFrom(left, span, const Duration(milliseconds: 1500));
    await tester.timedDragFrom(
      left + span,
      -span,
      const Duration(milliseconds: 1500),
    );
    await _until(() => true, settle: true);
  });

  frames.detach();
  final view = binding.platformDispatcher.views.first;
  return <String, Object?>{
    'name': name,
    'captured_at': DateTime.now().toUtc().toIso8601String(),
    'mode': kProfileMode ? 'profile' : (kReleaseMode ? 'release' : 'debug'),
    'window': <String, Object?>{
      'logical_width': view.physicalSize.width / view.devicePixelRatio,
      'logical_height': view.physicalSize.height / view.devicePixelRatio,
      'dpr': view.devicePixelRatio,
      'refresh_hz': view.display.refreshRate,
    },
    'activated': activated,
    'ambient_motion': !Platform.environment.containsKey('FLUTTER_TEST'),
    'search_term': searchTerm,
    'latency_ms': latencies,
    'memory_mb': <String, int>{
      'rss_end': ProcessInfo.currentRss >> 20,
      'max_rss': ProcessInfo.maxRss >> 20,
    },
    'scenarios': scenarios,
    // Acceptance gate: build+raster fits 16.7 ms (scroll >= 99).
    'under_budget_sum_pct': <String, Object?>{
      for (final k in const ['scroll', 'slider'])
        k: (scenarios[k]! as Map<String, Object>)['under_budget_sum_pct'],
    },
    'scroll_cycle_frame_p90': cycleP90,
  };
}

double _ms(Stopwatch sw) => sw.elapsedMicroseconds / 1000;

/// Waits for the next frame to finish (painted, not yet rasterized).
Future<void> _frame() => SchedulerBinding.instance.endOfFrame;

/// Polls [done] in real time; with [settle] also idles a further 300 ms.
Future<void> _until(
  bool Function() done, {
  bool settle = false,
  Duration timeout = const Duration(seconds: 30),
}) async {
  final sw = Stopwatch()..start();
  while (!done()) {
    if (sw.elapsed > timeout) {
      throw TimeoutException('benchmark wait timed out', timeout);
    }
    await Future<void>.delayed(const Duration(milliseconds: 8));
  }
  if (settle) await Future<void>.delayed(const Duration(milliseconds: 300));
}

Map<String, Object> _summarize(List<FrameTiming> t) => summarizeFrames(
  [for (final f in t) f.buildDuration.inMicroseconds / 1000],
  [for (final f in t) f.rasterDuration.inMicroseconds / 1000],
);

class _FrameCollector {
  final List<FrameTiming> _timings = <FrameTiming>[];

  void _onTimings(List<FrameTiming> t) => _timings.addAll(t);

  void attach() => SchedulerBinding.instance.addTimingsCallback(_onTimings);
  void detach() => SchedulerBinding.instance.removeTimingsCallback(_onTimings);

  /// Profile builds batch FrameTimings for up to 100 ms; wait that out.
  Future<void> _flush() =>
      Future<void>.delayed(const Duration(milliseconds: 250));

  /// Number of frames collected so far (after flushing).
  Future<int> pending() async {
    await _flush();
    return _timings.length;
  }

  /// Everything collected since the previous take.
  Future<List<FrameTiming>> take() async {
    await _flush();
    final out = List<FrameTiming>.of(_timings);
    _timings.clear();
    return out;
  }
}
