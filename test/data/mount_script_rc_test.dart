// The mount script is zsh for macOS launchd; its checks run /bin/zsh.
@TestOn('mac-os')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/macos_mount_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory home;
  late MacosMountController ctl;
  late RcloneBackendSettings base;

  setUp(() {
    home = Directory.systemTemp.createTempSync('rc_script');
    ctl = MacosMountController(homeDir: home.path);
    base = RcloneBackendSettings.defaults(homeDir: home.path)
        .copyWith(enableRc: false);
  });
  tearDown(() => home.deleteSync(recursive: true));

  Future<void> expectZshParses(String script) async {
    final f = File('${home.path}/m.sh')..writeAsStringSync(script);
    final r = await Process.run('/bin/zsh', ['-n', f.path]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
  }

  test('enableRc defaults to true and round-trips through JSON', () {
    expect(RcloneBackendSettings.defaults(homeDir: home.path).enableRc, isTrue);
    final on = base.copyWith(enableRc: true);
    final back = RcloneBackendSettings.fromJson(
      jsonDecode(jsonEncode(on.toJson())) as Map<String, dynamic>,
      homeDir: home.path,
    );
    expect(back.enableRc, isTrue);
    expect(
      RcloneBackendSettings.fromJson(const {}, homeDir: home.path).enableRc,
      isTrue,
    );
  });

  test('the port is picked without python3', () async {
    final script = ctl.renderMountScript(base);
    expect(script, isNot(contains('python')));
    final start = script.indexOf('PORT=0');
    final end = script.indexOf('done\n', start) + 5;
    final r = await Process.run('/bin/zsh', [
      '-c',
      'set -euo pipefail\n${script.substring(start, end)}\necho \$PORT',
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(
      int.parse((r.stdout as String).trim()),
      inInclusiveRange(20000, 39999),
    );
  });

  test('rc off: no rc flags, socket lines or cleanup', () async {
    final script = ctl.renderMountScript(base);
    expect(script, isNot(contains('--rc')));
    expect(script, isNot(contains('RC_SOCK')));
    await expectZshParses(script);
  });

  test(
    'rclone output reaches the log even after the log file is deleted',
    () async {
      final script = ctl.renderMountScript(base);
      expect(script, contains('--log-level NOTICE > >(log_lines) 2>&1 &'));
      final start = script.indexOf('LOG_FILE=');
      final end = script.indexOf('\n}\n', start) + 3;
      Directory('${home.path}/Library/Logs').createSync(recursive: true);
      final harness = File('${home.path}/h.sh')
        ..writeAsStringSync('''
set -euo pipefail
${script.substring(start, end)}
GO="\$LOG_FILE.go"
# Bounded waits: a broken logger fails the test instead of hanging it.
wait_for() { for _ in {1..100}; do eval "\$1" && return 0; sleep 0.05; done; return 1; }
{
  echo one
  wait_for '[[ -e \$GO ]]'
  echo two >&2
} > >(log_lines; touch "\$LOG_FILE.done") 2>&1 &
PID=\$!
wait_for 'grep -qx one "\$LOG_FILE" 2>/dev/null'
rm -f "\$LOG_FILE"
touch "\$GO"
wait "\$PID"
wait_for '[[ -e \$LOG_FILE.done ]]'
''');
      final r = await Process.run('/bin/zsh', [harness.path]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(File(ctl.mountLogPath).readAsStringSync(), 'two\n');
    },
  );

  test('rc on: unix socket flags, 0700 dir, cleanup, zsh -n', () async {
    final script = ctl.renderMountScript(base.copyWith(enableRc: true));
    for (final flag in [
      '  --rc \\',
      '--rc-addr "unix://\${RC_SOCK}"',
      '--rc-no-auth',
      '--rc-job-expire-duration 2h',
    ]) {
      expect(script, contains(flag));
    }
    expect(script, contains("RC_DIR='${ctl.rcDirPath}'"));
    expect(script, contains('chmod 700 "\$RC_DIR"'));
    // RC_SOCK must exist before the trap under set -u.
    expect(
      script.indexOf('RC_SOCK='),
      lessThan(script.indexOf('trap cleanup')),
    );
    final cleanup = script.substring(
      script.indexOf('cleanup() {'),
      script.indexOf('trap cleanup'),
    );
    expect(cleanup, contains('rm -f "\$RC_SOCK"'));
    for (final banned in [
      '--rc-serve',
      '--rc-web-gui',
      '--rc-files',
      '--rc-allow-origin',
      'metrics',
      RegExp(r'--rc-addr\s+(?!"unix://)'),
    ]) {
      expect(script, isNot(contains(banned)));
    }
    await expectZshParses(script);
  });

  test('parse-back detects --rc and not --rc-addr alone', () async {
    final script = ctl.renderMountScript(base.copyWith(enableRc: true));
    File(ctl.mountScriptPath)
      ..createSync(recursive: true)
      ..writeAsStringSync(script);
    expect((await ctl.loadSettings()).enableRc, isTrue);

    File(ctl.mountScriptPath).writeAsStringSync(
      ctl
          .renderMountScript(base)
          .replaceFirst('--log-level', '--rc-addr "unix:///x" --log-level'),
    );
    // --rc-addr alone is not --rc; a script without --rc keeps the default.
    expect((await ctl.loadSettings()).enableRc, isTrue);
  });

  test('socket path over 103 bytes is refused only when rc is on', () {
    expect(ctl.rcSocketPath, contains('Application Support'));
    final on = base.copyWith(enableRc: true);
    expect(on.validate(rcSocketPath: '/Users/u/rc.sock'), isNull);
    final long =
        '/${'h' * 60}/Library/Application Support/DriveGallery/rc/rc.sock';
    expect(on.validate(rcSocketPath: long), contains('103'));
    expect(base.validate(rcSocketPath: long), isNull);
  });

  test('mount_nfs locks locally so Finder xattr writes work (-8058)', () {
    final script = ctl.renderMountScript(base);
    final line = script
        .split('\n')
        .singleWhere((l) => l.startsWith('/sbin/mount_nfs '));
    final opts = RegExp(r'-o "([^"]+)"').firstMatch(line)!.group(1)!.split(',');
    expect(
      opts,
      containsAll([
        'tcp',
        'actimeo=1',
        'nonegnamecache',
        'locallocks',
        'soft',
        'intr',
        'timeo=50',
        'retrans=6',
        'mutejukebox',
      ]),
    );
    expect(opts, isNot(contains('nolocks')));
    expect(script, contains('--nfs-cache-type disk'));
    expect(script, contains('--nfs-cache-dir "\${NFS_CACHE_DIR}"'));
    expect(script, contains('for _ in {1..5}; do'));
    expect(script, contains('kill -KILL "\${RCLONE_PID}"'));
  });

  test(
    'every preset and the new flags round-trip through the script',
    () async {
      final custom = base.copyWith(
        vfsReadChunkStreams: 4,
        driveChunkSize: '64M',
        drivePacerMinSleep: '10ms',
        tpsLimit: 10,
        timeout: '60s',
        connectTimeout: '15s',
        retries: 5,
        lowLevelRetries: 20,
        driveHttp2: true,
        logLevel: 'DEBUG',
        bwLimit: '1M:4M',
      );
      for (final s in [
        for (final p in RcloneProfile.presets) p.applyTo(base),
        custom,
      ]) {
        final script = ctl.renderMountScript(s);
        expect(script, isNot(contains('--bind')));
        expect(script.contains('--drive-disable-http2=false'), s.driveHttp2);
        await expectZshParses(script);
        File(ctl.mountScriptPath)
          ..createSync(recursive: true)
          ..writeAsStringSync(script);
        final back = await ctl.loadSettings();
        // maxConcurrentDownloads and thumbSyncConcurrency are app-only (JSON).
        expect(
          back
              .copyWith(
                maxConcurrentDownloads: s.maxConcurrentDownloads,
                thumbSyncConcurrency: s.thumbSyncConcurrency,
                multiThreadStreams: s.multiThreadStreams,
                enableRc: s.enableRc,
              )
              .toJson(),
          s.toJson(),
        );
      }
    },
  );

  test('an old script without the new flags keeps their defaults', () async {
    final old = ctl
        .renderMountScript(base.copyWith(retries: 7))
        .replaceAll(
          RegExp(
            r'^  --(?!log-level).*(retries|timeout|tpslimit|drive-|chunk-streams).*\n',
            multiLine: true,
          ),
          '',
        );
    expect(old, isNot(contains('--retries')));
    File(ctl.mountScriptPath)
      ..createSync(recursive: true)
      ..writeAsStringSync(old);
    expect(
      (await ctl.loadSettings()).copyWith(enableRc: false).toJson(),
      base.toJson(),
    );
  });

  test('legacy 1M/4G script loads as Balanced', () async {
    File(ctl.mountScriptPath)
      ..createSync(recursive: true)
      ..writeAsStringSync(
        ctl.renderMountScript(
          base.copyWith(vfsReadChunkSize: '1M', vfsCacheMaxSize: '4G'),
        ),
      );
    expect(
      (await ctl.loadSettings()).copyWith(enableRc: false).toJson(),
      base.toJson(),
    );
  });

  test('legacy JSON migrates once; a chosen 4G cache or 1M chunk then '
      'survives reloads', () async {
    final file = File(ctl.settingsFilePath)..createSync(recursive: true);
    final chosen = base.copyWith(vfsCacheMaxSize: '4G', vfsReadChunkSize: '1M');
    file.writeAsStringSync(
      jsonEncode(chosen.toJson()..remove('settingsVersion')),
    );
    final migrated = await ctl.loadSettings();
    expect(
      (migrated.vfsCacheMaxSize, migrated.vfsReadChunkSize),
      ('10G', '128M'),
    );
    expect(
      (jsonDecode(file.readAsStringSync()) as Map)['vfsCacheMaxSize'],
      '10G',
    );

    file.writeAsStringSync(jsonEncode(chosen.toJson()));
    final kept = await ctl.loadSettings();
    expect((kept.vfsCacheMaxSize, kept.vfsReadChunkSize), ('4G', '1M'));
  });

  test('only bwlimit or log level changes skip the remount', () {
    final a = ctl.renderMountScript(base);
    String r(RcloneBackendSettings s) => ctl.renderMountScript(s);
    expect(MacosMountController.requiresRemount(a, a), isFalse);
    expect(
      MacosMountController.requiresRemount(
        a,
        r(base.copyWith(bwLimit: '2M:8M', logLevel: 'DEBUG')),
      ),
      isFalse,
    );
    // App-only fields are not in the script at all.
    expect(
      MacosMountController.requiresRemount(
        a,
        r(
          RcloneProfile.performance
              .applyTo(base)
              .copyWith(driveChunkSize: '8M'),
        ),
      ),
      isFalse,
    );
    for (final s in [
      base.copyWith(vfsReadChunkSize: '32M'),
      base.copyWith(timeout: '60s'),
      base.copyWith(driveHttp2: true),
      base.copyWith(driveChunkSize: '32M'),
      base.copyWith(enableRc: true),
    ]) {
      expect(MacosMountController.requiresRemount(a, r(s)), isTrue);
    }
    // A pre-Phase-8 script (no new flags) needs a remount to pick them up.
    final old = a.replaceAll(RegExp(r'^  --tpslimit.*\n', multiLine: true), '');
    expect(MacosMountController.requiresRemount(old, a), isTrue);
  });

  test('a version 1 file moves the old 15m listing cache to 24h, once; '
      'a chosen value stays', () async {
    final f = File(ctl.settingsFilePath)..createSync(recursive: true);
    Future<String> loadWith(String dirCache, {int version = 1}) async {
      f.writeAsStringSync(
        jsonEncode({
          ...base.copyWith(dirCacheTime: dirCache).toJson(),
          'settingsVersion': version,
        }),
      );
      return (await ctl.loadSettings()).dirCacheTime;
    }

    expect(await loadWith('15m'), '24h');
    final saved = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    expect((saved['settingsVersion'], saved['dirCacheTime']), (2, '24h'));
    expect(await loadWith('30m'), '30m');
    // Chosen again after the move: it is the user's own value now.
    expect(await loadWith('15m', version: 2), '15m');
    expect(
      RcloneBackendSettings.defaults(homeDir: home.path).dirCacheTime,
      '24h',
    );
  });

  test('rclone is not started at reduced priority', () async {
    final script = ctl.renderMountScript(base);
    expect(script, contains('setopt NO_BG_NICE'));
    expect(
      script.indexOf('setopt NO_BG_NICE'),
      lessThan(script.indexOf('serve nfs')),
    );
    await expectZshParses(script);
  });

  group('clearVfsStreamingCache', () {
    late File fakeMount;
    late Directory vfs;
    late File sentinel;

    setUp(() async {
      fakeMount = File('${home.path}/fake-mount')
        ..writeAsStringSync('#!/bin/sh\necho "x on ${base.mountDir} (nfs)"\n');
      await Process.run('/bin/chmod', ['0755', fakeMount.path]);
      vfs = Directory('${home.path}/Library/Caches/rclone/vfs')
        ..createSync(recursive: true);
      File('${vfs.path}/gdrive/pending.mov')
        ..createSync(recursive: true)
        ..writeAsStringSync('only copy');
      final outside = Directory('${home.path}/outside')..createSync();
      sentinel = File('${outside.path}/keep.txt')..writeAsStringSync('keep');
      Link('${vfs.path}/link').createSync(outside.path);
    });

    test('refuses while rclone still has uploads in its cache', () async {
      final c = MacosMountController(
        homeDir: home.path,
        mountBinary: fakeMount.path,
        pendingVfsUploads: () async => 1,
      );
      await expectLater(c.clearVfsStreamingCache(), throwsStateError);
      expect(File('${vfs.path}/gdrive/pending.mov').existsSync(), isTrue);
    });

    test('refuses when the pending count cannot be read', () async {
      final c = MacosMountController(
        homeDir: home.path,
        mountBinary: fakeMount.path,
        pendingVfsUploads: () async => throw const SocketException('down'),
      );
      await expectLater(c.clearVfsStreamingCache(), throwsStateError);
      expect(File('${vfs.path}/gdrive/pending.mov').existsSync(), isTrue);
    });

    test(
      'refuses with the mount down while an upload is still cached',
      () async {
        File('${home.path}/Library/Caches/rclone/vfsMeta/gdrive/pending.mov')
          ..createSync(recursive: true)
          ..writeAsStringSync('{"Size":9,"Dirty":true}');
        final c = MacosMountController(
          homeDir: home.path,
          mountBinary: '/usr/bin/true',
        );
        await expectLater(c.clearVfsStreamingCache(), throwsStateError);
        expect(File('${vfs.path}/gdrive/pending.mov').existsSync(), isTrue);
      },
    );

    test('clears only inside the cache and never follows links', () async {
      final c = MacosMountController(
        homeDir: home.path,
        mountBinary: fakeMount.path,
        pendingVfsUploads: () async => 0,
      );
      expect(await c.clearVfsStreamingCache(), greaterThan(0));
      expect(vfs.listSync(), isEmpty);
      expect(sentinel.readAsStringSync(), 'keep');
    });

    test(
      'refuses when readOnly is true if vfsMeta still has dirty items',
      () async {
        final c = MacosMountController(
          homeDir: home.path,
          mountBinary: '/usr/bin/true',
        );
        await File(c.settingsFilePath).create(recursive: true);
        await File(c.settingsFilePath)
            .writeAsString(jsonEncode(base.copyWith(readOnly: true).toJson()));
        File('${home.path}/Library/Caches/rclone/vfsMeta/gdrive/pending.mov')
          ..createSync(recursive: true)
          ..writeAsStringSync('{"Size":9,"Dirty":true}');

        await expectLater(c.clearVfsStreamingCache(), throwsStateError);
        expect(File('${vfs.path}/gdrive/pending.mov').existsSync(), isTrue);
      },
    );

    test('refuses when an inactive remote has dirty items while another is mounted', () async {
      File(
          '${home.path}/Library/Caches/rclone/vfsMeta/other_remote/unsynced.mov',
        )
        ..createSync(recursive: true)
        ..writeAsStringSync('{"Size":9,"Dirty":true}');
      File('${vfs.path}/other_remote/unsynced.mov')
        ..createSync(recursive: true)
        ..writeAsStringSync('unsynced');

      final c = MacosMountController(
        homeDir: home.path,
        mountBinary: fakeMount.path,
        pendingVfsUploads: () async => 0,
      );
      await expectLater(c.clearVfsStreamingCache(), throwsStateError);
      expect(
        File('${vfs.path}/other_remote/unsynced.mov').existsSync(),
        isTrue,
      );
      expect(File('${vfs.path}/gdrive/pending.mov').existsSync(), isTrue);
    });
  });

  test(
    'needsRemount decides from the deployed script, as apply does',
    () async {
      // A fake `mount` that reports the drive as mounted.
      final fakeMount = File('${home.path}/fake-mount')
        ..writeAsStringSync('#!/bin/sh\necho "x on ${base.mountDir} (nfs)"\n');
      await Process.run('/bin/chmod', ['0755', fakeMount.path]);
      final c = MacosMountController(
        homeDir: home.path,
        mountBinary: fakeMount.path,
      );
      final script = File(c.mountScriptPath)..createSync(recursive: true);
      final bwOnly = base.copyWith(bwLimit: '5M');

      script.writeAsStringSync(c.renderMountScript(base));
      expect(await c.needsRemount(bwOnly), isFalse);

      // A Phase 7 script lacks the new flags: any apply restarts rclone.
      script.writeAsStringSync(
        c
            .renderMountScript(base)
            .replaceAll(
              RegExp(
                r'^  --(tpslimit|timeout|drive-chunk-size).*\n',
                multiLine: true,
              ),
              '',
            ),
      );
      expect(await c.needsRemount(bwOnly), isTrue);

      script.deleteSync();
      expect(await c.needsRemount(bwOnly), isTrue);
    },
  );

  test('apply calls beforeRemount only when it restarts the LaunchAgent, '
      'deciding at apply time', () async {
    final fakeMount = File('${home.path}/fake-mount')
      ..writeAsStringSync('#!/bin/sh\necho "x on ${base.mountDir} (nfs)"\n');
    final fakeRclone = File('${home.path}/rclone')..writeAsStringSync('');
    await Process.run('/bin/chmod', ['0755', fakeMount.path]);
    // No plist under the temp home, so a restart fails before launchctl runs.
    final c = MacosMountController(
      homeDir: home.path,
      mountBinary: fakeMount.path,
      launchctlBinary: '/usr/bin/false',
    );
    final s = base.copyWith(rcloneBinaryPath: fakeRclone.path);
    File(c.mountScriptPath)
      ..createSync(recursive: true)
      ..writeAsStringSync(c.renderMountScript(s));
    var calls = 0;

    final live = await c.applySettingsAndRemount(
      s.copyWith(bwLimit: '5M'),
      beforeRemount: () async => calls++,
    );
    expect((live.success, live.remounted, calls), (true, false, 0));

    // The drive dropped after any earlier check: apply restarts, and says so.
    fakeMount.writeAsStringSync('#!/bin/sh\n');
    final scriptBefore = File(c.mountScriptPath).readAsStringSync();
    final jsonBefore = File(c.settingsFilePath).readAsStringSync();
    final restart = await c.applySettingsAndRemount(
      s.copyWith(bwLimit: '6M'),
      beforeRemount: () async => calls++,
    );
    expect((restart.rolledBack, calls), (true, 1));
    expect(File(c.mountScriptPath).readAsStringSync(), scriptBefore);
    expect(File(c.settingsFilePath).readAsStringSync(), jsonBefore);
    // Restored from the executable backup by rename, with no chmod to fail.
    expect(File(c.mountScriptPath).statSync().mode & 0x40, isNonZero);
    expect(File('${c.mountScriptPath}.bak').existsSync(), isFalse);
  });

  test('a failed first apply leaves no script or settings behind', () async {
    final fakeMount = File('${home.path}/fake-mount')
      ..writeAsStringSync('#!/bin/sh\n'); // unmounted: apply restarts
    final fakeRclone = File('${home.path}/rclone')..writeAsStringSync('');
    await Process.run('/bin/chmod', ['0755', fakeMount.path]);
    // No plist under the temp home, so the restart fails and rolls back.
    final c = MacosMountController(
      homeDir: home.path,
      mountBinary: fakeMount.path,
      launchctlBinary: '/usr/bin/false',
    );
    final r = await c.applySettingsAndRemount(
      base.copyWith(rcloneBinaryPath: fakeRclone.path),
    );
    expect(r.success, isFalse);
    expect(r.rolledBack, isTrue);
    expect(File(c.mountScriptPath).existsSync(), isFalse);
    expect(File(c.settingsFilePath).existsSync(), isFalse);
  });

  test(
    'an apply that joins one in flight still gets its beforeRemount',
    () async {
      final fakeMount = File('${home.path}/fake-mount')
        ..writeAsStringSync('#!/bin/sh\n'); // unmounted: apply restarts
      final fakeRclone = File('${home.path}/rclone')..writeAsStringSync('');
      await Process.run('/bin/chmod', ['0755', fakeMount.path]);
      final c = MacosMountController(
        homeDir: home.path,
        mountBinary: fakeMount.path,
        launchctlBinary: '/usr/bin/false',
      );
      final s = base.copyWith(rcloneBinaryPath: fakeRclone.path);
      File(c.mountScriptPath)
        ..createSync(recursive: true)
        ..writeAsStringSync(c.renderMountScript(s));
      var first = 0, joiner = 0;
      final a = c.applySettingsAndRemount(
        s.copyWith(bwLimit: '5M'),
        beforeRemount: () async => first++,
      );
      final b = c.applySettingsAndRemount(
        s.copyWith(bwLimit: '5M'),
        beforeRemount: () async => joiner++,
      );
      expect(identical(await a, await b), isTrue);
      expect((first, joiner), (1, 1));
    },
  );

  test('an apply with other settings runs after the one in flight instead of '
      'taking its result', () async {
    final fakeMount = File('${home.path}/fake-mount')
      ..writeAsStringSync('#!/bin/sh\necho "x on ${base.mountDir} (nfs)"\n');
    final fakeRclone = File('${home.path}/rclone')..writeAsStringSync('');
    await Process.run('/bin/chmod', ['0755', fakeMount.path]);
    final c = MacosMountController(
      homeDir: home.path,
      mountBinary: fakeMount.path,
      launchctlBinary: '/usr/bin/false',
    );
    final s = base.copyWith(rcloneBinaryPath: fakeRclone.path);
    File(c.mountScriptPath)
      ..createSync(recursive: true)
      ..writeAsStringSync(c.renderMountScript(s));
    // Live-only changes: both applies succeed without a restart.
    final a = c.applySettingsAndRemount(s.copyWith(bwLimit: '5M'));
    final b = c.applySettingsAndRemount(s.copyWith(bwLimit: '7M'));
    final (ra, rb) = (await a, await b);
    expect(identical(ra, rb), isFalse);
    expect((ra.success, rb.success), (true, true));
    expect((await c.loadSettings()).bwLimit, '7M');
  });

  test('apply refuses to mount over the home folder', () async {
    final fakeRclone = File('${home.path}/rclone')..writeAsStringSync('');
    final c = MacosMountController(
      homeDir: home.path,
      mountBinary: '/usr/bin/true',
      launchctlBinary: '/usr/bin/false',
    );
    for (final dir in [home.path, '${home.path}/Library/x', 'Drive']) {
      final r = await c.applySettingsAndRemount(
        base.copyWith(rcloneBinaryPath: fakeRclone.path, mountDir: dir),
      );
      expect((r.success, r.rolledBack), (false, false), reason: dir);
      expect(File(c.mountScriptPath).existsSync(), isFalse, reason: dir);
    }
  });

  test('ensureMounted waits for an apply in flight instead of restarting '
      'the mount it waits for', () async {
    final log = File('${home.path}/launchctl.log');
    final marker = File('${home.path}/mounted');
    final fakeLaunchctl = File('${home.path}/fake-launchctl')
      ..writeAsStringSync(
        '#!/bin/sh\necho "\$1" >> "${log.path}"\n'
        'if [ "\$1" = kickstart ]; then sleep 0.3; touch "${marker.path}"; fi\n'
        'exit 0\n',
      );
    final fakeMount = File('${home.path}/fake-mount')
      ..writeAsStringSync(
        '#!/bin/sh\n[ -f "${marker.path}" ] && '
        'echo "x on ${base.mountDir} (nfs)"\nexit 0\n',
      );
    final fakeRclone = File('${home.path}/rclone')..writeAsStringSync('');
    await Process.run('/bin/chmod', [
      '0755',
      fakeMount.path,
      fakeLaunchctl.path,
    ]);
    final c = MacosMountController(
      homeDir: home.path,
      mountBinary: fakeMount.path,
      launchctlBinary: fakeLaunchctl.path,
    );
    File(c.launchAgentPlistPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('<plist/>');
    final apply = c.applySettingsAndRemount(
      base.copyWith(rcloneBinaryPath: fakeRclone.path),
    );
    final ensured = c.ensureMounted();
    expect((await apply).success, isTrue);
    expect(await ensured, isTrue);
    expect(log.readAsLinesSync().where((l) => l == 'kickstart'), hasLength(1));
  });

  group('a slow start', () {
    late File log;
    late File marker;
    late File state;
    late MacosMountController c;

    setUp(() async {
      log = File('${home.path}/launchctl.log')..writeAsStringSync('');
      marker = File('${home.path}/mounted');
      state = File('${home.path}/state')..writeAsStringSync('state = running');
      final fakeLaunchctl = File('${home.path}/fake-launchctl')
        ..writeAsStringSync(
          '#!/bin/sh\necho "\$1" >> "${log.path}"\n'
          '[ "\$1" = print ] && cat "${state.path}"\nexit 0\n',
        );
      final fakeMount = File('${home.path}/fake-mount')
        ..writeAsStringSync(
          '#!/bin/sh\n[ -f "${marker.path}" ] && '
          'echo "x on ${base.mountDir} (nfs)"\nexit 0\n',
        );
      await Process.run('/bin/chmod', [
        '0755',
        fakeMount.path,
        fakeLaunchctl.path,
      ]);
      c = MacosMountController(
        homeDir: home.path,
        mountBinary: fakeMount.path,
        launchctlBinary: fakeLaunchctl.path,
      );
      File(c.settingsFilePath)
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(base.toJson()));
      File(c.launchAgentPlistPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('<plist/>');
    });

    int starts() => log.readAsLinesSync().where((l) => l == 'kickstart').length;

    // The property is the join, not a delay: two opens and a restart share one
    // launch, and an open waits for the mount to appear instead of giving up
    // on a deadline of its own. A fixed sleep here only raced that wait, so
    // the mount is made ready as soon as the join is observed.
    test('is joined by Mount, and a later Restart still restarts', () async {
      final opens = [c.ensureMounted(), c.ensureMounted()];
      final mount = c.startOrRestartMount();
      var opensDone = false;
      unawaited(
        Future.wait(opens).then((_) {
          opensDone = true;
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(starts(), 1);
      expect(opensDone, isFalse, reason: 'nothing is mounted yet');

      marker.writeAsStringSync('');
      expect(await Future.wait(opens), [true, true]);
      final status = await mount;
      expect((status.mounted, status.error), (true, null));
      expect(starts(), 1);

      await c.startOrRestartMount();
      expect(starts(), 2);
    });

    test('called off by an eject stays off', () async {
      final slow = File('${home.path}/slow-launchctl')
        ..writeAsStringSync(
          '#!/bin/sh\necho "\$1" >> "${log.path}"\n'
          '[ "\$1" = print ] && sleep 0.5 && cat "${state.path}"\nexit 0\n',
        );
      await Process.run('/bin/chmod', ['0755', slow.path]);
      final ejected = MacosMountController(
        homeDir: home.path,
        mountBinary: c.mountBinary,
        launchctlBinary: slow.path,
      );
      final open = ejected.ensureMounted();
      while (!log.readAsStringSync().contains('print')) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await ejected.unmount();
      expect(await open, isFalse);
      expect(starts(), 0);
      expect(log.readAsLinesSync(), contains('bootout'));
    });

    MacosMountController unreadableCount() => MacosMountController(
      homeDir: home.path,
      mountBinary: c.mountBinary,
      launchctlBinary: c.launchctlBinary,
      pendingVfsUploads: () async => throw const SocketException('down'),
    );

    test('eject refuses a dirty cache when the count cannot be read', () async {
      marker.writeAsStringSync('');
      File('${home.path}/Library/Caches/rclone/vfsMeta/gdrive/x.mov')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"Dirty":true}');
      final status = await unreadableCount().unmount();
      expect(status.error, contains('still being written'));
      expect(log.readAsLinesSync(), isNot(contains('bootout')));
    });

    File meta(String name) =>
        File('${home.path}/Library/Caches/rclone/vfsMeta/gdrive/$name')
          ..createSync(recursive: true);

    test('another remote\'s dirty cache does not block eject', () async {
      marker.writeAsStringSync('');
      meta('clean.mov').writeAsStringSync('{"Dirty":false}');
      File('${home.path}/Library/Caches/rclone/vfsMeta/other/x.mov')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"Dirty":true}');
      await unreadableCount().unmount();
      expect(log.readAsLinesSync(), contains('bootout'));
    });

    test('eject refuses metadata it cannot parse', () async {
      marker.writeAsStringSync('');
      meta('x.mov').writeAsStringSync('{"Dirty":tr');
      final status = await unreadableCount().unmount();
      expect(status.error, contains('still being written'));
      expect(log.readAsLinesSync(), isNot(contains('bootout')));
    });

    test('eject refuses metadata it cannot read', () async {
      marker.writeAsStringSync('');
      final file = meta('x.mov')..writeAsStringSync('{"Dirty":false}');
      await Process.run('/bin/chmod', ['0000', file.path]);
      final status = await unreadableCount().unmount();
      expect(status.error, contains('Could not verify'));
      expect(log.readAsLinesSync(), isNot(contains('bootout')));
    });

    test('a Finder .DS_Store does not block eject', () async {
      marker.writeAsStringSync('');
      meta('.DS_Store').writeAsBytesSync([0, 0, 0, 1, 0xff, 0xfe]);
      await unreadableCount().unmount();
      expect(log.readAsLinesSync(), contains('bootout'));
    });

    test('eject goes on with a clean cache and no upload count', () async {
      marker.writeAsStringSync('');
      await unreadableCount().unmount();
      expect(log.readAsLinesSync(), contains('bootout'));
    });

    // Reported at once means one attempt per call and an error each time, not
    // a wall-clock slice: the slice only measured how loaded the runner was.
    test('that failed is reported early and started again', () async {
      state.writeAsStringSync('state = not running');
      expect((await c.startOrRestartMount()).error, isNotNull);
      expect(starts(), 1);
      expect((await c.startOrRestartMount()).error, isNotNull);
      expect(starts(), 2);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  test('ensureMounted sees a mount made through a symlinked folder', () async {
    final real = Directory('${home.path}/real')..createSync();
    final link = Link('${home.path}/link')..createSync(real.path);
    final fakeMount = File('${home.path}/fake-mount')
      ..writeAsStringSync(
        '#!/bin/sh\necho "x on ${real.resolveSymbolicLinksSync()} (nfs)"\n',
      );
    await Process.run('/bin/chmod', ['0755', fakeMount.path]);
    final c = MacosMountController(
      homeDir: home.path,
      mountBinary: fakeMount.path,
      launchctlBinary: '/usr/bin/false',
    );
    File(c.settingsFilePath)
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode(base.copyWith(mountDir: link.path).toJson()),
      );
    expect(await c.ensureMounted(), isTrue);
  });

  test('real home socket path is within 103 bytes', () {
    final real = MacosMountController(homeDir: requireHomeDir());
    expect(
      utf8.encode(real.rcSocketPath).length,
      lessThanOrEqualTo(RcloneBackendSettings.maxUnixSocketPathBytes),
    );
  });

  test('a mount confirmation is not reused for another mount folder', () async {
    final a = '${home.path}/A';
    final b = '${home.path}/B';
    final fakeMount = File('${home.path}/fake-mount')
      ..writeAsStringSync('#!/bin/sh\necho "x on $a (nfs)"\n');
    await Process.run('/bin/chmod', ['0755', fakeMount.path]);
    final c = MacosMountController(
      homeDir: home.path,
      mountBinary: fakeMount.path,
    );
    void save(String dir) => File(c.settingsFilePath)
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode(base.copyWith(mountDir: dir).toJson()));
    save(a);
    expect(await c.ensureMounted(), isTrue);
    // Saved without a remount: B is not mounted, whatever A's check said.
    save(b);
    expect(await c.ensureMounted(), isFalse);
  });

  test(
    'listRemotes expands ~/ and skips spawning rclone if config is missing',
    () async {
      final sentinel = File('${home.path}/spawned');
      final fakeBin = File('${home.path}/fake-rclone')
        ..writeAsStringSync(
          '#!/bin/sh\ntouch "${sentinel.path}"\necho "bad:"\n',
        );
      await Process.run('/bin/chmod', ['0755', fakeBin.path]);

      final missing = await ctl.listRemotes(
        rcloneBinaryPath: fakeBin.path,
        rcloneConfigPath: '~/missing.conf',
      );
      expect(missing, ['gdrive']);
      expect(sentinel.existsSync(), isFalse);

      File('${home.path}/custom.conf')
          .writeAsStringSync('[work]\ntype = drive\n');
      final found = await ctl.listRemotes(
        rcloneBinaryPath: fakeBin.path,
        rcloneConfigPath: '~/custom.conf',
      );
      expect(found, ['work']);
      expect(sentinel.existsSync(), isFalse);
    },
  );

  group('status metrics cache TTL and invalidation', () {
    late Directory vfsDir;
    late File duLog;
    late File dfLog;
    late File rcloneLog;
    late File fakeMount;
    late File fakeLaunchctl;
    late File fakeDu;
    late File fakeDf;
    late File fakeRclone;
    late RcloneBackendSettings settings;
    late DateTime fakeNow;

    int lineCount(File f) => f.existsSync() ? f.readAsLinesSync().length : 0;

    setUp(() async {
      fakeNow = DateTime(2026, 12, 22, 1);
      vfsDir = Directory(
        p.join(home.path, 'Library', 'Caches', 'rclone', 'vfs'),
      )..createSync(recursive: true);
      File(p.join(vfsDir.path, 'gdrive', 'cached.mov'))
        ..createSync(recursive: true)
        ..writeAsStringSync('cached bytes');
      final rcloneConf = File(p.join(home.path, 'empty.conf'))
        ..writeAsStringSync('');

      duLog = File(p.join(home.path, 'du.log'));
      dfLog = File(p.join(home.path, 'df.log'));
      rcloneLog = File(p.join(home.path, 'rclone.log'));

      fakeMount = File(p.join(home.path, 'fake-mount'))
        ..writeAsStringSync('#!/bin/sh\necho "x on ${base.mountDir} (nfs)"\n');
      fakeLaunchctl = File(p.join(home.path, 'fake-launchctl'))
        ..writeAsStringSync(
          '#!/bin/sh\n[ "\$1" = print ] && echo "state = running"\nexit 0\n',
        );
      fakeDu = File(p.join(home.path, 'fake-du'))
        ..writeAsStringSync(
          '#!/bin/sh\necho hit >> "${duLog.path}"\necho "42\t\$2"\n',
        );
      fakeDf = File(p.join(home.path, 'fake-df'))
        ..writeAsStringSync(
          '#!/bin/sh\necho hit >> "${dfLog.path}"\n'
          'echo "Filesystem 1024-blocks Used Available Capacity Mounted on"\n'
          'echo "/dev/disk1 1000 500 250 50% /"\n',
        );
      fakeRclone = File(p.join(home.path, 'fake-rclone'))
        ..writeAsStringSync(
          '#!/bin/sh\necho hit >> "${rcloneLog.path}"\necho "gdrive:"\n',
        );
      await Process.run('/bin/chmod', <String>[
        '0755',
        fakeMount.path,
        fakeLaunchctl.path,
        fakeDu.path,
        fakeDf.path,
        fakeRclone.path,
      ]);

      settings = base.copyWith(
        rcloneBinaryPath: fakeRclone.path,
        rcloneConfigPath: rcloneConf.path,
      );
    });

    test('reuses cached vfsCacheBytes and freeDiskBytes for 60s and expires after TTL', () async {
      final c = MacosMountController(
        homeDir: home.path,
        mountBinary: fakeMount.path,
        launchctlBinary: fakeLaunchctl.path,
        dfBinary: fakeDf.path,
        duBinary: fakeDu.path,
        pendingVfsUploads: () async => 0,
        now: () => fakeNow,
      );
      File(c.launchAgentPlistPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('<plist/>');
      File(c.mountScriptPath)
        ..createSync(recursive: true)
        ..writeAsStringSync(c.renderMountScript(settings));
      File(c.settingsFilePath)
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(settings.toJson()));

      final initial = await c.getStatus();
      expect(initial.vfsCacheBytes, 42 * 1024);
      expect(initial.freeDiskBytes, 250 * 1024);
      expect(lineCount(duLog), 1);
      expect(lineCount(dfLog), 1);
      expect(lineCount(rcloneLog), 1);

      // Within 60s TTL: getStatus and fast paths reuse cached metrics.
      fakeNow = fakeNow.add(const Duration(seconds: 59));
      final cachedGet = await c.getStatus();
      expect(cachedGet.vfsCacheBytes, 42 * 1024);
      expect(cachedGet.freeDiskBytes, 250 * 1024);
      expect(lineCount(duLog), 1);
      expect(lineCount(dfLog), 1);
      expect(lineCount(rcloneLog), 2);

      final fastApply = await c.applySettingsAndRemount(
        settings.copyWith(bwLimit: '8M'),
      );
      expect(fastApply.success, isTrue);
      expect(fastApply.status.vfsCacheBytes, 42 * 1024);
      expect(fastApply.status.freeDiskBytes, 250 * 1024);
      expect(lineCount(duLog), 1);
      expect(lineCount(dfLog), 1);
      expect(lineCount(rcloneLog), 2);

      final fastRestart = await c.startOrRestartMount();
      expect(fastRestart.mounted, isTrue);
      expect(fastRestart.vfsCacheBytes, 42 * 1024);
      expect(fastRestart.freeDiskBytes, 250 * 1024);
      expect(lineCount(duLog), 1);
      expect(lineCount(dfLog), 1);
      expect(lineCount(rcloneLog), 2);

      // Past 60s TTL: fast path returns 0 without spawning du/df; getStatus refreshes.
      fakeNow = fakeNow.add(const Duration(seconds: 2));
      final expiredRestart = await c.startOrRestartMount();
      expect(expiredRestart.vfsCacheBytes, 0);
      expect(expiredRestart.freeDiskBytes, 0);
      expect(lineCount(duLog), 1);
      expect(lineCount(dfLog), 1);
      expect(lineCount(rcloneLog), 2);

      final refreshed = await c.getStatus();
      expect(refreshed.vfsCacheBytes, 42 * 1024);
      expect(refreshed.freeDiskBytes, 250 * 1024);
      expect(lineCount(duLog), 2);
      expect(lineCount(dfLog), 2);
      expect(lineCount(rcloneLog), 3);
    });

    test('clearVfsStreamingCache invalidates cached vfsCacheBytes and freeDiskBytes', () async {
      final c = MacosMountController(
        homeDir: home.path,
        mountBinary: fakeMount.path,
        launchctlBinary: fakeLaunchctl.path,
        dfBinary: fakeDf.path,
        duBinary: fakeDu.path,
        pendingVfsUploads: () async => 0,
        now: () => fakeNow,
      );
      File(c.launchAgentPlistPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('<plist/>');
      File(c.settingsFilePath)
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(settings.toJson()));

      final initial = await c.getStatus();
      expect(initial.vfsCacheBytes, 42 * 1024);
      expect(initial.freeDiskBytes, 250 * 1024);
      expect(lineCount(dfLog), 1);

      await c.clearVfsStreamingCache();
      expect(vfsDir.listSync(), isEmpty);

      // Within TTL, fast status still reports 0 because clearVfsStreamingCache invalidated it.
      fakeNow = fakeNow.add(const Duration(seconds: 5));
      final afterClearFast = await c.startOrRestartMount();
      expect(afterClearFast.vfsCacheBytes, 0);
      expect(afterClearFast.freeDiskBytes, 0);
      expect(lineCount(dfLog), 1);

      // Full getStatus recomputes fresh metrics after invalidation.
      final afterClearFull = await c.getStatus();
      expect(afterClearFull.vfsCacheBytes, 42 * 1024);
      expect(afterClearFull.freeDiskBytes, 250 * 1024);
      expect(lineCount(dfLog), 2);
    });
  });
}
