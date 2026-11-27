// Gate helper driven by run_gate.sh. Prints JSON with sizes, counts and
// timings only: Drive file names stay in the gate's temp dir.
//
//   rc_gate pick    <sock> <candidates.tsv> <out.sel> <want>
//   rc_gate start   <sock> <srcRemote-file> <dstDir> <state.json> [bwLimitFile]
//   rc_gate status  <sock> <state.json>
//   rc_gate attach  <sock> <state.json>
//   rc_gate recover <sock> <state.json>
//   rc_gate bulk    <sock> <list.sel> <dstDir> <concurrency>
//   rc_gate final   <sock>
import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Relative so the gate can compile a copy outside the package (no pub get).
// ignore: avoid_relative_lib_imports
import '../../lib/data/rclone_rc_client.dart';

const _group = 'task/gate';
const _remote = 'gdrive:';

Future<void> main(List<String> args) async {
  final rc = RcloneRcClient(args[1], timeout: const Duration(seconds: 30));
  try {
    final out = switch (args[0]) {
      'pick' => await _pick(rc, args[2], args[3], int.parse(args[4])),
      'start' => await _start(
        rc,
        args[2],
        args[3],
        args[4],
        args.length > 5 ? args[5] : null,
      ),
      'status' => await _status(rc, _read(args[2])),
      'attach' => await _attach(rc, _read(args[2])),
      'recover' => await _recover(rc, args[2]),
      'bulk' => await _bulk(rc, args[2], args[3], int.parse(args[4])),
      'final' => await _final(rc),
      _ => throw ArgumentError(args[0]),
    };
    stdout.writeln(jsonEncode(out));
  } finally {
    rc.close();
  }
}

Map<String, dynamic> _read(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

Future<int?> _remoteSize(RcloneRcClient rc, String remote) async {
  final r = await rc.call('operations/stat', {'fs': _remote, 'remote': remote});
  final item = r['item'];
  return item is Map ? (item['Size'] as num?)?.toInt() : null;
}

/// Keeps candidates (`size<TAB>relPath`) that exist on Drive at that size.
Future<Map<String, Object?>> _pick(
  RcloneRcClient rc,
  String tsv,
  String out,
  int want,
) async {
  final kept = <String>[];
  var tried = 0, rejected = 0, bytes = 0;
  for (final line in File(tsv).readAsLinesSync()) {
    if (kept.length >= want) break;
    final tab = line.indexOf('\t');
    if (tab < 1) continue;
    final size = int.parse(line.substring(0, tab));
    final remote = line.substring(tab + 1);
    tried++;
    if (await _remoteSize(rc, remote) == size) {
      kept.add(remote);
      bytes += size;
    } else {
      rejected++;
    }
  }
  File(out).writeAsStringSync(kept.map((k) => '$k\n').join());
  return {
    'kept': kept.length,
    'tried': tried,
    'rejected': rejected,
    'bytes': bytes,
  };
}

Map<String, Object?> _copyParams(String remote, String dstDir) => {
  'srcFs': _remote,
  'srcRemote': remote,
  'dstFs': dstDir,
  'dstRemote': 'gate.bin',
};

Future<Map<String, Object?>> _start(
  RcloneRcClient rc,
  String remoteFile,
  String dstDir,
  String statePath,
  String? bwLimitFile,
) async {
  final remote = File(remoteFile).readAsLinesSync().first;
  final size = await _remoteSize(rc, remote);
  final raw = await rc.call('operations/copyfile', {
    ..._copyParams(remote, dstDir),
    '_async': true,
    '_group': _group,
    if (bwLimitFile != null) '_config': {'BwLimitFile': bwLimitFile},
  });
  final state = {
    'remote': remote,
    'dstDir': dstDir,
    'size': size,
    'jobid': raw['jobid'],
    'executeId': raw['executeId'],
  };
  File(statePath).writeAsStringSync(jsonEncode(state));
  return {
    'jobid': raw['jobid'],
    'asyncReplyHasExecuteId': raw['executeId'] is String,
    'size': size,
  };
}

Future<Map<String, Object?>> _status(
  RcloneRcClient rc,
  Map<String, dynamic> st,
) async {
  final s = await rc.jobStatus(st['jobid'] as int);
  return {
    'found': s != null,
    'running': s != null && !s.finished,
    'bytes': (await rc.stats(_group)).bytes,
  };
}

/// Polls a job by id from a fresh process, as the app will after relaunch.
Future<Map<String, Object?>> _attach(
  RcloneRcClient rc,
  Map<String, dynamic> st, {
  int? jobid,
}) async {
  final id = jobid ?? st['jobid'] as int;
  final sw = Stopwatch()..start();
  final first = await rc.jobStatus(id);
  final sameExecuteId = first?.executeId == st['executeId'];
  final samples = <int>[];
  RcJobStatus? s = first;
  while (s != null && !s.finished && sw.elapsed < const Duration(minutes: 5)) {
    samples.add((await rc.stats(_group)).bytes);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    s = await rc.jobStatus(id);
  }
  var rising = false;
  for (var i = 1; i < samples.length; i++) {
    if (samples[i] > samples[i - 1]) rising = true;
  }
  final local = File('${st['dstDir']}/gate.bin');
  final localSize = local.existsSync() ? local.lengthSync() : -1;
  return {
    'foundOnAttach': first != null,
    'sameExecuteId': sameExecuteId,
    'unfinishedOnAttach': first != null && !first.finished,
    'groupBytesRising': rising,
    'polls': samples.length,
    'success': s?.success ?? false,
    'error': s == null ? 'job vanished' : (s.error.isEmpty ? null : 'set'),
    'localSize': localSize,
    'expectedSize': st['size'],
    'sizeMatch': localSize == st['size'],
    'partials': _partials(st['dstDir'] as String),
    'seconds': sw.elapsedMilliseconds / 1000,
  };
}

int _partials(String dir) => Directory(dir).existsSync()
    ? Directory(dir).listSync().where((e) => e.path.endsWith('.partial')).length
    : 0;

/// After an rclone restart: a job id is only trusted if the executeId matches.
Future<Map<String, Object?>> _recover(
  RcloneRcClient rc,
  String statePath,
) async {
  final st = _read(statePath);
  final current = await rc.executeId();
  final old = await rc.jobStatus(st['jobid'] as int);
  final executeIdChanged = current != st['executeId'];
  final partialsBefore = _partials(st['dstDir'] as String);
  if (!executeIdChanged) {
    return {'executeIdChanged': false, ...await _attach(rc, st)};
  }
  final job = await rc.startJob(
    'operations/copyfile',
    _copyParams(st['remote'] as String, st['dstDir'] as String),
    group: _group,
  );
  final next = {...st, 'jobid': job.id, 'executeId': job.executeId};
  File(statePath).writeAsStringSync(jsonEncode(next));
  return {
    'executeIdChanged': true,
    'oldJobIdNowPointsAtOtherJob': old != null,
    'partialsAfterRestart': partialsBefore,
    'reissued': true,
    ...await _attach(rc, next),
  };
}

Future<Map<String, Object?>> _bulk(
  RcloneRcClient rc,
  String listFile,
  String dstDir,
  int concurrency,
) async {
  final remotes = File(listFile).readAsLinesSync();
  final sw = Stopwatch()..start();
  var next = 0, ok = 0, failed = 0;
  Future<void> worker(int w) async {
    while (next < remotes.length) {
      final i = next++;
      final job = await rc.startJob('operations/copyfile', {
        'srcFs': _remote,
        'srcRemote': remotes[i],
        'dstFs': dstDir,
        'dstRemote': 'b$i.bin',
      }, group: 'task/bulk');
      RcJobStatus? s;
      do {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        s = await rc.jobStatus(job.id);
      } while (s != null && !s.finished);
      s?.success == true ? ok++ : failed++;
    }
  }

  await Future.wait([for (var w = 0; w < concurrency; w++) worker(w)]);
  final stats = await rc.stats('task/bulk');
  return {
    'files': remotes.length,
    'ok': ok,
    'failed': failed,
    'bytes': stats.bytes,
    'groupErrors': stats.errors,
    'seconds': sw.elapsedMilliseconds / 1000,
  };
}

Future<Map<String, Object?>> _final(RcloneRcClient rc) async {
  final list = await rc.call('job/list');
  final all = await rc.call('core/stats');
  return {
    'jobListLength': (list['jobids'] as List).length,
    'jobListReplyBytes': jsonEncode(list).length,
    'coreStatsErrors': all['errors'],
  };
}
