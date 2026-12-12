import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import '../core/platform/path_utils.dart';

/// Top-level MP4/MOV ISO BMFF container layout inspected from the file header.
enum MediaBoxLayout {
  /// `moov` appears before `mdat` (faststart): only the head chunk is needed.
  fastStart,

  /// `mdat` appears before `moov` (index at end) or container puts cues at end.
  indexAtEnd,

  /// Not an MP4/MOV/MKV/WebM container or header too small to classify.
  unknown,
}

/// Classifies the box layout of an MP4/MOV/MKV/WebM header slice.
///
/// For ISO BMFF containers (`ftyp`), walks top-level boxes inside [header]:
/// if `moov` precedes `mdat`, returns [MediaBoxLayout.fastStart]; if `mdat`
/// precedes `moov` (or `mdat` extends past [header]), returns
/// [MediaBoxLayout.indexAtEnd]. For Matroska/WebM (EBML magic `0x1A45DFA3`),
/// cues usually sit at the end, so returns [MediaBoxLayout.indexAtEnd].
MediaBoxLayout classifyMediaHeader(Uint8List header) {
  if (header.length < 12) return MediaBoxLayout.unknown;

  // Matroska / WebM EBML header (`1A 45 DF A3`).
  if (header[0] == 0x1A &&
      header[1] == 0x45 &&
      header[2] == 0xDF &&
      header[3] == 0xA3) {
    return MediaBoxLayout.indexAtEnd;
  }

  // ISO BMFF / QuickTime: first box is typically `ftyp` or `wide`/`free`.
  final data = ByteData.sublistView(header);
  var offset = 0;
  var sawIsoBox = false;
  while (offset + 8 <= header.length) {
    final size32 = data.getUint32(offset);
    final type = String.fromCharCodes(header, offset + 4, offset + 8);
    if (type == 'ftyp' || type == 'moov' || type == 'mdat' || type == 'wide') {
      sawIsoBox = true;
    }
    if (type == 'moov') return MediaBoxLayout.fastStart;
    if (type == 'mdat') return MediaBoxLayout.indexAtEnd;

    int boxSize;
    if (size32 == 1) {
      if (offset + 16 > header.length) break;
      final hi = data.getUint32(offset + 8);
      final lo = data.getUint32(offset + 12);
      boxSize = (hi << 32) | lo;
    } else if (size32 == 0) {
      break;
    } else {
      boxSize = size32;
    }
    if (boxSize < 8 || offset + boxSize > header.length) {
      return sawIsoBox ? MediaBoxLayout.indexAtEnd : MediaBoxLayout.unknown;
    }
    offset += boxSize;
  }
  return sawIsoBox ? MediaBoxLayout.indexAtEnd : MediaBoxLayout.unknown;
}

/// Result of one background prewarm pass.
typedef PrewarmOutcome = ({bool warmed, MediaBoxLayout layout, int bytesRead});

/// Runs inside a background isolate so a stalled NFS mount never blocks the UI.
PrewarmOutcome prewarmVideoPathSync(
  String mountDir,
  String relPath, {
  int headBytes = 64 * 1024,
  int tailBytes = 1024 * 1024,
}) {
  final path = resolveLocalFilePathSync(mountDir, relPath);
  if (path == null || path.isEmpty) {
    return (warmed: false, layout: MediaBoxLayout.unknown, bytesRead: 0);
  }
  RandomAccessFile? raf;
  try {
    final file = File(path);
    raf = file.openSync();
    final length = raf.lengthSync();
    if (length <= 0) {
      return (warmed: false, layout: MediaBoxLayout.unknown, bytesRead: 0);
    }

    final headCount = length < headBytes ? length : headBytes;
    final head = raf.readSync(headCount);
    var totalRead = head.length;
    final layout = classifyMediaHeader(head);

    // Only fetch the trailing index when the container places moov/cues at the
    // end and the file is larger than what the head read already covered.
    if (layout == MediaBoxLayout.indexAtEnd && length > headCount) {
      final tailOffset = length > tailBytes ? length - tailBytes : headCount;
      final toRead = length - tailOffset;
      if (toRead > 0) {
        raf.setPositionSync(tailOffset);
        final tail = raf.readSync(toRead);
        totalRead += tail.length;
      }
    }
    return (warmed: true, layout: layout, bytesRead: totalRead);
  } on FileSystemException {
    return (warmed: false, layout: MediaBoxLayout.unknown, bytesRead: 0);
  } finally {
    try {
      raf?.closeSync();
    } on FileSystemException {
      // Best-effort close on stale NFS handles.
    }
  }
}

/// Largest picture a selection reads end to end.
const int imagePrewarmMaxBytes = 32 * 1024 * 1024;

/// What a selection warms: the whole picture, the video head/tail, or only the
/// parent directory listing (non-media, or a picture over the cap).
enum PrewarmKind { video, image, directory }

/// Lists the parent folder of [relPath] so rclone's cold directory lookups are
/// cached before the file is opened. Runs in the isolate. Returns whether the
/// listing succeeded, so a failed one is tried again on the next selection.
bool warmParentDirSync(String mountDir, String relPath) {
  final path = resolveLocalFilePathSync(mountDir, relPath);
  if (path == null || path.isEmpty) return false;
  try {
    Directory(p.dirname(path)).listSync(followLinks: false);
    return true;
  } on FileSystemException {
    // Best-effort: a stale or missing folder just stays cold.
    return false;
  }
}

/// Reads a whole picture sequentially so rclone's VFS caches it. Isolate-only.
///
/// The index's size can be stale, so the opened file's length is checked
/// again: a picture past [maxBytes] is not read, and a read stops at
/// [maxBytes] if the file grows while it runs.
PrewarmOutcome prewarmImagePathSync(
  String mountDir,
  String relPath, {
  int maxBytes = imagePrewarmMaxBytes,
}) {
  const unknown = (warmed: false, layout: MediaBoxLayout.unknown, bytesRead: 0);
  final path = resolveLocalFilePathSync(mountDir, relPath);
  if (path == null || path.isEmpty) return unknown;
  RandomAccessFile? raf;
  try {
    raf = File(path).openSync();
    if (raf.lengthSync() > maxBytes) return unknown;
    var total = 0;
    while (total < maxBytes) {
      final want = maxBytes - total;
      final chunk = raf.readSync(want < 1024 * 1024 ? want : 1024 * 1024);
      if (chunk.isEmpty) break;
      total += chunk.length;
    }
    return (
      warmed: total > 0,
      layout: MediaBoxLayout.unknown,
      bytesRead: total,
    );
  } on FileSystemException {
    return unknown;
  } finally {
    try {
      raf?.closeSync();
    } on FileSystemException {
      // Best-effort close on stale NFS handles.
    }
  }
}

/// One prewarm pass: lists the parent folder, then warms [relPath] as [kind].
/// Runs in the isolate.
PrewarmOutcome prewarmSync(String mountDir, String relPath, PrewarmKind kind) {
  final listed = warmParentDirSync(mountDir, relPath);
  return switch (kind) {
    PrewarmKind.video => prewarmVideoPathSync(mountDir, relPath),
    PrewarmKind.image => prewarmImagePathSync(mountDir, relPath),
    PrewarmKind.directory => (
      warmed: listed,
      layout: MediaBoxLayout.unknown,
      bytesRead: 0,
    ),
  };
}

/// Debounced, single-flight, isolate-backed VFS cache prewarmer for selected
/// mounted videos and pictures.
///
/// Implements the app-side TTFF optimization from `docs/phase2/streaming.md`:
/// selecting a video warms the cold NFS directory `stat` + first 64 KiB chunk,
/// and for index-at-end MP4/MKV files also pre-reads the trailing 1 MiB so the
/// `moov`/Cues index is already cached in rclone's VFS before IINA opens it.
///
/// Selection only, never hover: rclone answers each small read by fetching about
/// 35 MB (`--vfs-read-ahead` plus `--buffer-size`), so warming every card that
/// stops under the pointer starves the video being played.
///
/// Pictures up to [imagePrewarmMaxBytes] are read whole. Every selected file also
/// gets its parent directory listed, so files opened from search, smart folders
/// or recents skip the cold component lookups.
class VideoStreamPrewarmer {
  VideoStreamPrewarmer({
    this.debounce = const Duration(milliseconds: 350),
    this.maxRemembered = 32,
    this.timeout = const Duration(seconds: 10),
    @visibleForTesting bool? enabledOverride,
    @visibleForTesting
    Future<PrewarmOutcome> Function(String mountDir, String relPath)?
    runnerOverride,
  }) : _enabled =
           enabledOverride ?? !Platform.environment.containsKey('FLUTTER_TEST'),
       _runner = runnerOverride == null
           ? _defaultRunner
           : ((mountDir, relPath, kind) => kind == PrewarmKind.directory
                 ? Future<PrewarmOutcome>.value((
                     warmed: false,
                     layout: MediaBoxLayout.unknown,
                     bytesRead: 0,
                   ))
                 : runnerOverride(mountDir, relPath));

  final Duration debounce;
  final int maxRemembered;
  final Duration timeout;
  final bool _enabled;
  final Future<PrewarmOutcome> Function(
    String mountDir,
    String relPath,
    PrewarmKind kind,
  )
  _runner;

  Timer? _debounceTimer;
  final LinkedHashSet<String> _warmedKeys = LinkedHashSet<String>();
  int _cacheGeneration = 0;
  bool _inFlight = false;
  bool _disposed = false;
  ({String key, String mountDir, String relPath, PrewarmKind kind})? _pending;

  static Future<PrewarmOutcome> _defaultRunner(
    String mountDir,
    String relPath,
    PrewarmKind kind,
  ) => Isolate.run(() => prewarmSync(mountDir, relPath, kind));

  /// Schedules a debounced background prewarm for [video] on [mountDir].
  /// Calling again replaces any unstarted timer; rapid arrowing causes zero
  /// Drive traffic.
  void schedule({required DriveFile video, required String mountDir}) {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    // A newer selection supersedes one still queued behind the running pass.
    _pending = null;
    if (_disposed || !_enabled) return;
    if (!video.inMyDrive || video.relPath.isEmpty) return;
    if (mountDir.isEmpty) return;

    final key = '${video.id}:${video.modifiedTime}:${video.size}';
    if (_warmedKeys.contains(key)) return;

    final kind = switch (video) {
      _ when video.isVideo => PrewarmKind.video,
      _ when video.isImage && video.size <= imagePrewarmMaxBytes =>
        PrewarmKind.image,
      _ => PrewarmKind.directory,
    };
    _debounceTimer = Timer(debounce, () {
      if (_disposed) return;
      _enqueue(
        key: key,
        mountDir: mountDir,
        relPath: video.relPath,
        kind: kind,
      );
    });
  }

  /// Cancels any pending debounce timer (e.g. when selection clears or mount goes
  /// offline).
  void cancelPending() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _pending = null;
  }

  /// Clears remembered warmed keys (e.g. after VFS cache clear or remount).
  void clearCache() {
    _cacheGeneration++;
    _warmedKeys.clear();
    // Queued before the clear: what it would warm may be gone (eject, remount).
    _pending = null;
  }

  void _enqueue({
    required String key,
    required String mountDir,
    required String relPath,
    required PrewarmKind kind,
  }) {
    if (_warmedKeys.contains(key)) return;
    if (_inFlight) {
      // Coalesce: keep only the latest target to run after the current pass.
      _pending = (key: key, mountDir: mountDir, relPath: relPath, kind: kind);
      return;
    }
    unawaited(_run(key: key, mountDir: mountDir, relPath: relPath, kind: kind));
  }

  Future<void> _run({
    required String key,
    required String mountDir,
    required String relPath,
    required PrewarmKind kind,
  }) async {
    _inFlight = true;
    final gen = _cacheGeneration;
    var handedOffToStalledWorker = false;
    try {
      var timedOut = false;
      final work = _runner(mountDir, relPath, kind);
      final outcome = await work.timeout(
        timeout,
        onTimeout: () {
          timedOut = true;
          return (warmed: false, layout: MediaBoxLayout.unknown, bytesRead: 0);
        },
      );
      if (timedOut) {
        // Keep the single-flight slot occupied until the underlying NFS worker
        // actually exits so rapid selections cannot pile up blocked isolates.
        handedOffToStalledWorker = true;
        unawaited(
          work
              .then<void>(
                (lateOutcome) {
                  if (!_disposed &&
                      lateOutcome.warmed &&
                      gen == _cacheGeneration) {
                    _rememberWarmed(key);
                  }
                },
                onError: (Object _) {
                  // Stalled worker failed; slot will still be released below.
                },
              )
              .whenComplete(_releaseWorkerSlot),
        );
        return;
      }
      if (_disposed) return;
      if (outcome.warmed && gen == _cacheGeneration) {
        _rememberWarmed(key);
      }
    } catch (e) {
      AppLogger.instance.warn('VideoStreamPrewarmer', 'Prewarm skipped', e);
    } finally {
      if (!handedOffToStalledWorker) {
        _releaseWorkerSlot();
      }
    }
  }

  void _rememberWarmed(String key) {
    _warmedKeys.remove(key);
    _warmedKeys.add(key);
    while (_warmedKeys.length > maxRemembered) {
      _warmedKeys.remove(_warmedKeys.first);
    }
  }

  void _releaseWorkerSlot() {
    _inFlight = false;
    final next = _pending;
    _pending = null;
    if (!_disposed && next != null && !_warmedKeys.contains(next.key)) {
      unawaited(
        _run(
          key: next.key,
          mountDir: next.mountDir,
          relPath: next.relPath,
          kind: next.kind,
        ),
      );
    }
  }

  void dispose() {
    _disposed = true;
    cancelPending();
    _warmedKeys.clear();
  }
}
