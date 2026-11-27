import 'package:drive_glass/core/models/drive_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final d = RcloneBackendSettings.defaults(homeDir: '/h');

  test('Balanced is defaults()', () {
    expect(RcloneProfile.balanced.applyTo(d).toJson(), d.toJson());
    expect(RcloneProfile.match(d), RcloneProfile.balanced);
  });

  test('every preset validates and matches itself', () {
    for (final p in RcloneProfile.presets) {
      final s = p.applyTo(d);
      expect(s.validate(), isNull, reason: p.label);
      expect(RcloneProfile.match(s), p, reason: p.label);
    }
  });

  test('Performance read-side flags equal Balanced', () {
    final perf = RcloneProfile.performance.applyTo(d);
    String readSide(RcloneBackendSettings s) => [
      s.vfsCacheMode,
      s.vfsReadChunkSize,
      s.vfsReadChunkSizeLimit,
      s.vfsReadChunkStreams,
      s.vfsReadAhead,
      s.bufferSize,
      s.bwLimit,
      s.timeout,
      s.connectTimeout,
      s.tpsLimit,
      s.drivePacerMinSleep,
      s.driveHttp2,
    ].join('|');
    expect(readSide(perf), readSide(d));
    expect(perf.toJson(), isNot(d.toJson()));
  });

  test('match ignores paths and switches; any tunable edit is Custom', () {
    final moved = d.copyWith(
      mountDir: '/elsewhere',
      remoteName: 'other',
      readOnly: true,
      autoSyncOnLaunch: true,
      enableRc: false,
    );
    expect(RcloneProfile.match(moved), RcloneProfile.balanced);
    expect(RcloneProfile.match(d.copyWith(retries: 5)), RcloneProfile.custom);
    final lr = RcloneProfile.limitedBandwidth.applyTo(moved);
    expect(lr.mountDir, '/elsewhere');
    expect(lr.bwLimit, '2M:8M');
    expect(RcloneProfile.custom.applyTo(lr), same(lr));
  });

  test('legacy 1M chunks and 4G cache upgrade on their own, whatever else '
      'was tweaked', () {
    final legacy = d.copyWith(vfsReadChunkSize: '1M', vfsCacheMaxSize: '4G');
    expect(RcloneProfile.upgradeLegacy(legacy).toJson(), d.toJson());
    final tweaked = legacy.copyWith(bwLimit: '50M', multiThreadStreams: 4);
    final up = RcloneProfile.upgradeLegacy(tweaked);
    expect((up.vfsReadChunkSize, up.vfsCacheMaxSize), ('128M', '10G'));
    expect((up.bwLimit, up.multiThreadStreams), ('50M', 4));
    final chunkOnly = RcloneProfile.upgradeLegacy(
      d.copyWith(vfsReadChunkSize: '1M', vfsCacheMaxSize: '30G'),
    );
    expect(
      (chunkOnly.vfsReadChunkSize, chunkOnly.vfsCacheMaxSize),
      ('128M', '30G'),
    );
    expect(RcloneProfile.upgradeLegacy(d).toJson(), d.toJson());
  });

  test('validation rejects unsafe or out-of-range values', () {
    for (final bad in <RcloneBackendSettings>[
      d.copyWith(driveChunkSize: '8M; rm -rf ~'),
      d.copyWith(driveChunkSize: ' 8M'),
      d.copyWith(timeout: '5 m'),
      d.copyWith(connectTimeout: r'$(x)'),
      d.copyWith(drivePacerMinSleep: '100us'),
      d.copyWith(logLevel: 'notice'),
      d.copyWith(logLevel: 'DEBUG --bind 0.0.0.0'),
      d.copyWith(retries: 0),
      d.copyWith(lowLevelRetries: 101),
      d.copyWith(tpsLimit: -1),
      d.copyWith(vfsReadChunkStreams: 17),
      d.copyWith(bwLimit: '2M:8M:1M'),
      d.copyWith(bwLimit: '2M:'),
      d.copyWith(bwLimit: '2M;x'),
      d.copyWith(driveChunkSize: '3M'), // not a power of two
      d.copyWith(driveChunkSize: '1.5M'),
      d.copyWith(driveChunkSize: '8'), // 8 KiB
      d.copyWith(driveChunkSize: '128K'), // under 256K
      d.copyWith(timeout: '0s'), // 0 turns the timeout off
      d.copyWith(connectTimeout: '0m'),
      d.copyWith(timeout: '500ms'),
      d.copyWith(timeout: '99999999999999999999s'), // must not throw
      d.copyWith(driveChunkSize: '99999999999999999999M'),
    ]) {
      expect(bad.validate(), isNotNull, reason: bad.toJson().toString());
    }
    expect(d.copyWith(bwLimit: '50M').validate(), isNull);
    for (final ok in ['256K', '256', '8M', '32M', '1G']) {
      expect(d.copyWith(driveChunkSize: ok).validate(), isNull, reason: ok);
    }
    expect(RcloneProfile.performance.applyTo(d).validate(), isNull);
    expect(
      d.copyWith(timeout: '1000ms', drivePacerMinSleep: '0ms').validate(),
      isNull,
    );
    expect(
      d.copyWith(timeout: '60s', connectTimeout: '15s').validate(),
      isNull,
    );
  });

  test('mount and downloads folders must be safe absolute paths', () {
    expect(d.validate(homeDir: '/h'), isNull);
    expect(d.copyWith(mountDir: '~/Drive').validate(homeDir: '/h'), isNull);
    for (final bad in <String>[
      '',
      'Drive',
      '/h',
      '/h/',
      '~',
      '~/',
      '/',
      '/h/Library',
      '/h/Library/Mount',
      '~/Library/Caches/x',
      '/Applications/X',
      '/Library/X',
      '/usr/local/x',
      '/bin',
      '/private/tmp/x',
      '/Volumes/Ext',
      '/System/X',
      '/applications/x',
      '~/library/x',
      '/h/x/../..',
    ]) {
      expect(
        d.copyWith(mountDir: bad).validate(homeDir: '/h'),
        isNotNull,
        reason: bad,
      );
    }
    expect(d.copyWith(downloadsDir: 'dl').validate(homeDir: '/h'), isNotNull);
    expect(d.copyWith(downloadsDir: '~/dl').validate(homeDir: '/h'), isNull);
  });

  test('UiPreferences equal by width also hash equal', () {
    const a = UiPreferences(sidebarWidth: 264.499, previewPanelWidth: 300.004);
    const b = UiPreferences(sidebarWidth: 264.501, previewPanelWidth: 299.996);
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a == const UiPreferences(sidebarWidth: 265), isFalse);
  });
}
