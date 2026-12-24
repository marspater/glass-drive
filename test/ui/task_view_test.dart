import 'dart:async';

import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/task_store.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/task_panel.dart'
    show TaskPanel, isThumbnailTask;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlite3/sqlite3.dart';

import '../tasks/fakes.dart';
import 'fakes.dart';

void main() {
  late FakeRunner downloads;
  late FakeRunner thumbs;
  late FakeRunner uploads;
  late TaskCentre centre;
  late GalleryController controller;
  late Database db;

  Map<String, Object?> args(String id) => <String, Object?>{
    'fileId': id,
    'name': '$id.mov',
    'relPath': '$id.mov',
    'size': 1000,
    'dir': '/tmp',
  };

  TaskRecord download(String id) => centre.enqueue(
    'download',
    key: 'download:$id',
    cls: TaskClass.transfer,
    args: args(id),
  );

  TaskRecord thumb(String id) => centre.enqueue(
    'thumb',
    key: 'thumb:$id',
    cls: TaskClass.maintenance,
    persistent: false,
  );

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> pumpShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final lib = FakeDriveLibraryService();
    final host = FakeHostPlatformBridge();
    downloads = FakeRunner('download');
    thumbs = FakeRunner('thumb');
    uploads = FakeRunner('upload');
    db = sqlite3.openInMemory();
    runLibraryMigrations(db);
    centre = TaskCentre(
      runners: [downloads, thumbs, uploads],
      store: TaskStore(db),
    );
    controller = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
    );
    addTearDown(() async {
      controller.dispose();
      centre.dispose();
      db.close();
      await lib.dispose();
      await host.dispose();
    });
    unawaited(controller.initialize());
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: ListenableBuilder(
          listenable: controller,
          builder: (context, _) =>
              DriveGlassShell(controller: controller, hostBridge: host),
        ),
      ),
    );
    await settle(tester);
  }

  Finder keyed(String prefix) => find.byWidgetPredicate(
    (w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith(prefix),
  );

  Future<void> openPanel(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('hud_open_task_panel')));
    await settle(tester);
    expect(find.byKey(const Key('task_panel')), findsOneWidget);
  }

  testWidgets('compact view shows counts and at most 3 rows', (tester) async {
    await pumpShell(tester);
    final tasks = <TaskRecord>[for (var i = 1; i <= 6; i++) download('f$i')];
    for (var i = 1; i <= 4; i++) {
      thumb('t$i');
    }
    await settle(tester);
    // Two downloads run (transfer cap), two thumbnails run (maintenance cap).
    expect(
      find.text('2 downloading · 4 queued · 4 thumbnails'),
      findsOneWidget,
    );

    downloads.fail(tasks[0].id, const TaskError('boom'));
    downloads.fail(tasks[1].id, const TaskError('boom'));
    await settle(tester);

    expect(
      find.text('2 downloading · 2 queued · 4 thumbnails'),
      findsOneWidget,
    );
    // 2 failed + 2 running candidates, capped at 3.
    expect(keyed('hud_cancel_download_'), findsNWidgets(3));
    expect(keyed('hud_retry_download_'), findsNWidgets(2));
  });

  testWidgets('uploads show in the HUD and panel; Retry re-runs a cancel', (
    tester,
  ) async {
    await pumpShell(tester);
    final u = centre.enqueue(
      'upload',
      key: 'upload:root/clip.mov',
      cls: TaskClass.transfer,
      args: <String, Object?>{
        'op': 'uploadFile',
        'src': '/tmp/clip.mov',
        'name': 'clip.mov',
        'destFolderId': 'root',
        'destRelPath': '',
        'remote': 'gdrive',
        'size': 1000,
      },
    );
    await settle(tester);
    expect(find.text('1 uploading'), findsOneWidget);
    expect(find.text('clip.mov'), findsOneWidget);

    await openPanel(tester);
    expect(
      find.descendant(
        of: find.byKey(Key('task_row_${u.id}')),
        matching: find.byIcon(Icons.upload_rounded),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('task_panel_close')));
    await settle(tester);

    await tester.tap(find.byKey(Key('hud_cancel_download_upload_${u.id}')));
    await settle(tester);
    expect(u.state, TaskState.cancelled);
    expect(find.text('Cancelled'), findsOneWidget);

    await tester.tap(find.byKey(Key('hud_retry_download_upload_${u.id}')));
    await settle(tester);
    final again = centre.live.single;
    expect(again.id, isNot(u.id));
    expect(again.kind, 'upload');
    expect(again.args['name'], 'clip.mov');
    expect(find.text('Cancelled'), findsNothing);
    expect(find.text('1 uploading'), findsOneWidget);
  });

  testWidgets('maintenance work alone never raises the HUD', (tester) async {
    await pumpShell(tester);
    thumb('t1');
    await settle(tester);
    expect(find.byKey(const Key('floating_hud_surface')), findsNothing);
  });

  testWidgets('HUD Retry and Cancel act on the task; Resume on paused', (
    tester,
  ) async {
    await pumpShell(tester);
    final a = download('a');
    await settle(tester);
    downloads.fail(a.id, const TaskError('boom'));
    await settle(tester);
    expect(a.state, TaskState.failed);

    await tester.tap(find.byKey(const Key('hud_retry_download_a')));
    await settle(tester);
    expect(a.state, TaskState.running);

    centre.pause(a.id);
    await settle(tester);
    expect(a.state, TaskState.paused);
    await tester.tap(find.byKey(const Key('hud_resume_download_a')));
    await settle(tester);
    expect(a.state, TaskState.running);

    await tester.tap(find.byKey(const Key('hud_cancel_download_a')));
    await settle(tester);
    expect(centre.live, isEmpty);
  });

  testWidgets('HUD Clear drops cancelled and failed rows, keeps the rest', (
    tester,
  ) async {
    await pumpShell(tester);
    final a = download('a');
    final b = download('b');
    final c = download('c'); // queued behind the cap
    await settle(tester);
    centre.cancel(a.id);
    centre.pause(c.id);
    downloads.fail(b.id, const TaskError('boom'));
    final d = download('d');
    await settle(tester);
    expect(c.state, TaskState.paused);
    expect(find.text('Cancelled'), findsOneWidget);
    expect(find.text('boom'), findsOneWidget);

    await tester.tap(find.byKey(const Key('hud_clear_downloads_button')));
    await settle(tester);

    expect(find.text('Cancelled'), findsNothing);
    expect(find.text('boom'), findsNothing);
    expect(centre.live, isNot(contains(b)));
    expect(c.state, TaskState.paused);
    expect(d.state, TaskState.running);
    expect(centre.live, contains(c));
  });

  testWidgets('HUD close hides it until new work, without stopping any', (
    tester,
  ) async {
    await pumpShell(tester);
    final a = download('a');
    final b = download('b');
    await settle(tester);
    downloads.fail(b.id, const TaskError('boom'));
    await settle(tester);
    expect(find.byKey(const Key('floating_hud_surface')), findsOneWidget);

    await tester.tap(find.byKey(const Key('hud_close_button')));
    await settle(tester);

    expect(find.byKey(const Key('floating_hud_surface')), findsNothing);
    expect(controller.showHud, isFalse, reason: 'no space kept when hidden');
    expect(a.state, TaskState.running);
    expect(centre.live, contains(b), reason: 'only Clear clears');

    download('c');
    await settle(tester);
    expect(find.byKey(const Key('floating_hud_surface')), findsOneWidget);
  });

  testWidgets('a paused transfer offers no Clear, and Close hides it', (
    tester,
  ) async {
    await pumpShell(tester);
    final a = download('a');
    await settle(tester);
    centre.pause(a.id);
    await settle(tester);
    expect(a.state, TaskState.paused);
    expect(find.byKey(const Key('floating_hud_surface')), findsOneWidget);
    // Nothing Clear could remove: it is not offered.
    expect(find.byKey(const Key('hud_clear_downloads_button')), findsNothing);

    await tester.tap(find.byKey(const Key('hud_close_button')));
    await settle(tester);
    expect(find.byKey(const Key('floating_hud_surface')), findsNothing);
    expect(controller.showHud, isFalse);
    expect(a.state, TaskState.paused); // closing never cancels it
  });

  testWidgets('panel lists sections and aggregates thumbnails', (tester) async {
    await pumpShell(tester);
    final tasks = <TaskRecord>[for (var i = 1; i <= 4; i++) download('f$i')];
    for (var i = 1; i <= 5; i++) {
      thumb('t$i');
    }
    await settle(tester);
    downloads.fail(tasks[0].id, const TaskError('boom'));
    downloads.complete(tasks[1].id);
    await settle(tester);

    await openPanel(tester);
    expect(find.byKey(const Key('task_section_running')), findsOneWidget);
    expect(find.byKey(const Key('task_section_queued')), findsNothing);
    expect(find.byKey(const Key('task_section_attention')), findsOneWidget);
    expect(find.byKey(const Key('task_section_history')), findsOneWidget);
    // One aggregated row for five thumbnail tasks.
    expect(find.byKey(const Key('task_thumbnails_row')), findsOneWidget);
    expect(find.text('5 remaining'), findsOneWidget);
    // The failed persistent task is in live and history; shown once.
    expect(
      find.descendant(
        of: find.byKey(const Key('task_panel')),
        matching: find.text('f1.mov'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(Key('task_history_${tasks[1].id}')), findsOneWidget);
  });

  testWidgets('panel pause, resume, cancel, retry and pause all', (
    tester,
  ) async {
    await pumpShell(tester);
    final r1 = download('r1');
    final r2 = download('r2');
    final q = download('q');
    await settle(tester);
    await openPanel(tester);

    await tester.tap(find.byKey(Key('task_primary_action_${q.id}')));
    await settle(tester);
    expect(q.state, TaskState.paused);

    await tester.tap(find.byKey(Key('task_primary_action_${q.id}')));
    await settle(tester);
    expect(q.state, TaskState.queued);

    await tester.tap(find.byKey(const Key('task_panel_toggle_queue')));
    await settle(tester);
    expect(centre.queuePaused, isTrue);
    await tester.tap(find.byKey(const Key('task_panel_toggle_queue')));
    await settle(tester);
    expect(centre.queuePaused, isFalse);

    downloads.fail(r1.id, const TaskError('boom'));
    await settle(tester);
    expect(r1.state, TaskState.failed);
    await tester.tap(find.byKey(Key('task_primary_action_${r1.id}')));
    await settle(tester);
    expect(r1.state, anyOf(TaskState.queued, TaskState.running));

    await tester.tap(find.byKey(Key('task_cancel_${r2.id}')));
    await settle(tester);
    expect(r2.state, TaskState.cancelled);
  });

  testWidgets('panel Clear all empties attention and history, keeps live', (
    tester,
  ) async {
    await pumpShell(tester);
    final a = download('a');
    final b = download('b');
    final c = download('c');
    await settle(tester);
    centre.pause(c.id);
    downloads.complete(a.id);
    downloads.fail(b.id, const TaskError('boom'));
    final d = download('d');
    await settle(tester);
    await openPanel(tester);
    expect(find.byKey(Key('task_history_${a.id}')), findsOneWidget);
    expect(find.byKey(const Key('task_section_attention')), findsOneWidget);

    await tester.tap(find.byKey(const Key('task_panel_clear_all')));
    await settle(tester);

    expect(find.byKey(const Key('task_section_history')), findsNothing);
    expect(find.byKey(const Key('task_section_attention')), findsNothing);
    expect(find.byKey(const Key('task_panel')), findsOneWidget);
    expect(c.state, TaskState.paused);
    expect(d.state, TaskState.running);
    expect(await centre.history(), isEmpty);
  });

  testWidgets('panel Clear all closes the panel once nothing is left', (
    tester,
  ) async {
    await pumpShell(tester);
    final a = download('a');
    thumb('t1'); // background work does not hold the panel open
    await settle(tester);
    downloads.fail(a.id, const TaskError('boom'));
    await settle(tester);
    await openPanel(tester);

    await tester.tap(find.byKey(const Key('task_panel_clear_all')));
    await settle(tester);

    expect(find.byKey(const Key('task_panel')), findsNothing);
    expect(centre.live.where((t) => !isThumbnailTask(t)), isEmpty);
  });

  testWidgets('Option-Command-T toggles the panel; Escape closes it', (
    tester,
  ) async {
    await pumpShell(tester);
    Future<void> chord() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await settle(tester);
    }

    await chord();
    expect(find.byKey(const Key('task_panel')), findsOneWidget);
    expect(find.byKey(const Key('task_panel_empty')), findsOneWidget);
    await chord();
    expect(find.byKey(const Key('task_panel')), findsNothing);
    await chord();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byKey(const Key('task_panel')), findsNothing);
  });

  testWidgets(
    'thumbnails stay in Running until paused and Pause all is fixed',
    (tester) async {
      await pumpShell(tester);
      // Queue 3 thumbnails so at least 1 is queued while 2 are running (or all
      // queued/retrying): Pause all lives in the panel header and Thumbnails
      // never jumps into Queued unless paused/offline.
      final t1 = thumb('t1');
      final t2 = thumb('t2');
      thumb('t3');
      await settle(tester);
      thumbs.fail(t1.id, const TaskError('temp', retryable: true));
      thumbs.fail(t2.id, const TaskError('temp', retryable: true));
      await settle(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await settle(tester);
      expect(find.byKey(const Key('task_section_running')), findsOneWidget);
      expect(find.byKey(const Key('task_section_queued')), findsNothing);
      expect(find.byKey(const Key('task_panel_toggle_queue')), findsOneWidget);
      expect(find.text('Pause all'), findsOneWidget);

      await tester.tap(find.byKey(const Key('task_panel_toggle_queue')));
      await settle(tester);
      expect(find.byKey(const Key('task_section_running')), findsNothing);
      expect(find.byKey(const Key('task_section_queued')), findsOneWidget);
      expect(find.byKey(const Key('task_panel_toggle_queue')), findsOneWidget);
      expect(find.text('Resume all'), findsOneWidget);
    },
  );

  testWidgets('Needs attention Fix all retries retryable tasks', (
    tester,
  ) async {
    await pumpShell(tester);
    final dead = download('dead');
    final retryable = download('retryable');
    await settle(tester);
    downloads.fail(dead.id, const TaskError('gone', canRetry: false));
    downloads.fail(retryable.id, const TaskError('temporary'));
    await settle(tester);

    await openPanel(tester);
    expect(find.byKey(const Key('task_panel_fix_all')), findsOneWidget);
    await tester.tap(find.byKey(const Key('task_panel_fix_all')));
    await settle(tester);

    expect(dead.state, TaskState.failed);
    expect(retryable.state, anyOf(TaskState.queued, TaskState.running));
  });

  testWidgets(
    'task panel passes a11y guidelines, announces queue state, keeps focus, '
    'and avoids overflow at 2x text',
    (tester) async {
      final host = FakeHostPlatformBridge();
      final lib = FakeDriveLibraryService();
      final dl = FakeRunner('download');
      final th = FakeRunner('thumb');
      final memDb = sqlite3.openInMemory();
      runLibraryMigrations(memDb);
      final tc = TaskCentre(runners: [dl, th], store: TaskStore(memDb));
      final ctrl = GalleryController(
        libraryService: lib,
        hostBridge: host,
        mountController: FakeMountController(),
        taskCentre: tc,
      );
      addTearDown(() async {
        ctrl.dispose();
        tc.dispose();
        memDb.close();
        await lib.dispose();
        await host.dispose();
      });
      final handle = tester.ensureSemantics();
      try {
        TaskRecord addDl(String id) => tc.enqueue(
          'download',
          key: 'download:$id',
          cls: TaskClass.transfer,
          args: args(id),
        );
        final r = addDl('run');
        final f = addDl('fail');
        tc.enqueue(
          'thumb',
          key: 'thumb:t1',
          cls: TaskClass.maintenance,
          persistent: false,
        );
        await tester.pump();
        dl.fail(f.id, const TaskError('missing locally', canRetry: false));
        dl.fail(r.id, const TaskError('temporary'));
        addDl('run2');
        await tester.pump();

        for (final brightness in <Brightness>[
          Brightness.dark,
          Brightness.light,
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: DriveGlassTheme.build(
                brightness: brightness,
                accentColor: const Color(0xFF007AFF),
              ),
              home: Scaffold(
                body: Center(
                  child: TaskPanel(
                    controller: ctrl,
                    hostBridge: host,
                    onClose: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        }

        // Toggle queue via keyboard: focus stays on the control and a
        // discrete live-region announcement reports the transition.
        final toggle = find.byKey(const Key('task_panel_toggle_queue'));
        final toggleFocus = Focus.of(
          tester.element(
            find.descendant(of: toggle, matching: find.byType(GestureDetector)),
          ),
        );
        toggleFocus.requestFocus();
        await tester.pump();
        expect(toggleFocus.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(tc.queuePaused, isTrue);
        expect(toggleFocus.hasFocus, isTrue);
        expect(
          tester
              .getSemantics(
                find.byKey(const Key('task_panel_live_announcement')),
              )
              .label,
          'Queue paused',
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(tc.queuePaused, isFalse);
        expect(toggleFocus.hasFocus, isTrue);
        expect(
          tester
              .getSemantics(
                find.byKey(const Key('task_panel_live_announcement')),
              )
              .label,
          'Queue resumed',
        );

        tester.platformDispatcher.textScaleFactorTestValue = 2.0;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pump();
        expect(tester.takeException(), isNull);
      } finally {
        handle.dispose();
      }
    },
  );

  testWidgets('GlassModalScrim passes labeledTapTargetGuideline', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: DriveGlassTheme.build(
            brightness: Brightness.dark,
            accentColor: const Color(0xFF007AFF),
          ),
          home: Scaffold(
            body: GlassModalHost(
              modal: GlassModalScrim(
                semanticLabel: 'Tasks dialog',
                onDismiss: () {},
                child: const SizedBox(width: 200, height: 100),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    } finally {
      handle.dispose();
    }
  });
}
