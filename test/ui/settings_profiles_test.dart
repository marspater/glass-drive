import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/core/platform/rclone_rc_client.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/settings_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../tasks/fakes.dart';
import 'fakes.dart';

void main() {
  late FakeMountController mount;
  late FakeRcClient rc;
  late GalleryController c;

  Future<void> pumpSheet(WidgetTester tester, {bool withRc = true}) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    mount = FakeMountController();
    rc = FakeRcClient();
    final host = FakeHostPlatformBridge();
    final tasks = TaskCentre(runners: const []);
    c = GalleryController(
      libraryService: FakeDriveLibraryService(),
      hostBridge: host,
      mountController: mount,
      taskCentre: tasks,
      transfers: TransferRunner(rc: withRc ? rc : null),
    );
    addTearDown(() async {
      c.dispose();
      tasks.dispose();
      await host.dispose();
    });
    await c.app.loadBackendSettings();
    await c.app.refreshMountStatus();
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: Center(
            child: SettingsSheet(controller: c, hostBridge: host),
          ),
        ),
      ),
    );
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final f = find.byKey(Key(key));
    await tester.ensureVisible(f);
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  bool picked(WidgetTester tester, RcloneProfile p) => tester
      .widget<GlassPill>(find.byKey(Key('settings_profile_${p.name}')))
      .prominent;

  Finder applyLabel(String label) => find.descendant(
    of: find.byKey(const Key('settings_apply_remount_button')),
    matching: find.text(label),
  );

  testWidgets('remount is disabled while settings are being applied', (
    tester,
  ) async {
    await pumpSheet(tester);
    final button = find.byKey(const Key('settings_remount_button'));
    final restart = tester.widget<GlassPill>(button).onTap!;
    final gate = mount.applyGate = Completer<void>();
    final apply = c.applyBackendSettingsAndRemount(c.backendSettings);
    restart(); // A click before the disabled button has rebuilt.
    final overlappingRestart = c.startOrRestartMount();
    await tester.pump();
    expect(tester.widget<GlassPill>(button).onTap, isNull);
    gate.complete();
    await apply;
    await overlappingRestart;
    await tester.pumpAndSettle();
    expect(mount.startOrRestartCalls, 0);
    expect(tester.widget<GlassPill>(button).onTap, isNotNull);
  });

  testWidgets('picker copies a preset; any edit flips it to Custom', (
    tester,
  ) async {
    await pumpSheet(tester);
    await tap(tester, 'settings_tab_vfsCache');
    expect(picked(tester, RcloneProfile.balanced), isTrue);
    expect(applyLabel('Apply'), findsOneWidget);
    // Per-field Remount badges are omitted; footer indicator appears when
    // pending changes require a remount.
    expect(find.text('Remount'), findsNothing);
    expect(find.byKey(const Key('settings_remount_indicator')), findsNothing);
    expect(find.text('Live'), findsNothing);
    const applyKey = Key('settings_apply_remount_button');
    final applyRight = tester.getTopRight(find.byKey(applyKey)).dx;

    await tap(tester, 'settings_profile_performance');
    // The indicator appears beside Apply without pushing it off the edge.
    expect(tester.getTopRight(find.byKey(applyKey)).dx, applyRight);
    expect(picked(tester, RcloneProfile.performance), isTrue);
    expect(picked(tester, RcloneProfile.balanced), isFalse);
    // Upload chunk size is a mount flag.
    expect(applyLabel('Apply & Remount'), findsOneWidget);
    expect(find.byKey(const Key('settings_remount_indicator')), findsOneWidget);

    await tap(tester, 'settings_advanced_toggle');
    await tester.enterText(find.widgetWithText(TextField, '32M'), '16M');
    await tester.pumpAndSettle();
    expect(picked(tester, RcloneProfile.custom), isTrue);

    await tap(tester, 'settings_apply_remount_button');
    expect(mount.appliedSettings.single.maxConcurrentDownloads, 3);
    expect(mount.appliedSettings.single.driveChunkSize, '16M');
    expect(rc.calls, isEmpty);
  });

  testWidgets('a live-only change says Apply and goes through rc', (
    tester,
  ) async {
    await pumpSheet(tester);
    mount.remountOnApply = false;
    await tap(tester, 'settings_tab_transfersAndSync');
    await tester.enterText(
      find.byKey(const Key('settings_bwlimit_field')),
      '2M:8M',
    );
    await tester.pumpAndSettle();
    expect(applyLabel('Apply'), findsOneWidget);
    expect(find.text('Live'), findsWidgets);

    await tap(tester, 'settings_apply_remount_button');
    expect(mount.appliedSettings.single.bwLimit, '2M:8M');
    expect(rc.calls.single.$1, 'core/bwlimit');
    expect(rc.calls.single.$2, <String, Object?>{'rate': '2M:8M'});

    await c.applyBackendSettingsAndRemount(
      c.backendSettings.copyWith(logLevel: 'DEBUG'),
    );
    expect(rc.calls.last.$1, 'options/set');
    expect(rc.calls.last.$2, <String, Object?>{
      'main': <String, Object?>{'LogLevel': 'DEBUG'},
    });
    expect(c.app.toasts.value.where((t) => t.isError), isEmpty);
    expect(c.app.settingsNeedRemount(c.backendSettings), isFalse);
  });

  test('when the controller says the deployed script needs a remount, a '
      'bwlimit-only apply says Apply & Remount and pauses transfers', () async {
    final runner = FakeRunner(TransferRunner.kindName);
    final tasks = TaskCentre(runners: [runner]);
    final m = FakeMountController();
    var stale = true; // a Phase 7 script on disk
    final c = GalleryController(
      libraryService: FakeDriveLibraryService(),
      hostBridge: FakeHostPlatformBridge(),
      mountController: m,
      taskCentre: tasks,
      remountCheck: (_) async => stale,
    );
    await c.app.loadBackendSettings();
    await c.app.refreshMountStatus();
    final next = c.backendSettings.copyWith(bwLimit: '5M');
    expect(c.settingsNeedRemount(next), isTrue);

    final t = tasks.enqueue(
      TransferRunner.kindName,
      key: 'a',
      cls: TaskClass.transfer,
    );
    await Future<void>.delayed(Duration.zero);
    expect(t.state, TaskState.running);
    await c.applyBackendSettingsAndRemount(next);
    expect(runner.cancelled, [t.id]); // paused before the restart

    // Pausing follows the controller's restart, not the label: once it says
    // no remount, nothing is paused even before the cached label catches up.
    stale = false;
    m.remountOnApply = false;
    await Future<void>.delayed(Duration.zero);
    await c.applyBackendSettingsAndRemount(next.copyWith(bwLimit: '6M'));
    expect(runner.cancelled, [t.id]);
    await c.app.loadBackendSettings();
    expect(c.settingsNeedRemount(next.copyWith(bwLimit: '7M')), isFalse);
    c.dispose();
    tasks.dispose();
  });

  test('a restart the pre-check did not predict still pauses transfers '
      'first and resumes them after', () async {
    final runner = FakeRunner(TransferRunner.kindName);
    final tasks = TaskCentre(runners: [runner]);
    final m = FakeMountController(); // restarts on apply
    final c = GalleryController(
      libraryService: FakeDriveLibraryService(),
      hostBridge: FakeHostPlatformBridge(),
      mountController: m,
      taskCentre: tasks,
      remountCheck: (_) async => false, // rc answered during the pre-check
    );
    await c.app.loadBackendSettings();
    final t = tasks.enqueue(
      TransferRunner.kindName,
      key: 'a',
      cls: TaskClass.transfer,
    );
    await Future<void>.delayed(Duration.zero);
    await c.applyBackendSettingsAndRemount(
      c.backendSettings.copyWith(bwLimit: '5M'),
    );
    expect(runner.cancelled, [t.id]);
    expect(t.state, isNot(TaskState.paused)); // resumed after the restart
    c.dispose();
    tasks.dispose();
  });

  test('a host change pauses running transfers before the restart and '
      'resumes them after', () async {
    final runner = FakeRunner(TransferRunner.kindName);
    final tasks = TaskCentre(runners: [runner]);
    final m = FakeMountController(); // restarts on apply
    final c = GalleryController(
      libraryService: FakeDriveLibraryService(),
      hostBridge: FakeHostPlatformBridge(),
      mountController: m,
      taskCentre: tasks,
    );
    await c.app.loadBackendSettings();
    final t = tasks.enqueue(
      TransferRunner.kindName,
      key: 'a',
      cls: TaskClass.transfer,
    );
    await Future<void>.delayed(Duration.zero);
    expect(await c.updateMountHost('nas.local'), isTrue);
    expect(m.appliedSettings.single.mountHost, 'nas.local');
    expect(runner.cancelled, [t.id]);
    expect(t.state, isNot(TaskState.paused));
    c.dispose();
    tasks.dispose();
  });

  test(
    'dispose writes a view-prefs change still inside the debounce',
    () async {
      final lib = FakeDriveLibraryService();
      final tasks = TaskCentre(runners: const []);
      final c = GalleryController(
        libraryService: lib,
        hostBridge: FakeHostPlatformBridge(),
        mountController: FakeMountController(),
        taskCentre: tasks,
      );
      c.app.setDensity(GlassDensity.compact);
      c.dispose();
      tasks.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(lib.viewPrefs['density'], GlassDensity.compact.name);
    },
  );

  testWidgets('the app going inactive writes a pending view-prefs change', (
    tester,
  ) async {
    final lib = FakeDriveLibraryService();
    final host = FakeHostPlatformBridge();
    final tasks = TaskCentre(runners: const []);
    final c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: tasks,
    );
    addTearDown(() async {
      c.dispose();
      tasks.dispose();
      await host.dispose();
    });
    await tester.runAsync(c.initialize);
    c.app.setDensity(GlassDensity.compact);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(lib.viewPrefs['density'], GlassDensity.compact.name);
  });

  testWidgets('the mount log keeps its own scroll offset apart from the tab', (
    tester,
  ) async {
    await pumpSheet(tester);
    tester.view.physicalSize = const Size(1200, 600);
    final m = mount.status;
    mount.status = MountStatus(
      mounted: m.mounted,
      mountDir: m.mountDir,
      mountHost: m.mountHost,
      vfsCacheBytes: m.vfsCacheBytes,
      vfsCachePolicy: m.vfsCachePolicy,
      launchAgentLoaded: m.launchAgentLoaded,
      freeDiskBytes: m.freeDiskBytes,
      availableRemotes: m.availableRemotes,
      recentLogTail: [for (var i = 0; i < 80; i++) 'NOTICE line $i'].join('\n'),
    );
    await c.refreshRecentMountLogs();
    await tester.tap(find.byKey(const Key('settings_tab_commandAndLogs')));
    await tester.pumpAndSettle();
    final surface = find.byKey(const Key('settings_sheet_surface'));
    ScrollPosition position(Finder of) => tester
        .state<ScrollableState>(
          find.descendant(of: of, matching: find.byType(Scrollable)).first,
        )
        .position;
    final logs = find.byKey(const Key('settings_mount_logs'));

    position(surface).jumpTo(300);
    await tester.pumpAndSettle();
    position(logs).jumpTo(50);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_tab_vfsCache')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_tab_commandAndLogs')));
    await tester.pumpAndSettle();

    expect(position(surface).pixels, 300);
    expect(position(logs).pixels, 50);
  });

  testWidgets('Settings replaces tab bodies without moving the sheet', (
    tester,
  ) async {
    await pumpSheet(tester);
    tester.view.physicalSize = const Size(480, 360);
    await tester.pumpAndSettle();
    final surface = find.byKey(const Key('settings_sheet_surface'));
    ScrollPosition bodyPosition() => tester
        .state<ScrollableState>(
          find.descendant(of: surface, matching: find.byType(Scrollable)).first,
        )
        .position;

    bodyPosition().jumpTo(100);
    await tester.pumpAndSettle();
    final initialBounds = tester.getRect(surface);
    const tabs = [
      ('vfsCache', 'Profile'),
      ('transfersAndSync', 'Multi-Stream Downloads & Concurrency'),
      ('commandAndLogs', 'Generated rclone Command Preview'),
      ('mountAndPaths', 'RcloneDrive Mount Status'),
    ];
    var outgoing = 'RcloneDrive Mount Status';

    for (final (id, heading) in tabs) {
      await tester.tap(find.byKey(Key('settings_tab_$id')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.takeException(), isNull);
      expect(find.text(outgoing), findsNothing);
      expect(find.text(heading), findsOneWidget);
      expect(tester.getRect(surface), initialBounds);
      expect(bodyPosition().pixels, id == 'mountAndPaths' ? 100 : 0);
      outgoing = heading;
    }
    await tester.pumpAndSettle();
  });

  testWidgets(
    'Settings tab highlight slides without overshooting the end tab',
    (tester) async {
      await pumpSheet(tester);
      double x() => tester
          .getTopLeft(
            find.descendant(
              of: find
                  .descendant(
                    of: find.byKey(const Key('settings_tab_bar')),
                    matching: find.byType(AnimatedAlign),
                  )
                  .first,
              matching: find.byType(DecoratedBox),
            ),
          )
          .dx;
      final start = x();
      final tab = tester.getRect(
        find.byKey(const Key('settings_tab_commandAndLogs')),
      );
      await tester.tap(find.byKey(const Key('settings_tab_commandAndLogs')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(
        x(),
        inExclusiveRange(start, tab.left - 2),
        reason: 'on its way, not jumped',
      );
      for (var elapsed = 40; elapsed < 320; elapsed += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(x(), inInclusiveRange(start - 1, tab.left + 1));
      }
      await tester.pumpAndSettle();
      expect(x(), closeTo(tab.left, 2));
    },
  );

  testWidgets('an unmounted drive always says Apply & Remount', (tester) async {
    await pumpSheet(tester);
    mount.status = const MountStatus(
      mounted: false,
      mountDir: '/m',
      mountHost: 'h',
      vfsCacheBytes: 0,
      vfsCachePolicy: '',
      launchAgentLoaded: false,
      availableRemotes: <String>[],
    );
    await c.app.refreshMountStatus();
    await tester.pumpAndSettle();
    expect(applyLabel('Apply & Remount'), findsOneWidget);
  });

  testWidgets('a failed rc call warns that the change waits for a remount', (
    tester,
  ) async {
    await pumpSheet(tester);
    mount.remountOnApply = false;
    rc.failWith = RcException(0, 'core/bwlimit timed out');
    await c.applyBackendSettingsAndRemount(
      c.backendSettings.copyWith(bwLimit: '8M'),
    );
    expect(c.backendSettings.bwLimit, '8M');
    expect(c.app.toasts.value.last.isError, isTrue);
    expect(c.app.toasts.value.last.message, contains('next remount'));
  });

  testWidgets('without rc, an app-only change applies with no warning', (
    tester,
  ) async {
    await pumpSheet(tester, withRc: false);
    mount.remountOnApply = false;
    await c.applyBackendSettingsAndRemount(
      c.backendSettings.copyWith(maxConcurrentDownloads: 3),
    );
    expect(c.app.toasts.value.last.isError, isFalse);
    expect(rc.calls, isEmpty);
  });

  testWidgets('several warnings show at once and never block Apply', (
    tester,
  ) async {
    await pumpSheet(tester);
    await c.applyBackendSettingsAndRemount(
      c.backendSettings.copyWith(vfsReadChunkStreams: 2, driveHttp2: true),
    );
    // The sheet follows the applied settings while it is not dirty.
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settings_warning_0')), findsOneWidget);
    expect(find.byKey(const Key('settings_warning_1')), findsOneWidget);
    final apply = tester.widget<GlassPill>(
      find.byKey(const Key('settings_apply_remount_button')),
    );
    expect(apply.onTap, isNotNull);
  });

  test('warnings: chunk streams, HTTP/2, upload chunk x cap over 256M', () {
    final d = RcloneBackendSettings.defaults(homeDir: '/h');
    expect(settingsWarnings(d), isEmpty);
    for (final p in RcloneProfile.presets) {
      expect(settingsWarnings(p.applyTo(d)), isEmpty, reason: p.label);
    }
    expect(
      settingsWarnings(
        d.copyWith(maxConcurrentDownloads: 4, driveChunkSize: '64M'),
      ),
      isEmpty,
    );
    expect(
      settingsWarnings(
        d.copyWith(
          vfsReadChunkStreams: 2,
          driveHttp2: true,
          maxConcurrentDownloads: 3,
          driveChunkSize: '128M',
        ),
      ),
      hasLength(3),
    );
  });

  Future<void> typePlayer(WidgetTester tester, String text) async {
    final f = find.byKey(const Key('settings_player_app_field'));
    await tester.ensureVisible(f);
    await tester.enterText(f, text);
    await tester.pump();
  }

  String playerText(WidgetTester tester) => tester
      .widget<TextField>(find.byKey(const Key('settings_player_app_field')))
      .controller!
      .text;

  testWidgets('F-01: an edit typed during Apply survives the apply', (
    tester,
  ) async {
    await pumpSheet(tester);
    await typePlayer(tester, '/Applications/VLC.app');
    mount.applyGate = Completer<void>();
    final applyBtn = find.byKey(const Key('settings_apply_remount_button'));
    await tester.ensureVisible(applyBtn);
    await tester.tap(applyBtn);
    await tester.pump();
    await typePlayer(tester, '/Applications/mpv.app');
    mount.applyGate!.complete();
    await tester.pumpAndSettle();
    await c.app.refreshMountStatus(); // a later notify must not reload it
    await tester.pumpAndSettle();
    expect(
      mount.appliedSettings.single.preferredPlayerApp,
      '/Applications/VLC.app',
    );
    expect(playerText(tester), '/Applications/mpv.app');
    await tester.pump(const Duration(seconds: 10)); // feedback and toast timers
  });

  testWidgets('F-02: Reset to Defaults only loads the draft', (tester) async {
    await pumpSheet(tester);
    await typePlayer(tester, '/Applications/VLC.app');
    await tap(tester, 'settings_reset_defaults_button');
    expect(mount.resetDefaultsCalls, 0);
    expect(mount.appliedSettings, isEmpty);
    expect(
      playerText(tester),
      RcloneBackendSettings.defaults().preferredPlayerApp,
    );
    await tap(tester, 'settings_apply_remount_button');
    expect(mount.appliedSettings, hasLength(1));
    await tester.pump(const Duration(seconds: 10)); // feedback and toast timers
  });

  testWidgets('Reset then Apply keeps a non-default Drive identity', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = FakeDriveLibraryService();
    final host = FakeHostPlatformBridge();
    final centre = TaskCentre(runners: const []);
    mount = FakeMountController(
      initialSettings: RcloneBackendSettings.defaults().copyWith(
        remoteName: 'work',
        rcloneConfigPath: '/tmp/work-rclone.conf',
        bwLimit: '50M',
      ),
    );
    // Live file services arm the account-identity guard on Apply.
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: mount,
      taskCentre: centre,
      createFileServices: () =>
          (ops: FakeFileOps(), uploads: FakeUploads(), drive: FakeShareDrive()),
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    await c.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: Center(
            child: SettingsSheet(controller: c, hostBridge: host),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tap(tester, 'settings_reset_defaults_button');
    await tap(tester, 'settings_apply_remount_button');

    expect(mount.appliedSettings, hasLength(1));
    final applied = mount.appliedSettings.single;
    expect(applied.remoteName, 'work');
    expect(applied.rcloneConfigPath, '/tmp/work-rclone.conf');
    expect(applied.bwLimit, RcloneBackendSettings.defaults().bwLimit);
    expect(
      c.app.toasts.value.map((t) => t.message),
      isNot(contains(contains('Live account changes are not supported'))),
    );
    await tester.pump(const Duration(seconds: 10)); // feedback and toast timers
  });

  testWidgets('F-09: closing with unsaved edits asks first', (tester) async {
    await pumpSheet(tester);
    c.openSettings();
    await tester.pumpAndSettle();
    await typePlayer(tester, '/Applications/VLC.app');
    await tap(tester, 'settings_close_button');
    expect(c.settingsOpen, isTrue);
    expect(find.text('Discard changes?'), findsOneWidget);
    await tap(tester, 'settings_keep_editing_button');
    expect(find.text('Discard changes?'), findsNothing);
    expect(playerText(tester), '/Applications/VLC.app');
    await tap(tester, 'settings_close_button');
    await tap(tester, 'settings_discard_button');
    expect(c.settingsOpen, isFalse);
  });

  testWidgets('Apply is disabled during 250ms async mountDir validation gap', (
    tester,
  ) async {
    await pumpSheet(tester);
    final initialDir = c.backendSettings.mountDir;
    final fieldFinder = find.byWidgetPredicate(
      (w) => w is TextField && w.controller?.text == initialDir,
    );
    expect(fieldFinder, findsOneWidget);
    final mountDirController = tester
        .widget<TextField>(fieldFinder)
        .controller!;
    final field = find.byWidgetPredicate(
      (w) => w is TextField && identical(w.controller, mountDirController),
    );
    final applyBtn = find.byKey(const Key('settings_apply_remount_button'));
    expect(tester.widget<GlassPill>(applyBtn).onTap, isNotNull);

    await tester.ensureVisible(field);
    await tester.enterText(field, '~/glass-drive-nonexistent-check');
    await tester.pump();
    expect(
      tester.widget<GlassPill>(applyBtn).onTap,
      isNull,
      reason: 'Apply stays disabled until async mountDir validation finishes',
    );

    // Advance past the 250ms debounce so validation runs off-isolate.
    await tester.pump(const Duration(milliseconds: 260));
    for (var i = 0; i < 40; i++) {
      if (tester.widget<GlassPill>(applyBtn).onTap != null) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }
    expect(tester.widget<GlassPill>(applyBtn).onTap, isNotNull);

    // A path that passes lexical checks but resolves into a system folder
    // must disable Apply during the debounce AND show the async error
    // afterwards. Own symlink: /tmp only links to /private/tmp on macOS.
    final tmp = Directory.systemTemp.createTempSync('settings_symlink_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    Link('${tmp.path}/alias').createSync('/usr');
    await tester.enterText(field, '${tmp.path}/alias/glass-drive-escape');
    await tester.pump();
    expect(tester.widget<GlassPill>(applyBtn).onTap, isNull);
    await tester.pump(const Duration(milliseconds: 260));
    for (var i = 0; i < 40; i++) {
      if (find
          .byKey(const Key('settings_validation_error'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }
    expect(find.byKey(const Key('settings_validation_error')), findsOneWidget);
    expect(tester.widget<GlassPill>(applyBtn).onTap, isNull);

    // Leaving the rejected path and returning while another field is invalid
    // discards that result; repairing the other field must check it again.
    final otherFinder = find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          w.controller?.text == c.backendSettings.downloadsDir,
    );
    expect(otherFinder, findsOneWidget);
    final otherController = tester.widget<TextField>(otherFinder).controller!;
    final other = find.byWidgetPredicate(
      (w) => w is TextField && identical(w.controller, otherController),
    );
    await tester.enterText(other, 'not-absolute');
    await tester.pump();
    await tester.enterText(field, '~/glass-drive-elsewhere');
    await tester.pump();
    await tester.enterText(field, '${tmp.path}/alias/glass-drive-escape');
    await tester.pump();
    await tester.enterText(other, c.backendSettings.downloadsDir);
    await tester.pump();
    expect(tester.widget<GlassPill>(applyBtn).onTap, isNull);
    await tester.pump(const Duration(milliseconds: 260));
    for (var i = 0; i < 40; i++) {
      if (find
          .byKey(const Key('settings_validation_error'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }
    expect(find.byKey(const Key('settings_validation_error')), findsOneWidget);
    expect(tester.widget<GlassPill>(applyBtn).onTap, isNull);
  });

  testWidgets(
    'swapping controller resets and reschedules mountDir validation',
    (tester) async {
      await pumpSheet(tester);
      final applyBtn = find.byKey(const Key('settings_apply_remount_button'));
      expect(tester.widget<GlassPill>(applyBtn).onTap, isNotNull);

      final nextHost = FakeHostPlatformBridge();
      final nextTasks = TaskCentre(runners: const []);
      final nextMount = FakeMountController(
        initialSettings: c.backendSettings.copyWith(
          mountDir: '~/glass-drive-other-mount',
        ),
      );
      final c2 = GalleryController(
        libraryService: FakeDriveLibraryService(),
        hostBridge: nextHost,
        mountController: nextMount,
        taskCentre: nextTasks,
      );
      addTearDown(() async {
        c2.dispose();
        nextTasks.dispose();
        await nextHost.dispose();
      });
      await c2.app.loadBackendSettings();
      await c2.app.refreshMountStatus();

      await tester.pumpWidget(
        MaterialApp(
          theme: DriveGlassTheme.build(
            brightness: Brightness.dark,
            accentColor: const Color(0xFF007AFF),
          ),
          home: Scaffold(
            body: Center(
              child: SettingsSheet(controller: c2, hostBridge: nextHost),
            ),
          ),
        ),
      );
      expect(
        tester.widget<GlassPill>(applyBtn).onTap,
        isNull,
        reason: 'Controller swap reschedules async mountDir validation',
      );

      await tester.pump(const Duration(milliseconds: 260));
      for (var i = 0; i < 40; i++) {
        if (tester.widget<GlassPill>(applyBtn).onTap != null) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }
      expect(tester.widget<GlassPill>(applyBtn).onTap, isNotNull);
    },
  );

  testWidgets('inline notice banner uses textPrimary in light and HC modes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    mount = FakeMountController();
    rc = FakeRcClient();
    final host = FakeHostPlatformBridge();
    final tasks = TaskCentre(runners: const []);
    c = GalleryController(
      libraryService: FakeDriveLibraryService(),
      hostBridge: host,
      mountController: mount,
      taskCentre: tasks,
      transfers: TransferRunner(rc: rc),
    );
    addTearDown(() async {
      c.dispose();
      tasks.dispose();
      await host.dispose();
    });
    await c.app.loadBackendSettings();
    await c.app.refreshMountStatus();

    for (final (brightness, highContrast) in <(Brightness, bool)>[
      (Brightness.light, false),
      (Brightness.light, true),
      (Brightness.dark, true),
    ]) {
      final theme = DriveGlassTheme.build(
        brightness: brightness,
        accentColor: const Color(0xFF007AFF),
        highContrast: highContrast,
      );
      final palette = theme.extension<DriveGlassPalette>()!;
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: MediaQuery(
            data: MediaQueryData(highContrast: highContrast),
            child: Scaffold(
              body: Center(
                child: SettingsSheet(controller: c, hostBridge: host),
              ),
            ),
          ),
        ),
      );
      await c.applyBackendSettingsAndRemount(
        c.backendSettings.copyWith(vfsReadChunkStreams: 2),
      );
      await tester.pumpAndSettle();

      final banner = find.byKey(const Key('settings_warning_0'));
      expect(banner, findsOneWidget);
      final badge = tester.widget<GlassBadge>(
        find.descendant(of: banner, matching: find.byType(GlassBadge)),
      );
      expect(badge.color, palette.statusAmber);
      expect(badge.textStyle?.color, palette.textPrimary);

      final icon = tester.widget<Icon>(
        find.descendant(of: banner, matching: find.byType(Icon)),
      );
      expect(icon.color, palette.statusAmber);

      final container = tester.widget<Container>(
        find.descendant(of: banner, matching: find.byType(Container)).first,
      );
      final decoration = container.decoration! as BoxDecoration;
      final effectiveBg = Color.alphaBlend(
        decoration.color!,
        brightness == Brightness.dark
            ? p3Color(0.118, 0.122, 0.141)
            : p3Color(0.961, 0.965, 0.973),
      );
      expect(
        wcagContrastRatio(badge.textStyle!.color!, effectiveBg),
        greaterThanOrEqualTo(4.5),
        reason: 'brightness=$brightness highContrast=$highContrast',
      );
    }
  });
}
