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
//   rc_gate options_live <sock> <srcRemote-file> <rclone.log>
import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Relative so run_gate.sh can compile a copy outside the package (no pub get).
// ignore: avoid_relative_lib_imports
import '../../lib/core/platform/rclone_rc_client.dart';

const _group = 'task/gate';
const _remote = 'gdrive:';
const _usage = '''
usage:
  rc_gate pick         <sock> <candidates.tsv> <out.sel> <want>
  rc_gate start        <sock> <srcRemote-file> <dstDir> <state.json> [bwLimitFile]
  rc_gate status       <sock> <state.json>
  rc_gate attach       <sock> <state.json>
  rc_gate recover      <sock> <state.json>
  rc_gate bulk         <sock> <list.sel> <dstDir> <concurrency>
  rc_gate final        <sock>
  rc_gate options_live <sock> <srcRemote-file> <rclone.log>''';

Future<void> main(List<String> args) async {
  final cmd = args.isNotEmpty ? args[0] : null;
  final need = switch (cmd) {
    'pick' || 'start' || 'bulk' => 5,
    'options_live' => 4,
    'status' || 'attach' || 'recover' => 3,
    'final' => 2,
    _ => null,
  };
  if (need == null || args.length < need) {
    stderr.writeln(_usage);
    exitCode = 64;
    return;
  }
  final rc = RcloneRcClient(args[1], timeout: const Duration(seconds: 30));
  try {
    final out = switch (cmd) {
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
      'options_live' => await _optionsLive(rc, args[1], args[2], args[3]),
      _ => throw ArgumentError(args[0]),
    };
    stdout.writeln(jsonEncode(out));
  } finally {
    rc.close();
  }
}

Map<String, Object?> _read(String path) {
  final decoded = jsonDecode(File(path).readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    throw FormatException('Expected JSON object in $path');
  }
  return decoded;
}

int _requireInt(Map<String, Object?> st, String key) {
  final v = st[key];
  if (v is! int) {
    throw FormatException('Expected int for "$key" in state');
  }
  return v;
}

String _requireString(Map<String, Object?> st, String key) {
  final v = st[key];
  if (v is! String) {
    throw FormatException('Expected string for "$key" in state');
  }
  return v;
}

Future<int?> _remoteSize(RcloneRcClient rc, String remote) async {
  final r = await rc.call('operations/stat', {'fs': _remote, 'remote': remote});
  final item = r['item'];
  final size = item is Map<String, Object?> ? item['Size'] : null;
  return size is num ? size.toInt() : null;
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
  Map<String, Object?> st,
) async {
  final s = await rc.jobStatus(_requireInt(st, 'jobid'));
  return {
    'found': s != null,
    'running': s != null && !s.finished,
    'bytes': (await rc.stats(_group)).bytes,
  };
}

/// Polls a job by id from a fresh process, as the app will after relaunch.
Future<Map<String, Object?>> _attach(
  RcloneRcClient rc,
  Map<String, Object?> st, {
  int? jobid,
}) async {
  final id = jobid ?? _requireInt(st, 'jobid');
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
    'partials': _partials(_requireString(st, 'dstDir')),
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
  final old = await rc.jobStatus(_requireInt(st, 'jobid'));
  final executeIdChanged = current != st['executeId'];
  final partialsBefore = _partials(_requireString(st, 'dstDir'));
  if (!executeIdChanged) {
    return {'executeIdChanged': false, ...await _attach(rc, st)};
  }
  final job = await rc.startJob(
    'operations/copyfile',
    _copyParams(_requireString(st, 'remote'), _requireString(st, 'dstDir')),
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
  final jobids = list['jobids'];
  if (jobids is! List) {
    throw const FormatException('Expected jobids list in job/list response');
  }
  return {
    'jobListLength': jobids.length,
    'jobListReplyBytes': jsonEncode(list).length,
    'coreStatsErrors': all['errors'],
  };
}

/// Which `options/set` keys take effect on a running rclone (Phase 8). Run on
/// the throwaway gate rclone only: it changes its log level and TPS limit,
/// then puts both back.
Future<Map<String, Object?>> _optionsLive(
  RcloneRcClient rc,
  String sock,
  String remoteFile,
  String logPath,
) async {
  final remote = File(remoteFile).readAsLinesSync().first;
  final log = File(logPath);
  int debugLines() => log.existsSync()
      ? log.readAsLinesSync().where((l) => l.contains(' DEBUG ')).length
      : 0;

  // Control: at NOTICE an rc call adds no DEBUG lines.
  await rc.setLogLevel('NOTICE');
  final debugStart = debugLines();
  await _remoteSize(rc, remote);
  await Future<void>.delayed(const Duration(seconds: 1));
  final debugBefore = debugLines();
  await rc.setLogLevel('DEBUG');
  await _remoteSize(rc, remote);
  await Future<void>.delayed(const Duration(seconds: 1));
  final debugAfter = debugLines();
  await rc.setLogLevel('NOTICE');

  Future<double> time20() async {
    final sw = Stopwatch()..start();
    for (var i = 0; i < 20; i++) {
      await _remoteSize(rc, remote);
    }
    return sw.elapsedMilliseconds / 1000;
  }

  final tpsBefore = await time20();
  await _rawOptionsSet(sock, {
    'main': {'TPSLimit': 2},
  });
  final double tpsAfter;
  try {
    tpsAfter = await time20();
  } finally {
    await _rawOptionsSet(sock, {
      'main': {'TPSLimit': 0},
    });
  }
  return {
    'logLevelLive': debugBefore == debugStart && debugAfter > debugBefore,
    'debugLinesAtNotice': debugBefore - debugStart,
    'debugLinesAdded': debugAfter - debugBefore,
    'tps20SecondsBefore': tpsBefore,
    'tps20SecondsAtLimit2': tpsAfter,
    // 20 calls at 2/s take at least about 9.5 s when the limit applies.
    'tpsLimitLive': tpsAfter >= tpsBefore + 5,
  };
}

/// The app's client only lets `main.LogLevel` through `options/set`; this
/// gate-only probe also needs `main.TPSLimit`.
Future<void> _rawOptionsSet(String sock, Map<String, Object?> body) async {
  final http = HttpClient()
    ..connectionFactory = ((_, _, _) => Socket.startConnect(
      InternetAddress(sock, type: InternetAddressType.unix),
      0,
    ));
  try {
    final req = await http.postUrl(Uri.parse('http://rc/options/set'));
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final res = await req.close();
    await res.drain<void>();
    if (res.statusCode != 200) {
      throw StateError('options/set HTTP ${res.statusCode}');
    }
  } finally {
    http.close(force: true);
  }
}
