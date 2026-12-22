import 'dart:io';

import 'package:drive_glass/core/logging/app_logger.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the log rotates once it passes its size limit mid-session', () async {
    final tmp = Directory.systemTemp.createTempSync('gd_log_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final path = '${tmp.path}/glass-drive.log';
    final log = AppLogger.at(path, maxBytes: 1000);
    for (var i = 0; i < 40; i++) {
      log.info('Test', 'line $i ${'x' * 40}');
    }
    await log.flush();
    expect(File('$path.1').existsSync(), isTrue);
    expect(File(path).lengthSync(), lessThanOrEqualTo(1000));
    expect(File(path).readAsStringSync(), contains('line 39'));
  });

  test('rotation goes by the size on disk, not a cached count', () async {
    final tmp = Directory.systemTemp.createTempSync('gd_log_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final path = '${tmp.path}/glass-drive.log';
    final log = AppLogger.at(path, maxBytes: 1000);
    log.info('Test', 'first');
    await log.flush();
    // The sync isolate's own logger appends to the same file.
    File(path).writeAsStringSync('y' * 990, mode: FileMode.append);
    log.info('Test', 'second');
    await log.flush();
    expect(File('$path.1').readAsStringSync(), contains('y'));
    expect(File(path).readAsStringSync(), isNot(contains('y')));
  });
}
