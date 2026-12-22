import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/platform/network_path.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/network_watch.dart';
import 'package:drive_glass/core/platform/rclone_rc_client.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tasks/fakes.dart';

const NetworkPath _wifi = (reachable: true, interfaces: ['en0']);
const _revoked = 'invalid_grant: revoked';
const NetworkPath _vpn = (reachable: true, interfaces: ['utun4', 'en0']);

final _t0 = DateTime.utc(2026);
final _dialError = RcException(500, 'dial tcp 142.250.0.1:443: i/o timeout');

/// Runs [body] on a fake clock with a watch on a fake path stream, a probe
/// that answers from [results] (null is success, a Completer hangs), and a
/// centre whose transfers report [bytes].
void _withWatch(
  void Function(
    FakeAsync async,
    NetworkWatch watch,
    TaskCentre centre,
    FakeRunner runner,
    StreamController<NetworkPath> paths,
    List<Object?> results,
    List<Duration> probes,
    Map<int, int> bytes,
  )
  body, {
  Future<void> Function()? refreshToken,
}) {
  fakeAsync((async) {
    final runner = FakeRunner();
    DateTime now() => _t0.add(async.elapsed);
    final centre = TaskCentre(
      runners: [runner],
      now: now,
      random: SeqRandom([0.5]),
    );
    final paths = StreamController<NetworkPath>();
    final results = <Object?>[];
    final probes = <Duration>[];
    final bytes = <int, int>{};
    final watch = NetworkWatch(
      paths: paths.stream,
      probe: () async {
        probes.add(async.elapsed);
        final r = results.isEmpty ? null : results.removeAt(0);
        if (r is Completer<void>) return r.future;
        if (r != null) throw r;
      },
      tasks: centre,
      progressOf: (id) {
        final b = bytes[id];
        return b == null
            ? null
            : (bytes: b, total: 100, speed: 0.0, etaSeconds: null)
                  as TransferProgress;
      },
      refreshToken: refreshToken,
      random: SeqRandom([0.5]),
      now: now,
    );
    paths.add(_wifi); // launch state: no probe
    async.flushMicrotasks();
    body(async, watch, centre, runner, paths, results, probes, bytes);
    watch.dispose();
    centre.dispose();
    unawaited(paths.close());
  });
}

void main() {
  test('a path change probes at once; offline only once the probe fails', () {
    _withWatch((async, watch, centre, runner, paths, results, probes, _) {
      expect(probes, isEmpty);
      final hang = Completer<void>();
      results.add(hang);
      paths.add(_vpn);
      async.elapse(Duration.zero);
      expect(probes, [Duration.zero]);
      expect(watch.state, NetworkState.checking);
      expect(centre.offline, isFalse); // not confirmed yet

      // The probe times out after 10 s: that is a transport failure.
      async.elapse(NetworkWatch.probeTimeout);
      expect(watch.state, NetworkState.offline);
      expect(centre.offline, isTrue);
    });
  });

  test('re-probes at 5, 10, 20, 40, 60, 60 s; a path change resets that and '
      'probes at once; success resumes', () {
    _withWatch((async, watch, centre, runner, paths, results, probes, _) {
      results.addAll(List.filled(7, _dialError));
      paths.add(_vpn);
      async.elapse(const Duration(seconds: 200));
      expect(probes, [
        for (final s in [0, 5, 15, 35, 75, 135, 195]) Duration(seconds: s),
      ]);
      expect(centre.offline, isTrue);

      results.add(_dialError);
      paths.add(_wifi);
      async.elapse(Duration.zero);
      expect(probes.last, const Duration(seconds: 200));
      async.elapse(const Duration(seconds: 5)); // backoff restarted, succeeds
      expect(probes.last, const Duration(seconds: 205));
      expect(watch.state, NetworkState.online);
      expect(centre.offline, isFalse);
    });
  });

  test(
    'an inconclusive probe error never pauses; an auth error is authError',
    () {
      _withWatch((async, watch, centre, runner, paths, results, probes, _) {
        results.add(ArgumentError('rc method not allowed'));
        paths.add(_vpn);
        async.elapse(Duration.zero);
        expect((watch.state, centre.offline), (NetworkState.online, false));

        results.add(RcException(500, 'oauth2: "invalid_grant"'));
        paths.add(_wifi);
        async.elapse(Duration.zero);
        expect((watch.state, centre.offline), (NetworkState.authError, false));
      });
    },
  );

  test('on recovery a failed token refresh shows authError', () {
    _withWatch(refreshToken: () async => throw StateError(_revoked), (
      async,
      watch,
      centre,
      runner,
      paths,
      results,
      probes,
      _,
    ) {
      paths.add(_vpn);
      async.elapse(Duration.zero);
      expect(watch.state, NetworkState.authError);
    });
  });

  test('a DNS blip during the token refresh stays online', () {
    _withWatch(
      refreshToken: () async =>
          throw const SocketException('Failed host lookup: oauth2'),
      (async, watch, centre, runner, paths, results, probes, _) {
        paths.add(_vpn);
        async.elapse(Duration.zero);
        expect(watch.state, NetworkState.online);
      },
    );
  });

  test('a hung token refresh times out and later probes still run', () {
    _withWatch(refreshToken: () => Completer<void>().future, (
      async,
      watch,
      centre,
      runner,
      paths,
      results,
      probes,
      _,
    ) {
      paths.add(_vpn);
      async.elapse(NetworkWatch.probeTimeout + const Duration(seconds: 1));
      expect(watch.state, NetworkState.online);
      paths.add(_wifi);
      async.elapse(Duration.zero);
      expect(probes.length, 2);
    });
  });

  test('a refresh callback that throws before its future lets probes run', () {
    _withWatch(refreshToken: () => throw StateError('boom'), (
      async,
      watch,
      centre,
      runner,
      paths,
      results,
      probes,
      _,
    ) {
      paths.add(_vpn);
      async.elapse(Duration.zero);
      expect(probes, hasLength(1));
      paths.add(_wifi);
      async.elapse(Duration.zero);
      expect(probes, hasLength(2));
    });
  });

  test('an auth rejection after the refresh wait still shows authError', () {
    Completer<void>? late; // made inside the fake zone, so microtasks flush
    _withWatch(refreshToken: () => (late = Completer<void>()).future, (
      async,
      watch,
      centre,
      runner,
      paths,
      results,
      probes,
      _,
    ) {
      paths.add(_vpn);
      async.elapse(NetworkWatch.probeTimeout + const Duration(seconds: 2));
      expect(watch.state, NetworkState.online);
      late!.completeError(StateError(_revoked));
      async.flushMicrotasks();
      expect(watch.state, NetworkState.authError);
    });
  });

  test(
    'a late rejection from an older probe does not overwrite a newer one',
    () {
      Completer<void>? late; // made inside the fake zone, so microtasks flush
      _withWatch(
        refreshToken: () => late == null
            ? (late = Completer<void>()).future
            : Future<void>.value(),
        (async, watch, centre, runner, paths, results, probes, _) {
          paths.add(_vpn);
          async.elapse(NetworkWatch.probeTimeout + const Duration(seconds: 2));
          paths.add(_wifi);
          async.elapse(Duration.zero);
          expect(probes.length, 2);
          late!.completeError(StateError(_revoked));
          async.flushMicrotasks();
          expect(watch.state, NetworkState.online);
        },
      );
    },
  );

  test('a skipped probe leaves an older probe\'s late rejection standing', () {
    Completer<void>? late; // made inside the fake zone, so microtasks flush
    _withWatch(refreshToken: () => (late = Completer<void>()).future, (
      async,
      watch,
      centre,
      runner,
      paths,
      results,
      probes,
      _,
    ) {
      paths.add(_vpn);
      async.elapse(NetworkWatch.probeTimeout + const Duration(seconds: 2));
      results.add(const ProbeSkipped());
      paths.add(_wifi);
      async.elapse(Duration.zero);
      expect(probes.length, 2);
      late!.completeError(StateError(_revoked));
      async.flushMicrotasks();
      expect(watch.state, NetworkState.authError);
    });
  });

  test('an auth rejection that lands while a probe is skipped survives it', () {
    Completer<void>? late; // made inside the fake zone, so microtasks flush
    _withWatch(refreshToken: () => (late = Completer<void>()).future, (
      async,
      watch,
      centre,
      runner,
      paths,
      results,
      probes,
      _,
    ) {
      paths.add(_vpn);
      async.elapse(NetworkWatch.probeTimeout + const Duration(seconds: 2));
      expect(watch.state, NetworkState.online);

      // The next probe cannot run (rclone is down) and the rejection from the
      // first one lands before it answers.
      final skipping = Completer<void>();
      results.add(skipping);
      paths.add(_wifi);
      async.elapse(Duration.zero);
      expect(probes, hasLength(2));
      late!.completeError(StateError(_revoked));
      async.flushMicrotasks();
      expect(watch.state, NetworkState.authError);
      skipping.completeError(const ProbeSkipped());
      async.flushMicrotasks();
      expect(watch.state, NetworkState.authError);
    });
  });

  test('a file that keeps failing on the network while probes succeed ends '
      'failed', () {
    _withWatch((async, watch, centre, runner, paths, results, probes, _) {
      runner.body = (t, ctx) async =>
          throw const TaskError('unexpected EOF', network: true);
      final t = centre.enqueue('fake', key: 'a', cls: TaskClass.transfer);
      async.elapse(const Duration(minutes: 10));
      expect(t.state, TaskState.failed);
      expect(probes, isNotEmpty);
      expect(centre.offline, isFalse);
    });
  });

  test('a network-tagged task failure probes after 2 s; a failed probe '
      'refunds the attempt', () {
    _withWatch((async, watch, centre, runner, paths, results, probes, _) {
      final t = centre.enqueue('fake', key: 'a', cls: TaskClass.transfer);
      async.flushMicrotasks();
      runner.fail(t.id, const TaskError('dial tcp', network: true));
      async.flushMicrotasks();
      expect(t.attempts, 1); // charged until the probe answers
      async.elapse(const Duration(milliseconds: 1999));
      expect(probes, isEmpty);
      results.add(_dialError);
      async.elapse(const Duration(milliseconds: 1));
      expect(probes, hasLength(1));
      expect((t.attempts, t.error), (0, waitingForNetwork));
    });
  });

  test(
    'a skipped probe (rclone down) neither pauses nor resumes the queue',
    () {
      _withWatch((async, watch, centre, runner, paths, results, probes, _) {
        results.add(const ProbeSkipped());
        paths.add(_vpn);
        async.elapse(Duration.zero);
        expect((watch.state, centre.offline), (NetworkState.online, false));

        results.add(_dialError);
        paths.add(_wifi);
        async.elapse(Duration.zero);
        expect(centre.offline, isTrue);
        results.add(const ProbeSkipped());
        async.elapse(const Duration(seconds: 5));
        expect(probes, hasLength(3));
        expect((watch.state, centre.offline), (NetworkState.offline, true));
        async.elapse(const Duration(seconds: 10)); // still probing; succeeds
        expect(probes, hasLength(4));
        expect(centre.offline, isFalse);
      });
    },
  );

  test('20 s after a path change, transfers whose bytes did not move are '
      'restarted', () {
    _withWatch((async, watch, centre, runner, paths, results, probes, bytes) {
      final stuck = centre.enqueue('fake', key: 's', cls: TaskClass.transfer);
      final moving = centre.enqueue('fake', key: 'm', cls: TaskClass.transfer);
      async.flushMicrotasks();
      bytes[stuck.id] = 10;
      bytes[moving.id] = 10;
      paths.add(_vpn);
      async.elapse(const Duration(seconds: 19));
      bytes[moving.id] = 50;
      expect(runner.cancelled, isEmpty);
      async.elapse(const Duration(seconds: 1));
      expect(runner.cancelled, [stuck.id]);
      expect(runner.started, [stuck.id, moving.id, stuck.id]);
    });
  });

  test(
    'a transfer still at 0 bytes (listing or checking) is not restarted',
    () {
      _withWatch((async, watch, centre, runner, paths, results, probes, bytes) {
        final t = centre.enqueue('fake', key: 'c', cls: TaskClass.transfer);
        async.flushMicrotasks();
        bytes[t.id] = 0;
        paths.add(_vpn);
        async.elapse(NetworkWatch.stallCheck);
        expect(runner.cancelled, isEmpty);
      });
    },
  );

  test('a task failure while a probe is in flight probes again after its '
      'verdict', () {
    _withWatch((async, watch, centre, runner, paths, results, probes, _) {
      final t = centre.enqueue('fake', key: 'a', cls: TaskClass.transfer);
      async.flushMicrotasks();
      final hang = Completer<void>();
      results.add(hang);
      paths.add(_vpn);
      async.elapse(Duration.zero);
      expect(probes, hasLength(1));
      runner.fail(t.id, const TaskError('dial tcp', network: true));
      async.flushMicrotasks();
      hang.complete(); // the probe's request got through first
      results.add(_dialError);
      async.elapse(Duration.zero);
      expect(probes, hasLength(2));
      expect(centre.offline, isTrue);
    });
  });

  test('a task failure during a probe that fails on transport keeps the '
      '5 s backoff', () {
    _withWatch((async, watch, centre, runner, paths, results, probes, _) {
      final t = centre.enqueue('fake', key: 'a', cls: TaskClass.transfer);
      async.flushMicrotasks();
      final hang = Completer<void>();
      results.add(hang);
      paths.add(_vpn);
      async.elapse(Duration.zero);
      runner.fail(t.id, const TaskError('dial tcp', network: true));
      async.flushMicrotasks();
      hang.completeError(_dialError);
      results.addAll([_dialError, _dialError]);
      async.elapse(const Duration(seconds: 15));
      expect(probes, [
        for (final s in [0, 5, 15]) Duration(seconds: s),
      ]);
      expect(centre.offline, isTrue);
    });
  });

  test('a stalled task that was retried meanwhile is not restarted', () {
    _withWatch((async, watch, centre, runner, paths, results, probes, bytes) {
      final t = centre.enqueue('fake', key: 's', cls: TaskClass.transfer);
      async.flushMicrotasks();
      bytes[t.id] = 10;
      paths.add(_vpn);
      async.elapse(const Duration(seconds: 1));
      runner.fail(t.id, const TaskError('flaky', retryable: true));
      async.elapse(const Duration(seconds: 5)); // retry starts again
      expect(runner.started, [t.id, t.id]);
      bytes[t.id] = 10; // the fresh run happens to sit at the same count
      async.elapse(NetworkWatch.stallCheck);
      expect(runner.cancelled, isEmpty);
    });
  });

  test('ignores path events, stream errors, and task errors after dispose', () {
    _withWatch((async, watch, centre, runner, paths, results, probes, _) {
      final t = centre.enqueue('fake', key: 'd', cls: TaskClass.transfer);
      async.flushMicrotasks();

      var notifications = 0;
      watch.addListener(() => notifications++);

      watch.dispose();
      paths.add(_vpn);
      paths.addError(StateError('path stream error'));
      runner.fail(t.id, const TaskError('dial tcp', network: true));
      async.elapse(const Duration(seconds: 30));

      expect(notifications, 0);
      expect(probes, isEmpty);
    });
  });
}
