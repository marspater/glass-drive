import 'dart:async';

import 'package:drive_glass/ui/commands/command_registry.dart';
import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/widgets/thumbnail_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late FakeMountController mount;
  late TaskCentre centre;
  late FakeFileOps ops;
  late FakeShareDrive drive;
  late GalleryController c;

  Future<void> start(
    WidgetTester tester, {
    FakeUploads? uploads,
    RcloneBackendSettings? initial,
  }) async {
    lib = FakeDriveLibraryService();
    host = FakeHostPlatformBridge();
    mount = FakeMountController(initialSettings: initial);
    centre = TaskCentre(runners: const []);
    ops = FakeFileOps();
    drive = FakeShareDrive();
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: mount,
      taskCentre: centre,
      createFileServices: () => (ops: ops, uploads: uploads, drive: drive),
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

  Iterable<String> toasts() => c.app.toasts.value.map((t) => t.message);

  testWidgets('a refused eject is never reported as ejected', (tester) async {
    await start(tester);
    // Mount state unknown: the status says unmounted, but carries the refusal.
    mount.unmountError = 'Could not verify mount status';
    await c.app.ejectMount();
    expect(toasts(), contains('Could not verify mount status'));
    expect(toasts(), isNot(contains('RcloneDrive ejected')));
  });

  testWidgets('BUG-03: apply, host change and eject run one at a time', (
    tester,
  ) async {
    await start(tester);
    final gate = mount.applyGate = Completer<void>();
    final apply = c.applyBackendSettingsAndRemount(
      c.backendSettings.copyWith(bwLimit: '50M'),
    );
    final hostChange = c.app.updateMountHost('nas.local');
    final eject = c.app.ejectMount();
    await tester.pump();
    expect(mount.appliedSettings, hasLength(1));
    expect(mount.unmountCalls, 0);

    gate.complete();
    await apply;
    await hostChange;
    await eject;
    expect(mount.appliedSettings, hasLength(2));
    // The host change loaded the settings the apply had just written.
    expect(mount.appliedSettings.last.bwLimit, '50M');
    expect(mount.appliedSettings.last.mountHost, 'nas.local');
    expect(mount.unmountCalls, 1);
    expect(c.backendSettings.bwLimit, '50M');
    expect(c.backendSettings.mountHost, 'nas.local');
  });

  testWidgets('BUG-03: updateMountHost keeps loaded settings and a slower '
      'load does not undo it', (tester) async {
    await start(tester);
    mount.settings = mount.settings.copyWith(bwLimit: '9M');
    final gate = mount.loadSettingsGate = Completer<void>();
    final slow = c.app.loadBackendSettings(); // captured before the change
    mount.loadSettingsGate = null;
    expect(await c.app.updateMountHost('nas.local'), isTrue);
    expect(mount.appliedSettings.last.bwLimit, '9M');
    gate.complete();
    await slow;
    expect(c.backendSettings.mountHost, 'nas.local');
    expect(c.backendSettings.bwLimit, '9M');
  });

  testWidgets('BUG-03: a failing keeper check trashes nothing and reports', (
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
    drive.getError = StateError('network down');
    await c.trashConfirmedDuplicates(<String>[copy.id]);
    expect(ops.calls.where((x) => x.startsWith('trash')), isEmpty);
    expect(toasts(), contains(contains('network down')));
    expect(c.app.duplicateTrashProgress.value, isNull);
  });

  testWidgets('BUG-04: a full thumbnail cache clear forgets landed thumbs', (
    tester,
  ) async {
    await start(tester);
    ThumbnailImage.thumbnailLanded(
      thumbsDirPath: lib.thumbsDirPath,
      videoId: 'vid_landed',
    );
    expect(ThumbnailImage.hasLanded('vid_landed'), isTrue);
    await c.app.clearThumbnailCache(orphanedOnly: true);
    expect(ThumbnailImage.hasLanded('vid_landed'), isTrue);
    await c.app.clearThumbnailCache();
    expect(lib.clearThumbnailCacheCalls, 2);
    expect(ThumbnailImage.hasLanded('vid_landed'), isFalse);
  });

  group('Drive identity while file services are live', () {
    const refused = 'Live account changes are not supported';

    testWidgets('Reset keeps the remote and rclone.conf, resets the rest', (
      tester,
    ) async {
      await start(
        tester,
        initial: RcloneBackendSettings.defaults().copyWith(
          remoteName: 'work',
          rcloneConfigPath: '/tmp/work.conf',
          bwLimit: '9M',
        ),
      );
      final reset = await c.resetBackendSettingsToDefaults();
      expect(reset, isNotNull);
      expect(c.backendSettings.remoteName, 'work');
      expect(c.backendSettings.rcloneConfigPath, '/tmp/work.conf');
      expect(
        c.backendSettings.bwLimit,
        RcloneBackendSettings.defaults().bwLimit,
      );
      // What reached disk agrees, so the next load is not a switch.
      await c.app.loadBackendSettings();
      expect(toasts(), isNot(contains(contains(refused))));
      expect(c.backendSettings.remoteName, 'work');
    });

    testWidgets('a load that names another remote is refused', (tester) async {
      await start(tester);
      final original = c.backendSettings;
      mount.settings = mount.settings.copyWith(remoteName: 'other');
      await c.app.loadBackendSettings();
      expect(c.backendSettings.remoteName, original.remoteName);
      expect(toasts(), contains(contains(refused)));
    });

    testWidgets('a host change over another remote applies nothing', (
      tester,
    ) async {
      await start(tester);
      mount.settings = mount.settings.copyWith(
        rcloneConfigPath: '/tmp/other.conf',
      );
      expect(await c.app.updateMountHost('nas.local'), isFalse);
      expect(mount.appliedSettings, isEmpty);
      expect(toasts(), contains(contains(refused)));
    });
  });

  group('Choose Image picker errors', () {
    const channel = MethodChannel('drive_glass/host_bridge');

    void answer(WidgetTester tester, Future<Object?> Function() reply) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method != 'chooseImage') return null;
        return reply();
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
    }

    testWidgets('an unreadable image is reported', (tester) async {
      await start(tester);
      answer(
        tester,
        () async => throw PlatformException(
          code: 'unreadable_image',
          message: 'Could not read broken.heic',
        ),
      );
      expect(await c.pickCustomThumbnailImage(), isNull);
      expect(toasts(), contains('Could not read broken.heic'));
    });

    testWidgets('cancel stays silent', (tester) async {
      await start(tester);
      final before = toasts().length;
      answer(tester, () async => null);
      expect(await c.pickCustomThumbnailImage(), isNull);
      expect(toasts().length, before);
    });
  });

  testWidgets('BUG-09: Paste Files is disabled while uploads are refused', (
    tester,
  ) async {
    final uploads = FakeUploads()..refusalText = 'The drive is read-only';
    await start(tester, uploads: uploads);
    final registry = CommandRegistry(
      controller: c,
      onFocusSearch: () {},
      isEditingText: () => false,
      hostBridge: host,
    );
    AppCommand paste() =>
        registry.getCommands().firstWhere((x) => x.id == 'edit.pasteFiles');
    expect(paste().enabled, isFalse);
    expect(paste().execute, isNull);

    uploads.refusalText = null;
    expect(paste().enabled, isTrue);
    expect(paste().execute, isNotNull);
  });
}
