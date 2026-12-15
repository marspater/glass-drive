import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/models/smart_folder_rules.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Database db;

  // Local noon on 1 May, stored as Drive does (UTC, RFC 3339).
  final noonMay1 = DateTime(2026, 5, 1, 12).toUtc().toIso8601String();

  DriveFile file(String modified, {int size = 0, int durationMs = 0}) =>
      DriveFile(
        id: 'f',
        name: 'clip.mp4',
        parentId: 'root',
        relPath: 'clip.mp4',
        inMyDrive: true,
        mimeType: 'video/mp4',
        size: size,
        modifiedTime: modified,
        durationMs: durationMs,
        width: 0,
        height: 0,
        thumbStatus: 'ok',
        lastOpened: 0,
      );

  setUp(() {
    db = sqlite3.openInMemory()
      ..execute(
        'CREATE TABLE files(id TEXT, size INTEGER, duration_ms INTEGER, '
        'modified_time TEXT, created_time TEXT)',
      );
  });
  tearDown(() => db.close());

  void insert(DriveFile f) => db.execute(
    'INSERT INTO files VALUES(?, ?, ?, ?, NULL)',
    [f.id, f.size, f.durationMs, f.modifiedTime],
  );

  bool sqlMatches(SmartFolderGroup g) {
    final c = SmartFolderSqlCompiler.compile(g);
    return db
        .select('SELECT f.id FROM files f WHERE ${c.whereClause}', c.args)
        .isNotEmpty;
  }

  SmartFolderGroup one(SmartRuleField field, SmartRuleOperator op, String v) =>
      SmartFolderGroup(
        rules: [SmartFolderRule(field: field, operator: op, value: v)],
      );

  test('date rules use the local day of a YYYY-MM-DD value', () {
    final f = file(noonMay1);
    insert(f);
    final expected = <(SmartRuleOperator, String, bool)>[
      (SmartRuleOperator.equals, '2026-05-01', true),
      (SmartRuleOperator.equals, '2026-04-30', false),
      (SmartRuleOperator.greaterThan, '2026-05-01', false),
      (SmartRuleOperator.greaterThan, '2026-04-30', true),
      (SmartRuleOperator.greaterOrEqual, '2026-05-01', true),
      (SmartRuleOperator.greaterOrEqual, '2026-05-02', false),
      (SmartRuleOperator.lessThan, '2026-05-01', false),
      (SmartRuleOperator.lessThan, '2026-05-02', true),
      (SmartRuleOperator.lessOrEqual, '2026-05-01', true),
      (SmartRuleOperator.lessOrEqual, '2026-04-30', false),
    ];
    for (final (op, value, want) in expected) {
      final g = one(SmartRuleField.modifiedTime, op, value);
      expect(sqlMatches(g), want, reason: 'sql ${op.apiKey} $value');
      expect(
        matchesSmartFolderGroup(f, g),
        want,
        reason: 'memory ${op.apiKey} $value',
      );
    }
  });

  test('local midnight belongs to its own day', () {
    final f = file(DateTime(2026, 5).toUtc().toIso8601String()); // 1 May
    insert(f);
    final g = one(
      SmartRuleField.modifiedTime,
      SmartRuleOperator.equals,
      '2026-05-01',
    );
    expect((sqlMatches(g), matchesSmartFolderGroup(f, g)), (true, true));
  });

  test('an unparsable rule matches nothing and is reported', () {
    final f = file(noonMay1, size: 10);
    insert(f);
    for (final g in [
      one(SmartRuleField.sizeBytes, SmartRuleOperator.greaterThan, 'big'),
      one(SmartRuleField.modifiedTime, SmartRuleOperator.equals, 'May 1'),
      one(
        SmartRuleField.modifiedTime,
        SmartRuleOperator.lessThan,
        '2026-02-31',
      ),
      one(SmartRuleField.durationMs, SmartRuleOperator.lessThan, '1:2:3:4'),
    ]) {
      final rule = g.rules.single;
      expect(sqlMatches(g), isFalse, reason: rule.value);
      expect(matchesSmartFolderGroup(f, g), isFalse, reason: rule.value);
      expect(SmartFolderSqlCompiler.validateRule(rule), isNotNull);
    }
    final ok = one(SmartRuleField.sizeBytes, SmartRuleOperator.lessThan, '1kb');
    expect(SmartFolderSqlCompiler.validateRule(ok.rules.single), isNull);
    // Only blank rules is nothing; no rules at all is the whole library.
    final blank = one(SmartRuleField.name, SmartRuleOperator.contains, ' ');
    expect(
      (sqlMatches(blank), matchesSmartFolderGroup(f, blank)),
      (false, false),
    );
    expect(sqlMatches(const SmartFolderGroup()), isTrue);
    expect(matchesSmartFolderGroup(f, const SmartFolderGroup()), isTrue);
  });

  test('durations accept h:mm:ss and m:ss', () {
    final f = file(noonMay1, durationMs: 5400000);
    insert(f);
    for (final v in ['1:30:00', '90:00']) {
      final g = one(SmartRuleField.durationMs, SmartRuleOperator.equals, v);
      expect((sqlMatches(g), matchesSmartFolderGroup(f, g)), (true, true));
    }
    final other = one(
      SmartRuleField.durationMs,
      SmartRuleOperator.equals,
      '1:00:00',
    );
    expect(
      (sqlMatches(other), matchesSmartFolderGroup(f, other)),
      (false, false),
    );
  });

  test('overflowing clock and numeric durations return validation error without throwing', () {
    for (final bad in [
      '999999999999999999999999999999:00',
      '9999999999999999999:00:00',
      '9' * 400,
    ]) {
      final g = one(
        SmartRuleField.durationMs,
        SmartRuleOperator.greaterThan,
        bad,
      );
      expect(
        SmartFolderSqlCompiler.validateRule(g.rules.single),
        isNotNull,
        reason: bad,
      );
      expect(sqlMatches(g), isFalse, reason: bad);
      expect(
        matchesSmartFolderGroup(file(noonMay1, durationMs: 1000), g),
        isFalse,
        reason: bad,
      );
    }
    expect(
      SmartFolderSqlCompiler.validateRule(
        one(
          SmartRuleField.durationMs,
          SmartRuleOperator.greaterThan,
          '1:30',
        ).rules.single,
      ),
      isNull,
    );
    expect(
      SmartFolderSqlCompiler.validateRule(
        one(
          SmartRuleField.durationMs,
          SmartRuleOperator.greaterThan,
          '1:30:00',
        ).rules.single,
      ),
      isNull,
    );
  });
}
