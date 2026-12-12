// Same script as scroll_benchmark_test.dart, against the user's real library.
// Read-only: the DB is copied to a temp dir first and the copy is opened;
// thumbnails are read in place. Never submits a search (no history write),
// never plays, syncs, downloads, or applies settings.
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/macos_mount_controller.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

import 'support/benchmark_script.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('real library benchmark', (tester) async {
    final home = Platform.environment['HOME']!;
    final appDir = p.join(
      home,
      'Library',
      'Application Support',
      'DriveGallery',
    );

    final settings = await tester.runAsync(MacosMountController().loadSettings);
    if (settings!.autoSyncOnLaunch) {
      fail('autoSyncOnLaunch is on; refusing to boot (would start a sync).');
    }

    final copyDir = Directory(
      p.join(Directory.systemTemp.path, 'glass_drive_perf_db'),
    )..createSync(recursive: true);
    await tester.runAsync(() async {
      for (final suffix in <String>['', '-wal']) {
        final src = File(p.join(appDir, 'library.db$suffix'));
        final dst = File(p.join(copyDir.path, 'library.db$suffix'));
        if (dst.existsSync()) dst.deleteSync();
        if (src.existsSync()) await src.copy(dst.path);
      }
      // The copied rows say their thumbnails exist, so the benchmark needs the
      // files too. An APFS clone costs no time or space and keeps every write
      // out of the live folder.
      final thumbsCopy = Directory(p.join(copyDir.path, 'thumbs'));
      if (thumbsCopy.existsSync()) thumbsCopy.deleteSync(recursive: true);
      final liveThumbs = Directory(p.join(appDir, 'thumbs'));
      if (liveThumbs.existsSync()) {
        final clone = await Process.run('/bin/cp', <String>[
          '-cR',
          liveThumbs.path,
          thumbsCopy.path,
        ]);
        if (clone.exitCode != 0) {
          fail('could not clone the thumbnails: ${clone.stderr}');
        }
      }
    });

    final library = DriveLibraryServiceImpl(
      dbPath: p.join(copyDir.path, 'library.db'),
      thumbsDirPath: p.join(copyDir.path, 'thumbs'),
    );
    addTearDown(library.dispose);

    binding.reportData = await runGalleryBenchmark(
      tester,
      binding,
      name: 'real_library',
      app: DriveGlassApp(libraryService: library),
      // Generic term (matches the file extension) so nothing private is logged.
      searchTerm: 'mp4',
      openFolderId: _largestFolderId,
    );
  });
}

String _largestFolderId(FolderTreeResult tree) {
  DriveFolder? best;
  void visit(List<DriveFolder> nodes) {
    for (final f in nodes) {
      if (best == null || f.directCount > best!.directCount) best = f;
      visit(f.children);
    }
  }

  visit(tree.folders);
  return best!.id;
}
