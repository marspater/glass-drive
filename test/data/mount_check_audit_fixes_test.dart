@TestOn('mac-os')
library;

import 'dart:async';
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
}
