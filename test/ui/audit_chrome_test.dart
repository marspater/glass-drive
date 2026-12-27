import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/window_arrangement.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/commands/command_registry.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/glass_sidebar.dart';
import 'package:drive_glass/ui/widgets/main_pane_header.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../tasks/fakes.dart';
import 'fakes.dart';

/// Behaviour of the window chrome and commands fixed after the UI audit of
/// 2026-12-24 (docs/audit); test names carry the finding numbers.
void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late FakeRunner runner;
  late TaskCentre centre;
  late GalleryController c;
  late CommandRegistry registry;
  final contexts = <int, TaskContext>{};
  final runs = <int, Completer<void>>{};

  // Not pumpAndSettle: a busy progress strip never settles.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
  }

  Future<void> pumpShell(
    WidgetTester tester, {
    Size size = const Size(1440, 900),
    FakeDriveLibraryService? library,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    contexts.clear();
    runs.clear();
    lib = library ?? FakeDriveLibraryService();
    host = FakeHostPlatformBridge();
    runner = FakeRunner('download', (t, ctx) {
      contexts[t.id] = ctx;
      return (runs[t.id] = Completer<void>()).future;
    });
    centre = TaskCentre(runners: <TaskRunner>[runner]);
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
      createFileServices: () =>
          (ops: FakeFileOps(), uploads: FakeUploads(), drive: FakeShareDrive()),
    );
    registry = CommandRegistry(
      controller: c,
      hostBridge: host,
      onFocusSearch: () {},
      isEditingText: () => false,
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    unawaited(c.initialize());
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: ListenableBuilder(
          listenable: c,
          builder: (context, _) =>
              DriveGlassShell(controller: c, hostBridge: host),
        ),
      ),
    );
    await settle(tester);
  }

  AppCommand command(String id) =>
      registry.getCommands().singleWhere((cmd) => cmd.id == id);

  List<String> menuLabels() {
    final out = <String>[];
    void walk(Iterable<PlatformMenuItem> items) {
      for (final item in items) {
        if (item is PlatformMenuItemGroup) {
          walk(item.members);
        } else {
          out.add(item.label);
          if (item is PlatformMenu) walk(item.menus);
        }
      }
    }

    walk(registry.getPlatformMenus());
    return out;
  }

  TaskRecord download(String id, {int size = 1000}) => centre.enqueue(
    'download',
    key: 'download:$id',
    cls: TaskClass.transfer,
    args: <String, Object?>{
      'fileId': id,
      'name': '$id.mov',
      'relPath': '$id.mov',
      'size': size,
      'dir': '/tmp',
    },
  );

  final card = find.byKey(const Key('floating_hud_surface'));

  testWidgets('10: the toolbar cannot act on files that are not on screen', (
    tester,
  ) async {
    await pumpShell(tester);
    const gated = <String>[
      'toolbar_new_folder',
      'toolbar_upload_button',
      'toolbar_view_toggle',
      'toolbar_preview_toggle',
      'toolbar_recursive_toggle',
      'toolbar_folders_first_toggle',
    ];
    GlassPill pill(String key) =>
        tester.widget<GlassPill>(find.byKey(Key(key)));
    Slider slider() =>
        tester.widget<Slider>(find.byKey(const Key('toolbar_size_slider')));
    for (final key in gated) {
      expect(pill(key).onTap, isNotNull, reason: key);
    }
    expect(slider().onChanged, isNotNull);

    for (final section in WorkspaceSection.values) {
      if (section == WorkspaceSection.browser) continue;
      c.selectWorkspaceSection(section);
      await settle(tester);
      for (final key in gated) {
        expect(pill(key).onTap, isNull, reason: '$key in ${section.name}');
      }
      expect(slider().onChanged, isNull);
      host.nextContextMenuResult = 'sort:${VideoSort.nameDesc.apiKey}';
      final sort = c.query.sort;
      await tester.tap(find.byKey(const Key('toolbar_sort_button')));
      await settle(tester);
      expect(c.query.sort, sort);
      expect(command('file.upload').enabled, isFalse);
      expect(command('view.mode.list').enabled, isFalse);
      expect(pill('toolbar_sidebar_toggle').onTap, isNotNull);
      expect(pill('toolbar_sync_button').onTap, isNotNull);
    }

    final sem = tester.ensureSemantics();
    await tester.pump();
    expect(
      tester.getSemantics(find.byKey(const Key('toolbar_sort_button'))),
      isSemantics(
        label: 'Sort by ${c.query.sort.label}',
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
      ),
    );
    sem.dispose();
  });

  testWidgets('11: Command-D downloads every selected My Drive file', (
    tester,
  ) async {
    await pumpShell(tester);
    c.selectScope(LibraryScope.allVideos);
    await settle(tester);
    final mine = c.videos.where((f) => f.inMyDrive).take(3).toList();
    expect(mine, hasLength(3));
    expect(
      command('file.download').label,
      'Fast Download to ~/Downloads',
      reason: 'nothing selected',
    );
    c.selectItem(mine.first.id);
    for (final f in mine.skip(1)) {
      c.selectItem(f.id, toggle: true);
    }
    await settle(tester);
    expect(command('file.download').label, contains('3 Files'));
    expect(menuLabels(), contains(command('file.download').label));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.meta);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.meta);
    await settle(tester);

    expect(
      centre.live.map((t) => t.args['fileId']).toSet(),
      mine.map((f) => f.id).toSet(),
    );
    expect(c.toasts.map((t) => t.message), <Matcher>[
      startsWith('Downloading 3 files'),
    ]);
  });

  testWidgets('11: files outside My Drive are skipped, and the toast says so', (
    tester,
  ) async {
    await pumpShell(tester);
    const all = FakeDriveLibraryService.sampleVideos;
    final shared = all.firstWhere((f) => !f.inMyDrive);
    final mine = all.firstWhere((f) => f.inMyDrive);

    await c.downloadFiles(<DriveFile>[shared, mine]);
    expect(centre.live.map((t) => t.args['fileId']), <String>[mine.id]);
    expect(c.toasts.single.message, contains('1 not in My Drive skipped'));

    await c.downloadFiles(<DriveFile>[shared, shared]);
    expect(centre.live, hasLength(1));
    expect(c.toasts.last.isError, isTrue);
    await settle(tester);
  });

  testWidgets('18: overall progress never falls until the queue empties', (
    tester,
  ) async {
    await pumpShell(tester);
    final a = download('a', size: 9000);
    final b = download('b');
    download('queued');
    await settle(tester);
    var last = 0.0;
    Future<void> expectNoFall(String step) async {
      await settle(tester);
      final now = c.overallTransferProgress!;
      expect(now, greaterThanOrEqualTo(last), reason: step);
      expect(
        tester
            .widget<GlassProgressStrip>(
              find.byKey(const Key('hud_aggregate_progress')),
            )
            .progress,
        now,
      );
      last = now;
    }

    contexts[a.id]!.progress(0.9);
    await expectNoFall('progress');
    expect(last, closeTo(8100 / 11000, 0.001));
    runs[a.id]!.complete();
    await expectNoFall('one finished');
    expect(last, closeTo(9000 / 11000, 0.001));
    download('late', size: 50000);
    await expectNoFall('more work queued');
    runs[b.id]!.completeError(const TaskError('boom'));
    await expectNoFall('one failed');

    for (final t in [...centre.live]) {
      centre.cancel(t.id);
    }
    for (final run in runs.values) {
      if (!run.isCompleted) run.completeError(const TaskError('stopped'));
    }
    await settle(tester);
    expect(c.overallTransferProgress, isNull);
    download('next');
    await settle(tester);
    expect(c.overallTransferProgress, 0);
  });

  testWidgets('20: list view has no card size slider', (tester) async {
    await pumpShell(tester);
    final slider = find.byKey(const Key('toolbar_size_slider'));
    expect(slider, findsOneWidget);
    c.setViewMode(GalleryViewMode.list);
    await settle(tester);
    expect(slider, findsNothing);
  });

  testWidgets('23: a quiet check changes nothing; a real sync does', (
    tester,
  ) async {
    await pumpShell(tester);
    final syncing = find.text('Syncing library…');
    GlassPill button() =>
        tester.widget<GlassPill>(find.byKey(const Key('toolbar_sync_button')));
    lib.emitSyncStatus(
      const SyncStatus(running: true, phase: SyncPhase.listing, quiet: true),
    );
    await settle(tester);
    expect(syncing, findsNothing);
    expect(button().semanticLabel, 'Incremental Sync');
    expect(tester.hasRunningAnimations, isFalse);
    // A click during the check is answered, not swallowed.
    await tester.tap(find.byKey(const Key('toolbar_sync_button')));
    await tester.pump();
    expect(c.toasts.single.message, 'Already checking Drive for changes');

    lib.emitSyncStatus(
      const SyncStatus(running: true, phase: SyncPhase.listing),
    );
    await settle(tester);
    expect(syncing, findsOneWidget);
    expect(button().onTap, isNull);
  });

  testWidgets('23: a sync asked for during a quiet check runs after it', (
    tester,
  ) async {
    final recorder = _SyncRecorder();
    await pumpShell(tester, library: recorder);
    recorder.retries.clear();
    lib.emitSyncStatus(
      const SyncStatus(running: true, phase: SyncPhase.listing, quiet: true),
    );
    await settle(tester);
    await c.app.triggerSync(announce: false);
    expect(c.toasts, isEmpty);
    await c.triggerSync(retryFailed: true);
    await c.triggerSync();
    expect(recorder.retries, isEmpty);

    lib.emitSyncStatus(const SyncStatus(phase: SyncPhase.done, quiet: true));
    await settle(tester);
    expect(recorder.retries, <bool>[true]);
    // Let the done banner's auto-dismiss timer finish.
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a retry asked for during a sync runs after it', (tester) async {
    final recorder = _SyncRecorder();
    await pumpShell(tester, library: recorder);
    recorder.retries.clear();
    lib.emitSyncStatus(
      const SyncStatus(running: true, phase: SyncPhase.listing),
    );
    await settle(tester);
    await c.triggerSync(retryFailed: true);
    expect(recorder.retries, isEmpty);

    lib.emitSyncStatus(const SyncStatus(phase: SyncPhase.done));
    await settle(tester);
    expect(recorder.retries, <bool>[true]);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a retry is kept while another sync is still starting', (
    tester,
  ) async {
    final recorder = _SyncRecorder();
    await pumpShell(tester, library: recorder);
    recorder.retries.clear();
    final gate = recorder.gate = Completer<void>();
    final starting = c.triggerSync();
    await c.triggerSync(retryFailed: true);
    recorder.gate = null;
    gate.complete();
    await starting;

    lib.emitSyncStatus(const SyncStatus(phase: SyncPhase.done));
    await settle(tester);
    expect(recorder.retries, <bool>[false, true]);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('24: a sync failure the banner shows is not in the card', (
    tester,
  ) async {
    await pumpShell(tester);
    lib.emitSyncStatus(
      const SyncStatus(
        phase: SyncPhase.error,
        errorKind: SyncErrorKind.networkOffline,
        error: 'dial tcp: lookup',
      ),
    );
    await settle(tester);
    expect(c.hasActionableRecoveryBanner, isTrue);
    expect(card, findsNothing);

    // Analytics has no banner, so there the card shows it, until dismissed.
    c.selectWorkspaceSection(WorkspaceSection.analytics);
    await settle(tester);
    expect(card, findsOneWidget);
    c.selectWorkspaceSection(WorkspaceSection.browser);
    await settle(tester);
    expect(card, findsNothing);
    c
      ..dismissSyncRecoveryBanner()
      ..selectWorkspaceSection(WorkspaceSection.analytics);
    await settle(tester);
    expect(card, findsNothing);
    c.selectWorkspaceSection(WorkspaceSection.browser);

    // The banner skips a failure without a kind: the card must keep it.
    lib.emitSyncStatus(
      const SyncStatus(phase: SyncPhase.error, error: 'odd one'),
    );
    await settle(tester);
    expect(c.hasActionableRecoveryBanner, isFalse);
    expect(card, findsOneWidget);
  });

  testWidgets('24: an expired sign-in offers Reconnect where no banner is', (
    tester,
  ) async {
    await pumpShell(tester);
    c.selectWorkspaceSection(WorkspaceSection.analytics);
    lib.emitSyncStatus(
      const SyncStatus(
        phase: SyncPhase.error,
        errorKind: SyncErrorKind.oauthExpired,
        error: 'invalid_grant',
      ),
    );
    await settle(tester);
    expect(find.text('Retry'), findsNothing);
    await tester.tap(find.text('Reconnect'));
    await settle(tester);
    expect(host.openedTerminalCommands, hasLength(1));
  });

  testWidgets('29: × hides failed and interrupted transfers, keeps them', (
    tester,
  ) async {
    await pumpShell(tester);
    final failed = download('failed');
    final cancelled = download('cancelled');
    await settle(tester);
    runs[failed.id]!.completeError(const TaskError('boom'));
    centre.cancel(cancelled.id);
    runs[cancelled.id]!.completeError(const TaskError('stopped'));
    await settle(tester);
    expect(failed.state, TaskState.failed);
    expect(card, findsOneWidget);

    await tester.tap(find.byKey(const Key('hud_close_button')));
    await settle(tester);
    expect(card, findsNothing);
    expect(c.showHud, isFalse);
    expect(failed.state, TaskState.failed);
    expect(centre.live, contains(failed));

    // A retry is new activity, and so is its next failure.
    centre.retry(failed.id);
    await settle(tester);
    expect(failed.state, TaskState.running);
    expect(card, findsOneWidget);
    await tester.tap(find.byKey(const Key('hud_close_button')));
    await settle(tester);
    expect(card, findsNothing);
    expect(failed.state, TaskState.running);
    runs[failed.id]!.completeError(const TaskError('boom again'));
    await settle(tester);
    expect(card, findsOneWidget);

    await tester.tap(find.byKey(const Key('hud_clear_downloads_button')));
    await settle(tester);
    expect(centre.live, isEmpty);
    expect(card, findsNothing);
  });

  testWidgets('33: tab, upload and view commands work from keys and menus', (
    tester,
  ) async {
    await pumpShell(tester);
    expect(command('window.nextTab').enabled, isFalse);
    c
      ..newTab()
      ..newTab();
    await settle(tester);
    expect(c.activeTabIndex, 2);
    Future<void> controlTab({bool shift = false}) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await settle(tester);
    }

    await controlTab();
    expect(c.activeTabIndex, 0, reason: 'wraps to the first');
    await controlTab();
    expect(c.activeTabIndex, 1);
    await controlTab(shift: true);
    await controlTab(shift: true);
    expect(c.activeTabIndex, 2, reason: 'wraps to the last');

    command('view.mode.list').execute!();
    expect(c.viewMode, GalleryViewMode.list);
    expect(command('view.mode.list').checked, isTrue);
    expect(command('file.upload').enabled, isTrue);
    expect(
      menuLabels(),
      containsAll(<Matcher>[
        equals('Next Tab'),
        equals('Previous Tab'),
        equals('Upload…'),
        endsWith('View as Icons'),
        equals('✓ View as List'),
      ]),
    );

    final keys = <String>[
      for (final cmd in registry.getCommands()) ?cmd.shortcutLabel,
    ];
    expect(keys.toSet(), hasLength(keys.length), reason: 'shortcut clash');
  });

  testWidgets('36: sidebar labels and counts share a baseline', (tester) async {
    await pumpShell(tester);
    double baseline(Finder text) {
      final box = tester.renderObject<RenderBox>(text);
      return box.localToGlobal(Offset.zero).dy +
          box.getDryBaseline(box.constraints, TextBaseline.alphabetic)!;
    }

    var rows = 0;
    for (final prefix in <String>['scope_', 'folder_row_']) {
      final tiles = find.byWidgetPredicate((w) {
        final key = w.key;
        return key is ValueKey<String> && key.value.startsWith(prefix);
      });
      for (final tile in tiles.evaluate()) {
        // By Text, not RichText, which icons are too.
        final labels = find.descendant(
          of: find.byWidget(tile.widget),
          matching: find.byType(Text),
        );
        if (labels.evaluate().length < 2) continue;
        rows++;
        final ys = <double>[
          for (var i = 0; i < 2; i++)
            baseline(
              find.descendant(
                of: labels.at(i),
                matching: find.byType(RichText),
              ),
            ),
        ];
        expect(ys.first, moreOrLessEquals(ys.last, epsilon: 0.01));
      }
    }
    expect(rows, greaterThan(3));
  });

  test('21: the header leaves out a count it does not have yet', () {
    final bridge = FakeHostPlatformBridge();
    addTearDown(bridge.dispose);
    String line(int? count) => MainPaneHeader(
      hostBridge: bridge,
      breadcrumb: const <BreadcrumbSegment>[],
      title: 'Clips',
      itemCount: count,
      totalCount: 9,
      onTypeChanged: (_) {},
      onModifiedChanged: (_) {},
    ).statusLine;
    expect(line(null), 'Synced');
    expect(line(3), '3 of 9 items · Synced');
  });

  testWidgets('38: the first breadcrumb starts at the title', (tester) async {
    await pumpShell(tester);
    final crumb = find.descendant(
      of: find.byKey(const Key('breadcrumb_0')),
      matching: find.byType(Text),
    );
    expect(
      tester.getTopLeft(crumb).dx,
      tester.getTopLeft(find.byKey(const Key('header_title'))).dx,
    );
  });

  testWidgets('39: × sits at the search popover edge', (tester) async {
    await pumpShell(tester);
    c.openSearchPopover();
    await settle(tester);
    final surface = find.byKey(const Key('search_popover_surface'));
    final close = find.descendant(
      of: surface,
      matching: find.widgetWithIcon(GlassPill, Icons.close_rounded),
    );
    expect(
      tester.getTopRight(surface).dx - tester.getTopRight(close).dx,
      moreOrLessEquals(GlassSpace.mdPlus, epsilon: 1),
    );
  });

  testWidgets('41: Back and Forward fit from 843 pt up', (tester) async {
    await pumpShell(tester, size: const Size(843, 533));
    expect(find.byKey(const Key('toolbar_back_button')), findsOneWidget);
    expect(find.byKey(const Key('toolbar_forward_button')), findsOneWidget);
    // Every toolbar width from the constant up, idle and with a focused query.
    // Edges, not overflow errors: those are reported only once.
    final bar = find.byKey(const Key('toolbar_drag_region'));
    final last = find.byKey(const Key('toolbar_upload_button'));
    // What the window holds beside the toolbar's own content width.
    final chrome = 843 - (tester.getSize(bar).width - 2 * GlassSpace.md);
    Future<void> sweep() async {
      for (final width in <double>[
        // Where the row gains a control, the tightest points.
        chrome + GlassWindow.toolbarHistoryWidth,
        chrome + GlassWindow.toolbarNarrowWidth,
        chrome + 620,
        for (var w = 770.0; w <= 965; w += 15) w,
      ]) {
        tester.view.physicalSize = Size(width, 533);
        await settle(tester);
        final right = tester.getTopRight(bar).dx - GlassSpace.md;
        expect(tester.getTopRight(last).dx, lessThan(right + 0.5));
        expect(
          find.byKey(const Key('toolbar_back_button')),
          findsOneWidget,
          reason: 'window $width',
        );
      }
    }

    await sweep();
    // Narrow first, so the capsule is not still shrinking from a wide window.
    tester.view.physicalSize = Size(
      chrome + GlassWindow.toolbarHistoryWidth,
      533,
    );
    await settle(tester);
    await tester.enterText(
      find.byKey(const Key('toolbar_search_field')),
      'kyoto',
    );
    await sweep();
  });

  testWidgets('1: full screen drops the traffic-light spacer', (tester) async {
    await pumpShell(tester);
    double height() => tester
        .getSize(find.byKey(const Key('sidebar_traffic_light_spacer')))
        .height;
    expect(height(), GlassSidebar.trafficLightTopClearance);
    host.windowChromeNotifier.value = const WindowChromeState(
      isFullScreen: true,
    );
    await settle(tester);
    expect(height(), GlassSpace.md);
    host.windowChromeNotifier.value = WindowChromeState.unknown;
    await settle(tester);
    expect(height(), GlassSidebar.trafficLightTopClearance);
  });
}

class _SyncRecorder extends FakeDriveLibraryService {
  final List<bool> retries = <bool>[];

  @override
  Future<bool> startSync({bool retryFailed = false}) async {
    retries.add(retryFailed);
    await gate?.future;
    return super.startSync(retryFailed: retryFailed);
  }

  Completer<void>? gate;
}
