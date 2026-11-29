import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../core/models/drive_models.dart';
import '../core/services/drive_library_service.dart';
import '../core/tasks/task_models.dart';
import 'path_utils.dart';
import 'rclone_rc_client.dart';

/// Latest byte counts of a running transfer, kept in memory only.
typedef TransferProgress = ({
  int bytes,
  int total,
  double speed,
  int? etaSeconds,
});

String _remoteOf(RcloneBackendSettings s) =>
    s.remoteName.trim().isEmpty ? 'gdrive' : s.remoteName.trim();

/// Task args for a download of [f] into [s]'s downloads folder.
Map<String, Object?> downloadArgs(DriveFile f, RcloneBackendSettings s) => {
  'fileId': f.id,
  'name': f.name,
  'relPath': f.relPath,
  'trashed': f.trashed,
  'size': f.size,
  'dir': s.downloadsDir,
  'remote': _remoteOf(s),
  'streams': s.multiThreadStreams.clamp(1, 16),
};

/// Task args for a download of a whole Drive folder into [s]'s downloads
/// folder. `fileId` is the folder id (task views key downloads by it).
Map<String, Object?> downloadFolderArgs(
  SubfolderCard f,
  RcloneBackendSettings s,
) => {
  'op': 'downloadFolder',
  'fileId': f.id,
  'name': f.name,
  'relPath': f.relPath,
  'size': 0,
  'dir': s.downloadsDir,
  'remote': _remoteOf(s),
  'streams': s.multiThreadStreams.clamp(1, 16),
};

/// Task args for an upload of the local file or folder [src] into the Drive
/// folder [destFolderId], named [name]. No `dir` key: nothing local is
/// written, so the local-destination helpers never see an upload.
Map<String, Object?> uploadArgs({
  required String src,
  required String name,
  required bool isFolder,
  required String destFolderId,
  required String destRelPath,
  required RcloneBackendSettings settings,
  int size = 0,
}) => {
  'op': isFolder ? 'uploadFolder' : 'uploadFile',
  'src': src,
  'name': name,
  'destFolderId': destFolderId,
  'destRelPath': destRelPath,
  'remote': _remoteOf(settings),
  'size': size,
};

final _driveId = RegExp(r'^[A-Za-z0-9_-]+$');

/// `<remote>,root_folder_id=<id>:` addresses a Drive folder by id, so a stale
/// `rel_path` can never misroute a transfer (docs/phase4/spikes.md).
String driveFolderFs(String remote, String folderId) {
  // A stray `,` or `:` would change backend options or the path.
  if (!_driveId.hasMatch(folderId)) {
    throw ArgumentError.value(folderId, 'folderId', 'not a Drive id');
  }
  if (remote.isEmpty || remote.contains(RegExp('[,:]'))) {
    throw ArgumentError.value(remote, 'remote', 'bad remote name');
  }
  return '$remote,root_folder_id=$folderId:';
}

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

/// Runs transfer tasks on the mount's rc channel. The job comes from
/// `args['op']`: none (a file download, with the per-process
/// [DriveLibraryService] downloader as fallback), `downloadFolder`,
/// `uploadFile` or `uploadFolder`. One instance runs [kindName] tasks and a
/// second one [uploadKind] tasks.
class TransferRunner implements TaskRunner {
  TransferRunner({
    this.rc,
    this.legacy,
    this.kind = kindName,
    this.pollInterval = const Duration(milliseconds: 500),
  });

  static const kindName = 'download';
  static const uploadKind = 'upload';

  final RcloneRcClient? rc;
  final DriveLibraryService? legacy;
  final Duration pollInterval;

  final _progress = <int, TransferProgress>{};
  final _jobs = <int, RcJob>{};
  final _reattached = <int>{};
  // dst paths of runs in flight. Case-insensitive like the default APFS
  // volume, so `Clip.mp4` and `clip.mp4` never share one file.
  final _claimed = HashSet<String>(
    equals: (a, b) => a.toLowerCase() == b.toLowerCase(),
    hashCode: (s) => s.toLowerCase().hashCode,
  );

  @override
  final String kind;

  TransferProgress? progressOf(int taskId) => _progress[taskId];

  @override
  Future<void> run(TaskRecord t, TaskContext ctx) async {
    try {
      final client = rc;
      if (_reattached.remove(t.id)) {
        final path = _dstPath(t);
        if (path != null) _claimed.add(path);
        try {
          await _poll(client!, t, ctx);
          return await _checkUploaded(client, t);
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
      if (lib == null || t.args['op'] != null) {
        // No legacy fallback for this job, so a later retry may find rc up.
        throw const TaskError(
          'rclone control channel is not available',
          retryable: true,
        );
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
        if (st.success) {
          try {
            await _checkUploaded(client, t);
            return TaskState.done;
          } on TaskError catch (e) {
            if (e.retryable) return TaskState.paused; // rc hiccup: ask later
            t.error = e.message;
            return TaskState.failed;
          }
        }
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
    switch (a['op']) {
      case 'uploadFile' || 'uploadFolder':
        return _runUpload(client, t, ctx);
      case 'downloadFolder':
        final dir = a['dir']! as String;
        return _withFreshDst(
          t,
          dir,
          (dst) => _start(
            client,
            t,
            ctx,
            'sync/copy',
            {
              'srcFs': driveFolderFs(
                a['remote']! as String,
                a['fileId']! as String,
              ),
              'dstFs': p.join(dir, dst),
              'createEmptySrcDirs': true,
            },
            config: {'MultiThreadStreams': a['streams']},
            dst: dst,
          ),
          // A retry fills the same folder; sync/copy skips what is there.
          reusePrevious: true,
        );
      default:
        final dir = a['dir']! as String;
        return _withFreshDst(
          t,
          dir,
          (dst) => _start(
            client,
            t,
            ctx,
            'operations/copyfile',
            {
              // rclone lists a trashed file only with trashed_only set.
              'srcFs': a['trashed'] == true
                  ? '${a['remote']},trashed_only=true:'
                  : '${a['remote']}:',
              'srcRemote': a['relPath'],
              'dstFs': dir,
              'dstRemote': dst,
            },
            config: {'MultiThreadStreams': a['streams']},
            dst: dst,
          ),
        );
    }
  }

  /// Uploads never overwrite: `IgnoreExisting` keeps whatever is at the
  /// destination, and the first attempt fails at once when the name is taken
  /// so the user can choose again.
  Future<void> _runUpload(
    RcloneRcClient client,
    TaskRecord t,
    TaskContext ctx,
  ) async {
    final a = t.args;
    final name = a['name']! as String, src = a['src']! as String;
    final dstFs = driveFolderFs(
      a['remote']! as String,
      a['destFolderId']! as String,
    );
    await _stopStale(t);
    // A later attempt would find its own earlier upload; IgnoreExisting
    // already keeps that from being overwritten.
    final retry = t.resume['jobId'] != null;
    if (!retry) {
      final Map<String, dynamic> st;
      try {
        st = await client.call('operations/stat', {
          'fs': dstFs,
          'remote': name,
        });
      } on RcException catch (e) {
        throw _rcError(e);
      }
      if (st['item'] != null) {
        throw TaskError('"$name" already exists in the destination folder');
      }
    }
    final folder = a['op'] == 'uploadFolder';
    await _start(
      client,
      t,
      ctx,
      folder ? 'sync/copy' : 'operations/copyfile',
      folder
          ? {'srcFs': src, 'dstFs': '$dstFs$name', 'createEmptySrcDirs': true}
          : {
              'srcFs': p.dirname(src),
              'srcRemote': p.basename(src),
              'dstFs': dstFs,
              'dstRemote': name,
            },
      config: {'IgnoreExisting': true},
    );
    if (retry) await _checkUploaded(client, t);
  }

  /// IgnoreExisting skips a taken name without an error, so a retry (which
  /// skipped the stat) is done only when the file there is this one by
  /// rclone's own test: same size and modification time. A folder is done
  /// only when every source file is there with its size. A no-op for other
  /// ops, so reattached jobs can call it too.
  Future<void> _checkUploaded(RcloneRcClient client, TaskRecord t) async {
    final a = t.args;
    if (a['op'] == 'uploadFolder') return _checkFolderUploaded(client, t);
    if (a['op'] != 'uploadFile') return;
    final name = a['name']! as String, src = a['src']! as String;
    final dstFs = driveFolderFs(
      a['remote']! as String,
      a['destFolderId']! as String,
    );
    final Map<String, dynamic> st;
    try {
      st = await client.call('operations/stat', {'fs': dstFs, 'remote': name});
    } on RcException catch (e) {
      throw _rcError(e);
    }
    final item = st['item'];
    if (item is! Map) {
      throw TaskError('"$name" did not reach the destination folder');
    }
    final local = File(src).statSync();
    if (local.type == FileSystemEntityType.notFound) {
      throw TaskError('"$name" no longer exists on this Mac');
    }
    final mod = DateTime.tryParse('${item['ModTime']}');
    if (item['Size'] == local.size &&
        mod != null &&
        mod.difference(local.modified).abs() < const Duration(seconds: 1)) {
      return;
    }
    throw TaskError('"$name" already exists in the destination folder');
  }

  Future<void> _checkFolderUploaded(RcloneRcClient client, TaskRecord t) async {
    final a = t.args;
    final name = a['name']! as String, src = a['src']! as String;
    final dstFs = driveFolderFs(
      a['remote']! as String,
      a['destFolderId']! as String,
    );
    final Map<String, int> local;
    try {
      // Off the UI isolate: a large folder takes seconds to stat.
      local = await Isolate.run(
        () => {
          // Links are skipped, as rclone skips them without --links.
          for (final e in Directory(
            src,
          ).listSync(recursive: true, followLinks: false))
            if (e is File) p.relative(e.path, from: src): e.lengthSync(),
        },
      );
    } on FileSystemException {
      // The source moved or went away after rclone reported success: nothing
      // left to compare against, and a re-run could only fail.
      return;
    }
    if (local.isEmpty) return;
    final Map<String, dynamic> res;
    try {
      res = await client.call(
        'operations/list',
        {
          'fs': '$dstFs$name',
          'remote': '',
          'opt': {'recurse': true, 'filesOnly': true},
        },
        // A recursive Drive listing of a big folder outlasts the 5 s default.
        const Duration(minutes: 5),
      );
    } on RcException catch (e) {
      throw _rcError(e);
    }
    final remote = {
      for (final i in (res['list'] as List?) ?? const [])
        if (i is Map) '${i['Path']}': i['Size'],
    };
    final differ = local.entries.where((e) => remote[e.key] != e.value).length;
    if (differ == 0) return;
    throw TaskError(
      '$differ of ${local.length} files in "$name" are missing or differ in '
      'the destination folder (existing files were kept)',
    );
  }

  Future<void> _start(
    RcloneRcClient client,
    TaskRecord t,
    TaskContext ctx,
    String method,
    Map<String, Object?> params, {
    required Map<String, Object?> config,
    String? dst,
  }) async {
    final RcJob job;
    try {
      job = await client.startJob(
        method,
        params,
        group: 'task/${t.id}',
        config: config,
      );
    } on RcException catch (e) {
      throw _rcError(e);
    }
    ctx.saveResume({
      'jobId': job.id,
      'executeId': job.executeId,
      'group': 'task/${t.id}',
      'dst': ?dst,
    });
    if (ctx.isCancelled) {
      await _stop(job);
      throw const TaskError('Stopped');
    }
    await _poll(client, t, ctx);
  }

  /// Picks a non-colliding name and holds it until [body] settles; clears
  /// this run's leftovers if it fails.
  Future<void> _withFreshDst(
    TaskRecord t,
    String dir,
    Future<void> Function(String dst) body, {
    bool reusePrevious = false,
  }) async {
    await _stopStale(t);
    final prev = t.resume['dst'];
    final dst =
        reusePrevious && prev is String && !_claimed.contains(p.join(dir, prev))
        ? prev
        : freeName(
            localSafeName(t.args['name']! as String),
            (c) =>
                _claimed.contains(p.join(dir, c)) ||
                FileSystemEntity.typeSync(p.join(dir, c)) !=
                    FileSystemEntityType.notFound,
          );
    final path = p.join(dir, dst);
    if (!p.isWithin(dir, p.normalize(path))) {
      throw TaskError('"$dst" is not a valid name for a download');
    }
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
            if (st.error.isEmpty) throw const TaskError('Copy failed');
            final net = isNetworkError(st.error);
            throw TaskError(st.error, retryable: net, network: net);
          }
        }
        failures = 0;
      } on RcException catch (e) {
        // A busy socket is not a lost job; give up after ~3 s of silence.
        if (++failures >= 6) throw _rcError(e);
      }
      await Future<void>.delayed(pollInterval);
    }
  }

  /// Retryable; tagged network only by the message of an rclone reply.
  /// Status 0 is the local rc socket (rclone restarting or down), whose
  /// "connection refused" says nothing about the internet.
  static TaskError _rcError(RcException e) => TaskError(
    e.message,
    retryable: true,
    network: e.status != 0 && isNetworkError(e.message),
  );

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
          trashed: a['trashed'] == true,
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
