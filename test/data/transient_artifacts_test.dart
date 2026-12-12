import 'dart:io';

import 'package:drive_glass/data/cleanup_assistant.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/data/transient_artifacts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('isTransientArtifactName', () {
    test('matches the marker before an extension', () {
      expect(
        isTransientArtifactName(
          'Danny Ferrariii and Fedehub Twink (Federico) fuck in the van.temp'
          '.mp4',
        ),
        isTrue,
      );
      expect(isTransientArtifactName('clip.TEMP.mp4'), isTrue);
      expect(isTransientArtifactName('render.temp'), isTrue);
    });

    test("matches rclone's and browsers' in-flight suffixes", () {
      for (final name in <String>[
        'clip.mp4.partial', // rclone --partial-suffix
        'clip.mp4.part', // Firefox, wget
        'clip.mp4.crdownload', // Chromium
        'clip.mp4.download', // Safari
        'clip.mp4.tmp',
        'clip.mp4.temp',
        '.1L3QTTdM.jpg.tmp', // app-style hidden scratch name
      ]) {
        expect(isTransientArtifactName(name), isTrue, reason: name);
      }
    });

    test('matches an Office lock file', () {
      expect(isTransientArtifactName(r'~$budget.xlsx'), isTrue);
      expect(isTransientArtifactName(r'~$plan.docx'), isTrue);
    });

    test('a zero-byte name that is not a temporary stays', () {
      for (final name in <String>[
        'notes.txt',
        '__init__.py',
        'placeholder',
        'wake-fixture-auto.log',
        'script.tmpl',
        'temperature.png',
        'temp',
        'partials.md',
        '',
      ]) {
        expect(isTransientArtifactName(name), isFalse, reason: name);
      }
    });
  });

  group('migration v5', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('gd_transient_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    Database openAtV4(String path) {
      final db = sqlite3.open(path);
      for (final m in libraryMigrations.where((m) => m.toVersion <= 4)) {
        m.apply(db);
      }
      db.execute("INSERT INTO meta(key, value) VALUES ('root_id', 'root')");
      db.execute('PRAGMA user_version = 4;');
      return db;
    }

    void insertFile(
      Database db, {
      required String id,
      required String name,
      int size = 0,
      int trashed = 0,
    }) => db.execute(
      'INSERT INTO files(id, name, mime_type, parent_id, rel_path, in_my_drive,'
      ' size, trashed) VALUES (?, ?, ?, ?, ?, 1, ?, ?)',
      [id, name, 'video/mp4', 'root', name, size, trashed],
    );

    test('moves indexed temporaries out of files and keeps empty files', () {
      final path = p.join(tmp.path, 'library.db');
      final before = openAtV4(path)
        ..execute(
          "INSERT INTO folders(id, name, rel_path) "
          "VALUES ('root', 'My Drive', '')",
        );
      insertFile(before, id: 'temp', name: 'van.temp.mp4');
      insertFile(before, id: 'real', name: 'van.mp4', size: 628404852);
      insertFile(before, id: 'empty', name: 'notes.txt');
      insertFile(before, id: 'gone', name: 'old.tmp', trashed: 1);
      before.close();

      final db = openLibraryDatabase(path);
      ensureLibrarySchema(db);

      expect(
        db.select('PRAGMA user_version').first.values.first,
        latestLibrarySchemaVersion,
      );
      expect(
        db.select('SELECT id FROM files ORDER BY id').map((r) => r['id']),
        ['empty', 'gone', 'real'],
      );
      final moved = db
          .select('SELECT * FROM transient_artifacts ORDER BY id')
          .single;
      expect(moved['id'], 'temp');
      expect(moved['name'], 'van.temp.mp4');
      expect(moved['rel_path'], 'van.temp.mp4');
      expect(moved['trashed'], 0);
      // Full-text search never held it either.
      expect(
        db.select("SELECT 1 FROM files_fts WHERE files_fts MATCH 'temp'"),
        isEmpty,
      );
      db.close();
    });

    test('is idempotent and counts as v5 when the version is lost', () {
      final path = p.join(tmp.path, 'again.db');
      final before = openAtV4(path);
      insertFile(before, id: 'temp', name: 'a.partial');
      before.close();

      final db = openLibraryDatabase(path);
      ensureLibrarySchema(db);
      db.execute('PRAGMA user_version = 0');
      runLibraryMigrations(db);
      expect(
        db.select('PRAGMA user_version').first.values.first,
        latestLibrarySchemaVersion,
      );
      expect(db.select('SELECT id FROM transient_artifacts'), hasLength(1));
      db.close();
    });
  });

  group('cleanup report', () {
    late Directory tmp;
    late Database db;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('gd_transient_cleanup_');
      db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
      ensureLibrarySchema(db);
      db.execute(
        'INSERT INTO transient_artifacts(id, name, rel_path, size, '
        "modified_time) VALUES ('t1', 'van.temp.mp4', 'fun stuff/van.temp.mp4', "
        "0, '2026-08-11T20:23:13.391Z')",
      );
    });
    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    test('lists stale temporaries as a trashable suggestion', () async {
      final report = await CleanupAssistant(
        db,
        thumbsDirPath: p.join(tmp.path, 'thumbs'),
      ).buildReport();

      expect(report.transientArtifacts, hasLength(1));
      expect(report.transientArtifacts.single.name, 'van.temp.mp4');
      final suggestion = report.suggestions.singleWhere(
        (s) => s.id == 'cleanup_transient_artifacts',
      );
      expect(suggestion.canMoveToTrash, isTrue);
      expect(suggestion.isInformationalOnly, isFalse);
      expect(suggestion.targetFileIds, ['t1']);
    });

    test('a trashed temporary drops out of the report', () async {
      db.execute("UPDATE transient_artifacts SET trashed = 1 WHERE id = 't1'");
      final report = await CleanupAssistant(
        db,
        thumbsDirPath: p.join(tmp.path, 'thumbs'),
      ).buildReport();
      expect(report.transientArtifacts, isEmpty);
      expect(
        report.suggestions.where((s) => s.id == 'cleanup_transient_artifacts'),
        isEmpty,
      );
    });
  });
}
