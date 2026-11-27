import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/models/drive_models.dart';
import '../core/services/drive_library_service.dart';
import '../core/tasks/task_models.dart';
import 'rclone_rc_client.dart';

/// Latest byte counts of a running transfer, kept in memory only.
typedef TransferProgress = ({
  int bytes,
  int total,
  double speed,
  int? etaSeconds,
});

/// Task args for a download of [f] into [s]'s downloads folder.
Map<String, Object?> downloadArgs(DriveFile f, RcloneBackendSettings s) => {
  'fileId': f.id,
  'name': f.name,
  'relPath': f.relPath,
  'size': f.size,
  'dir': s.downloadsDir,
  'remote': s.remoteName.trim().isEmpty ? 'gdrive' : s.remoteName.trim(),
  'streams': s.multiThreadStreams.clamp(1, 16),
};

/// `name (2).ext`, `name (3).ext`, ... for the first name not taken.
String freeName(String name, bool Function(String candidate) taken) {
  if (!taken(name)) return name;
  final ext = p.extension(name);
  final stem = p.basenameWithoutExtension(name);
  for (var n = 2; ; n++) {
    final c = '$stem ($n)$ext';
    if (!taken(c)) return c;
  }
}

/// Runs `download` tasks: `operations/copyfile` on the mount's rc channel
/// when it answers, else the per-process [DriveLibraryService] downloader.
class TransferRunner implements TaskRunner {
  TransferRunner({
    this.rc,
    this.legacy,
    this.pollInterval = const Duration(milliseconds: 500),
  });

  static const kindName = 'download';

  final RcloneRcClient? rc;
  final DriveLibraryService? legacy;
  final Duration pollInterval;

  final _progress = <int, TransferProgress>{};
  final _jobs = <int, RcJob>{};
  final _reattached = <int>{};
  final _claimed = <String>{}; // dst paths of runs in flight

  @override
  String get kind => kindName;

  TransferProgress? progressOf(int taskId) => _progress[taskId];

  @override
  Future<void> run(TaskRecord t, TaskContext ctx) async {
    try {
      final client = rc;
      if (_reattached.remove(t.id)) {
        final path = _dstPath(t);
        if (path != null) _claimed.add(path);
        try {
          return await _poll(client!, t, ctx);
        } catch (_) {
          _claimed.remove(path);
          _cleanup(t);
          rethrow;
        } finally {
          _claimed.remove(path);
        }
      }
      if (client != null && await client.isAvailable()) {
        return await _runRc(client, t, ctx);
      }
      final lib = legacy;
      if (lib == null) {
        throw const TaskError('rclone control channel is not available');
      }
      await _runLegacy(lib, t, ctx);
    } finally {
      _progress.remove(t.id);
      _jobs.remove(t.id);
    }
  }

  @override
  Future<void> cancel(TaskRecord t) async {
    final job = _jobs[t.id];
    if (job != null) {
      await _stop(job);
    } else if (t.resume['legacy'] == true) {
      await legacy?.cancelDownload(t.args['fileId']! as String);
    }
  }

  @override
  Future<TaskState> reattach(TaskRecord t) async {
    final r = t.resume;
    final client = rc;
    final jobId = r['jobId'], executeId = r['executeId'];
    if (client != null &&
        jobId is int &&
        executeId is String &&
        await client.isAvailable()) {
      final st = await client.jobStatus(jobId);
      if (st != null && st.executeId == executeId) {
        if (!st.finished) {
          _reattached.add(t.id);
          return TaskState.running;
        }
        if (st.success) return TaskState.done;
        t.error = st.error;
        _cleanup(t);
        return TaskState.failed;
      }
    }
    if (_looksComplete(t)) return TaskState.done;
    _cleanup(t);
    return TaskState.paused;
  }

  Future<void> _runRc(RcloneRcClient client, TaskRecord t, TaskContext ctx) {
    final a = t.args;
    final dir = a['dir']! as String;
    return _withFreshDst(t, dir, (dst) async {
      final RcJob job;
      try {
        job = await client.startJob(
          'operations/copyfile',
          {
            'srcFs': '${a['remote']}:',
            'srcRemote': a['relPath'],
            'dstFs': dir,
            'dstRemote': dst,
          },
          group: 'task/${t.id}',
          config: {'MultiThreadStreams': a['streams']},
        );
      } on RcException catch (e) {
        throw TaskError(e.message, retryable: true);
      }
      ctx.saveResume({
        'jobId': job.id,
        'executeId': job.executeId,
        'group': 'task/${t.id}',
        'dst': dst,
      });
      if (ctx.isCancelled) {
        await _stop(job);
        throw const TaskError('Stopped');
      }
      await _poll(client, t, ctx);
    });
  }

  /// Picks a non-colliding name and holds it until [body] settles; clears
  /// this run's leftovers if it fails.
  Future<void> _withFreshDst(
    TaskRecord t,
    String dir,
    Future<void> Function(String dst) body,
  ) async {
    await _stopStale(t);
    final dst = freeName(
      t.args['name']! as String,
      (c) =>
          _claimed.contains(p.join(dir, c)) ||
          FileSystemEntity.typeSync(p.join(dir, c)) !=
              FileSystemEntityType.notFound,
    );
    final path = p.join(dir, dst);
    _claimed.add(path);
    var ok = false;
    try {
      await body(dst);
      ok = true;
    } finally {
      _claimed.remove(path);
      if (!ok) _cleanup(t);
    }
  }

  Future<void> _poll(
    RcloneRcClient client,
    TaskRecord t,
    TaskContext ctx,
  ) async {
    final r = t.resume;
    final job = (id: r['jobId']! as int, executeId: r['executeId']! as String);
    final group = r['group']! as String;
    final size = (t.args['size'] as int?) ?? 0;
    _jobs[t.id] = job;
    var failures = 0;
    for (var tick = 0; ; tick++) {
      if (ctx.isCancelled) throw const TaskError('Stopped');
      try {
        final s = await client.stats(group);
        final total = s.totalBytes > 0 ? s.totalBytes : size;
        _progress[t.id] = (
          bytes: s.bytes,
          total: total,
          speed: s.speed,
          etaSeconds: s.speed > 0 && total > s.bytes
              ? ((total - s.bytes) / s.speed).round()
              : null,
        );
        if (total > 0) ctx.progress((s.bytes / total).clamp(0.0, 1.0));
        // job/status every 4th tick, or at once when stats say it settled.
        if (tick % 4 == 0 || s.transfers > 0 || s.errors > 0) {
          final st = await client.jobStatus(job.id);
          if (st == null || st.executeId != job.executeId) {
            throw const TaskError('rclone restarted', retryable: true);
          }
          if (st.finished) {
            unawaited(_forgetStats(client, group));
            if (st.success) return;
            if (ctx.isCancelled) throw const TaskError('Stopped');
            throw TaskError(st.error.isEmpty ? 'Copy failed' : st.error);
          }
        }
        failures = 0;
      } on RcException catch (e) {
        // A busy socket is not a lost job; give up after ~3 s of silence.
        if (++failures >= 6) throw TaskError(e.message, retryable: true);
      }
      await Future<void>.delayed(pollInterval);
    }
  }

  Future<void> _runLegacy(
    DriveLibraryService lib,
    TaskRecord t,
    TaskContext ctx,
  ) async {
    final a = t.args;
    final id = a['fileId']! as String;
    ctx.saveResume({'legacy': true});
    final settled = Completer<void>();
    settled.future.ignore(); // may fail before it is awaited below
    final sub = lib.downloadsStream.listen((jobs) {
      final j = jobs.where((j) => j.id == id).firstOrNull;
      if (j == null || settled.isCompleted) return;
      switch (j.state) {
        case DownloadState.downloading:
          _progress[t.id] = (
            bytes: j.bytesTransferred,
            total: j.totalBytes,
            speed: j.speedBytesPerSec,
            etaSeconds: j.etaSeconds,
          );
          final f = j.progress;
          if (f != null) ctx.progress(f);
        case DownloadState.done:
          settled.complete();
        case DownloadState.cancelled:
          settled.completeError(const TaskError('Stopped'));
        case DownloadState.error:
          settled.completeError(TaskError(j.error ?? 'Download failed'));
      }
    });
    try {
      final started = await lib.startDownload(
        DriveFile(
          id: id,
          name: a['name']! as String,
          parentId: null,
          relPath: a['relPath']! as String,
          inMyDrive: true,
          mimeType: '',
          size: (a['size'] as int?) ?? 0,
          modifiedTime: '',
          durationMs: 0,
          width: 0,
          height: 0,
          thumbStatus: 'ok',
          lastOpened: 0,
        ),
      );
      if (started.state == DownloadState.error) {
        throw TaskError(started.error ?? 'Download failed');
      }
      if (ctx.isCancelled) await lib.cancelDownload(id);
      await settled.future;
    } finally {
      unawaited(sub.cancel()); // its future may belong to the root zone
    }
  }

  /// Stops the previous run's job if this rclone process still runs it, so a
  /// retry never writes alongside it.
  Future<void> _stopStale(TaskRecord t) async {
    final r = t.resume, client = rc;
    final jobId = r['jobId'], executeId = r['executeId'];
    if (client == null || jobId is! int || executeId is! String) return;
    try {
      final st = await client.jobStatus(jobId);
      if (st != null && st.executeId == executeId && !st.finished) {
        await client.stopJob(jobId);
      }
    } on RcException {
      // rclone gone: its job is gone with it.
    }
  }

  Future<void> _stop(RcJob job) async {
    final client = rc;
    if (client == null) return;
    // Ids restart at 1 with each rclone process: stop only our own job.
    final st = await client.jobStatus(job.id);
    if (st != null && st.executeId == job.executeId && !st.finished) {
      await client.stopJob(job.id);
    }
  }

  Future<void> _forgetStats(RcloneRcClient client, String group) async {
    try {
      await client.call('core/stats-delete', {'group': group});
    } on RcException {
      // Only frees memory in rclone.
    }
  }

  String? _dstPath(TaskRecord t) {
    final dst = t.resume['dst'], dir = t.args['dir'];
    return dst is String && dir is String ? p.join(dir, dst) : null;
  }

  bool _looksComplete(TaskRecord t) {
    final path = _dstPath(t), size = t.args['size'];
    if (path == null || size is! int || size <= 0) return false;
    final f = File(path);
    return f.existsSync() && f.lengthSync() == size;
  }

  /// Removes `<dst>.<8 hex>.partial`, which rclone leaves for an unfinished
  /// copy into a local folder (it renames to `<dst>` only on success, so the
  /// file at `<dst>` itself is never touched).
  void _cleanup(TaskRecord t) {
    final path = _dstPath(t);
    if (path == null || _claimed.contains(path)) return;
    final partial = RegExp(
      '^${RegExp.escape(p.basename(path))}\\.[0-9a-f]{8}\\.partial\$',
    );
    try {
      final dir = Directory(p.dirname(path));
      if (!dir.existsSync()) return;
      for (final e in dir.listSync(followLinks: false)) {
        if (e is File && partial.hasMatch(p.basename(e.path))) e.deleteSync();
      }
    } on FileSystemException {
      // Leftovers are cosmetic; never fail the task over them.
    }
  }
}
