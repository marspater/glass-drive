import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:flutter_test/flutter_test.dart';

import '../ui/fakes.dart';

void main() {
  test('unchanged signatures reuse MD5; same-size edits with restored mtime rehash', () async {
    final dir = Directory.systemTemp.createTempSync('edit_digest_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final service = DriveLibraryServiceImpl(
      dbPath: '${dir.path}/library.db',
      mountDirPath: dir.path,
      thumbsDirPath: '${dir.path}/thumbs',
    );
    await service.initialize();
    addTearDown(service.dispose);
    final local = File('${dir.path}/edit.mov')..writeAsStringSync('first');
    final originalStat = local.statSync();
    var baseline = FakeDriveLibraryService.sampleVideos.first.copyWith(
      id: 'edit',
      name: 'edit.mov',
      relPath: 'edit.mov',
      size: 5,
      modifiedTime: originalStat.modified.toUtc().toIso8601String(),
      md5: 'old',
    );
    final first = (await service.checkExternalEdit(baseline))!;
    expect(service.externalEditDigestComputations, 1);
    expect(first.localMd5, isNotEmpty);
    baseline = baseline.copyWith(md5: first.localMd5);
    expect(
      (await service.checkExternalEdit(baseline))!.modifiedExternally,
      isFalse,
    );
    expect(service.externalEditDigestComputations, 1);

    await Future<void>.delayed(const Duration(milliseconds: 30));
    local.writeAsStringSync('other');
    local.setLastModifiedSync(originalStat.modified);
    expect(local.statSync().size, originalStat.size);
    expect(local.statSync().modified, originalStat.modified);
    expect(local.statSync().changed, isNot(originalStat.changed));
    final second = (await service.checkExternalEdit(baseline))!;
    expect(second.modifiedExternally, isTrue);
    expect(second.localMd5, isNot(first.localMd5));
    expect(service.externalEditDigestComputations, 2);
    baseline = baseline.copyWith(md5: second.localMd5);
    expect(
      (await service.checkExternalEdit(baseline))!.modifiedExternally,
      isFalse,
    );
    expect(service.externalEditDigestComputations, 2);
  }, skip: !File('/sbin/md5').existsSync());

  test('digest cache evicts old paths at its fixed capacity', () async {
    final dir = Directory.systemTemp.createTempSync('edit_digest_bound_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final service = DriveLibraryServiceImpl(
      dbPath: '${dir.path}/library.db',
      mountDirPath: dir.path,
      thumbsDirPath: '${dir.path}/thumbs',
    );
    await service.initialize();
    addTearDown(service.dispose);
    DriveFile? first;
    for (var i = 0; i < 129; i++) {
      final local = File('${dir.path}/$i.mov')..writeAsStringSync('data');
      final file = FakeDriveLibraryService.sampleVideos.first.copyWith(
        id: 'file-$i',
        relPath: '$i.mov',
        size: 4,
        modifiedTime: local.statSync().modified.toUtc().toIso8601String(),
        md5: 'old',
      );
      first ??= file;
      await service.checkExternalEdit(file);
    }
    expect(service.externalEditDigestCacheSize, 128);
    expect(service.externalEditDigestComputations, 129);
    await service.checkExternalEdit(first!);
    expect(service.externalEditDigestComputations, 130);
    expect(service.externalEditDigestCacheSize, 128);
  }, skip: !File('/sbin/md5').existsSync());
}
