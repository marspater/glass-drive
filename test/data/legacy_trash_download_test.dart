import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/rclone_downloader.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:flutter_test/flutter_test.dart';

import '../ui/fakes.dart';

class _CliLibrary extends FakeDriveLibraryService {
  _CliLibrary(this.downloader);

  final RcloneDownloader downloader;
  final received = <DriveFile>[];

  @override
  Stream<List<DownloadJob>> get downloadsStream => downloader.stream;

  @override
  Future<DownloadJob> startDownload(DriveFile file) {
    received.add(file);
    return downloader.startDownload(file);
  }
}

void main() {
  for (final trashed in [false, true]) {
    test(
      'legacy download preserves trashed=$trashed through CLI invocation',
      () async {
        final dir = Directory.systemTemp.createTempSync('legacy_trash_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final argsFile = File('${dir.path}/args.txt');
        final executable = File('${dir.path}/rclone')
          ..writeAsStringSync(
            '#!/bin/sh\nprintf \'%s\\n\' "\$@" > "${argsFile.path}"\nexit 0\n',
          );
        expect(
          (await Process.run('/bin/chmod', ['+x', executable.path])).exitCode,
          0,
        );
        final downloader = RcloneDownloader(
          downloadsDir: '${dir.path}/downloads',
          rcloneBin: executable.path,
          remoteName: 'archive',
        );
        addTearDown(downloader.dispose);
        final library = _CliLibrary(downloader);
        addTearDown(library.dispose);
        final centre = TaskCentre(runners: [TransferRunner(legacy: library)]);
        addTearDown(centre.dispose);
        final file = FakeDriveLibraryService.sampleVideos.first.copyWith(
          trashed: trashed,
        );
        final task = centre.enqueue(
          TransferRunner.kindName,
          key: 'download:${file.id}',
          cls: TaskClass.transfer,
          args: {
            ...downloadArgs(
              file,
              RcloneBackendSettings.defaults(homeDir: dir.path),
            ),
            if (trashed) 'folderId': 'F1',
          },
          persistent: false,
        );
        for (var i = 0; i < 500 && !task.state.isTerminal; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(task.state, TaskState.done);
        expect(library.received.single.trashed, trashed);
        final args = argsFile.readAsLinesSync();
        expect(args, contains('copyto'));
        expect(
          args,
          contains(
            trashed
                ? 'archive,root_folder_id=F1:${file.relPath.split('/').last}'
                : 'archive:${file.relPath}',
          ),
        );
        expect(args.contains('--drive-trashed-only'), trashed);
        expect(args, contains('--ignore-existing'));
      },
    );
  }
}
