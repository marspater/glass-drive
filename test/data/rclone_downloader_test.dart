import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/rclone_downloader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

DriveFile _video(String name) => DriveFile(
  id: 'v1',
  name: name,
  parentId: 'root',
  relPath: 'Trips/$name',
  inMyDrive: true,
  mimeType: 'video/mp4',
  size: 10,
  modifiedTime: '2026-01-01T00:00:00Z',
  durationMs: 1000,
  width: 1920,
  height: 1080,
  thumbStatus: 'ok',
  lastOpened: 0,
);

void main() {
  test(
    'a malformed byte in rclone output does not fail a clean exit',
    () async {
      final tmp = Directory.systemTemp.createTempSync('dg_rclone_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final bin = File(p.join(tmp.path, 'rclone'));
      // 0xFF is not valid UTF-8; rclone still exits 0.
      bin.writeAsStringSync(
        "#!/bin/sh\nprintf 'transferring \\377 ok\\n'\nexit 0\n",
      );
      Process.runSync('chmod', ['+x', bin.path]);
      final downloads = Directory(p.join(tmp.path, 'Downloads'))..createSync();
      final downloader = RcloneDownloader(
        downloadsDir: downloads.path,
        rcloneBin: bin.path,
      );
      addTearDown(downloader.dispose);

      await downloader.startDownload(_video('clip.mp4'));
      for (
        var i = 0;
        i < 500 &&
            downloader.currentDownloads.single.state ==
                DownloadState.downloading;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(
        downloader.currentDownloads.single.state,
        DownloadState.done,
        reason: downloader.currentDownloads.single.error,
      );
    },
  );

  test(
    'dispose terminates active download process and awaits run completion',
    () async {
      final tmp = Directory.systemTemp.createTempSync('dg_rclone_dispose_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final bin = File(p.join(tmp.path, 'rclone'));
      final pidFile = File(p.join(tmp.path, 'pid'))..writeAsStringSync('');
      // Outlives SIGTERM by 300ms, so a dispose that only signals returns
      // while the process is still alive.
      bin.writeAsStringSync(
        '#!/bin/sh\ntrap "sleep 0.3; exit 0" TERM\n'
        'echo \$\$ > "${pidFile.path}"\n'
        'while :; do sleep 0.05; done\n',
      );
      Process.runSync('chmod', ['+x', bin.path]);
      final downloads = Directory(p.join(tmp.path, 'Downloads'))..createSync();
      final downloader = RcloneDownloader(
        downloadsDir: downloads.path,
        rcloneBin: bin.path,
      );

      await downloader.startDownload(_video('long.mp4'));
      for (var i = 0; i < 500 && pidFile.readAsStringSync().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final pid = int.parse(pidFile.readAsStringSync().trim());
      addTearDown(() => Process.killPid(pid, ProcessSignal.sigkill));
      bool alive() => Process.runSync('kill', ['-0', '$pid']).exitCode == 0;
      expect(alive(), isTrue);

      await downloader.dispose();
      // Still pending while the process wound down: the run was awaited.
      expect(alive(), isFalse);
    },
  );
}
