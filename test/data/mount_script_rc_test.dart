import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/macos_mount_controller.dart';
import 'package:flutter_test/flutter_test.dart';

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

  test('rc off: no rc flags, socket lines or cleanup', () async {
    final script = ctl.renderMountScript(base);
    expect(script, isNot(contains('--rc')));
    expect(script, isNot(contains('RC_SOCK')));
    await expectZshParses(script);
  });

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
    final line = ctl
        .renderMountScript(base)
        .split('\n')
        .singleWhere((l) => l.startsWith('/sbin/mount_nfs '));
    final opts = RegExp(r'-o "([^"]+)"').firstMatch(line)!.group(1)!.split(',');
    expect(
      opts,
      containsAll(['tcp', 'actimeo=1', 'nonegnamecache', 'locallocks']),
    );
    expect(opts, isNot(contains('nolocks')));
  });

  test('real home socket path is within 103 bytes', () {
    final real = MacosMountController(homeDir: requireHomeDir());
    expect(
      utf8.encode(real.rcSocketPath).length,
      lessThanOrEqualTo(RcloneBackendSettings.maxUnixSocketPathBytes),
    );
  });
}
