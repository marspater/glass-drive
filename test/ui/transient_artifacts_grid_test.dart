import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/ui/state/file_selection.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/file_list_view.dart';
import 'package:drive_glass/ui/widgets/video_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// A library written by a build that still indexed upload temporaries (schema
/// v4, a stale `van.temp.mp4` beside the real `van.mp4`) must open with the
/// temporary gone from every surface the grid reads.
void main() {
  late Directory tmp;
  late String dbPath;
  late LibraryDatabase lib;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gd_transient_grid_');
    dbPath = p.join(tmp.path, 'library.db');
    final v4 = sqlite3.open(dbPath);
    for (final m in libraryMigrations.where((m) => m.toVersion <= 4)) {
      m.apply(v4);
    }
    v4.execute("INSERT INTO meta(key, value) VALUES ('root_id', 'root')");
    void addFile(String id, String name, int size) => v4.execute(
      'INSERT INTO files(id, name, mime_type, parent_id, rel_path, '
      'in_my_drive, size, created_time, modified_time, duration_ms) '
      "VALUES (?, ?, 'video/mp4', 'root', ?, 1, ?, "
      "'2026-08-11T20:16:11.253Z', '2026-08-11T20:23:13.304Z', 1156333)",
      [id, name, name, size],
    );
    addFile('real', 'van.mp4', 628404852);
    addFile('temp', 'van.temp.mp4', 0);
    v4.execute(
      'INSERT INTO files(id, name, mime_type, parent_id, rel_path, '
      'in_my_drive, size, modified_time) '
      "VALUES ('empty', 'notes.txt', 'text/plain', 'root', 'notes.txt', 1, 0, "
      "'2026-08-11T20:23:13.391Z')",
    );
    v4.execute('PRAGMA user_version = 4;');
    v4.close();
    lib = LibraryDatabase(dbPath: dbPath, thumbsDirPath: p.join(tmp.path, 't'));
  });

  tearDown(() {
    lib.close();
    tmp.deleteSync(recursive: true);
  });

  List<String> names(FileQueryResult r) => [for (final f in r.files) f.name];

  test('no query returns the temporary, and counts leave it out', () {
    final browse = lib.queryFiles(const FileQuery(sort: VideoSort.nameAsc));
    expect(names(browse), ['notes.txt', 'van.mp4']);
    expect(browse.total, 2);

    final search = lib.queryFiles(const FileQuery(searchQuery: 'temp'));
    expect(names(search), isEmpty);

    final bySize = lib.queryFiles(const FileQuery(sort: VideoSort.sizeAsc));
    expect(names(bySize), isNot(contains('van.temp.mp4')));

    expect(lib.findFileById('temp'), isNull);
    expect(lib.findFileById('real')?.name, 'van.mp4');
  });

  testWidgets('the grid renders no card for a stale temporary', (tester) async {
    final files = lib.queryFiles(const FileQuery()).files;
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Wrap(
              children: <Widget>[
                for (final file in files)
                  SizedBox(
                    width: 240,
                    height: 240,
                    child: VideoGridCard(
                      key: Key('video_card_${file.id}'),
                      video: file,
                      thumbsDirPath: lib.thumbsDirPath,
                      targetCardWidth: 220,
                      selected: false,
                      showFolderPath: false,
                      onPlay: () {},
                      onDownload: () {},
                      onQuickLook: () {},
                      onRevealInFinder: () {},
                      onCopyPath: () {},
                      onOpenInDriveWeb: () {},
                      onSelect: () {},
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('video_card_temp')), findsNothing);
    expect(find.byKey(const Key('video_card_real')), findsOneWidget);
    expect(find.textContaining('.temp.'), findsNothing);
  });

  testWidgets('the list shows no row for a stale temporary', (tester) async {
    final files = lib.queryFiles(const FileQuery()).files;
    final selection = FileSelection()
      ..order = <String>[for (final f in files) f.id];
    addTearDown(selection.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: FileListView(
            files: files,
            selection: selection,
            sort: VideoSort.nameAsc,
            onSortChanged: (_) {},
            onOpen: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('list_row_temp')), findsNothing);
    expect(find.text('van.temp.mp4'), findsNothing);
  });
}
