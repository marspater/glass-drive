// The mount script is zsh for macOS launchd; its checks run /bin/zsh.
@TestOn('mac-os')
library;

import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/macos_mount_controller.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _Rig = ({MacosMountController c, RcloneBackendSettings s, File marker});

/// An unmounted mount whose LaunchAgent is a fake launchctl that records its
/// call in `marker`, sleeps [launchctlPause] and fails.
Future<_Rig> _rig(Directory home, {String launchctlPause = ''}) async {
  final base = RcloneBackendSettings.defaults(homeDir: home.path)
      .copyWith(enableRc: false);
  final fakeMount = File('${home.path}/fake-mount')
    ..writeAsStringSync('#!/bin/sh\n'); // unmounted: apply restarts
  final fakeRclone = File('${home.path}/rclone')..writeAsStringSync('');
  final marker = File('${home.path}/launchctl-called');
  final fakeLaunchctl = File('${home.path}/launchctl')
    ..writeAsStringSync(
      '#!/bin/sh\ntouch "${marker.path}"\n${launchctlPause}exit 1\n',
    );
  await Process.run('/bin/chmod', ['0755', fakeMount.path, fakeLaunchctl.path]);
  final c = MacosMountController(
    homeDir: home.path,
    mountBinary: fakeMount.path,
    launchctlBinary: fakeLaunchctl.path,
  );
  final s = base.copyWith(rcloneBinaryPath: fakeRclone.path);
  File(c.mountScriptPath)
    ..createSync(recursive: true)
    ..writeAsStringSync(c.renderMountScript(s));
  File(c.launchAgentPlistPath)
    ..createSync(recursive: true)
    ..writeAsStringSync('');
  return (c: c, s: s, marker: marker);
}

void main() {
  late Directory home;

  setUp(() => home = Directory.systemTemp.createTempSync('before_remount'));
  tearDown(() => home.deleteSync(recursive: true));

  test(
    'apply waits for beforeRemount before it touches the LaunchAgent',
    () async {
      final (:c, :s, :marker) = await _rig(home);

      final gate = Completer<void>();
      var entered = false;
      final apply = c.applySettingsAndRemount(
        s.copyWith(bwLimit: '5M'),
        beforeRemount: () async {
          entered = true;
          await gate.future;
        },
      );
      // Wait for the pause itself, not for a fixed slice of wall clock: under
      // a full suite the apply path can take longer than any such slice.
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!entered && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(entered, isTrue, reason: 'the pause was never entered');
      expect(marker.existsSync(), isFalse, reason: 'still waiting on the stop');

      gate.complete();
      await apply;
      expect(marker.existsSync(), isTrue);
    },
  );

  test('a caller joining mid-restart gets its result only after its own '
      'beforeRemount', () async {
    // Slow enough for a second caller to join after the restart began.
    final (:c, :s, :marker) = await _rig(home, launchctlPause: 'sleep 0.3\n');

    final next = s.copyWith(bwLimit: '5M');
    final first = c.applySettingsAndRemount(next, beforeRemount: () async {});
    while (!marker.existsSync()) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    final gate = Completer<void>();
    var joinerDone = false;
    final joiner = c.applySettingsAndRemount(
      next,
      beforeRemount: () => gate.future,
    )..then((_) => joinerDone = true).ignore();
    await first;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(joinerDone, isFalse, reason: 'its pause has not finished');

    gate.complete();
    expect(await joiner, same(await first));
  });
}
