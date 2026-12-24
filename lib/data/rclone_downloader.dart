import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import '../core/platform/path_utils.dart';
import 'transfer_runner.dart' show driveFolderFs, freeName;

/// Parsed progress snapshot from a single rclone `--use-json-log` line.
class RcloneStatsUpdate {
  const RcloneStatsUpdate({
    required this.bytes,
    required this.totalBytes,
    required this.speedBytesPerSec,
    this.etaSeconds,
  });

  final int bytes;
  final int totalBytes;
  final double speedBytesPerSec;
  final int? etaSeconds;
}

/// Parses a single JSON log line emitted by `rclone --use-json-log --stats ...`.
///
/// Returns `null` if the line is not valid JSON or does not contain a `stats` object.
RcloneStatsUpdate? parseRcloneJsonLogLine(String line) {
  final trimmed = line.trim();
  if (trimmed.isEmpty || !trimmed.startsWith('{')) return null;

  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map<String, dynamic>) return null;
    final stats = decoded['stats'];
    if (stats is! Map<String, dynamic>) return null;

    final bytes = (stats['bytes'] as num?)?.toInt() ?? 0;
    final totalBytes = (stats['totalBytes'] as num?)?.toInt() ?? 0;
    final speed = (stats['speed'] as num?)?.toDouble() ?? 0.0;
    final rawEta = stats['eta'];
    final etaSeconds = rawEta is num && rawEta.isFinite ? rawEta.round() : null;

    return RcloneStatsUpdate(
      bytes: bytes,
      totalBytes: totalBytes,
      speedBytesPerSec: speed,
      etaSeconds: etaSeconds,
    );
  } catch (_) {
    return null;
  }
}

/// Manages fast multi-stream `rclone copy` downloads with configurable concurrency cap.
class RcloneDownloader {
  RcloneDownloader({
    required this._downloadsDir,
    this._rcloneBin = '/opt/homebrew/bin/rclone',
    this._rcloneConfigPath = '',
    this._remoteName = 'gdrive',
    this._multiThreadStreams = 8,
    this._maxConcurrentDownloads = 2,
  });

  String _downloadsDir;
  String _rcloneBin;
  String _rcloneConfigPath;
  String _remoteName;
  int _multiThreadStreams;
  int _maxConcurrentDownloads;

  final _controller = StreamController<List<DownloadJob>>.broadcast();
  final Map<String, DownloadJob> _jobs = <String, DownloadJob>{};
  final Map<String, Process> _processes = <String, Process>{};
  final Set<String> _activeIds = <String>{};
  final Queue<DriveFile> _queue = Queue<DriveFile>();
  final Set<String> _queuedIds = <String>{};
  final Set<String> _cancelledIds = <String>{};
  // The current job's token per id: a run whose token is stale leaves state alone.
  final Map<String, int> _tokens = <String, int>{};
  int _nextToken = 0;
  final Map<String, Future<void>> _runs = <String, Future<void>>{};
  bool _disposed = false;

  Stream<List<DownloadJob>> get stream => _controller.stream;

  List<DownloadJob> get currentDownloads => List.unmodifiable(_jobs.values);

  int get activeCount => _activeIds.length;
  int get queuedCount => _queue.length;

  void updateBackendSettings(RcloneBackendSettings settings) {
    _downloadsDir = settings.downloadsDir;
    _rcloneBin = settings.rcloneBinaryPath;
    _rcloneConfigPath = settings.rcloneConfigPath;
    _remoteName = settings.remoteName.trim().isEmpty
        ? 'gdrive'
        : settings.remoteName.trim();
    _multiThreadStreams = settings.multiThreadStreams.clamp(1, 16);
    _maxConcurrentDownloads = settings.maxConcurrentDownloads.clamp(1, 4);
    _pumpQueue();
  }

  Future<DownloadJob> startDownload(DriveFile video) async {
    if (_disposed) {
      return DownloadJob(
        id: video.id,
        name: video.name,
        relPath: video.relPath,
        destPath: p.join(_downloadsDir, video.name),
        state: DownloadState.error,
        startedAt: DateTime.now(),
        error: 'Downloader disposed',
      );
    }

    final existing = _jobs[video.id];
    if (existing != null && existing.state == DownloadState.downloading) {
      return existing;
    }

    _cancelledIds.remove(video.id);
    // A free, single-segment name: never overwrite what is in the folder,
    // and never leave it (Drive names may hold `/` or be `..`).
    final destPath = p.join(
      _downloadsDir,
      freeName(
        localSafeName(video.name),
        (c) =>
            _jobs.values.any(
              (j) =>
                  j.state == DownloadState.downloading &&
                  j.destPath.toLowerCase() ==
                      p.join(_downloadsDir, c).toLowerCase(),
            ) ||
            FileSystemEntity.typeSync(p.join(_downloadsDir, c)) !=
                FileSystemEntityType.notFound,
      ),
    );
    final initialJob = DownloadJob(
      id: video.id,
      name: video.name,
      relPath: video.relPath,
      destPath: destPath,
      state: DownloadState.downloading,
      startedAt: DateTime.now(),
      totalBytes: video.size,
    );

    _jobs[video.id] = initialJob;
    _tokens[video.id] = ++_nextToken;
    _emit();

    // An id still active is a cancelled run whose rclone has not exited yet.
    if (_activeIds.length < _maxConcurrentDownloads &&
        !_activeIds.contains(video.id)) {
      _activeIds.add(video.id);
      _runs[video.id] = _runProcess(video, initialJob, _tokens[video.id]!);
    } else if (!_queuedIds.contains(video.id)) {
      _queuedIds.add(video.id);
      _queue.addLast(video);
    }
    return initialJob;
  }

  Future<DownloadJob> retryDownload(DriveFile video) async {
    final existing = _jobs[video.id];
    if (existing != null && existing.state == DownloadState.downloading) {
      return existing;
    }
    _jobs.remove(video.id);
    return startDownload(video);
  }

  void _pumpQueue() {
    if (_disposed) return;
    final waiting = <DriveFile>[];
    while (_activeIds.length < _maxConcurrentDownloads && _queue.isNotEmpty) {
      final next = _queue.removeFirst();
      if (_activeIds.contains(next.id)) {
        waiting.add(next); // its previous run is still exiting
        continue;
      }
      _queuedIds.remove(next.id);
      if (_cancelledIds.contains(next.id)) continue;
      final job = _jobs[next.id];
      if (job == null || job.state != DownloadState.downloading) continue;
      _activeIds.add(next.id);
      _runs[next.id] = _runProcess(next, job, _tokens[next.id]!);
    }
    for (final w in waiting.reversed) {
      _queue.addFirst(w);
    }
  }

  Future<void> _runProcess(
    DriveFile video,
    DownloadJob initialJob,
    int token,
  ) async {
    bool isCurrent() => _tokens[video.id] == token;
    final errorLines = <String>[];
    StreamSubscription<String>? stdoutSub;
    StreamSubscription<String>? stderrSub;

    try {
      if (!File(_rcloneBin).existsSync()) {
        throw FileSystemException('rclone binary not found', _rcloneBin);
      }

      final dir = Directory(_downloadsDir);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }

      final args = <String>[
        if (_rcloneConfigPath.isNotEmpty) ...<String>[
          '--config',
          _rcloneConfigPath,
        ],
        'copyto',
        // By folder id where known: a folder's name in the path can be stale.
        if (video.parentId case final String folder)
          '${driveFolderFs(_remoteName, folder)}'
              '${p.posix.basename(video.relPath)}'
        else
          '$_remoteName:${video.relPath}',
        initialJob.destPath,
        if (video.trashed) '--drive-trashed-only',
        '--ignore-existing',
        '--multi-thread-streams',
        '$_multiThreadStreams',
        '--stats',
        '500ms',
        '--stats-log-level',
        'NOTICE',
        '--use-json-log',
      ];

      final proc = await Process.start(_rcloneBin, args);
      if (!isCurrent() || _cancelledIds.contains(video.id) || _disposed) {
        proc.kill();
        await proc.exitCode;
        return;
      }
      _processes[video.id] = proc;

      void handleLine(String line) {
        final stats = parseRcloneJsonLogLine(line);
        if (stats != null) {
          if (!isCurrent()) return;
          final current = _jobs[video.id] ?? initialJob;
          if (current.state == DownloadState.downloading) {
            _jobs[video.id] = DownloadJob(
              id: current.id,
              name: current.name,
              relPath: current.relPath,
              destPath: current.destPath,
              state: DownloadState.downloading,
              startedAt: current.startedAt,
              bytesTransferred: stats.bytes,
              totalBytes: stats.totalBytes > 0
                  ? stats.totalBytes
                  : current.totalBytes,
              speedBytesPerSec: stats.speedBytesPerSec,
              etaSeconds: stats.etaSeconds,
            );
            _emit();
          }
          return;
        }
        if (line.trim().isNotEmpty) {
          errorLines.add(line.trim());
          if (errorLines.length > 20) {
            errorLines.removeAt(0);
          }
        }
      }

      // A malformed byte must not fail a transfer that exited 0.
      stdoutSub = proc.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(handleLine);
      stderrSub = proc.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(handleLine);
      // Taken now: a pipe that closes before the process exits would be
      // missed by a later asFuture and cost the full timeout.
      final pipesDone =
          Future.wait(<Future<void>>[
            stdoutSub.asFuture<void>(),
            stderrSub.asFuture<void>(),
          ]).catchError((Object e) {
            AppLogger.instance.warn(
              'RcloneDownloader',
              'Error draining rclone output pipes for ${video.id}',
              e,
            );
            return <void>[];
          });

      final exitCode = await proc.exitCode;
      // Let both pipes drain so the last error line is not lost; bounded in
      // case a grandchild process keeps a pipe open.
      await pipesDone.timeout(
        const Duration(seconds: 2),
        onTimeout: () => <void>[],
      );
      await Future.wait(<Future<void>>[stdoutSub.cancel(), stderrSub.cancel()]);
      _processes.remove(video.id);
      if (!isCurrent()) return;

      final current = _jobs[video.id] ?? initialJob;
      if (_cancelledIds.contains(video.id)) {
        _jobs[video.id] = DownloadJob(
          id: current.id,
          name: current.name,
          relPath: current.relPath,
          destPath: current.destPath,
          state: DownloadState.cancelled,
          startedAt: current.startedAt,
          bytesTransferred: current.bytesTransferred,
          totalBytes: current.totalBytes,
        );
      } else if (exitCode == 0) {
        _jobs[video.id] = DownloadJob(
          id: current.id,
          name: current.name,
          relPath: current.relPath,
          destPath: current.destPath,
          state: DownloadState.done,
          startedAt: current.startedAt,
          bytesTransferred: current.totalBytes > 0
              ? current.totalBytes
              : current.bytesTransferred,
          totalBytes: current.totalBytes,
        );
      } else {
        final msg = errorLines.isNotEmpty
            ? errorLines.last
            : 'rclone copy failed (exit $exitCode)';
        AppLogger.instance.warn(
          'RcloneDownloader',
          'Download failed for ${video.name}: $msg',
        );
        _jobs[video.id] = DownloadJob(
          id: current.id,
          name: current.name,
          relPath: current.relPath,
          destPath: current.destPath,
          state: DownloadState.error,
          startedAt: current.startedAt,
          bytesTransferred: current.bytesTransferred,
          totalBytes: current.totalBytes,
          error: msg.length > 300 ? msg.substring(msg.length - 300) : msg,
        );
      }
      _emit();
    } catch (e, st) {
      await stdoutSub?.cancel();
      await stderrSub?.cancel();
      _processes.remove(video.id);
      AppLogger.instance.error(
        'RcloneDownloader',
        'Exception downloading ${video.name}',
        e,
        st,
      );
      if (!isCurrent()) return;
      final current = _jobs[video.id] ?? initialJob;
      _jobs[video.id] = DownloadJob(
        id: current.id,
        name: current.name,
        relPath: current.relPath,
        destPath: current.destPath,
        state: _cancelledIds.contains(video.id)
            ? DownloadState.cancelled
            : DownloadState.error,
        startedAt: current.startedAt,
        error: e.toString(),
      );
      _emit();
    } finally {
      _activeIds.remove(video.id);
      unawaited(_runs.remove(video.id)); // this run's own future
      _pumpQueue();
    }
  }

  void _stopProcess(Process proc) {
    proc.kill();
    final timer = Timer(const Duration(seconds: 2), () {
      proc.kill(ProcessSignal.sigkill);
    });
    unawaited(proc.exitCode.whenComplete(timer.cancel));
  }

  Future<void> cancelDownload(String videoId) async {
    _cancelledIds.add(videoId);
    _queuedIds.remove(videoId);
    _queue.removeWhere((v) => v.id == videoId);
    // The slot stays taken until rclone has exited: the run frees it.
    final proc = _processes[videoId];
    if (proc != null) _stopProcess(proc);

    final current = _jobs[videoId];
    if (current != null && current.state == DownloadState.downloading) {
      _jobs[videoId] = DownloadJob(
        id: current.id,
        name: current.name,
        relPath: current.relPath,
        destPath: current.destPath,
        state: DownloadState.cancelled,
        startedAt: current.startedAt,
        bytesTransferred: current.bytesTransferred,
        totalBytes: current.totalBytes,
      );
      _emit();
    }
    final run = _runs[videoId];
    if (run != null) {
      await run;
    } else {
      _pumpQueue();
    }
  }

  void clearFinishedDownloads() {
    _jobs.removeWhere((_, job) => job.state != DownloadState.downloading);
    _emit();
  }

  void _emit() {
    if (!_controller.isClosed) {
      _controller.add(currentDownloads);
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    _queue.clear();
    _queuedIds.clear();
    _activeIds.clear();
    final activeRuns = _runs.values.toList();
    for (final proc in _processes.values) {
      _stopProcess(proc);
    }
    _processes.clear();
    if (activeRuns.isNotEmpty) {
      await Future.wait(activeRuns)
          .timeout(const Duration(seconds: 3), onTimeout: () => <void>[]);
    }
    await _controller.close();
  }
}
