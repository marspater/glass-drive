import 'dart:io';

import 'package:drive_glass/core/logging/app_logger.dart';
import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/macos_mount_controller.dart';
import 'package:drive_glass/data/rclone_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('redactSecrets', () {
    final secrets = <String>[
      'ya29.a0AfH6SMBxyz-_123',
      '1//0gAbCdEf-ghIJ_klm',
      'GOCSPX-supersecret',
      'abc123.apps.googleusercontent.com',
    ];
    final inputs = <String>[
      'token ya29.a0AfH6SMBxyz-_123 used',
      'refresh 1//0gAbCdEf-ghIJ_klm used',
      '{"access_token": "ya29.a0AfH6SMBxyz-_123", "expires_in": 3599}',
      '{"refresh_token":"1//0gAbCdEf-ghIJ_klm"}',
      '{"id_token": "eyJhbGciOi.payload.sig"}',
      'client_secret=GOCSPX-supersecret&grant_type=refresh_token',
      '{"client_id": "abc123.apps.googleusercontent.com"}',
      'Authorization: Bearer ya29.a0AfH6SMBxyz-_123',
      r'body \"access_token\": \"ya29.a0AfH6SMBxyz-_123\"',
    ];

    test('removes every secret shape', () {
      for (final input in inputs) {
        final out = redactSecrets(input);
        expect(out, contains('[redacted]'), reason: input);
        for (final s in secrets) {
          expect(out, isNot(contains(s)), reason: input);
        }
        expect(out, isNot(contains('eyJhbGciOi')), reason: input);
      }
    });

    test('redacts rclone.conf token line, keeps other lines', () {
      const conf =
          '[gdrive]\ntype = drive\ntoken = {"access_token":"ya29.x","refresh_token":"1//y"}\n';
      final out = redactSecrets(conf);
      expect(out, contains('type = drive'));
      expect(out, contains('token = [redacted]'));
      expect(out, isNot(contains('ya29')));
      expect(out, isNot(contains('1//y')));
    });

    test('caps error bodies at 500 chars', () {
      expect(redactAndCap('x' * 2000).length, lessThanOrEqualTo(501));
    });
  });

  group('remote name validation', () {
    RcloneBackendSettings withRemote(String r) =>
        RcloneBackendSettings.defaults(homeDir: '/h').copyWith(remoteName: r);

    test('accepts safe names', () {
      expect(withRemote('gdrive').validate(), isNull);
      expect(withRemote('my_drive-2').validate(), isNull);
    });

    test('rejects hostile names', () {
      for (final r in ['a;rm -rf ~', r'$(x)', 'a b', '`x`', '', 'a:']) {
        expect(withRemote(r).validate(), isNotNull, reason: r);
      }
    });
  });

  group('mount script', () {
    test('quotes binary path with space and passes bash -n', () async {
      final tmp = Directory.systemTemp.createTempSync('sec_test');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final ctl = MacosMountController(homeDir: tmp.path);
      final s = RcloneBackendSettings.defaults(homeDir: tmp.path).copyWith(
        rcloneBinaryPath: "/opt/my apps/it's/rclone",
        mountDir: '${tmp.path}/Rclone Drive',
      );
      final script = ctl.renderMountScript(s);
      expect(
        script,
        contains(r"'/opt/my apps/it'\''s/rclone' serve nfs 'gdrive:'"),
      );
      expect(script, contains("MOUNT_DIR='${tmp.path}/Rclone Drive'"));
      final f = File('${tmp.path}/m.sh')..writeAsStringSync(script);
      final r = await Process.run('/bin/bash', ['-n', f.path]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    });

    test('throws on invalid remote at generation time', () {
      final ctl = MacosMountController(homeDir: '/h');
      final s = RcloneBackendSettings.defaults(homeDir: '/h')
          .copyWith(remoteName: 'a;rm -rf ~');
      expect(() => ctl.renderMountScript(s), throwsArgumentError);
    });

    test('shellQuote escapes single quotes', () {
      expect(shellQuote("a'b"), r"'a'\''b'");
    });

    test('the OAuth recovery command quotes the remote name', () {
      expect(
        const OAuthExpiredException(
          'x',
          remoteName: 'my drive',
        ).recoveryCommand,
        "rclone config reconnect 'my drive:'",
      );
    });
  });

  test('tightenFilePermissions chmods broad files to 0600', () async {
    final tmp = Directory.systemTemp.createTempSync('sec_perm');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final f = File('${tmp.path}/rclone.conf')..writeAsStringSync('x');
    await Process.run('/bin/chmod', ['644', f.path]);
    expect(await tightenFilePermissions(f.path), isTrue);
    expect((await f.stat()).mode & 0x1ff, 0x180); // 0600
    expect(await tightenFilePermissions(f.path), isFalse);
  });

  test(
    'RcloneOAuthConfig.loadFromFile reads async and tightens permissions',
    () async {
      final tmp = Directory.systemTemp.createTempSync('sec_load_conf');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final f = File('${tmp.path}/rclone.conf')
        ..writeAsStringSync('''
[gdrive]
type = drive
client_id = cid
client_secret = csec
token = {"refresh_token":"1//rt"}
''');
      await Process.run('/bin/chmod', ['644', f.path]);
      final cfg = await RcloneOAuthConfig.loadFromFile(f.path);
      expect(cfg.clientId, 'cid');
      expect(cfg.clientSecret, 'csec');
      expect(cfg.refreshToken, '1//rt');
      expect((await f.stat()).mode & 0x1ff, 0x180); // 0600
    },
  );

  test('mountDirErrorAsync resolves symlinks and non-existent children under symlinked parents', () async {
    final tmp = Directory.systemTemp.createTempSync('sec_mount_alias');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final home = Directory('${tmp.path}/home')..createSync();
    final library = Directory('${home.path}/Library')..createSync();
    final safeDir = Directory('${home.path}/RcloneDrive')..createSync();

    final aliasToLibrary = Link('${home.path}/MountAlias')
      ..createSync(library.path);
    final danglingAliasToLibrary = Link('${home.path}/DanglingAlias')
      ..createSync('${library.path}/FutureSubdir');
    final aliasToRootLibrary = Link('${home.path}/SysAlias')
      ..createSync('/Library');

    expect(
      await RcloneBackendSettings.mountDirErrorAsync(safeDir.path, home.path),
      isNull,
    );
    expect(
      await RcloneBackendSettings.mountDirErrorAsync(
        '${home.path}/NewMount',
        home.path,
      ),
      isNull,
    );
    expect(
      await RcloneBackendSettings.mountDirErrorAsync(
        aliasToLibrary.path,
        home.path,
      ),
      isNotNull,
    );
    expect(
      await RcloneBackendSettings.mountDirErrorAsync(
        '${aliasToLibrary.path}/NonExistentSubdir',
        home.path,
      ),
      isNotNull,
    );
    expect(
      await RcloneBackendSettings.mountDirErrorAsync(
        danglingAliasToLibrary.path,
        home.path,
      ),
      isNotNull,
    );
    expect(
      await RcloneBackendSettings.mountDirErrorAsync(
        aliasToRootLibrary.path,
        home.path,
      ),
      isNotNull,
    );
  });
}
