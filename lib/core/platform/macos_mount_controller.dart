import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/drive_models.dart';
import 'host_platform_bridge.dart';

class MacosMountController implements MountController {
  MacosMountController({
    String? homeDir,
    this.mountBinary = '/sbin/mount',
    this.launchctlBinary = '/bin/launchctl',
    this.idBinary = '/usr/bin/id',
  }) : _homeDir = homeDir ?? Platform.environment['HOME'] ?? '/Users/marspater';

  static const String launchAgentLabel = 'com.marspater.rclone-gdrive';
  static const String _defaultMountHost = 'totally-homework.localhost';
  static const String _defaultPolicy = '24h sliding';

  static final RegExp _mountHostLineRegex = RegExp(
    r'''^MOUNT_HOST=(?:"([^"]*)"|'([^']*)'|([^\s#]+))''',
    multiLine: true,
  );
  static final RegExp _validHostRegex = RegExp(r'^[a-zA-Z0-9.-]+$');

  final String _homeDir;
  final String mountBinary;
  final String launchctlBinary;
  final String idBinary;

  String? _cachedUid;

  String get mountDir => p.join(_homeDir, 'RcloneDrive');
  String get mountScriptPath =>
      p.join(_homeDir, '.local', 'bin', 'rclone-gdrive-mount.sh');
  String get launchAgentPlistPath =>
      p.join(_homeDir, 'Library', 'LaunchAgents', '$launchAgentLabel.plist');
  String get vfsCacheDirPath =>
      p.normalize(p.join(_homeDir, 'Library', 'Caches', 'rclone', 'vfs'));

  @override
  Future<MountStatus> getStatus({String? error}) async {
    final results = await Future.wait<dynamic>([
      _isMounted(),
      _readMountHost(),
      _computeVfsCacheBytes(),
      _isLaunchAgentLoaded(),
    ]);

    return MountStatus(
      mounted: results[0] as bool,
      mountDir: mountDir,
      mountHost: results[1] as String,
      vfsCacheBytes: results[2] as int,
      vfsCachePolicy: _defaultPolicy,
      launchAgentLoaded: results[3] as bool,
      error: error,
    );
  }

  @override
  Future<bool> ensureMounted() async {
    if (await _isMounted()) {
      return true;
    }

    final plistFile = File(launchAgentPlistPath);
    if (!await plistFile.exists()) {
      return false;
    }

    final uid = await _getUid();
    if (uid == null) {
      return false;
    }

    final loaded = await _isLaunchAgentLoaded();
    if (!loaded) {
      await Process.run(
        launchctlBinary,
        <String>['bootstrap', 'gui/$uid', launchAgentPlistPath],
      );
    } else {
      await Process.run(
        launchctlBinary,
        <String>['kickstart', '-k', 'gui/$uid/$launchAgentLabel'],
      );
    }

    return _pollUntilMounted();
  }

  @override
  Future<MountStatus> startOrRestartMount() async {
    final plistFile = File(launchAgentPlistPath);
    if (!await plistFile.exists()) {
      return getStatus(
        error: 'LaunchAgent plist not found at $launchAgentPlistPath',
      );
    }

    final uid = await _getUid();
    if (uid == null) {
      return getStatus(error: 'Failed to determine current user UID');
    }

    final loaded = await _isLaunchAgentLoaded();
    final ProcessResult res;
    if (loaded) {
      res = await Process.run(
        launchctlBinary,
        <String>['kickstart', '-k', 'gui/$uid/$launchAgentLabel'],
      );
      // Give the previous process's cleanup trap a brief moment to umount before polling.
      await Future<void>.delayed(const Duration(milliseconds: 450));
    } else {
      res = await Process.run(
        launchctlBinary,
        <String>['bootstrap', 'gui/$uid', launchAgentPlistPath],
      );
    }

    if (res.exitCode != 0) {
      final stderrText = (res.stderr as String? ?? '').trim();
      return getStatus(
        error: stderrText.isNotEmpty
            ? stderrText
            : 'launchctl exited with code ${res.exitCode}',
      );
    }

    final mounted = await _pollUntilMounted(maxAttempts: 35);
    return getStatus(
      error: mounted
          ? null
          : 'Timed out waiting for RcloneDrive mount at $mountDir',
    );
  }

  @override
  Future<int> clearVfsStreamingCache() async {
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
      return 0;
    }

    final int bytesBefore = await _computeDirectoryBytes(dir);

    try {
      await for (final entity in dir.list(followLinks: false)) {
        try {
          final type = FileSystemEntity.typeSync(entity.path, followLinks: false);
          if (type == FileSystemEntityType.link) {
            await Link(entity.path).delete();
          } else {
            await entity.delete(recursive: true);
          }
        } on FileSystemException {
          // Best-effort per entry in case rclone holds an active cache handle.
        }
      }
    } on FileSystemException {
      // Directory inaccessible or removed concurrently.
    }

    final int bytesAfter = await _computeDirectoryBytes(dir);
    final int freed = bytesBefore - bytesAfter;
    return freed > 0 ? freed : 0;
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

    final scriptFile = File(mountScriptPath);
    if (!await scriptFile.exists()) {
      return false;
    }

    final original = await scriptFile.readAsString();
    final updatedLine = 'MOUNT_HOST="$trimmed"';
    final String updated;
    if (_mountHostLineRegex.hasMatch(original)) {
      updated = original.replaceFirst(_mountHostLineRegex, updatedLine);
    } else {
      return false;
    }

    final tmpFile = File('$mountScriptPath.tmp');
    await tmpFile.writeAsString(updated);
    await Process.run('/bin/chmod', <String>['0755', tmpFile.path]);
    await tmpFile.rename(scriptFile.path);

    final status = await startOrRestartMount();
    return status.mounted && status.mountHost == trimmed;
  }

  @override
  Future<RcloneBackendSettings> loadSettings() async =>
      RcloneBackendSettings.defaults(homeDir: _homeDir);

  @override
  Future<MountApplyResult> applySettingsAndRemount(
    RcloneBackendSettings settings,
  ) async {
    final status = await getStatus();
    return MountApplyResult(success: status.mounted, status: status);
  }

  @override
  Future<RcloneBackendSettings> resetSettingsToDefaults() async =>
      RcloneBackendSettings.defaults(homeDir: _homeDir);

  @override
  Future<List<String>> listRemotes({
    String? rcloneBinaryPath,
    String? rcloneConfigPath,
  }) async =>
      const <String>['gdrive'];

  @override
  Future<String> readRecentMountLogs({int maxLines = 40}) async => '';

  Future<bool> _pollUntilMounted({int maxAttempts = 25}) async {
    for (var i = 0; i < maxAttempts; i++) {
      if (await _isMounted()) {
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return _isMounted();
  }

  Future<bool> _isMounted() async {
    try {
      final res = await Process.run(mountBinary, const <String>[]);
      if (res.exitCode != 0) return false;
      final out = res.stdout as String? ?? '';
      return out.contains(' on $mountDir ');
    } on ProcessException {
      return false;
    }
  }

  Future<String> _readMountHost() async {
    try {
      final scriptFile = File(mountScriptPath);
      if (!await scriptFile.exists()) return _defaultMountHost;
      final content = await scriptFile.readAsString();
      final match = _mountHostLineRegex.firstMatch(content);
      if (match == null) return _defaultMountHost;
      final value = match.group(1) ?? match.group(2) ?? match.group(3) ?? '';
      return value.isNotEmpty ? value : _defaultMountHost;
    } on FileSystemException {
      return _defaultMountHost;
    }
  }

  Future<int> _computeVfsCacheBytes() async {
    final dir = Directory(vfsCacheDirPath);
    if (!await dir.exists()) return 0;
    return _computeDirectoryBytes(dir);
  }

  Future<int> _computeDirectoryBytes(Directory dir) async {
    var total = 0;
    try {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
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
    try {
      final res = await Process.run(idBinary, const <String>['-u']);
      if (res.exitCode != 0) return null;
      final uid = (res.stdout as String? ?? '').trim();
      if (uid.isEmpty) return null;
      _cachedUid = uid;
      return uid;
    } on ProcessException {
      return null;
    }
  }

  Future<bool> _isLaunchAgentLoaded() async {
    final uid = await _getUid();
    if (uid == null) return false;
    try {
      final res = await Process.run(
        launchctlBinary,
        <String>['print', 'gui/$uid/$launchAgentLabel'],
      );
      return res.exitCode == 0;
    } on ProcessException {
      return false;
    }
  }
}
