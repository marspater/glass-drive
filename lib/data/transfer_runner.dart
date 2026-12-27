import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import '../core/services/drive_library_service.dart';
import '../core/tasks/task_models.dart';
import '../core/platform/path_utils.dart';
import '../core/platform/rclone_rc_client.dart';

/// Latest byte counts of a running transfer, kept in memory only.
typedef TransferProgress = ({
  int bytes,
  int total,
  double speed,
  int? etaSeconds,
});

String _remoteOf(RcloneBackendSettings s) =>
    s.remoteName.trim().isEmpty ? 'gdrive' : s.remoteName.trim();

/// Where a download's file is now; `shared` if its path names another too.
/// `relPath` can hold a folder's name from before the last sync, so
/// `folderId`, where Drive gave it, says which folder the file is in.
typedef DownloadSource = ({
  String name,
  String relPath,
  bool trashed,
  String? folderId,
  bool shared,
});

/// Why a single-file download is refused: it names its source by path.
const sharedPathMessage =
    'Another file in the same folder has this name, so the wrong one could be '
    'downloaded. Rename one of them and try again.';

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
  bool moveSource = false,
}) => {
  'op': isFolder ? 'uploadFolder' : 'uploadFile',
  'src': src,
  'name': name,
  'destFolderId': destFolderId,
  'destRelPath': destRelPath,
  'remote': _remoteOf(settings),
  'size': size,
  // A move (Command-drag): the source goes to the Trash once Drive has it.
  if (moveSource) 'moveSource': true,
};

/// A plain file. Dart lists named pipes and sockets as [File]s, and opening
/// a pipe blocks until a writer appears; rclone skips both, so do we.
bool _isRegular(File f) => FileSystemEntity.isFileSync(f.path);

/// One local file as a move compares it with Drive.
/// [changedUs] is the inode change time: a replaced file, or one whose
/// mtime was set back, cannot keep it.
typedef LocalDigest = ({int size, int modifiedMs, int changedUs, String md5});

/// The MD5 of [f], or null once it holds more than [maxBytes] or [deadline]
/// passes while reading.
String? fileMd5(File f, {int? maxBytes, DateTime? deadline}) {
  final sink = _DigestSink();
  final input = md5.startChunkedConversion(sink);
  final raf = f.openSync();
  try {
    final buf = Uint8List(1 << 20);
    var total = 0;
    for (var n = raf.readIntoSync(buf); n > 0; n = raf.readIntoSync(buf)) {
      total += n;
      if (maxBytes != null && total > maxBytes) return null;
      if (deadline != null && DateTime.now().isAfter(deadline)) return null;
      input.add(Uint8List.sublistView(buf, 0, n));
    }
  } finally {
    raf.closeSync();
  }
  input.close();
  return sink.value.toString();
}

/// Size, modification time and (with [hash]) MD5 of [src], keyed '' for a
/// file or by relative path under a folder. Null when [src] is gone or holds
/// a link, which an upload skips and a move therefore cannot prove.
Map<String, LocalDigest>? localDigests(String src, {bool hash = true}) {
  LocalDigest digest(File f) {
    final st = f.statSync();
    final md5Hex = hash ? fileMd5(f)! : '';
    return (
      size: st.size,
      modifiedMs: st.modified.millisecondsSinceEpoch,
      changedUs: st.changed.microsecondsSinceEpoch,
      md5: md5Hex,
    );
  }

  try {
    switch (FileSystemEntity.typeSync(src, followLinks: false)) {
      case FileSystemEntityType.file:
        return {'': digest(File(src))};
      case FileSystemEntityType.directory:
        final out = <String, LocalDigest>{};
        for (final e in Directory(
          src,
        ).listSync(recursive: true, followLinks: false)) {
          if (e is Link) return null;
          if (e is File && _isRegular(e)) {
            out[p.relative(e.path, from: src)] = digest(e);
          }
        }
        return out;
      default:
        return null;
    }
  } on FileSystemException {
    return null;
  }
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// Reads one byte of [src] (or of every file under it) so the File Provider
/// downloads iCloud placeholders. The rclone mount runs from launchd, where
/// macOS refuses that download with EDEADLK ("resource deadlock avoided");
/// this app may trigger it. Returns how many files were placeholders.
int materializeLocalSource(String src) {
  var touched = 0;
  void touch(File f) {
    final raf = f.openSync();
    try {
      raf.readSync(1);
      touched++;
    } finally {
      raf.closeSync();
    }
  }

  if (FileSystemEntity.isDirectorySync(src)) {
    for (final e in Directory(
      src,
    ).listSync(recursive: true, followLinks: false)) {
      if (e is File && _isRegular(e)) touch(e);
    }
  } else {
    if (_isRegular(File(src))) touch(File(src));
  }
  return touched;
}

final _driveId = RegExp(r'^[A-Za-z0-9_-]+$');

void _validateRemote(String remote) {
  if (remote.isEmpty || remote.contains(RegExp('[,:]'))) {
    throw ArgumentError.value(remote, 'remote', 'bad remote name');
  }
}

/// `<remote>,root_folder_id=<id>:` addresses a Drive folder by id, so a stale
/// `rel_path` can never misroute a transfer.
String driveFolderFs(String remote, String folderId, {bool trashed = false}) {
  // A stray `,` or `:` would change backend options or the path.
  if (!_driveId.hasMatch(folderId)) {
    throw ArgumentError.value(folderId, 'folderId', 'not a Drive id');
  }
  _validateRemote(remote);
  // rclone lists a trashed file only with trashed_only set.
  return '$remote${trashed ? ',trashed_only=true' : ''}'
      ',root_folder_id=$folderId:';
}

/// `name (2).ext`, `name (3).ext`, ... for the first name not taken.
/// If [name] already ends with ` (k)` before the extension (e.g.
/// `report (2).pdf`), increments from `k + 1` instead of producing
/// `report (2) (2).pdf`.
String freeName(String name, bool Function(String candidate) taken) {
  if (!taken(name)) return name;
  final ext = p.extension(name);
  final rawStem = p.basenameWithoutExtension(name);
  final numbered = RegExp(r'^(.*) \((\d+)\)$').firstMatch(rawStem);
  final stem = numbered != null ? numbered.group(1)! : rawStem;
  final start = numbered != null
      ? (int.tryParse(numbered.group(2)!) ?? 1) + 1
      : 2;
  for (var n = start; ; n++) {
    final c = '$stem ($n)$ext';
    if (!taken(c)) return c;
  }
}

int _atomicWriteSeq = 0;

/// Writes [bytes] atomically to [path] via a same-directory temp file,
/// flushing to disk before renaming over [path].
void atomicWriteBytesSync(String path, List<int> bytes) {
  final dir = p.dirname(path);
  final tmp = File(
    p.join(
      dir,
      '.${p.basename(path)}.${pid}_${DateTime.now().microsecondsSinceEpoch}_${_atomicWriteSeq++}.tmp',
    ),
  );
  try {
    final raf = tmp.openSync(mode: FileMode.write);
    try {
      raf.writeFromSync(bytes);
      raf.flushSync();
    } finally {
      raf.closeSync();
    }
    tmp.renameSync(path);
  } catch (_) {
    if (tmp.existsSync()) {
      try {
        tmp.deleteSync();
      } on FileSystemException {
        // Best-effort cleanup of temp file.
      }
    }
    rethrow;
  }
}

/// Offloads [atomicWriteBytesSync] to a background isolate.
Future<void> atomicWriteBytes(String path, List<int> bytes) =>
    Isolate.run(() => atomicWriteBytesSync(path, bytes));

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

  /// Moves a moved upload's verified source to the Trash. Set by the app.
  Future<void> Function(String path)? trashSource;

  /// Told when a moved upload's source stays because Drive's copy could
  /// not be proven identical: the move became a copy. Set by the app.
  void Function(String path)? sourceKept;

  /// Where a download's file is now, null if unknown. Set by the app.
  Future<DownloadSource?> Function(String fileId)? placeOf;

  /// Downloads cloud placeholders under a source before rclone reads it.
  /// Replaceable in tests.
  Future<void> Function(String src) materialize = (src) =>
      Isolate.run(() => materializeLocalSource(src));

  final _progress = <int, TransferProgress>{};
  // Cancel signal of each run: Cancel abandons a stalled step (a Drive
  // lookup, a placeholder download, the move check, a kept job's stop)
  // instead of holding the task slot until it returns or times out.
  final _stops = <int, Completer<void>>{};
  final _jobs = <int, RcJob>{};
  final _reattached = <int>{};
  // dst paths of runs in flight. Case- and form-insensitive like the default
  // APFS volume, so `Clip.mp4`, `clip.mp4` and NFC/NFD `Café` never share
  // one file.
  final _claimed = HashSet<String>(
    equals: (a, b) => _claimKey(a) == _claimKey(b),
    hashCode: (s) => _claimKey(s).hashCode,
  );
  // Claimed dst paths whose job never confirmed its stop: rclone may still
  // write there, so the name and partial file stay until it lets go.
  // shortcut: checked only when a download starts, and in memory only (a
  // partial kept at quit stays on disk); add a timer or persist if needed.
  final _kept = HashMap<String, RcJob>(
    equals: (a, b) => _claimKey(a) == _claimKey(b),
    hashCode: (s) => _claimKey(s).hashCode,
  );

  /// Lowercased, with combining marks dropped and Latin letters folded to
  /// their base, so both Unicode forms of a name give one key.
  // shortcut: folds only U+00C0–U+017F and drops marks, so `Café` also
  // claims `Cafe` (a harmless " (2)"); use a real NFD if names outside
  // Latin-1/Extended-A (e.g. Vietnamese) collide.
  static String _claimKey(String s) => String.fromCharCodes([
    for (final r in s.toLowerCase().runes)
      if (r < 0x300 || r > 0x36F)
        r >= 0xC0 && r <= 0x17F ? _latinBase.codeUnitAt(r - 0xC0) : r,
  ]);

  // Generated: the first code point of each one's NFD.
  static const _latinBase =
      'AAAAAAÆCEEEEIIIIÐNOOOOO×ØUUUUYÞßaaaaaaæceeeeiiiiðnooooo÷øuuuuyþy'
      'AaAaAaCcCcCcCcDdĐđEeEeEeEeEeGgGgGgGgHhĦħIiIiIiIiIıĲĳJjKkĸLlLlLlĿŀŁł'
      'NnNnNnŉŊŋOoOoOoŒœRrRrRrSsSsSsSsTtTtŦŧUuUuUuUuUuUuWwYyYZzZzZzſ';

  @override
  final String kind;

  TransferProgress? progressOf(int taskId) => _progress[taskId];

  @override
  Future<void> run(TaskRecord t, TaskContext ctx) async {
    final stop = _stops[t.id] = Completer<void>();
    try {
      final client = rc;
      if (_reattached.remove(t.id)) {
        final path = _dstPath(t);
        if (client == null) {
          // rclone quit between the reattach probe and this run; its job went
          // with it, so the leftover partial file can go too.
          _cleanup(path);
          throw const TaskError(
            'rclone control channel is not available',
            retryable: true,
          );
        }
        if (path != null) _claimed.add(path);
        try {
          await _poll(client, t, ctx);
          return await _finishUpload(client, t, ctx);
        } catch (_) {
          if (!_kept.containsKey(path)) _claimed.remove(path);
          _cleanup(path);
          rethrow;
        } finally {
          if (!_kept.containsKey(path)) _claimed.remove(path);
        }
      }
      // Checked at run time, so a Retry or a queued task follows a file that
      // was renamed, moved or trashed since.
      final a = t.args;
      final ask = placeOf;
      final folder = a['op'] == 'downloadFolder';
      if ((a['op'] == null || folder) && ask != null) {
        final now = await _orStop(t, ask(a['fileId']! as String));
        if (now != null && folder) {
          // Addressed by id: only the Trash changes where rclone looks.
          a['trashed'] = now.trashed;
        } else if (now != null) {
          a['name'] = now.name;
          a['relPath'] = now.relPath;
          a['trashed'] = now.trashed;
          a['folderId'] = now.folderId;
          if (now.shared) throw const TaskError(sharedPathMessage);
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
      if (_stops[t.id] == stop) _stops.remove(t.id);
      _progress.remove(t.id);
      _jobs.remove(t.id);
    }
  }

  /// [work], or `Stopped` as soon as [t]'s run is cancelled; a late result
  /// or error of [work] is dropped.
  Future<T> _orStop<T>(TaskRecord t, Future<T> work) {
    final stop = _stops[t.id];
    if (stop == null) return work;
    work.ignore();
    if (stop.isCompleted) return Future.error(const TaskError('Stopped'));
    return Future.any([
      work,
      stop.future.then<T>((_) => throw const TaskError('Stopped')),
    ]);
  }

  @override
  Future<void> cancel(TaskRecord t) async {
    final stop = _stops[t.id];
    if (stop != null && !stop.isCompleted) stop.complete();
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
        // An unverified move would trash its source, so it finishes in run,
        // where the verified checkpoint is saved first.
        final unverifiedMove =
            t.args['moveSource'] == true && t.resume['verified'] != true;
        if (!st.finished || (st.success && unverifiedMove)) {
          _reattached.add(t.id);
          return TaskState.running;
        }
        if (st.success) {
          try {
            await _finishUpload(client, t);
            return TaskState.done;
          } on TaskError catch (e) {
            if (e.retryable) return TaskState.paused; // rc hiccup: ask later
            t
              ..error = e.message
              ..canRetry = e.canRetry;
            return TaskState.failed;
          }
        }
        t.error = st.error;
        _cleanup(_dstPath(t));
        return TaskState.failed;
      }
    }
    if (_looksComplete(t)) return TaskState.done;
    _cleanup(_dstPath(t));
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
                trashed: a['trashed'] == true,
              ),
              'dstFs': p.join(dir, dst),
              'createEmptySrcDirs': true,
            },
            // UpdateOlder: a retry must not replace a file edited since.
            config: {'MultiThreadStreams': a['streams'], 'UpdateOlder': true},
            dst: dst,
          ),
          // A retry fills the same folder; sync/copy skips what is there.
          reusePrevious: true,
        );
      case null:
        final dir = a['dir']! as String;
        final remote = a['remote']! as String;
        _validateRemote(remote);
        final trashed = a['trashed'] == true;
        final relPath = a['relPath']! as String;
        final folderId = a['folderId'] as String?;
        return _withFreshDst(
          t,
          dir,
          (dst) => _start(
            client,
            t,
            ctx,
            'operations/copyfile',
            {
              'srcFs': folderId != null
                  ? driveFolderFs(remote, folderId, trashed: trashed)
                  : trashed
                  ? '$remote,trashed_only=true:'
                  : '$remote:',
              'srcRemote': folderId != null
                  ? p.posix.basename(relPath)
                  : relPath,
              'dstFs': dir,
              'dstRemote': dst,
            },
            config: {'MultiThreadStreams': a['streams']},
            dst: dst,
          ),
        );
      case final other:
        throw TaskError('Unknown transfer operation: $other');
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
    await _orStop(t, _stopStale(t));
    if (a['rolledBack'] == true) {
      throw TaskError(
        '"$name" was not replaced and the original is being put back. '
        'Upload it again and choose Replace',
        canRetry: false,
      );
    }
    // A later attempt would find its own earlier upload; IgnoreExisting
    // already keeps that from being overwritten.
    final retry =
        t.resume['jobId'] != null ||
        a['resumeUpload'] == true ||
        a['mergeFolder'] == true;
    if (ctx.isCancelled) throw const TaskError('Stopped');
    if (!retry) {
      final Map<String, dynamic> st;
      try {
        st = await _orStop(t, _stat(client, dstFs, name));
      } on RcException catch (e) {
        throw _rcError(e);
      }
      if (st['item'] != null) {
        throw TaskError(
          '"$name" already exists in the destination folder',
          canRetry: false,
        );
      }
    }
    if (await FileSystemEntity.type(src) == FileSystemEntityType.notFound) {
      // A move verified and trashed just before the app (and rclone) quit.
      if (a['moveSource'] == true && t.resume['verified'] == true) return;
      final localName = p.basename(src);
      throw TaskError(
        '"$localName" no longer exists on this Mac',
        canRetry: false,
      );
    }
    try {
      // shortcut: a read stuck in File Provider cannot be interrupted, so
      // Cancel abandons it (its isolate ends when the read returns).
      await _orStop(t, materialize(src));
    } on FileSystemException catch (e) {
      throw TaskError(
        'Could not read "$name" on this Mac'
        '${e.osError == null ? '' : ': ${e.osError!.message}'}',
        retryable: true,
      );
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
    // IgnoreExisting reports success on a skipped name: a move checks always.
    if (retry || a['moveSource'] == true) await _finishUpload(client, t, ctx);
  }

  /// Looks up [name] in a Drive folder. rclone lists the whole folder to do
  /// it, which takes seconds for a few thousand files: far past the 5 s rc
  /// default meant for local calls.
  static Future<Map<String, dynamic>> _stat(
    RcloneRcClient client,
    String fs,
    String name, {
    Map<String, Object?>? opt,
  }) => client.call('operations/stat', {
    'fs': fs,
    'remote': name,
    'opt': ?opt,
  }, const Duration(minutes: 2));

  /// Checks an upload landed and, for a moved item, moves the source to the
  /// Trash. The source stays put unless [_sameContentOnDrive] proves it.
  Future<void> _finishUpload(
    RcloneRcClient client,
    TaskRecord t, [
    TaskContext? ctx,
  ]) async {
    final src = t.args['src'];
    final trash = trashSource;
    final move = t.args['moveSource'] == true && src is String && trash != null;
    // Verified and trashed by a run the app quit after: already finished.
    if (move &&
        t.resume['verified'] == true &&
        await FileSystemEntity.type(src) == FileSystemEntityType.notFound) {
      return;
    }
    // Abandoned on Cancel: a late answer then never reaches the trash below.
    await _orStop(t, _checkUploaded(client, t));
    if (!move) return;
    if (!await _orStop(t, _sameContentOnDrive(client, t))) {
      AppLogger.instance.warn(
        'TransferRunner',
        'Kept "$src": Drive does not hold the same content for every file',
      );
      sourceKept?.call(src);
      return;
    }
    // Cancel during verification still means stop: keep the source.
    if (ctx?.isCancelled ?? false) throw const TaskError('Stopped');
    ctx?.saveResume({...t.resume, 'verified': true});
    try {
      await trash(src);
    } catch (e) {
      // The upload is done either way; the source simply stays.
      AppLogger.instance.warn('TransferRunner', 'Could not trash "$src"', e);
    }
  }

  /// Whether Drive holds exactly what is at the source now: every local file
  /// by MD5, no links (rclone skips them), and nothing added or changed
  /// while hashing. Anything it cannot prove is false, so the source stays.
  Future<bool> _sameContentOnDrive(RcloneRcClient client, TaskRecord t) async {
    final a = t.args;
    final name = a['name']! as String, src = a['src']! as String;
    final folder = a['op'] == 'uploadFolder';
    final dstFs = driveFolderFs(
      a['remote']! as String,
      a['destFolderId']! as String,
    );
    final local = await Isolate.run(() => localDigests(src));
    if (local == null || local.isEmpty) return false;
    const hash = {
      'showHash': true,
      'hashTypes': ['md5'],
    };
    final Map<String, Object?> remote;
    try {
      if (folder) {
        final res = await client.call('operations/list', {
          'fs': '$dstFs$name',
          'remote': '',
          'opt': {'recurse': true, 'filesOnly': true, ...hash},
        }, const Duration(minutes: 5));
        remote = {
          for (final i in (res['list'] as List?) ?? const [])
            if (i is Map) '${i['Path']}': _md5Of(i),
        };
      } else {
        final st = await _stat(client, dstFs, name, opt: hash);
        remote = {'': _md5Of(st['item'])};
      }
    } on RcException {
      return false;
    }
    for (final MapEntry(:key, :value) in local.entries) {
      final md5 = remote[key];
      if (md5 is! String || md5.toLowerCase() != value.md5) return false;
    }
    // Edited, replaced or added since hashing began: what would be trashed
    // is not what was checked.
    final now = await Isolate.run(() => localDigests(src, hash: false));
    if (now == null || now.length != local.length) return false;
    for (final MapEntry(:key, :value) in now.entries) {
      final was = local[key];
      if (was == null ||
          was.size != value.size ||
          was.modifiedMs != value.modifiedMs ||
          was.changedUs != value.changedUs) {
        return false;
      }
    }
    return true;
  }

  static Object? _md5Of(Object? item) {
    if (item is! Map) return null;
    final hashes = item['Hashes'];
    return hashes is Map ? hashes['md5'] : null;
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
      st = await _stat(client, dstFs, name);
    } on RcException catch (e) {
      throw _rcError(e);
    }
    final item = st['item'];
    if (item is! Map) {
      throw TaskError('"$name" did not reach the destination folder');
    }
    final local = await File(src).stat();
    if (local.type == FileSystemEntityType.notFound) {
      throw TaskError(
        '"${p.basename(src)}" no longer exists on this Mac',
        canRetry: false,
      );
    }
    final mod = DateTime.tryParse('${item['ModTime']}');
    if (item['Size'] == local.size &&
        mod != null &&
        mod.difference(local.modified).abs() < const Duration(seconds: 1)) {
      return;
    }
    throw TaskError(
      '"$name" already exists in the destination folder',
      canRetry: false,
    );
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
            if (e is File && _isRegular(e))
              p.relative(e.path, from: src): e.lengthSync(),
        },
      );
    } on PathNotFoundException {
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
    if (ctx.isCancelled) throw const TaskError('Stopped');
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
      await _stopOrKeep(t, job);
      throw const TaskError('Stopped');
    }
    await _poll(client, t, ctx);
  }

  /// Picks a non-colliding name and holds it until [body] settles (longer
  /// if its job's stop is unconfirmed); clears this run's leftovers if it
  /// fails.
  Future<void> _withFreshDst(
    TaskRecord t,
    String dir,
    Future<void> Function(String dst) body, {
    bool reusePrevious = false,
  }) async {
    await _orStop(t, _stopStale(t));
    // Before the name pick, so a retry can reuse its own kept folder; all at
    // once, so several hung jobs cost one wait.
    await _orStop(
      t,
      Future.wait([
        for (final MapEntry<String, RcJob>(key: kept, value: job)
            in _kept.entries.toList())
          _stop(job).then((gone) {
            if (gone && _kept[kept] == job) {
              _kept.remove(kept);
              _claimed.remove(kept);
              _cleanup(kept);
            }
          }),
      ]),
    );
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
      if (!_kept.containsKey(path)) _claimed.remove(path);
      if (!ok) _cleanup(_dstPath(t));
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
      if (ctx.isCancelled) {
        // The caller removes the partial file next, once the job is stopped.
        await _stopOrKeep(t, job);
        throw const TaskError('Stopped');
      }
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
            final transient = net || _isTransientTransferError(st.error);
            final rateLimited = _isRateLimitError(st.error);
            throw TaskError(
              st.error,
              retryable: transient || rateLimited,
              rateLimited: rateLimited,
              network: net,
            );
          }
        }
        failures = 0;
      } on RcException catch (e) {
        // A busy socket is not a lost job; give up after ~3 s of silence.
        if (++failures >= 6) {
          await _stopOrKeep(t, job);
          throw _rcError(e);
        }
      }
      await Future<void>.delayed(pollInterval);
    }
  }

  static bool _isRateLimitError(String message) {
    final m = message.toLowerCase();
    return m.contains('ratelimitexceeded') ||
        m.contains('rate limit') ||
        m.contains('quota exceeded') ||
        m.contains('http 429');
  }

  static bool _isTransientTransferError(String message) {
    final m = message.toLowerCase();
    return m.contains('internal error') ||
        m.contains('backend error') ||
        m.contains('temporarily unavailable') ||
        m.contains('service unavailable') ||
        m.contains('bad gateway') ||
        m.contains('gateway timeout') ||
        m.contains('error 500') ||
        m.contains('error 502') ||
        m.contains('error 503') ||
        m.contains('error 504') ||
        m.contains('googleapi: error 5') ||
        m.contains('token expired');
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
          parentId: a['folderId'] as String?,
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

  /// Stops [job]; true once it is known to have let go: finished, unknown to
  /// this rclone, or rclone gone. Never throws, so callers keep their own
  /// error.
  Future<bool> _stop(RcJob job) async {
    final client = rc;
    if (client == null) return true;
    // Ids restart at 1 with each rclone process: stop only our own job.
    bool over(RcJobStatus? s) =>
        s == null || s.executeId != job.executeId || s.finished;
    try {
      if (over(await client.jobStatus(job.id))) return true;
      await client.stopJob(job.id);
      // job/stop only signals: wait (about 3 s) for the job to let go.
      for (var i = 0; i < 6; i++) {
        if (over(await client.jobStatus(job.id))) return true;
        await Future<void>.delayed(pollInterval);
      }
    } on RcException catch (e) {
      // Refused: rclone is gone, and its job with it. A timeout, a broken
      // reply or a missing socket (the mount script removes it at start)
      // proves nothing.
      if (e.status == 0 && e.message.contains('Connection refused')) {
        return true;
      }
      AppLogger.instance.warn('TransferRunner', 'Could not stop job', e);
    } on FormatException {
      // A job/status reply without an id: nothing to tell by.
    }
    return false;
  }

  /// Stops [job]; if that is unconfirmed, [t]'s dst stays claimed in [_kept].
  Future<void> _stopOrKeep(TaskRecord t, RcJob job) async {
    final path = _dstPath(t);
    if (!await _stop(job) && path != null) _kept[path] = job;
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
  void _cleanup(String? path) {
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
