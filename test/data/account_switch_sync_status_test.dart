import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('switching remotes during a quiet check ends its status', () async {
    final tmp = Directory.systemTemp.createTempSync('dg_switch_');
    final service = DriveLibraryServiceImpl(
      dbPath: p.join(tmp.path, 'library.db'),
      thumbsDirPath: p.join(tmp.path, 'thumbs'),
      mountDirPath: tmp.path,
      rcloneConfPath: p.join(tmp.path, 'rclone.conf'),
    );
    addTearDown(() async {
      await service.dispose();
      tmp.deleteSync(recursive: true);
    });
    await service.initialize();
    final seen = <SyncStatus>[];
    final sub = service.syncStatusStream.listen(seen.add);
    addTearDown(sub.cancel);

    expect(await service.startSync(quiet: true), isTrue);
    service.updateBackendSettings(
      RcloneBackendSettings.defaults(homeDir: tmp.path)
          .copyWith(remoteName: 'other'),
    );

    expect(service.currentSyncStatus.running, isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(seen.last.running, isFalse);
  });
}
