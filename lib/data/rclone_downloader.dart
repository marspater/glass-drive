import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/models/drive_models.dart';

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
    final etaSeconds = rawEta is num ? rawEta.round() : null;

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

/// Manages fast multi-stream `rclone copy` downloads to `~/Downloads`.
class RcloneDownloader {
  RcloneDownloader({
    required this.downloadsDir,
    this.rcloneBin = '/opt/homebrew/bin/rclone',
  });

  final String downloadsDir;
  final String rcloneBin;

  final _controller = StreamController<List<DownloadJob>>.broadcast();
  final Map<String, DownloadJob> _jobs = {};
  final Map<String, Process> _processes = {};
  final Set<String> _cancelledIds = {};

  Stream<List<DownloadJob>> get stream => _controller.stream;

  List<DownloadJob> get currentDownloads => List.unmodifiable(_jobs.values);

  Future<DownloadJob> startDownload(DriveVideo video) async {
    final existing = _jobs[video.id];
    if (existing != null && existing.state == DownloadState.downloading) {
      return existing;
    }

    _cancelledIds.remove(video.id);
    final destPath = p.join(downloadsDir, video.name);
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
    _emit();

    unawaited(_runProcess(video, initialJob));
    return initialJob;
  }

  Future<void> _runProcess(DriveVideo video, DownloadJob initialJob) async {
    final errorLines = <String>[];
    try {
      final dir = Directory(downloadsDir);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }

      final proc = await Process.start(rcloneBin, [
        'copy',
        'gdrive:${video.relPath}',
        downloadsDir,
        '--multi-thread-streams',
        '8',
        '--stats',
        '500ms',
        '--stats-log-level',
        'NOTICE',
        '--use-json-log',
      ]);
      _processes[video.id] = proc;

      void handleLine(String line) {
        final stats = parseRcloneJsonLogLine(line);
        if (stats != null) {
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

      final stdoutSub = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(handleLine);
      final stderrSub = proc.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(handleLine);

      final exitCode = await proc.exitCode;
      await Future.wait([stdoutSub.cancel(), stderrSub.cancel()]);
      _processes.remove(video.id);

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
    } catch (e) {
      _processes.remove(video.id);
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
    }
  }

  Future<void> cancelDownload(String videoId) async {
    _cancelledIds.add(videoId);
    final proc = _processes.remove(videoId);
    if (proc != null) {
      proc.kill(ProcessSignal.sigterm);
    }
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
    for (final proc in _processes.values) {
      proc.kill(ProcessSignal.sigterm);
    }
    _processes.clear();
    await _controller.close();
  }
}
