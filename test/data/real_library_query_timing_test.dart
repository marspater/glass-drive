import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// Times full-set grid queries against a snapshot of the real library, through
/// the same worker isolate the app uses. Opt-in: set GD_REAL_DB to the live
/// library.db path. The live file is only opened read-only.
void main() {
  final realPath = Platform.environment['GD_REAL_DB'];

  test('full-set query cost per sort', () async {
    final dir = Directory.systemTemp.createTempSync('gd_real_query_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final copy = p.join(dir.path, 'library.db');
    final source = sqlite3.open(realPath!, mode: OpenMode.readOnly);
    source.execute('VACUUM INTO ?', [copy]);
    source.close();

    final worker = await LibraryDbWorker.spawn(
      dbPath: copy,
      thumbsDirPath: p.join(dir.path, 'thumbs'),
    );
    addTearDown(worker.close);
    await worker.initialize();

    String largestFolder(List<DriveFolder> nodes) {
      DriveFolder? best;
      void visit(List<DriveFolder> ns) {
        for (final f in ns) {
          if (best == null || f.directCount > best!.directCount) best = f;
          visit(f.children);
        }
      }

      visit(nodes);
      return best!.id;
    }

    final folderId = largestFolder((await worker.getFolderTree()).folders);
    final views = <String, FileQuery>{
      'all_files_root': const FileQuery(scope: LibraryScope.allFiles),
      'all_videos': const FileQuery(scope: LibraryScope.allVideos),
      'all_files_recursive': const FileQuery(
        scope: LibraryScope.allFiles,
        recursive: true,
      ),
      'largest_folder': FileQuery(folderId: folderId),
    };

    for (final MapEntry(key: view, value: base) in views.entries) {
      for (final sort in VideoSort.values) {
        final query = FileQuery(
          scope: base.scope,
          folderId: base.folderId,
          recursive: base.recursive,
          sort: sort,
        );
        await worker.queryFiles(query); // warm the page cache
        final trips = <int>[];
        final inWorker = <int>[];
        late int rows;
        for (var i = 0; i < 3; i++) {
          final sw = Stopwatch()..start();
          final r = await worker.queryFiles(query);
          trips.add(sw.elapsedMilliseconds);
          inWorker.add(r.queryElapsedMs);
          rows = r.files.length;
        }
        trips.sort();
        inWorker.sort();
        // Medians of three runs.
        stdout.writeln(
          'QUERY_MS view=$view sort=${sort.apiKey} rows=$rows '
          'worker=${inWorker[1]} roundtrip=${trips[1]}',
        );
      }
    }
  }, skip: realPath == null ? 'set GD_REAL_DB to run' : false);
}
