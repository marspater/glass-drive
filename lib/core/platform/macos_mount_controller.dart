import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import 'rclone_rc_client.dart';
import '../logging/app_logger.dart';
import '../models/drive_models.dart';
import 'host_platform_bridge.dart';

class MacosMountController implements MountController {
  MacosMountController({
    String? homeDir,
    this.mountBinary = '/sbin/mount',
    this.launchctlBinary = '/bin/launchctl',
    this.idBinary = '/usr/bin/id',
    this.dfBinary = '/bin/df',
    this.duBinary = '/usr/bin/du',
    Future<int> Function()? pendingVfsUploads,
    DateTime Function()? now,
  }) : _homeDir = homeDir ?? requireHomeDir(),
       _pendingVfsUploadsOverride = pendingVfsUploads,
       _metricsNow = now ?? DateTime.now;

  /// Test seam for [_pendingVfsUploads].
  final Future<int> Function()? _pendingVfsUploadsOverride;

  /// Test seam for disk metrics cache TTL expiration.
  final DateTime Function() _metricsNow;

  static const String launchAgentLabel = 'com.marspater.rclone-gdrive';

  static final RegExp _mountDirLineRegex = RegExp(
    r'''^MOUNT_DIR=(?:"([^"]*)"|'([^']*)'|([^\s#]+))''',
    multiLine: true,
  );
  static final RegExp _mountHostLineRegex = RegExp(
    r'''^MOUNT_HOST=(?:"([^"]*)"|'([^']*)'|([^\s#]+))''',
    multiLine: true,
  );
  static final RegExp _serveNfsRegex = RegExp(
    r'''^(.+?)\s+serve\s+nfs\s+'?([^\s:']+):''',
    multiLine: true,
  );
  static final RegExp _validHostRegex = RegExp(r'^[a-zA-Z0-9.-]+$');
  static final RegExp _iniSectionRegex = RegExp(r'^\[([^\]]+)\]\s*$');

  final String _homeDir;
  final String mountBinary;
  final String launchctlBinary;
  final String idBinary;
  final String dfBinary;
  final String duBinary;

  String? _cachedUid;
  ({int bytes, DateTime at})? _vfsCacheBytesCache;
  ({int bytes, DateTime at})? _freeDiskBytesCache;
  int _diskMetricsCacheEpoch = 0;

  void _invalidateDiskMetricsCache() {
    _diskMetricsCacheEpoch++;
    _vfsCacheBytesCache = null;
    _freeDiskBytesCache = null;
  }

  Future<MountStatus>? _restartInFlight;
  Future<MountApplyResult>? _applyInFlight;
  String? _applyInFlightJson;
  // Every caller's beforeRemount for the apply in flight, joiners included.
  final List<Future<void> Function()> _beforeRemount =
      <Future<void> Function()>[];
  bool _remountStarted = false;
  Future<int>? _clearCacheInFlight;

  /// The folder last seen mounted, and when; only that folder may reuse it.
  ({String dir, DateTime at})? _mountConfirmed;

  /// Bumped by each probe and invalidation: a probe publishes its answer only
  /// if nothing newer started after it, so a slow one cannot undo a newer miss.
  int _mountProbeEpoch = 0;

  void _invalidateMountConfirmation() {
    _mountProbeEpoch++;
    _mountConfirmed = null;
  }

  void _publishMountProbe(int epoch, String dir, bool mounted, DateTime at) {
    if (epoch != _mountProbeEpoch) return;
    if (mounted) _startPending = null;
    _mountConfirmed = mounted ? (dir: dir, at: at) : null;
  }

  /// How long rclone may take to serve the mount on a busy Mac. launchd can
  /// hold a restarted job back for its 10 s ThrottleInterval before the mount
  /// script starts its 30 s wait, so allow 45 s total.
  static const Duration _startBudget = Duration(seconds: 45);

  @visibleForTesting
  static const Duration startBudget = _startBudget;

  static const Duration _diskMetricsCacheTtl = Duration(seconds: 60);

  @visibleForTesting
  static const Duration diskMetricsCacheTtl = _diskMetricsCacheTtl;

  /// When the last start was sent, until its mount is seen.
  DateTime? _startPending;

  /// The launchctl calls of a start, one start at a time.
  Future<ProcessResult>? _launching;

  String _activeMountDir(RcloneBackendSettings settings) =>
      settings.mountDir.trim().isNotEmpty
      ? settings.mountDir.trim()
      : defaultMountDir;

  /// Folders rclone refreshed, with when; insertion order is age order.
  final Map<String, DateTime> _warmedVfsDirs = <String, DateTime>{};
  final Set<String> _warmingVfsDirs = <String>{};

  /// Bumped when rclone stops or restarts: warmups belong to one instance.
  int _vfsGeneration = 0;

  void _resetVfsWarmups() {
    _vfsGeneration++;
    _warmedVfsDirs.clear();
    _warmingVfsDirs.clear();
  }

  static const Duration _mountedCacheTtl = Duration(seconds: 15);
  static const int _maxWarmedVfsDirs = 32;

  /// A refreshed listing goes stale as Drive changes; warm it again after.
  static const Duration _warmedVfsTtl = Duration(minutes: 5);

  String get defaultMountDir => p.join(_homeDir, 'RcloneDrive');
  String get mountScriptPath =>
      p.join(_homeDir, '.local', 'bin', 'rclone-gdrive-mount.sh');
  String get launchAgentPlistPath =>
      p.join(_homeDir, 'Library', 'LaunchAgents', '$launchAgentLabel.plist');
  String get vfsCacheDirPath =>
      p.normalize(p.join(_homeDir, 'Library', 'Caches', 'rclone', 'vfs'));
  String get nfsCacheDirPath =>
      p.normalize(p.join(_homeDir, 'Library', 'Caches', 'rclone', 'nfs'));
  String get settingsFilePath => p.join(
    _homeDir,
    'Library',
    'Application Support',
    'DriveGallery',
    'glass_drive_settings.json',
  );
  String get rcDirPath =>
      p.join(_homeDir, 'Library', 'Application Support', 'DriveGallery', 'rc');
  String get rcSocketPath => p.join(rcDirPath, 'rc.sock');
  String get mountLogPath =>
      p.join(_homeDir, 'Library', 'Logs', 'rclone-gdrive.log');

  @override
  Future<MountStatus> getStatus({String? error}) async {
    final settings = await loadSettings();
    return _collectStatus(settings: settings, error: error);
  }

  Future<MountStatus> _collectStatus({
    required RcloneBackendSettings settings,
    String? error,
    bool fast = false,
  }) async {
    final activeMountDir = _activeMountDir(settings);
    final epoch = ++_mountProbeEpoch;
    DateTime? checkedAt;
    final (
      mountedState,
      vfsCacheBytes,
      launchAgentLoaded,
      freeDiskBytes,
      availableRemotes,
      recentLogTail,
      rcloneBinaryExists,
      rcloneConfigExists,
    ) = await (
      // Stamped when the check answers, not after the slower work below.
      _isMounted(mountDir: activeMountDir).then((m) {
        checkedAt = DateTime.now();
        return m;
      }),
      _getVfsCacheBytes(fast: fast),
      _isLaunchAgentLoaded(),
      _getFreeDiskBytes(fast: fast),
      fast
          ? Future<List<String>>.value(const <String>[])
          : listRemotes(
              rcloneBinaryPath: settings.rcloneBinaryPath,
              rcloneConfigPath: settings.rcloneConfigPath,
            ),
      readRecentMountLogs(maxLines: 30),
      File(settings.rcloneBinaryPath).exists(),
      File(settings.rcloneConfigPath).exists(),
    ).wait;

    final mounted = mountedState == true;
    _publishMountProbe(epoch, activeMountDir, mounted, checkedAt!);

    return MountStatus(
      mounted: mounted,
      mountDir: activeMountDir,
      mountHost: settings.mountHost,
      vfsCacheBytes: vfsCacheBytes,
      vfsCachePolicy: '${settings.vfsCacheMaxAge} sliding',
      launchAgentLoaded: launchAgentLoaded == true,
      error: error,
      freeDiskBytes: freeDiskBytes,
      availableRemotes: availableRemotes,
      recentLogTail: recentLogTail,
      rcloneBinaryExists: rcloneBinaryExists,
      rcloneConfigExists: rcloneConfigExists,
    );
  }

  @override
  Future<bool> ensureMounted({bool forceCheck = false}) async {
    // The user ejected: opening a file must not quietly bring the mount back.
    if (_ejected) return false;
    // A kickstart now would kill the mount an apply or restart is waiting for.
    while (true) {
      final busy = _applyInFlight ?? _restartInFlight;
      if (busy == null) break;
      try {
        await busy;
      } on Object {
        // Its caller handles the failure; the checks below see the outcome.
      }
    }
    final settings = await loadSettings();
    final targetMountDir = _activeMountDir(settings);
    if (!forceCheck) {
      final confirmed = _mountConfirmed;
      if (confirmed != null &&
          confirmed.dir == targetMountDir &&
          DateTime.now().difference(confirmed.at) < _mountedCacheTtl) {
        return true;
      }
    }
    final epoch = ++_mountProbeEpoch;
    final mountedState = await _isMounted(mountDir: targetMountDir);
    _publishMountProbe(
      epoch,
      targetMountDir,
      mountedState == true,
      DateTime.now(),
    );
    if (mountedState == true) return true;
    // Unknown (e.g. /sbin/mount timed out): fail closed without kickstarting a
    // potentially healthy mount.
    if (mountedState == null) {
      return false;
    }

    final plistFile = File(launchAgentPlistPath);
    if (!await plistFile.exists()) {
      return false;
    }

    final uid = await _getUid();
    if (uid == null) {
      return false;
    }

    // An eject may have started while the checks above were waiting.
    if (_ejected) return false;
    final res = await _startLaunchAgent(
      uid,
      mountDir: targetMountDir,
      join: true,
    );
    if (_ejected) return false;
    const shortest = Duration(seconds: 6);
    final started = res.exitCode == 0 ? _startPending : null;
    final left = started == null
        ? shortest
        : _startBudget - DateTime.now().difference(started);
    return _pollUntilMounted(
      mountDir: targetMountDir,
      join: true,
      budget: left > shortest ? left : shortest,
    );
  }

  @override
  Future<MountStatus> startOrRestartMount() {
    final existing = _restartInFlight;
    if (existing != null) {
      return existing;
    }
    final future = _performStartOrRestart();
    _restartInFlight = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_restartInFlight, future)) {
          _restartInFlight = null;
        }
      }),
    );
    return future;
  }

  var _ejected = false;

  @override
  Future<MountStatus> unmount() async {
    final settings = await loadSettings();
    final mountDir = _activeMountDir(settings);
    final initialMounted = await _isMounted(mountDir: mountDir);
    if (initialMounted != false) {
      // Uploads live in rclone's cache until written: stopping now strands them.
      // When mount state is unknown (timed out), fail closed unless we can
      // confirm zero pending uploads.
      var pending = 0;
      try {
        pending = await _pendingVfsUploads();
      } on Object catch (e) {
        // Known mounted but no answer (no RC socket, or rclone too busy):
        // the cache's own dirty markers still show what is not uploaded.
        int? dirty;
        if (initialMounted != null) {
          AppLogger.instance.warn(
            'MountController',
            'Upload count unavailable, reading cache metadata: $e',
          );
          try {
            dirty = await _dirtyVfsCacheItems(
              remote: settings.remoteName.trim(),
            );
          } on FileSystemException catch (error) {
            AppLogger.instance.warn(
              'MountController',
              'Cannot read the cache metadata before eject: $error',
            );
          }
        }
        if (dirty == null) {
          return _collectStatus(
            settings: settings,
            error:
                'Could not verify mount status or pending uploads before ejecting. '
                'Try again once the system responds.',
          );
        }
        pending = dirty;
      }
      if (pending > 0) {
        return _collectStatus(
          settings: settings,
          error:
              '$pending upload${pending == 1 ? ' is' : 's are'} still being '
              'written to Drive. Eject when ${pending == 1 ? 'it finishes' : 'they finish'}.',
        );
      }
    }
    _ejected = true; // from here a pending file open must not restart the agent
    // A launchctl call already sent would undo the bootout below.
    while (_launching != null) {
      await _launching;
    }
    _startPending = null;
    _invalidateMountConfirmation();
    _resetVfsWarmups();
    final uid = await _getUid();
    final loadedState = uid != null ? await _isLaunchAgentLoaded() : false;
    if (uid != null && loadedState != false) {
      // The agent's exit trap unmounts; bootout also stops launchd restarting it.
      await _runWithTimeout(launchctlBinary, <String>[
        'bootout',
        'gui/$uid/$launchAgentLabel',
      ], timeout: _launchctlTimeout);
    }
    var mounted = true;
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (mounted && DateTime.now().isBefore(deadline)) {
      mounted =
          (await _isMounted(mountDir: mountDir, deadline: deadline)) != false;
      if (mounted) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
    if (mounted) {
      // A stale NFS mount can hang umount itself.
      await _runWithTimeout('/sbin/umount', <String>[mountDir]);
      mounted = (await _isMounted(mountDir: mountDir)) != false;
    }
    _ejected = !mounted;
    return _collectStatus(
      settings: settings,
      error: mounted ? 'Could not eject $mountDir: it is still in use' : null,
    );
  }

  Future<MountStatus> _performStartOrRestart() async {
    _ejected = false;
    _invalidateMountConfirmation();
    final settings = await loadSettings();
    final err = await _restartLaunchAgentAndWait(
      mountDir: _activeMountDir(settings),
      join: true,
    );
    return _collectStatus(settings: settings, error: err, fast: true);
  }

  /// Warms rclone's VFS directory cache asynchronously for [relPath] via the
  /// local rc Unix socket (`vfs/refresh`) so opening a video inside a cold
  /// folder avoids a 2–6s directory listing round-trip on double-click.
  @override
  Future<void> warmVfsDirectory(String relPath) async {
    if (_ejected || Platform.environment.containsKey('FLUTTER_TEST')) return;
    final normalized = relPath.replaceAll(RegExp(r'^/+|/+$'), '');
    final warmedAt = _warmedVfsDirs[normalized];
    if (warmedAt != null &&
        DateTime.now().difference(warmedAt) < _warmedVfsTtl) {
      return;
    }
    if (_warmingVfsDirs.contains(normalized)) return;
    _warmingVfsDirs.add(normalized);
    final generation = _vfsGeneration;
    RcloneRcClient? client;
    try {
      final type = await FileSystemEntity.type(rcSocketPath);
      if (type == FileSystemEntityType.notFound ||
          _ejected ||
          generation != _vfsGeneration) {
        return;
      }
      // Synchronous on rclone's side: the answer says whether the folder was
      // listed, which an `_async` job id does not. The caller never waits.
      client = RcloneRcClient(
        rcSocketPath,
        timeout: const Duration(seconds: 30),
      );
      final res = await client.call('vfs/refresh', <String, Object?>{
        if (normalized.isNotEmpty) 'dir': normalized,
        'recursive': 'false',
      });
      final result = res['result'];
      final ok =
          result is Map &&
          result.isNotEmpty &&
          result.values.every((v) => v == 'OK');
      if (ok && !_ejected && generation == _vfsGeneration) {
        _warmedVfsDirs
          ..remove(normalized)
          ..[normalized] = DateTime.now();
        while (_warmedVfsDirs.length > _maxWarmedVfsDirs) {
          _warmedVfsDirs.remove(_warmedVfsDirs.keys.first);
        }
      }
    } on Object {
      // Best-effort warmup: ignore if rc socket is unavailable or busy.
    } finally {
      client?.close();
      // A newer instance may already be warming the same folder.
      if (generation == _vfsGeneration) _warmingVfsDirs.remove(normalized);
    }
  }

  Future<String?> _restartLaunchAgentAndWait({
    required String mountDir,
    bool join = false,
  }) async {
    final plistFile = File(launchAgentPlistPath);
    if (!await plistFile.exists()) {
      return 'LaunchAgent plist not found at $launchAgentPlistPath';
    }

    final uid = await _getUid();
    if (uid == null) {
      return 'Failed to determine current user UID';
    }

    final res = await _startLaunchAgent(uid, mountDir: mountDir, join: join);

    if (res.exitCode != 0) {
      final stderrText = (res.stderr as String? ?? '').trim();
      final msg = stderrText.isNotEmpty
          ? stderrText
          : 'launchctl exited with code ${res.exitCode}';
      AppLogger.instance.warn('MountController', 'Restart failed: $msg');
      return msg;
    }

    final mounted = await _pollUntilMounted(
      mountDir: mountDir,
      budget: _startBudget,
      join: join,
    );
    if (!mounted) {
      final msg = 'Timed out waiting for RcloneDrive mount at $mountDir';
      AppLogger.instance.warn('MountController', msg);
      return msg;
    }
    return null;
  }

  @override
  Future<int> clearVfsStreamingCache() {
    final existing = _clearCacheInFlight;
    if (existing != null) {
      return existing;
    }
    final future = _performClearVfsStreamingCache();
    _clearCacheInFlight = future;
    void done([Object? _]) {
      if (identical(_clearCacheInFlight, future)) _clearCacheInFlight = null;
    }

    // The caller gets the error from [future]; this branch must not rethrow.
    unawaited(future.then(done, onError: done));
    return future;
  }

  /// Uploads rclone still holds in its cache (in progress or queued).
  Future<int> _pendingVfsUploads() async {
    final override = _pendingVfsUploadsOverride;
    if (override != null) return override();
    final client = RcloneRcClient(rcSocketPath);
    try {
      final d = (await client.vfsStats())['diskCache'];
      // A missing counter is no evidence of zero uploads: fail closed.
      if (d is! Map ||
          d['uploadsInProgress'] is! num ||
          d['uploadsQueued'] is! num) {
        throw StateError('no upload counters in disk cache stats');
      }
      return (d['uploadsInProgress'] as num).toInt() +
          (d['uploadsQueued'] as num).toInt();
    } finally {
      client.close();
    }
  }

  /// Cache items rclone marked as not yet uploaded (`"Dirty": true` in the
  /// `vfsMeta` tree beside the cache), read while rclone is not running.
  Future<int> _dirtyVfsCacheItems({String? remote}) async {
    final meta = Directory(p.join(p.dirname(vfsCacheDirPath), 'vfsMeta'));
    if (!await meta.exists()) return 0;
    var roots = <Directory>[meta];
    if (remote != null) {
      // rclone names the folder `remote`, or `remote{hash}` when flags
      // override the config. No such folder (an alias remote): scan them all.
      final own = <Directory>[
        await for (final e in meta.list(followLinks: false))
          if (e is Directory &&
              (p.basename(e.path) == remote ||
                  p.basename(e.path).startsWith('$remote{')))
            e,
      ];
      if (own.isNotEmpty) roots = own;
    }
    var dirty = 0;
    for (final root in roots) {
      dirty += await _dirtyItemsUnder(root);
    }
    return dirty;
  }

  Future<int> _dirtyItemsUnder(Directory root) async {
    var dirty = 0;
    await for (final e in root.list(recursive: true, followLinks: false)) {
      if (e is File && await _isUnsentItem(e)) dirty++;
    }
    return dirty;
  }

  Future<bool> _isUnsentItem(File meta) async {
    try {
      final j = jsonDecode(await meta.readAsString());
      return j is Map && j['Dirty'] == true;
    } on FormatException {
      // Half-written or corrupt: fail closed, as _isVfsCacheFileDirty does.
      // Finder's own litter is not an item record.
      return p.basename(meta.path) != '.DS_Store';
    } on FileSystemException {
      // A binary .DS_Store fails as bad UTF-8.
      if (p.basename(meta.path) != '.DS_Store') rethrow;
      return false;
    }
  }

  /// Whether [vfsFilePath] has a `"Dirty": true` marker in `vfsMeta`.
  /// Fails closed (returns `true`) if the metadata exists but cannot be read.
  Future<bool> _isVfsCacheFileDirty(
    String vfsFilePath,
    String vfsRootPath,
  ) async {
    final rel = p.relative(vfsFilePath, from: vfsRootPath);
    final metaFile = File(p.join(p.dirname(vfsRootPath), 'vfsMeta', rel));
    if (!await metaFile.exists()) return false;
    try {
      final decoded = jsonDecode(await metaFile.readAsString());
      return decoded is Map && decoded['Dirty'] == true;
    } on FormatException {
      return true;
    } on FileSystemException {
      return true;
    }
  }

  Future<int> _performClearVfsStreamingCache() async {
    final targetPath = vfsCacheDirPath;
    // Hard safety guard: strictly restrict deletion to .../Library/Caches/rclone/vfs
    // and never allow any path touching DriveGallery application support.
    final expectedSuffix = p.join('Library', 'Caches', 'rclone', 'vfs');
    if (!targetPath.endsWith(expectedSuffix) ||
        targetPath.contains('DriveGallery')) {
      throw StateError('Refusing unsafe cache clear path: $targetPath');
    }

    final dir = Directory(targetPath);
    if (!await dir.exists()) {
      _invalidateDiskMetricsCache();
      return 0;
    }

    // Coordinate with any mount/remount operation in flight.
    while (true) {
      final busy = _applyInFlight ?? _restartInFlight;
      if (busy == null) break;
      try {
        await busy;
      } on Object {
        // Its caller handles the failure; proceed with current mount state.
      }
    }

    // A file written through the mount exists only in this cache until
    // rclone has uploaded it: clearing then would delete the only copy.
    // Check both retained vfsMeta across all remotes (regardless of readOnly)
    // and live RC upload stats for the active mount.
    final settings = await loadSettings();
    final mountedState = await _isMounted(mountDir: _activeMountDir(settings));
    if (mountedState == null) {
      throw StateError(
        'Cannot confirm that no uploads are pending. Try again once the '
        'mount responds.',
      );
    }
    final mounted = mountedState;
    final checkStartedAt = DateTime.now();

    Future<void> ensureNoPendingUploads() async {
      final int pending;
      try {
        final dirtyMeta = await _dirtyVfsCacheItems();
        final activeUploads = mounted ? await _pendingVfsUploads() : 0;
        pending = dirtyMeta + activeUploads;
      } catch (_) {
        throw StateError(
          'Cannot confirm that no uploads are pending. Try again once the '
          'mount responds.',
        );
      }
      if (pending > 0) {
        throw StateError(
          '$pending file${pending == 1 ? ' is' : 's are'} still uploading '
          'to Google Drive. Clear the cache once that has finished.',
        );
      }
    }

    await ensureNoPendingUploads();

    final int bytesBefore = await _computeVfsCacheBytes();

    // Re-check live uploads after scanning cache bytes to narrow the window
    // for a Finder write that closed while scanning.
    if (mounted && !settings.readOnly) {
      await ensureNoPendingUploads();
    }

    await _deleteCleanCacheEntries(
      dir,
      vfsRootPath: targetPath,
      checkStartedAt: checkStartedAt,
      guardRecentWrites: mounted && !settings.readOnly,
    );

    _invalidateDiskMetricsCache();

    final int bytesAfter = await _computeVfsCacheBytes();
    final int freed = bytesBefore - bytesAfter;
    return freed > 0 ? freed : 0;
  }

  /// Recursively deletes clean cache files and empty directories inside [dir],
  /// never following symlinks and preserving any file that became dirty or was
  /// written after [checkStartedAt].
  Future<void> _deleteCleanCacheEntries(
    Directory dir, {
    required String vfsRootPath,
    required DateTime checkStartedAt,
    required bool guardRecentWrites,
  }) async {
    try {
      await for (final entity in dir.list(followLinks: false)) {
        try {
          final type = await FileSystemEntity.type(
            entity.path,
            followLinks: false,
          );
          switch (type) {
            case FileSystemEntityType.link:
              await Link(entity.path).delete();
            case FileSystemEntityType.directory:
              final sub = Directory(entity.path);
              await _deleteCleanCacheEntries(
                sub,
                vfsRootPath: vfsRootPath,
                checkStartedAt: checkStartedAt,
                guardRecentWrites: guardRecentWrites,
              );
              if (await sub.list(followLinks: false).isEmpty) {
                await sub.delete();
              }
            case FileSystemEntityType.file:
              if (await _isVfsCacheFileDirty(entity.path, vfsRootPath)) {
                continue;
              }
              if (guardRecentWrites) {
                final stat = await entity.stat();
                if (stat.modified.isAfter(checkStartedAt)) {
                  continue;
                }
              }
              await entity.delete();
            case FileSystemEntityType.notFound:
            case FileSystemEntityType.unixDomainSock:
            case FileSystemEntityType.pipe:
              break;
          }
        } on FileSystemException {
          // Best-effort per entry in case rclone holds an active cache handle.
        }
      }
    } on FileSystemException {
      // Directory inaccessible or removed concurrently.
    }
  }

  @override
  Future<bool> updateMountHost(String newHost) async {
    final trimmed = newHost.trim();
    if (trimmed.isEmpty ||
        trimmed.length > 253 ||
        trimmed.startsWith('-') ||
        trimmed.startsWith('.') ||
        trimmed.endsWith('.') ||
        !_validHostRegex.hasMatch(trimmed)) {
      return false;
    }

    final current = await loadSettings();
    final updated = current.copyWith(mountHost: trimmed);
    final result = await applySettingsAndRemount(updated);
    return result.success && result.status.mountHost == trimmed;
  }

  @override
  Future<RcloneBackendSettings> loadSettings() async {
    final defaults = RcloneBackendSettings.defaults(homeDir: _homeDir);
    var settings = defaults;

    final scriptFile = File(mountScriptPath);
    if (await scriptFile.exists()) {
      try {
        final scriptText = await scriptFile.readAsString();
        settings = _mergeFromMountScript(settings, scriptText);
      } on FileSystemException {
        // Ignore transient read issues.
      }
    }

    final jsonFile = File(settingsFilePath);
    var stampJson = false;
    if (await jsonFile.exists()) {
      try {
        final raw = await jsonFile.readAsString();
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          settings = RcloneBackendSettings.fromJson(decoded, homeDir: _homeDir);
          // Saved since versioning: the values are the user's own choice,
          // apart from defaults a later version moved.
          final version = decoded['settingsVersion'];
          if (version is int) {
            if (version >= RcloneBackendSettings.settingsVersion) {
              return settings;
            }
            final moved = RcloneProfile.upgradeTo2(settings);
            try {
              await _writeFileAtomically(
                jsonFile,
                const JsonEncoder.withIndent('  ').convert(moved.toJson()),
              );
            } on FileSystemException {
              // Moves again on the next load.
            }
            return moved;
          }
          stampJson = true;
        }
      } catch (e, st) {
        AppLogger.instance.warn(
          'MountController',
          'Failed parsing $settingsFilePath: $e',
          st,
        );
      }
    }

    final upgraded = RcloneProfile.upgradeTo2(
      RcloneProfile.upgradeLegacy(settings),
    );
    if (stampJson) {
      try {
        await _writeFileAtomically(
          jsonFile,
          const JsonEncoder.withIndent('  ').convert(upgraded.toJson()),
        );
      } on FileSystemException {
        // Migrates again on the next load.
      }
    }
    return upgraded;
  }

  @override
  Future<MountApplyResult> applySettingsAndRemount(
    RcloneBackendSettings settings, {
    Future<void> Function()? beforeRemount,
  }) {
    final existing = _applyInFlight;
    final json = jsonEncode(settings.toJson());
    if (existing != null && json != _applyInFlightJson) {
      // Other settings: run after the apply in flight instead of taking its
      // result, which would report them applied when they were not.
      return () async {
        try {
          await existing;
        } on Object {
          // That apply's caller handles its failure.
        }
        return applySettingsAndRemount(settings, beforeRemount: beforeRemount);
      }();
    }
    if (existing == null) {
      _beforeRemount.clear();
      _remountStarted = false;
    }
    Future<void>? ownPause;
    if (beforeRemount != null) {
      // A joiner that arrives mid-restart still pauses its transfers at once,
      // without holding the restart; its result waits for that pause.
      if (_remountStarted) {
        ownPause = Future<void>.sync(beforeRemount).catchError((
          Object e,
          StackTrace st,
        ) {
          AppLogger.instance.error('MountController', 'beforeRemount', e, st);
        });
      } else {
        _beforeRemount.add(beforeRemount);
      }
    }
    if (existing != null) {
      if (ownPause == null) return existing;
      existing.ignore();
      return () async {
        await ownPause;
        return await existing;
      }();
    }
    final future = _performApplySettingsAndRemount(settings);
    _applyInFlight = future;
    _applyInFlightJson = json;
    unawaited(
      future.whenComplete(() {
        if (identical(_applyInFlight, future)) {
          _applyInFlight = null;
        }
      }),
    );
    return future;
  }

  Future<MountApplyResult> _performApplySettingsAndRemount(
    RcloneBackendSettings settings,
  ) async {
    final validationError = settings.validate(
      rcSocketPath: rcSocketPath,
      homeDir: _homeDir,
    );
    if (validationError != null) {
      return MountApplyResult(
        success: false,
        status: await _collectStatus(
          settings: await loadSettings(),
          fast: true,
        ),
        error: validationError,
      );
    }

    final mountDirError = await RcloneBackendSettings.mountDirErrorAsync(
      settings.mountDir,
      _homeDir,
      activeMountDir: _mountConfirmed?.dir,
    );
    if (mountDirError != null) {
      return MountApplyResult(
        success: false,
        status: await _collectStatus(
          settings: await loadSettings(),
          fast: true,
        ),
        error: mountDirError,
      );
    }

    final normalizedSettings = _normalized(settings);

    if (!await File(normalizedSettings.rcloneBinaryPath).exists()) {
      return MountApplyResult(
        success: false,
        status: await _collectStatus(
          settings: await loadSettings(),
          fast: true,
        ),
        error:
            'rclone binary not found at ${normalizedSettings.rcloneBinaryPath}',
      );
    }

    final scriptFile = File(mountScriptPath);
    final backupFile = File('$mountScriptPath.bak');
    final jsonFile = File(settingsFilePath);

    final bool hadScript = await scriptFile.exists();
    final String? originalScript = hadScript
        ? await scriptFile.readAsString()
        : null;
    final bool hadJson = await jsonFile.exists();
    final String? originalJson = hadJson ? await jsonFile.readAsString() : null;

    if (originalScript != null) {
      // Executable now, so a rollback can restore it by rename alone.
      try {
        await _writeFileAtomically(
          backupFile,
          originalScript,
          executable: true,
        );
      } on Object catch (e) {
        return MountApplyResult(
          success: false,
          status: await _collectStatus(
            settings: await loadSettings(),
            fast: true,
          ),
          error: 'Could not back up the mount script: $e',
        );
      }
    }

    try {
      final newScript = _renderMountScript(normalizedSettings);
      // Live fields only: keep the running mount. The script is still written
      // because loadSettings reads values back from it.
      final remount = await _remountNeeded(
        normalizedSettings,
        originalScript,
        newScript,
      );
      await _writeFileAtomically(scriptFile, newScript, executable: true);
      await _writeFileAtomically(
        jsonFile,
        const JsonEncoder.withIndent('  ').convert(normalizedSettings.toJson()),
      );

      if (!remount) {
        await _deleteQuietly(backupFile);
        return MountApplyResult(
          success: true,
          remounted: false,
          status: await _collectStatus(
            settings: normalizedSettings,
            fast: true,
          ),
        );
      }

      // Callbacks may await; one that joins meanwhile is picked up by the next
      // pass. _remountStarted flips only once none is left.
      while (_beforeRemount.isNotEmpty) {
        final callbacks = List.of(_beforeRemount);
        _beforeRemount.clear();
        await Future.wait(<Future<void>>[for (final f in callbacks) f()]);
      }
      _remountStarted = true;
      var mountErr = await _restartLaunchAgentAndWait(
        mountDir: _activeMountDir(normalizedSettings),
      );
      if (mountErr == null && normalizedSettings.enableRc) {
        mountErr = await _probeRc(const Duration(seconds: 3));
      }
      if (mountErr == null) {
        _ejected = false; // an explicit remount ends an earlier eject
        await _deleteQuietly(backupFile);
        return MountApplyResult(
          success: true,
          status: await _collectStatus(
            settings: normalizedSettings,
            fast: true,
          ),
        );
      }

      // Automatic rollback on remount failure.
      AppLogger.instance.warn(
        'MountController',
        'Remount failed ($mountErr); rolling back mount configuration.',
      );
      final restoreErr = await _restoreApplyOriginals(
        scriptFile: scriptFile,
        backupFile: backupFile,
        originalScript: originalScript,
        jsonFile: jsonFile,
        originalJson: originalJson,
      );

      final prevSettings = await loadSettings();
      final rollbackErr = await _restartLaunchAgentAndWait(
        mountDir: _activeMountDir(prevSettings),
      );
      if (rollbackErr == null) {
        _ejected = false;
      }
      final baseError = restoreErr == null
          ? 'Remount failed ($mountErr). Rolled back to previous settings.'
          : 'Remount failed ($mountErr). $restoreErr.';
      final error = rollbackErr == null
          ? baseError
          : '$baseError Rollback restart failed: $rollbackErr.';
      return MountApplyResult(
        success: false,
        status: await _collectStatus(
          settings: prevSettings,
          error: error,
          fast: true,
        ),
        rolledBack: restoreErr == null,
        error: error,
      );
    } catch (e, st) {
      AppLogger.instance.error(
        'MountController',
        'applySettingsAndRemount threw exception; attempting rollback',
        e,
        st,
      );
      final restoreErr = await _restoreApplyOriginals(
        scriptFile: scriptFile,
        backupFile: backupFile,
        originalScript: originalScript,
        jsonFile: jsonFile,
        originalJson: originalJson,
      );
      final prevSettings = await loadSettings();
      String? rollbackErr;
      if (_remountStarted) {
        try {
          rollbackErr = await _restartLaunchAgentAndWait(
            mountDir: _activeMountDir(prevSettings),
          );
          if (rollbackErr == null) {
            _ejected = false;
          }
        } catch (restartError, restartSt) {
          AppLogger.instance.error(
            'MountController',
            'Rollback restart threw exception',
            restartError,
            restartSt,
          );
          rollbackErr = '$restartError';
        }
      }
      final baseError = restoreErr == null ? '$e' : '$e. $restoreErr.';
      final error = rollbackErr == null
          ? baseError
          : '$baseError Rollback restart failed: $rollbackErr.';
      return MountApplyResult(
        success: false,
        status: await _collectStatus(
          settings: prevSettings,
          error: error,
          fast: true,
        ),
        rolledBack: restoreErr == null,
        error: error,
      );
    }
  }

  /// Puts back the mount script and settings an apply replaced. Each file is
  /// restored on its own, so one failure cannot strand the other; returns
  /// what could not be restored, or null.
  Future<String?> _restoreApplyOriginals({
    required File scriptFile,
    required File backupFile,
    required String? originalScript,
    required File jsonFile,
    required String? originalJson,
  }) async {
    final failed = <String>[];
    try {
      if (originalScript == null) {
        await _deleteQuietly(scriptFile);
      } else if (await backupFile.exists()) {
        // Already executable: a rename has no chmod step left to fail.
        await backupFile.rename(scriptFile.path);
      } else {
        await _writeFileAtomically(
          scriptFile,
          originalScript,
          executable: true,
        );
      }
    } on Object catch (e) {
      failed.add('the mount script ($e)');
    }
    try {
      if (originalJson != null) {
        await _writeFileAtomically(jsonFile, originalJson);
      } else if (await jsonFile.exists()) {
        await jsonFile.delete();
      }
    } on Object catch (e) {
      failed.add('the settings file ($e)');
    }
    return failed.isEmpty ? null : 'Could not restore ${failed.join(' or ')}';
  }

  RcloneBackendSettings _normalized(RcloneBackendSettings settings) =>
      settings.copyWith(
        remoteName: settings.remoteName.trim(),
        rcloneBinaryPath: settings.rcloneBinaryPath.trim(),
        rcloneConfigPath: settings.rcloneConfigPath.trim().isEmpty
            ? ''
            : RcloneBackendSettings.expandHome(
                settings.rcloneConfigPath,
                _homeDir,
              ),
        mountDir: RcloneBackendSettings.expandHome(settings.mountDir, _homeDir),
        mountHost: settings.mountHost.trim(),
        downloadsDir: RcloneBackendSettings.expandHome(
          settings.downloadsDir,
          _homeDir,
        ),
        preferredPlayerApp: settings.preferredPlayerApp.trim(),
        vfsCacheMode: settings.vfsCacheMode.trim(),
        vfsCacheMaxAge: settings.vfsCacheMaxAge.trim(),
        vfsCacheMaxSize: settings.vfsCacheMaxSize.trim(),
        vfsCacheMinFreeSpace: settings.vfsCacheMinFreeSpace.trim(),
        vfsReadChunkSize: settings.vfsReadChunkSize.trim(),
        vfsReadChunkSizeLimit: settings.vfsReadChunkSizeLimit.trim(),
        vfsReadAhead: settings.vfsReadAhead.trim(),
        bufferSize: settings.bufferSize.trim(),
        dirCacheTime: settings.dirCacheTime.trim(),
        pollInterval: settings.pollInterval.trim(),
        bwLimit: settings.bwLimit.trim(),
      );

  /// Whether applying [settings] now would restart the LaunchAgent: the same
  /// decision [applySettingsAndRemount] makes, against the deployed script.
  /// The app labels Apply on it; pausing hangs on `beforeRemount` instead.
  Future<bool> needsRemount(RcloneBackendSettings settings) async {
    final s = _normalized(settings);
    final file = File(mountScriptPath);
    final old = await file.exists() ? await file.readAsString() : null;
    return _remountNeeded(s, old, _renderMountScript(s));
  }

  Future<bool> _remountNeeded(
    RcloneBackendSettings s,
    String? oldScript,
    String newScript,
  ) async =>
      oldScript == null ||
      requiresRemount(oldScript, newScript) ||
      (await _isMounted(mountDir: _activeMountDir(s))) == false ||
      (s.enableRc && await _probeRc(Duration.zero) != null);

  Future<void> _deleteQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } on FileSystemException {
      // Best-effort cleanup.
    }
  }

  static final RegExp _liveFlagRegex = RegExp(
    r'^\s*--(bwlimit|log-level)\s.*$\n?',
    multiLine: true,
  );

  /// Whether going from [oldScript] to [newScript] needs the LaunchAgent
  /// restarted: true unless they differ only in live (rc-settable) flags.
  /// Compares script text, not settings, so a legacy upgrade the running
  /// mount has not picked up still counts as a change.
  static bool requiresRemount(String oldScript, String newScript) =>
      oldScript.replaceAll(_liveFlagRegex, '') !=
      newScript.replaceAll(_liveFlagRegex, '');

  @override
  Future<RcloneBackendSettings> resetSettingsToDefaults() async {
    // The library and task journal belong to one Drive account: a reset
    // keeps the remote and rclone.conf and resets everything else.
    final current = await loadSettings();
    final defaults = RcloneBackendSettings.defaults(homeDir: _homeDir).copyWith(
      remoteName: current.remoteName,
      rcloneConfigPath: current.rcloneConfigPath,
    );
    await _writeFileAtomically(
      File(settingsFilePath),
      const JsonEncoder.withIndent('  ').convert(defaults.toJson()),
    );
    return defaults;
  }

  @override
  Future<List<String>> listRemotes({
    String? rcloneBinaryPath,
    String? rcloneConfigPath,
  }) async {
    final configPath =
        (rcloneConfigPath != null && rcloneConfigPath.trim().isNotEmpty)
        ? RcloneBackendSettings.expandHome(rcloneConfigPath, _homeDir)
        : p.join(_homeDir, '.config', 'rclone', 'rclone.conf');
    final remotes = <String>[];

    final confFile = File(configPath);
    final configExists = await confFile.exists();
    if (configExists) {
      try {
        final lines = await confFile.readAsLines();
        for (final line in lines) {
          final match = _iniSectionRegex.firstMatch(line.trim());
          if (match != null) {
            final name = match.group(1)?.trim() ?? '';
            if (name.isNotEmpty && !remotes.contains(name)) {
              remotes.add(name);
            }
          }
        }
      } on FileSystemException {
        // Ignore read error and fallback to rclone CLI.
      }
    }

    if (remotes.isEmpty && configExists) {
      final bin =
          (rcloneBinaryPath != null && rcloneBinaryPath.trim().isNotEmpty)
          ? rcloneBinaryPath.trim()
          : '/opt/homebrew/bin/rclone';
      if (await File(bin).exists()) {
        try {
          final res = await runProcessWithTimeout(bin, <String>[
            'listremotes',
            '--config',
            configPath,
          ], const Duration(seconds: 2));
          if (res != null && res.exitCode == 0) {
            final out = res.stdout as String? ?? '';
            for (final line in out.split('\n')) {
              final cleaned = line.trim().replaceAll(':', '');
              if (cleaned.isNotEmpty && !remotes.contains(cleaned)) {
                remotes.add(cleaned);
              }
            }
          }
        } catch (_) {
          // Non-fatal fallback.
        }
      }
    }

    if (remotes.isEmpty) {
      remotes.add('gdrive');
    }
    return remotes;
  }

  @override
  Future<String> readRecentMountLogs({int maxLines = 40}) async {
    if (maxLines <= 0) return '';
    final logFile = File(mountLogPath);
    if (!await logFile.exists()) return '';
    try {
      final length = await logFile.length();
      if (length == 0) return '';
      const maxReadBytes = 64 * 1024;
      final start = length > maxReadBytes ? length - maxReadBytes : 0;
      final raf = await logFile.open();
      try {
        await raf.setPosition(start);
        final bytes = await raf.read(length - start);
        final text = utf8.decode(bytes, allowMalformed: true);
        final lines = const LineSplitter().convert(text);
        if (lines.length <= maxLines) {
          return lines.join('\n').trimRight();
        }
        return lines.sublist(lines.length - maxLines).join('\n').trimRight();
      } finally {
        await raf.close();
      }
    } on FileSystemException {
      return '';
    }
  }

  RcloneBackendSettings _mergeFromMountScript(
    RcloneBackendSettings base,
    String scriptText,
  ) {
    var result = base;

    final dirMatch = _mountDirLineRegex.firstMatch(scriptText);
    if (dirMatch != null) {
      final dirVal =
          (dirMatch.group(1) ?? dirMatch.group(2) ?? dirMatch.group(3) ?? '')
              .trim();
      if (dirVal.isNotEmpty) {
        result = result.copyWith(mountDir: dirVal);
      }
    }

    final hostMatch = _mountHostLineRegex.firstMatch(scriptText);
    if (hostMatch != null) {
      final hostVal =
          (hostMatch.group(1) ?? hostMatch.group(2) ?? hostMatch.group(3) ?? '')
              .trim();
      if (hostVal.isNotEmpty) {
        result = result.copyWith(mountHost: hostVal);
      }
    }

    final serveMatch = _serveNfsRegex.firstMatch(scriptText);
    if (serveMatch != null) {
      var bin = serveMatch.group(1)?.trim() ?? '';
      if (bin.length > 1 && bin.startsWith("'") && bin.endsWith("'")) {
        bin = bin.substring(1, bin.length - 1).replaceAll(r"'\''", "'");
      }
      final remote = serveMatch.group(2)?.trim() ?? '';
      if (bin.isNotEmpty) {
        result = result.copyWith(rcloneBinaryPath: bin);
      }
      if (remote.isNotEmpty) {
        result = result.copyWith(remoteName: remote);
      }
    }

    String? extractFlag(String flag) {
      final re = RegExp(
        '(?:^|\\s)${RegExp.escape(flag)}\\s+(?:"([^"]*)"|\'([^\']*)\'|([^\\s\\\\]+))',
        multiLine: true,
      );
      final m = re.firstMatch(scriptText);
      if (m == null) return null;
      return (m.group(1) ?? m.group(2) ?? m.group(3))?.trim();
    }

    final configFlag = extractFlag('--config');
    final modeFlag = extractFlag('--vfs-cache-mode');
    final maxSizeFlag = extractFlag('--vfs-cache-max-size');
    final minFreeFlag = extractFlag('--vfs-cache-min-free-space');
    final maxAgeFlag = extractFlag('--vfs-cache-max-age');
    final chunkSizeFlag = extractFlag('--vfs-read-chunk-size');
    final chunkLimitFlag = extractFlag('--vfs-read-chunk-size-limit');
    final readAheadFlag = extractFlag('--vfs-read-ahead');
    final bufferFlag = extractFlag('--buffer-size');
    final dirCacheFlag = extractFlag('--dir-cache-time');
    final pollFlag = extractFlag('--poll-interval');
    final bwLimitFlag = extractFlag('--bwlimit');
    final hasReadOnly = RegExp(
      r'(?:^|\s)--read-only(?:\s|\\|$)',
      multiLine: true,
    ).hasMatch(scriptText);
    final hasRc = RegExp(
      r'(?:^|\s)--rc(?:\s|\\|$)',
      multiLine: true,
    ).hasMatch(scriptText);
    final hasHttp2 = RegExp(
      r'(?:^|\s)--drive-disable-http2=false(?:\s|\\|$)',
      multiLine: true,
    ).hasMatch(scriptText);
    // An absent flag (older script) keeps the value already loaded.
    String? str(String flag) {
      final v = extractFlag(flag);
      return (v != null && v.isNotEmpty) ? v : null;
    }

    int? num(String flag) => int.tryParse(extractFlag(flag) ?? '');

    return result.copyWith(
      rcloneConfigPath: (configFlag != null && configFlag.isNotEmpty)
          ? configFlag
          : null,
      vfsCacheMode: (modeFlag != null && modeFlag.isNotEmpty) ? modeFlag : null,
      vfsCacheMaxSize: (maxSizeFlag != null && maxSizeFlag.isNotEmpty)
          ? maxSizeFlag
          : null,
      vfsCacheMinFreeSpace: (minFreeFlag != null && minFreeFlag.isNotEmpty)
          ? minFreeFlag
          : null,
      vfsCacheMaxAge: (maxAgeFlag != null && maxAgeFlag.isNotEmpty)
          ? maxAgeFlag
          : null,
      vfsReadChunkSize: (chunkSizeFlag != null && chunkSizeFlag.isNotEmpty)
          ? chunkSizeFlag
          : null,
      vfsReadChunkSizeLimit:
          (chunkLimitFlag != null && chunkLimitFlag.isNotEmpty)
          ? chunkLimitFlag
          : null,
      vfsReadAhead: (readAheadFlag != null && readAheadFlag.isNotEmpty)
          ? readAheadFlag
          : null,
      bufferSize: (bufferFlag != null && bufferFlag.isNotEmpty)
          ? bufferFlag
          : null,
      dirCacheTime: (dirCacheFlag != null && dirCacheFlag.isNotEmpty)
          ? dirCacheFlag
          : null,
      pollInterval: (pollFlag != null && pollFlag.isNotEmpty) ? pollFlag : null,
      readOnly: hasReadOnly,
      enableRc: hasRc
          ? true
          : null, // no --rc in an old script: keep the default
      bwLimit: bwLimitFlag ?? '',
      vfsReadChunkStreams: num('--vfs-read-chunk-streams'),
      driveChunkSize: str('--drive-chunk-size'),
      drivePacerMinSleep: str('--drive-pacer-min-sleep'),
      tpsLimit: num('--tpslimit'),
      timeout: str('--timeout'),
      connectTimeout: str('--contimeout'),
      retries: num('--retries'),
      lowLevelRetries: num('--low-level-retries'),
      driveHttp2: hasHttp2,
      logLevel: str('--log-level'),
    );
  }

  @visibleForTesting
  String renderMountScript(RcloneBackendSettings s) => _renderMountScript(s);

  String _renderMountScript(RcloneBackendSettings s) {
    final defaultConf = p.join(_homeDir, '.config', 'rclone', 'rclone.conf');
    final remote = s.remoteName.trim();
    if (!RcloneBackendSettings.remoteNameRegex.hasMatch(remote)) {
      throw ArgumentError.value(remote, 'remoteName', 'Invalid remote name');
    }
    final escapedMountDir = shellQuote(s.mountDir);
    final escapedHost = shellQuote(s.mountHost);
    final escapedBin = shellQuote(s.rcloneBinaryPath);
    final escapedRemote = shellQuote('$remote:');
    final includeCustomConfig =
        s.rcloneConfigPath.isNotEmpty && s.rcloneConfigPath != defaultConf;

    final flags = <String>[
      '--addr "127.0.0.1:\${PORT}"',
      '--nfs-cache-type disk',
      '--nfs-cache-dir "\${NFS_CACHE_DIR}"',
      if (includeCustomConfig) '--config ${shellQuote(s.rcloneConfigPath)}',
      '--vfs-cache-mode ${s.vfsCacheMode}',
      '--vfs-cache-max-size ${s.vfsCacheMaxSize}',
      '--vfs-cache-min-free-space ${s.vfsCacheMinFreeSpace}',
      '--vfs-cache-max-age ${s.vfsCacheMaxAge}',
      '--vfs-cache-poll-interval 1m',
      '--vfs-read-chunk-size ${s.vfsReadChunkSize}',
      '--vfs-read-chunk-size-limit ${s.vfsReadChunkSizeLimit}',
      '--vfs-read-ahead ${s.vfsReadAhead}',
      '--buffer-size ${s.bufferSize}',
      '--dir-cache-time ${s.dirCacheTime}',
      '--poll-interval ${s.pollInterval}',
      '--vfs-fast-fingerprint',
      if (s.readOnly) '--read-only',
      if (s.bwLimit.isNotEmpty) '--bwlimit ${s.bwLimit}',
      // Unix socket only: never --rc-serve, --rc-web-gui, --rc-files or TCP.
      if (s.enableRc) ...<String>[
        '--rc',
        '--rc-addr "unix://\${RC_SOCK}"',
        '--rc-no-auth',
        '--rc-job-expire-duration 2h',
      ],
      ...s.networkFlags,
    ];

    final flagsBlock = flags.map((f) => '  $f \\').join('\n');
    // The 0700 folder is the rc access control; a stale socket blocks rebinding.
    final rcSetup = s.enableRc
        ? 'RC_DIR=${shellQuote(rcDirPath)}\n'
              'RC_SOCK="\$RC_DIR/rc.sock"\n'
              'mkdir -p "\$RC_DIR"\n'
              'chmod 700 "\$RC_DIR"\n'
              'rm -f "\$RC_SOCK"\n\n'
        : '';
    final rcCleanup = s.enableRc ? '  rm -f "\$RC_SOCK"\n' : '';
    final rcloneCmd =
        '$escapedBin serve nfs $escapedRemote \\\n'
        '${flagsBlock.substring(0, flagsBlock.length - 2)} > >(log_lines) 2>&1 &';

    return '''#!/bin/zsh
set -euo pipefail
# zsh starts background jobs at nice 5: rclone would lose the CPU to any
# busy foreground work and the NFS mount would stall.
setopt NO_BG_NICE

MOUNT_DIR=$escapedMountDir
MOUNT_HOST=$escapedHost
NFS_CACHE_DIR=${shellQuote(nfsCacheDirPath)}
mkdir -p "\$MOUNT_DIR" "\$NFS_CACHE_DIR"

# Clean up a stale mount if one was left behind
if /sbin/mount | grep -Fq " on \${MOUNT_DIR} ("; then
  /sbin/umount "\$MOUNT_DIR" 2>/dev/null || /sbin/umount -f "\$MOUNT_DIR" 2>/dev/null || true
fi

# Pick a free local TCP port with tools every macOS ships (nc, zsh RANDOM)
PORT=0
for _ in {1..50}; do
  PORT=\$(( 20000 + RANDOM % 20000 ))
  /usr/bin/nc -z 127.0.0.1 "\${PORT}" 2>/dev/null || break
done

${rcSetup}LOG_FILE=${shellQuote(mountLogPath)}
# rclone's output, appended line by line: launchd keeps its own log open for
# the job's life, so once that file is deleted every later line is lost.
# Reopening per line recreates it. Ignores INT/TERM so rclone's last lines
# still land, and never fails, so rclone never writes into a closed pipe. An
# unwritable log is reported once on launchd's stderr, without the line.
log_lines() {
  trap '' INT TERM
  trap - EXIT
  local line warned=0
  while IFS= read -r line; do
    if ! { print -r -- "\$line" >> "\$LOG_FILE"; } 2>/dev/null; then
      if (( ! warned )); then
        warned=1
        print -u2 -- "rclone-gdrive: cannot append to \$LOG_FILE" 2>/dev/null || true
      fi
    fi
  done
}

RCLONE_PID=""
cleanup() {
  if /sbin/mount | grep -Fq " on \${MOUNT_DIR} ("; then
    for _ in {1..5}; do
      /sbin/umount "\$MOUNT_DIR" 2>/dev/null && break
      sleep 0.2
    done
    if /sbin/mount | grep -Fq " on \${MOUNT_DIR} ("; then
      /sbin/umount -f "\$MOUNT_DIR" 2>/dev/null || true
    fi
  fi
  if [[ -n "\${RCLONE_PID}" ]] && kill -0 "\${RCLONE_PID}" 2>/dev/null; then
    kill -TERM "\${RCLONE_PID}" 2>/dev/null || true
    for _ in {1..10}; do
      kill -0 "\${RCLONE_PID}" 2>/dev/null || break
      sleep 0.2
    done
    if kill -0 "\${RCLONE_PID}" 2>/dev/null; then
      kill -KILL "\${RCLONE_PID}" 2>/dev/null || true
    else
      wait "\${RCLONE_PID}" 2>/dev/null || true
    fi
  fi
$rcCleanup}
trap cleanup INT TERM EXIT

$rcloneCmd
RCLONE_PID=\$!

# Wait up to 30 s for rclone NFS server to listen: a busy Mac needs over 10
PORT_READY=0
for _ in {1..150}; do
  if ! kill -0 "\${RCLONE_PID}" 2>/dev/null; then
    echo "rclone serve nfs exited early" >&2
    exit 1
  fi
  if /usr/bin/nc -z 127.0.0.1 "\${PORT}" 2>/dev/null; then
    PORT_READY=1
    break
  fi
  sleep 0.2
done
if [[ "\${PORT_READY}" -ne 1 ]]; then
  echo "rclone serve nfs did not listen on port \${PORT} within 30 s" >&2
  exit 1
fi

# locallocks: rclone serves no NLM, so forwarded locks fail and every
# xattr/FinderInfo write fails with EPERM.
# soft,intr,timeo=50,retrans=6,mutejukebox: avoid indefinite hangs and
# spurious "Server connections interrupted" alerts during transient delays.
/sbin/mount_nfs -o "tcp,port=\${PORT},mountport=\${PORT},actimeo=1,nonegnamecache,locallocks,soft,intr,timeo=50,retrans=6,mutejukebox" "\${MOUNT_HOST}:/" "\$MOUNT_DIR"

wait "\${RCLONE_PID}"
''';
  }

  /// null once `rc/noop` answers on [rcSocketPath] within [within].
  Future<String?> _probeRc(Duration within) async {
    final client = RcloneRcClient(rcSocketPath);
    final deadline = DateTime.now().add(within);
    try {
      do {
        if (await client.isAvailable()) return null;
        if (!DateTime.now().isBefore(deadline)) break;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      } while (DateTime.now().isBefore(deadline));
      return 'rclone remote control did not answer within ${within.inSeconds} s';
    } finally {
      client.close();
    }
  }

  static int _tmpCounter = 0;

  Future<void> _writeFileAtomically(
    File target,
    String contents, {
    bool executable = false,
  }) async {
    await target.parent.create(recursive: true);
    final tmp = File(
      '${target.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.${_tmpCounter++}.tmp',
    );
    try {
      await tmp.writeAsString(contents, flush: true);
      if (executable) {
        final chmod = await _runWithTimeout('/bin/chmod', <String>[
          '0755',
          tmp.path,
        ]);
        if (chmod == null || chmod.exitCode != 0) {
          throw FileSystemException(
            'chmod 0755 failed (${chmod?.exitCode ?? 'timeout'})',
            tmp.path,
          );
        }
      }
      await tmp.rename(target.path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } on FileSystemException {
        // Best-effort cleanup.
      }
      rethrow;
    }
  }

  Future<ProcessResult?> _runWithTimeout(
    String executable,
    List<String> arguments, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final res = await runProcessWithTimeout(executable, arguments, timeout);
    if (res == null) {
      AppLogger.instance.warn(
        'MountController',
        'No answer from $executable ${arguments.join(' ')}',
      );
    }
    return res;
  }

  static const _launchctlTimeout = Duration(seconds: 15);

  ProcessResult _launchctlTimedOut(String verb) =>
      ProcessResult(0, 1, '', 'launchctl $verb did not answer');

  /// Loads the agent if needed, then (re)starts it: it has no RunAtLoad, so
  /// the app is what starts the backend (and AppDelegate stops it on quit).
  /// With [join], a start still under way is left alone, since restarting it
  /// would kill a mount about to appear, and an eject calls the start off.
  Future<ProcessResult> _startLaunchAgent(
    String uid, {
    required String mountDir,
    bool join = false,
  }) async {
    for (var current = _launching; current != null; current = _launching) {
      final res = await current;
      if (join) return res;
    }
    final launch = _launch(uid, mountDir: mountDir, join: join);
    _launching = launch;
    try {
      return await launch;
    } finally {
      _launching = null;
    }
  }

  static final _calledOff = ProcessResult(0, 1, '', 'Drive was ejected');

  Future<ProcessResult> _launch(
    String uid, {
    required String mountDir,
    required bool join,
  }) async {
    final pending = _startPending;
    if (join && pending != null) {
      final starting =
          DateTime.now().difference(pending) < _startBudget &&
          ((await _agentPrint())?.contains('state = running') ?? false);
      // The mount may also have appeared after the last wait gave up.
      if (starting || (await _isMounted(mountDir: mountDir)) == true) {
        return ProcessResult(0, 0, '', '');
      }
    }
    // Every (re)start is a new rclone instance; old warmups say nothing about it.
    _resetVfsWarmups();
    final loaded = await _isLaunchAgentLoaded();
    if (loaded == null) {
      return ProcessResult(
        0,
        1,
        '',
        'Timed out checking LaunchAgent status for $launchAgentLabel',
      );
    }
    final wasMounted = loaded && (await _isMounted(mountDir: mountDir)) == true;
    if (join && _ejected) return _calledOff;
    if (!loaded) {
      final boot = await _runWithTimeout(launchctlBinary, <String>[
        'bootstrap',
        'gui/$uid',
        launchAgentPlistPath,
      ], timeout: _launchctlTimeout);
      if (boot == null) return _launchctlTimedOut('bootstrap');
      if (boot.exitCode != 0) return boot;
    }
    if (join && _ejected) return _calledOff;
    final res = await _runWithTimeout(launchctlBinary, <String>[
      'kickstart',
      if (loaded) '-k',
      'gui/$uid/$launchAgentLabel',
    ], timeout: _launchctlTimeout);
    if (res == null) return _launchctlTimedOut('kickstart');
    if (wasMounted && res.exitCode == 0) {
      // Wait for the previous process cleanup trap to unmount cleanly before
      // polling for the replacement mount.
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (DateTime.now().isBefore(deadline)) {
        if ((await _isMounted(mountDir: mountDir, deadline: deadline)) ==
            false) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    if (res.exitCode == 0) {
      _startPending = DateTime.now();
      // A probe still running may have seen the mount this start replaced.
      _invalidateMountConfirmation();
    }
    return res;
  }

  /// Polls until [mountDir] is mounted; [budget] bounds the whole wait, not
  /// each probe, so a hung `/sbin/mount` cannot stretch it to minutes. Ends
  /// early once the agent has stayed stopped, since nothing will mount then,
  /// and with [join] when the user ejects.
  Future<bool> _pollUntilMounted({
    required String mountDir,
    required Duration budget,
    required bool join,
  }) async {
    final deadline = DateTime.now().add(budget);
    var nextCheck = DateTime.now().add(const Duration(seconds: 1));
    DateTime? stoppedSince;
    while (true) {
      if (join && _ejected) return false;
      final start = _startPending;
      if ((await _isMounted(mountDir: mountDir, deadline: deadline)) == true) {
        if (_startPending == start) _startPending = null;
        return true;
      }
      if (DateTime.now().isAfter(nextCheck)) {
        final out = await _agentPrint(deadline: deadline);
        final now = DateTime.now();
        if (out?.contains('state = not running') ?? false) {
          stoppedSince ??= now;
          if (now.difference(stoppedSince) >= _respawnDelay) return false;
        } else {
          stoppedSince = null;
        }
        nextCheck = now.add(const Duration(seconds: 1));
      }
      if (!DateTime.now().isBefore(deadline)) return false;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  /// launchd may hold a restarted job back for its 10 s throttle interval.
  static const Duration _respawnDelay = Duration(seconds: 16);

  @visibleForTesting
  static const Duration respawnDelay = _respawnDelay;

  /// Returns `true` if mounted, `false` if confirmed unmounted, or `null` if
  /// mount state could not be determined (timeout or failed `/sbin/mount`).
  /// A [deadline] caps the probe at the time left; none left answers `null`.
  Future<bool?> _isMounted({
    required String mountDir,
    DateTime? deadline,
  }) async {
    var timeout = const Duration(seconds: 8);
    if (deadline != null) {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) return null;
      if (left < timeout) timeout = left;
    }
    try {
      final res = await _runWithTimeout(
        mountBinary,
        const <String>[],
        timeout: timeout,
      );
      if (res == null || res.exitCode != 0) return null;
      final out = res.stdout as String? ?? '';
      // The " (" ends the path: " on /x/Drive Archive (" must not match /x/Drive.
      if (out.contains(' on $mountDir (')) return true;
      // The mount table shows the real path of a symlinked folder.
      final Duration resolveTimeout;
      if (deadline != null) {
        final left = deadline.difference(DateTime.now());
        if (left <= Duration.zero) return null;
        resolveTimeout = left < const Duration(seconds: 8)
            ? left
            : const Duration(seconds: 8);
      } else {
        resolveTimeout = const Duration(seconds: 8);
      }
      final real = await Isolate.run(
        () => Directory(mountDir).resolveSymbolicLinks(),
      ).timeout(resolveTimeout);
      return real != mountDir && out.contains(' on $real (');
    } on TimeoutException {
      return null;
    } on FileSystemException catch (e) {
      // ENOENT (2) confirms the mount folder does not exist so it cannot be
      // mounted. Other errors (EIO, ESTALE, EACCES) leave state unknown.
      if (e.osError?.errorCode == 2) return false;
      return null;
    }
  }

  Future<int> _getFreeDiskBytes({required bool fast}) async {
    final now = _metricsNow();
    final cached = _freeDiskBytesCache;
    if (cached != null && now.difference(cached.at) < _diskMetricsCacheTtl) {
      return cached.bytes;
    }
    if (fast) return 0;
    final epoch = _diskMetricsCacheEpoch;
    final bytes = await _computeLocalFreeDiskBytes();
    if (epoch == _diskMetricsCacheEpoch) {
      _freeDiskBytesCache = (bytes: bytes, at: _metricsNow());
    }
    return bytes;
  }

  Future<int> _getVfsCacheBytes({required bool fast}) async {
    final now = _metricsNow();
    final cached = _vfsCacheBytesCache;
    if (cached != null && now.difference(cached.at) < _diskMetricsCacheTtl) {
      return cached.bytes;
    }
    if (fast) return 0;
    final epoch = _diskMetricsCacheEpoch;
    final bytes = await _computeVfsCacheBytes();
    if (epoch == _diskMetricsCacheEpoch) {
      _vfsCacheBytesCache = (bytes: bytes, at: _metricsNow());
    }
    return bytes;
  }

  Future<int> _computeLocalFreeDiskBytes() async {
    // Check local APFS volume (parent of VFS cache or homeDir) so we report
    // real local Mac free disk space rather than remote Google Drive quota.
    final probePath = await Directory(vfsCacheDirPath).exists()
        ? vfsCacheDirPath
        : _homeDir;
    final res = await _runWithTimeout(dfBinary, <String>['-Pk', probePath]);
    if (res == null || res.exitCode != 0) return 0;
    final lines = const LineSplitter().convert(
      (res.stdout as String? ?? '').trim(),
    );
    if (lines.length < 2) return 0;
    final parts = lines.last.trim().split(RegExp(r'\s+'));
    if (parts.length < 4) return 0;
    final kb = int.tryParse(parts[3]);
    return kb != null && kb > 0 ? kb * 1024 : 0;
  }

  Future<int> _computeVfsCacheBytes() async {
    final dir = Directory(vfsCacheDirPath);
    if (!await dir.exists()) return 0;
    // rclone's cache files are sparse: summed lengths read ~10x the space
    // really used, so ask for allocated blocks.
    final res = await _runWithTimeout(duBinary, <String>[
      '-sk',
      dir.path,
    ], timeout: const Duration(seconds: 12));
    if (res == null) return 0;
    if (res.exitCode == 0) {
      final kb = int.tryParse(
        (res.stdout as String? ?? '').trim().split(RegExp(r'\s+')).first,
      );
      if (kb != null) return kb * 1024;
    }
    return computeDirectoryBytes(dir);
  }

  @visibleForTesting
  Future<int> computeDirectoryBytes(
    Directory dir, {
    Duration budget = const Duration(seconds: 5),
    int maxEntries = 20000,
  }) async {
    var total = 0;
    var seen = 0;
    final stop = DateTime.now().add(budget);
    try {
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        // A partial size beats a status that waits minutes on a loaded disk.
        if (++seen > maxEntries || DateTime.now().isAfter(stop)) return total;
        if (entity is File) {
          try {
            final stat = await entity.stat();
            if (stat.type == FileSystemEntityType.file) {
              total += stat.size;
            }
          } on FileSystemException {
            // Skip transient cache files deleted mid-scan.
          }
        }
      }
    } on FileSystemException {
      return total;
    }
    return total;
  }

  Future<String?> _getUid() async {
    if (_cachedUid != null) return _cachedUid;
    final res = await _runWithTimeout(idBinary, const <String>['-u']);
    if (res == null || res.exitCode != 0) return null;
    final uid = (res.stdout as String? ?? '').trim();
    if (uid.isEmpty) return null;
    _cachedUid = uid;
    return uid;
  }

  /// What `launchctl print` says about the agent; null if it did not answer.
  /// A [deadline] caps the wait at the time left.
  Future<String?> _agentPrint({DateTime? deadline}) async {
    final uid = await _getUid();
    if (uid == null) return null;
    var timeout = const Duration(seconds: 2);
    if (deadline != null) {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) return null;
      if (left < timeout) timeout = left;
    }
    final res = await _runWithTimeout(launchctlBinary, <String>[
      'print',
      'gui/$uid/$launchAgentLabel',
    ], timeout: timeout);
    return res == null || res.exitCode != 0 ? null : res.stdout as String?;
  }

  /// Returns `true` if loaded, `false` if confirmed unloaded, or `null` if
  /// `launchctl print` timed out or UID could not be read.
  Future<bool?> _isLaunchAgentLoaded() async {
    final uid = await _getUid();
    if (uid == null) return null;
    final res = await _runWithTimeout(launchctlBinary, <String>[
      'print',
      'gui/$uid/$launchAgentLabel',
    ]);
    if (res == null) return null;
    return res.exitCode == 0;
  }
}

/// Runs [executable] like [Process.run], but kills it when it outlives
/// [timeout] so a command stalled on a dead mount cannot pile up behind
/// later polls. Null on timeout or when it cannot start. Never waits for the
/// killed process: one stuck in an NFS call may not exit at all.
@visibleForTesting
Future<ProcessResult?> runProcessWithTimeout(
  String executable,
  List<String> arguments,
  Duration timeout,
) async {
  final Process proc;
  try {
    proc = await Process.start(executable, arguments);
  } on ProcessException {
    return null;
  }
  // Read both pipes from the start, so a chatty process never blocks on a full one.
  final out = StringBuffer();
  final err = StringBuffer();
  final outSub = proc.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen(out.write);
  final errSub = proc.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen(err.write);
  try {
    // One deadline for exit and both pipes: a child that inherits stdout can
    // hold it open long after the process itself exits.
    final done = await Future.wait<Object?>(<Future<Object?>>[
      proc.exitCode,
      outSub.asFuture<Object?>(),
      errSub.asFuture<Object?>(),
    ]).timeout(timeout);
    return ProcessResult(proc.pid, done[0]! as int, '$out', '$err');
  } on TimeoutException {
    proc.kill(ProcessSignal.sigkill);
    unawaited(outSub.cancel());
    unawaited(errSub.cancel());
    return null;
  }
}
