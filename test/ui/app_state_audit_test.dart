import 'dart:async';
import 'dart:io';

import 'package:drive_glass/ui/commands/command_registry.dart';
import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/core/models/smart_folder_rules.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/widgets/main_pane_header.dart'
    show HeaderModifiedFilter;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../tasks/fakes.dart' show FakeRunner;
import 'fakes.dart';

void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late FakeMountController mount;
  late TaskCentre centre;
  late FakeFileOps ops;
  late FakeShareDrive drive;
  late GalleryController c;
  var picked = <String>['/tmp/clip.mov'];

  /// A controller with file services, no shell. [setup] runs before init.
  Future<void> start(
    WidgetTester tester, {
    void Function()? setup,
    List<TaskRunner> runners = const <TaskRunner>[],
  }) async {
    lib = FakeDriveLibraryService();
    host = FakeHostPlatformBridge();
    mount = FakeMountController();
    centre = TaskCentre(runners: runners);
    ops = FakeFileOps();
    drive = FakeShareDrive();
    picked = <String>['/tmp/clip.mov'];
    setup?.call();
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: mount,
      taskCentre: centre,
      createFileServices: () =>
          (ops: ops, uploads: FakeUploads(), drive: drive),
      chooseUploadItems: () async => picked,
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    await c.initialize();
    await tester.pump();
  }

  testWidgets('S-03: a reopened tab drops its date filter; Any always clears', (
    tester,
  ) async {
    await start(tester);
    c.newTab();
    c.setModifiedFilter(HeaderModifiedFilter.today);
    c.setAddedFilter(HeaderModifiedFilter.last7);
    await tester.pump();
    expect(c.query.modifiedAfter, isNotNull);
    expect(c.query.addedAfter, isNotNull);
    c.closeTab(c.activeTabIndex);
    c.reopenClosedTab();
    await tester.pump();
    expect(c.modifiedFilter, HeaderModifiedFilter.any);
    expect(c.query.modifiedAfter, isNull);
    expect(c.addedFilter, HeaderModifiedFilter.any);
    expect(c.query.addedAfter, isNull);

    final b = BrowserState(
      c.app,
      id: 'tab_x',
      initialQuery: FileQuery(modifiedAfter: DateTime(2026)),
    );
    addTearDown(b.dispose);
    b.setModifiedFilter(HeaderModifiedFilter.any);
    expect(b.query.modifiedAfter, isNull);
  });

  testWidgets('a smart folder has no target folder for uploads and pastes', (
    tester,
  ) async {
    await start(tester);
    expect(c.currentFolderId, isNotNull);
    final saved = await c.saveSmartFolder(
      const SmartFolder(name: 'Clips', rules: SmartFolderGroup()),
    );
    c.selectSmartFolder(saved!);
    await tester.pump();
    expect(c.currentFolderId, isNull);
  });

  testWidgets('a new tab keeps the card width and view mode in use', (
    tester,
  ) async {
    await start(tester);
    c.setCardMinWidth(300);
    c.newTab();
    await tester.pump();
    expect(c.browser.cardMinWidth.value, 300);
  });

  testWidgets('S-02: panel and card resizes are saved once, debounced', (
    tester,
  ) async {
    await start(tester);
    final before = lib.savedUiPreferencesCalls.length;
    for (var w = 300.0; w < 340; w += 4) {
      c.setSidebarWidth(w);
    }
    c.setCardMinWidth(280);
    expect(lib.savedUiPreferencesCalls.length, before);
    await tester.pump(const Duration(milliseconds: 500));
    expect(lib.savedUiPreferencesCalls.length, before + 1);
    expect(lib.savedUiPreferencesCalls.last.sidebarWidth, 336);
    expect(lib.savedUiPreferencesCalls.last.cardMinWidth, 280);

    c.setPreviewPanelWidth(400);
    c.app.flushViewPrefs();
    expect(lib.savedUiPreferencesCalls.length, before + 2);
    expect(lib.savedUiPreferencesCalls.last.previewPanelWidth, 400);
  });

  testWidgets('S-06: a failed init keeps its banner and still attaches '
      'file services', (tester) async {
    await start(tester, setup: () => lib.failInitialize = StateError('locked'));
    expect(c.loadError, contains('locked'));
    expect(c.fileOps, isNotNull);
    await c.browser.requery();
    expect(c.loadError, contains('locked'));
  });

  testWidgets('S-07: a failing play shows a toast', (tester) async {
    await start(tester);
    mount.ensureMountedError = StateError('mount helper crashed');
    await c.playVideo(c.videos.firstWhere((v) => v.inMyDrive));
    expect(
      c.app.toasts.value.map((t) => t.message),
      contains(contains('mount helper crashed')),
    );
  });

  testWidgets('S-07b: play launches before a slow mount status collection', (
    tester,
  ) async {
    final gate = Completer<void>();
    await start(tester, setup: () => mount = _GatedStatusMount(gate));
    (mount as _GatedStatusMount).armed = true;
    final play = c.playVideo(c.videos.firstWhere((v) => v.inMyDrive));
    await tester.pump(const Duration(milliseconds: 50));
    expect(host.openedInPlayerCalls, isNotEmpty);
    gate.complete();
    await play;
  });

  testWidgets('S-08: overlapping post-sync refreshes coalesce', (tester) async {
    await start(tester);
    final before = lib.refreshDriveQuotaCalls;
    await Future.wait(<Future<void>>[
      c.refreshAllAfterSync(),
      c.refreshAllAfterSync(),
      c.refreshAllAfterSync(),
    ]);
    expect(lib.refreshDriveQuotaCalls - before, 2);
    final all = lib.getDriveQuotaCalls;
    await c.app.refreshAllAfterSync(forceQuota: false);
    expect(lib.getDriveQuotaCalls, all + 1);
    expect(lib.refreshDriveQuotaCalls - before, 2);
  });

  testWidgets('S-14: a finished upload is not announced as a download', (
    tester,
  ) async {
    await start(
      tester,
      runners: <TaskRunner>[
        FakeRunner(TransferRunner.uploadKind, (t, ctx) async {}),
      ],
    );
    c.app.didChangeAppLifecycleState(AppLifecycleState.paused);
    centre.enqueue(
      TransferRunner.uploadKind,
      key: 'upload:root/clip.mov',
      cls: TaskClass.transfer,
      args: <String, Object?>{'name': 'clip.mov'},
      persistent: false,
    );
    await tester.pump();
    await tester.pump();
    final titles = host.sentNotifications.map((n) => n.title).toList();
    expect(titles, isNot(contains('Download Complete')));
    expect(titles, contains('Upload Complete'));
  });

  testWidgets('live file services reject a different Drive identity', (
    tester,
  ) async {
    await start(tester);
    final original = c.backendSettings;
    final next = original.copyWith(remoteName: 'another-account');
    expect(await c.applyBackendSettingsAndRemount(next), isNull);
    expect(c.backendSettings.remoteName, original.remoteName);
    expect(
      c.app.toasts.value.map((t) => t.message),
      contains(contains('Live account changes are not supported')),
    );
    final config = original.copyWith(
      rcloneConfigPath: '/tmp/other-rclone.conf',
    );
    expect(await c.applyBackendSettingsAndRemount(config), isNull);
    expect(c.backendSettings.rcloneConfigPath, original.rcloneConfigPath);
  });

  testWidgets('S-12: a slow settings load does not undo an Apply', (
    tester,
  ) async {
    await start(tester);
    final gate = mount.loadSettingsGate = Completer<void>();
    final slow = c.app.loadBackendSettings();
    final next = c.backendSettings.copyWith(bwLimit: '50M');
    await c.applyBackendSettingsAndRemount(next);
    expect(c.backendSettings.bwLimit, '50M');
    gate.complete();
    await slow;
    expect(c.backendSettings.bwLimit, '50M');
  });

  testWidgets('S-15: history is capped and view prefs reach every tab', (
    tester,
  ) async {
    await start(tester);
    for (var i = 0; i < 60; i++) {
      c.navigateToFolder(i.isEven ? 'folder_trips' : 'folder_studio');
    }
    await tester.pump();
    expect(c.browser.backStack.length, BrowserState.maxHistory);

    c.newTab();
    await lib.saveViewPrefs(<String, Object?>{'viewMode': 'list'});
    await c.app.loadViewPrefs();
    for (final b in c.app.browsers) {
      expect(b.viewMode, GalleryViewMode.list);
    }
  });

  testWidgets('T-12: duplicates whose keeper left Drive are not trashed', (
    tester,
  ) async {
    await start(tester);
    final keeper = c.videos[0];
    final copy = c.videos[1];
    lib.duplicateScanOverride = DuplicateScanResult(
      groups: <DuplicateGroup>[
        DuplicateGroup(
          id: 'g1',
          confidence: DuplicateConfidence.confirmedIdentical,
          files: <DriveFile>[keeper, copy],
          recommendedKeeperId: keeper.id,
          keeperReason: 'Oldest',
          reclaimableBytes: copy.size,
          matchReason: 'MD5',
          checksumVerified: true,
        ),
      ],
      totalReclaimableBytes: copy.size,
      scannedFiles: 2,
      elapsedMs: 1,
    );
    drive.items[keeper.id] = null; // gone from Drive since the last sync
    await c.trashConfirmedDuplicates(<String>[copy.id]);
    expect(ops.calls.where((x) => x.startsWith('trash')), isEmpty);

    drive.items.remove(keeper.id);
    await c.trashConfirmedDuplicates(<String>[copy.id]);
    expect(ops.calls.last, 'trash ${copy.id}');
  });

  testWidgets('F-07: Choose Image takes only a JPEG or PNG under 20 MB', (
    tester,
  ) async {
    await start(tester);
    expect(await tester.runAsync(c.pickCustomThumbnailImage), isNull);
    expect(
      c.app.toasts.value.map((t) => t.message),
      contains('Choose a JPEG, PNG or HEIC image under 20 MB'),
    );

    final dir = Directory.systemTemp.createTempSync('gd_thumb_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final png = File('${dir.path}/frame.png')..writeAsBytesSync(<int>[1, 2]);
    final big = File('${dir.path}/huge.jpg')
      ..writeAsBytesSync(List<int>.filled(21 * 1024 * 1024, 0));
    picked = <String>[png.path, big.path];
    expect(await tester.runAsync(c.pickCustomThumbnailImage), png.path);
    picked = <String>[big.path];
    expect(await tester.runAsync(c.pickCustomThumbnailImage), isNull);
  });

  testWidgets('V-02: grid lists are cached; a count-only selection change '
      'does not rebuild the menus', (tester) async {
    await start(tester);
    final b = c.browser;
    final mixed = b.mixedItems;
    expect(identical(b.mixedItems, mixed), isTrue);
    c.setSort(VideoSort.nameDesc);
    await tester.pump();
    expect(identical(b.mixedItems, mixed), isFalse);

    final registry = CommandRegistry(
      controller: c,
      onFocusSearch: () {},
      isEditingText: () => false,
      hostBridge: host,
    );
    c.selectItem('vid_root_4k');
    registry.getPlatformMenus();
    final builds = registry.menuBuildCount;
    c.selection.rubberBand(<String>['folder_trips', 'vid_root_4k']);
    expect(c.selection.length, 2);
    expect(b.selectedFileCount, 1);
    registry.getPlatformMenus();
    expect(registry.menuBuildCount, builds);
  });
}

/// A mount whose status collection hangs until [gate] completes.
class _GatedStatusMount extends FakeMountController {
  _GatedStatusMount(this.gate)
    : super(
        initialStatus: const MountStatus(
          mounted: false,
          mountDir: '/tmp/m',
          mountHost: 'h',
          vfsCacheBytes: 0,
          vfsCachePolicy: '',
          launchAgentLoaded: false,
        ),
      );
  final Completer<void> gate;
  bool armed = false;
  @override
  Future<MountStatus> getStatus() async {
    if (armed) await gate.future;
    return status;
  }
}
