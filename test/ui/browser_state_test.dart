import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tasks/fakes.dart';
import 'fakes.dart';

void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late FakeRunner downloads;
  late TaskCentre centre;
  late GalleryController c;

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  setUp(() async {
    lib = FakeDriveLibraryService();
    host = FakeHostPlatformBridge();
    downloads = FakeRunner('download');
    centre = TaskCentre(runners: [downloads]);
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
    );
    await c.initialize();
    await settle();
  });

  tearDown(() async {
    c.dispose();
    centre.dispose();
    await lib.dispose();
    await host.dispose();
  });

  test('two browsers keep their own selection, query and scroll', () async {
    final first = c.browser;
    c.selectItem('vid_root_4k');
    first.scrollOffsets['myDrive:'] = 120;

    final second = c.app.openBrowser();
    await settle();
    expect(c.browser, same(second));
    expect(c.app.browsers, <BrowserState>[first, second]);
    expect(c.selection.isEmpty, isTrue);
    c.navigateToFolder('folder_trips');
    await settle();
    c.selectItem('vid_trips_main');
    c.setViewMode(GalleryViewMode.list);

    expect(second.query.folderId, 'folder_trips');
    expect(first.query.folderId, '');
    expect(first.selectedIds, <String>['vid_root_4k']);
    expect(first.viewMode, GalleryViewMode.grid);
    expect(second.scrollOffsets, isEmpty);

    c.app.activate(first);
    expect(c.selectedIds, <String>['vid_root_4k']);
    expect(c.videos.map((f) => f.id), contains('vid_root_4k'));

    c.app.closeBrowser(first);
    expect(c.browser, same(second));
    expect(c.selectedIds, <String>['vid_trips_main']);
    c.app.closeBrowser(second); // the last browser stays open
    expect(c.app.browsers, <BrowserState>[second]);
  });

  test('sync requeries the active browser and marks others stale', () async {
    final first = c.browser;
    final second = c.app.openBrowser();
    await settle();
    c.navigateToFolder('folder_trips');
    await settle();

    final before = lib.recordedQueries.length;
    await c.refreshAllAfterSync();
    expect(lib.recordedQueries.length, before + 1);
    expect(lib.recordedQueries.last.folderId, 'folder_trips');
    expect(first.stale, isTrue);
    expect(second.stale, isFalse);

    c.app.activate(first);
    await settle();
    expect(lib.recordedQueries.length, before + 2);
    expect(lib.recordedQueries.last.folderId, '');
    expect(first.stale, isFalse);
  });

  test('the window title follows the active browser', () async {
    final first = c.browser;
    expect(host.windowTitles.last, 'Glass Drive — My Drive');
    final second = c.app.openBrowser();
    await settle();
    c.navigateToFolder('folder_trips');
    await settle();
    expect(host.windowTitles.last, 'Glass Drive — Trips');

    // A background browser's query leaves the title alone.
    unawaited(first.requery());
    await settle();
    expect(host.windowTitles.last, 'Glass Drive — Trips');

    c.app.activate(first);
    expect(host.windowTitles.last, 'Glass Drive — My Drive');
    c.app.activate(second);
    expect(host.windowTitles.last, 'Glass Drive — Trips');
  });

  test('byte progress ticks skip the facade but reach transferTicks', () async {
    late TaskContext ctx;
    final started = Completer<void>();
    final finish = Completer<void>();
    downloads.body = (t, context) {
      ctx = context;
      started.complete();
      return finish.future;
    };
    centre.enqueue(
      'download',
      key: 'download:a',
      cls: TaskClass.transfer,
      args: <String, Object?>{'fileId': 'a', 'name': 'a.mov', 'size': 10},
    );
    await started.future;
    await settle();
    expect(c.showHud, isTrue);

    var coarse = 0;
    var ticks = 0;
    void onCoarse() => coarse++;
    void onTick() => ticks++;
    c.addListener(onCoarse);
    c.app.transferTicks.addListener(onTick);
    ctx.progress(0.25);
    ctx.progress(0.5);
    await Future<void>.delayed(
      TaskCentre.progressCoalesce + const Duration(milliseconds: 20),
    );
    expect(ticks, 1);
    expect(coarse, 0);

    finish.complete();
    await settle();
    expect(coarse, greaterThan(0)); // the row left: the HUD hides
    expect(c.showHud, isFalse);
    c.removeListener(onCoarse);
    c.app.transferTicks.removeListener(onTick);
  });

  test('a burst of scroll saves writes the tabs session once', () async {
    final before = lib.savedTabsSessionCalls.length;
    final b = c.browser;
    for (var i = 1; i <= 20; i++) {
      b.saveActiveScrollOffset(i * 10.0);
    }
    expect(lib.savedTabsSessionCalls.length, before);
    // A scroll settles before it writes: the pauses inside one fling are not
    // places to persist (see tabs_session_write_coalescing_test.dart).
    await Future<void>.delayed(const Duration(milliseconds: 2200));
    expect(lib.savedTabsSessionCalls.length, before + 1);
  });

  test('a pending or failed navigation never exposes the old items', () async {
    final browser = c.browser;

    Future<void> expectHidden(
      LibraryScope from,
      void Function() navigate,
    ) async {
      browser.selectScope(from);
      await settle();
      expect(browser.videos, isNotEmpty);

      final gate = lib.queryGate = Completer<void>();
      navigate();
      c.selection.selectAll();
      expect(browser.selectedIds, isEmpty);

      gate.completeError(StateError('offline'));
      await settle();
      expect(browser.loadError, isNotNull);
      expect(browser.selectedIds, isEmpty);
      expect(browser.videos, isEmpty);

      // Going back reloads: it must not pass for an empty, settled view.
      final back = lib.queryGate = Completer<void>();
      browser.goBack();
      expect(browser.isLoadingVideos, isTrue);
      expect(browser.resultViewKey, isNot(browser.viewKey));
      back.complete();
      await settle();
      lib.queryGate = null;
    }

    await expectHidden(
      LibraryScope.myDrive,
      () => browser.navigateToFolder('folder_trips'),
    );
    // The Type chip leaves Videos without going through navigation.
    await expectHidden(
      LibraryScope.allVideos,
      () => browser.setKindFilter(FileKindFilter.images),
    );
  });

  test('leaving Videos by the Type chip drops the selection at once', () async {
    final browser = c.browser;
    browser.selectScope(LibraryScope.allVideos);
    await settle();
    c.selectItem(browser.videos.first.id);
    final gate = lib.queryGate = Completer<void>();
    browser.setKindFilter(FileKindFilter.images);
    expect(browser.selectedFiles, isEmpty);
    expect(browser.selectedVideo, isNull);
    gate.complete();
    await settle();
  });

  test(
    'going back before the next folder answers keeps items usable',
    () async {
      final browser = c.browser;
      final gate = lib.queryGate = Completer<void>();
      browser.navigateToFolder('folder_trips');
      browser.goBack();
      c.selection.selectAll();
      expect(browser.selectedIds, isNotEmpty);
      gate.complete();
      await settle();
    },
  );
}
