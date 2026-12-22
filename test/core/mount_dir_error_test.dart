import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('mountDirError rejects unsafe lexical paths and DriveGallery', () {
    const home = '/Users/tester';
    expect(
      RcloneBackendSettings.mountDirError('$home/RcloneDrive', home),
      isNull,
    );
    expect(
      RcloneBackendSettings.mountDirError('relative/mount', home),
      isNotNull,
    );
    expect(RcloneBackendSettings.mountDirError(home, home), isNotNull);
    expect(RcloneBackendSettings.mountDirError('/Users', home), isNotNull);
    expect(
      RcloneBackendSettings.mountDirError('$home/Library/Drive', home),
      isNotNull,
    );
    expect(
      RcloneBackendSettings.mountDirError('$home/drivegallery/mount', home),
      isNotNull,
    );
    expect(
      RcloneBackendSettings.mountDirError('$home/DriveGallery', home),
      isNotNull,
    );
    expect(
      RcloneBackendSettings.mountDirError('/Volumes/Drive', home),
      isNotNull,
    );
  });

  test('mountDirError is purely lexical and does not resolve symlinks', () {
    final tmp = Directory.systemTemp.createTempSync('mount_dir_lex_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final home = Directory('${tmp.path}/home')..createSync();
    final library = Directory('${home.path}/Library')..createSync();
    final aliasToLibrary = Link('${home.path}/MountAlias')
      ..createSync(library.path);

    expect(
      RcloneBackendSettings.mountDirError(aliasToLibrary.path, home.path),
      isNull,
    );
  });

  test('mountDirErrorAsync resolves symlinks and non-existent children under symlinked parents', () async {
    final tmp = Directory.systemTemp.createTempSync('mount_dir_async_');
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

  test('mountDirErrorAsync with activeMountDir checks parent symlinks without probing mountpoint', () async {
    final tmp = Directory.systemTemp.createTempSync('mount_dir_active_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final home = Directory('${tmp.path}/home')..createSync();
    final library = Directory('${home.path}/Library')..createSync();
    final safeDir = Directory('${home.path}/RcloneDrive')..createSync();
    final aliasToLibrary = Link('${home.path}/ParentAlias')
      ..createSync(library.path);

    expect(
      await RcloneBackendSettings.mountDirErrorAsync(
        safeDir.path,
        home.path,
        activeMountDir: safeDir.path,
      ),
      isNull,
    );
    expect(
      await RcloneBackendSettings.mountDirErrorAsync(
        '${aliasToLibrary.path}/ActiveChild',
        home.path,
        activeMountDir: '${aliasToLibrary.path}/ActiveChild',
      ),
      isNotNull,
    );
    // A remembered mountpoint that has since become a link is resolved.
    final leafAlias = Link('${home.path}/WasMounted')..createSync(library.path);
    expect(
      await RcloneBackendSettings.mountDirErrorAsync(
        leafAlias.path,
        home.path,
        activeMountDir: leafAlias.path,
      ),
      isNotNull,
    );
  });
}
