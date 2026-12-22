@TestOn('mac-os')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/macos_mount_controller.dart';
import 'package:drive_glass/core/platform/network_path.dart';
import 'package:drive_glass/core/platform/power_source.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/app_bootstrap.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _Power extends PowerSource {
  final calls = <bool>[];
  @override
  void setWindowActive(bool active) => calls.add(active);
}

class _Net extends NetworkPathSource {
  final calls = <bool>[];
  @override
  void setWindowActive(bool active) => calls.add(active);
}

class _Hang implements TaskRunner {
  @override
  String get kind => 'download';
  @override
  Future<void> run(TaskRecord t, TaskContext ctx) => Completer<void>().future;
  @override
  Future<void> cancel(TaskRecord t) async {}
  @override
  Future<TaskState> reattach(TaskRecord t) async => TaskState.queued;
}

void main() {
  group('mount check matches the whole path', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('mount_chk'));
    tearDown(() => home.deleteSync(recursive: true));

    test('script greps end the path with the mount-type parenthesis', () {
      final ctl = MacosMountController(homeDir: home.path);
      final script = ctl.renderMountScript(
        RcloneBackendSettings.defaults(homeDir: home.path),
      );
      expect(script, isNot(contains(r'" on ${MOUNT_DIR} "')));
      expect(
        RegExp(r'grep -Fq " on \$\{MOUNT_DIR\} \("').allMatches(script).length,
        3,
      );
    });

    test('grep -F in the script does not match a sibling folder', () async {
      const mount = '/Users/x/Drive Archive (smbfs, nodev)';
      final r = await Process.run('/bin/zsh', [
        '-c',
        r'MOUNT_DIR=/Users/x/Drive; print -r -- "$1" | grep -Fq " on ${MOUNT_DIR} ("',
        'z',
        'srv on $mount',
      ]);
      expect(r.exitCode, 1);
    });
  });

  group('window activity gate', () {
    late ValueNotifier<bool> active;
    late TaskCentre tasks;
    late _Power power;
    late _Net net;
    late VoidCallback unwire;

    setUp(() {
      active = ValueNotifier(true);
      tasks = TaskCentre(runners: [_Hang()]);
      power = _Power();
      net = _Net();
      unwire = AppBootstrap.wirePollGate(
        windowActive: active,
        tasks: tasks,
        power: power,
        netPath: net,
      );
    });
    tearDown(() {
      unwire();
      tasks.dispose();
    });

    test('hidden window pauses both pollers', () {
      active.value = false;
      expect(power.calls.last, isFalse);
      expect(net.calls.last, isFalse);
      active.value = true;
      expect(net.calls.last, isTrue);
    });

    test('a live transfer keeps the network poll on while hidden', () {
      tasks.enqueue(
        'download',
        key: 'k',
        cls: TaskClass.interactive,
        persistent: false,
      );
      active.value = false;
      expect(power.calls.last, isFalse);
      expect(net.calls.last, isTrue);
    });

    test('unwire stops following the window', () {
      unwire();
      final n = power.calls.length;
      active.value = false;
      expect(power.calls.length, n);
    });

    test('background work assertion follows active non-paused tasks', () {
      final calls = <bool>[];
      final unwireWork = AppBootstrap.wirePollGate(
        windowActive: active,
        tasks: tasks,
        setBackgroundWorkActive: calls.add,
      );
      expect(calls.last, isFalse);

      // Metadata cap is 1: t1 runs, t2 stays queued so pause(t2) settles at once.
      tasks.enqueue(
        'download',
        key: 'bg1',
        cls: TaskClass.metadata,
        persistent: false,
      );
      final t2 = tasks.enqueue(
        'download',
        key: 'bg2',
        cls: TaskClass.metadata,
        persistent: false,
      );
      active.value = false;
      expect(calls.last, isTrue);

      tasks.pauseQueue();
      expect(calls.last, isTrue); // t1 is still running
      tasks.resumeQueue();
      expect(calls.last, isTrue);

      expect(tasks.pause(t2.id), isTrue);
      expect(t2.state, TaskState.paused);
      expect(calls.last, isTrue); // t1 is still active
      final callsBeforeNoop = calls.length;
      active.value = true;
      expect(calls.length, callsBeforeNoop); // unchanged active state deduped

      unwireWork();
      expect(calls.last, isFalse);
    });
  });

  group('mount reliability budgets and fast status', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('mount_fast'));
    tearDown(() => home.deleteSync(recursive: true));

    test(
      'startBudget, respawnDelay, and disk metrics TTL use bumped values',
      () {
        expect(MacosMountController.startBudget, const Duration(seconds: 45));
        expect(MacosMountController.respawnDelay, const Duration(seconds: 16));
        expect(
          MacosMountController.diskMetricsCacheTtl,
          const Duration(seconds: 60),
        );
      },
    );

    test('applySettingsAndRemount and startOrRestartMount skip du, df, and listremotes when uncached', () async {
      final base = RcloneBackendSettings.defaults(homeDir: home.path)
          .copyWith(enableRc: false);
      Directory(p.join(home.path, 'Library', 'Caches', 'rclone', 'vfs'))
          .createSync(recursive: true);
      final rcloneConf = File(p.join(home.path, 'empty.conf'))
        ..writeAsStringSync('');
      final duLog = File(p.join(home.path, 'du.log'));
      final dfLog = File(p.join(home.path, 'df.log'));
      final rcloneLog = File(p.join(home.path, 'rclone.log'));

      final fakeMount = File(p.join(home.path, 'fake-mount'))
        ..writeAsStringSync('#!/bin/sh\necho "x on ${base.mountDir} (nfs)"\n');
      final fakeLaunchctl = File(p.join(home.path, 'fake-launchctl'))
        ..writeAsStringSync(
          '#!/bin/sh\n[ "\$1" = print ] && echo "state = running"\nexit 0\n',
        );
      final fakeDu = File(p.join(home.path, 'fake-du'))
        ..writeAsStringSync(
          '#!/bin/sh\necho hit >> "${duLog.path}"\necho "12\t\$2"\n',
        );
      final fakeDf = File(p.join(home.path, 'fake-df'))
        ..writeAsStringSync(
          '#!/bin/sh\necho hit >> "${dfLog.path}"\n'
          'echo "Filesystem 1024-blocks Used Available Capacity Mounted on"\n'
          'echo "/dev/disk1 1000 500 250 50% /"\n',
        );
      final fakeRclone = File(p.join(home.path, 'fake-rclone'))
        ..writeAsStringSync(
          '#!/bin/sh\necho hit >> "${rcloneLog.path}"\necho "gdrive:"\n',
        );
      await Process.run('/bin/chmod', <String>[
        '0755',
        fakeMount.path,
        fakeLaunchctl.path,
        fakeDu.path,
        fakeDf.path,
        fakeRclone.path,
      ]);

      final ctl = MacosMountController(
        homeDir: home.path,
        mountBinary: fakeMount.path,
        launchctlBinary: fakeLaunchctl.path,
        dfBinary: fakeDf.path,
        duBinary: fakeDu.path,
      );
      final settings = base.copyWith(
        rcloneBinaryPath: fakeRclone.path,
        rcloneConfigPath: rcloneConf.path,
      );
      File(ctl.launchAgentPlistPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('<plist/>');
      File(ctl.mountScriptPath)
        ..createSync(recursive: true)
        ..writeAsStringSync(ctl.renderMountScript(settings));
      File(ctl.settingsFilePath)
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(settings.toJson()));

      final apply = await ctl.applySettingsAndRemount(
        settings.copyWith(bwLimit: '4M'),
      );
      expect(apply.success, isTrue);
      expect(apply.status.vfsCacheBytes, 0);
      expect(apply.status.freeDiskBytes, 0);
      expect(apply.status.availableRemotes, isEmpty);

      final restarted = await ctl.startOrRestartMount();
      expect(restarted.mounted, isTrue);
      expect(restarted.vfsCacheBytes, 0);
      expect(restarted.freeDiskBytes, 0);
      expect(restarted.availableRemotes, isEmpty);

      expect(duLog.existsSync(), isFalse);
      expect(dfLog.existsSync(), isFalse);
      expect(rcloneLog.existsSync(), isFalse);
    });
  });
}
