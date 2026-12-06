import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/models/smart_folder_rules.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _F = SmartRuleField;
typedef _O = SmartRuleOperator;

void main() {
  const file = DriveFile(
    id: 'f',
    name: 'Holiday.MP4',
    parentId: 'root',
    relPath: 'trips/Holiday.MP4',
    inMyDrive: true,
    mimeType: 'video/mp4',
    size: 2048,
    modifiedTime: '2026-05-01T10:00:00.000Z',
    createdTime: '2026-04-01T10:00:00.000Z',
    durationMs: 90000,
    width: 1080,
    height: 1920,
    thumbStatus: 'ok',
    lastOpened: 5,
    starred: true,
    rating: 4,
    colorLabel: 'Red',
    tags: <String>['Family', 'beach'],
  );

  bool? run(_F field, _O op, [String value = '']) => matchesSmartFolderGroup(
    file,
    SmartFolderGroup(
      rules: [SmartFolderRule(field: field, operator: op, value: value)],
    ),
    nowUtc: DateTime.utc(2026, 5, 2),
  );

  // field, operator, value, expected match
  final cases = <(_F, _O, String, bool)>[
    (_F.name, _O.startsWith, 'holi', true),
    (_F.name, _O.endsWith, '.mp4', true),
    (_F.name, _O.equals, 'holiday.mp4', true),
    (_F.name, _O.notEquals, 'holiday.mp4', false),
    (_F.name, _O.notContains, 'xyz', true),
    (_F.name, _O.isEmpty, '', false),
    (_F.name, _O.isNotEmpty, '', true),
    (_F.path, _O.contains, 'trips', true),
    (_F.mimeType, _O.equals, 'video', true),
    (_F.mimeType, _O.notEquals, 'photos', true),
    (_F.mimeType, _O.equals, 'audio', false),
    (_F.mimeType, _O.equals, 'pdf', false),
    (_F.mimeType, _O.equals, 'folder', false),
    (_F.mimeType, _O.equals, 'docs', false),
    (_F.mimeType, _O.equals, 'video/mp4', true),
    (_F.extension, _O.equals, '.mp4', true),
    (_F.extension, _O.notEquals, 'mp4', false),
    (_F.sizeBytes, _O.greaterThan, '1kb', true),
    (_F.sizeBytes, _O.lessOrEqual, '2 kb', true),
    (_F.durationMs, _O.equals, '1:30', true),
    (_F.durationMs, _O.greaterOrEqual, '0:01:00', true),
    (_F.durationMs, _O.lessThan, '2m', true),
    (_F.durationMs, _O.lessThan, '1.5s', false),
    (_F.resolution, _O.equals, '4k', false),
    (_F.resolution, _O.equals, '1080p', true),
    (_F.resolution, _O.equals, 'hd', true),
    (_F.resolution, _O.equals, 'portrait', true),
    (_F.resolution, _O.equals, 'landscape', false),
    (_F.resolution, _O.notEquals, '4k', true),
    (_F.resolution, _O.greaterOrEqual, '1900', true),
    (_F.starred, _O.isTrue, '', true),
    (_F.rating, _O.greaterOrEqual, '4', true),
    (_F.rating, _O.equals, '9', false),
    (_F.colorLabel, _O.equals, 'red', true),
    (_F.tag, _O.isNotEmpty, '', true),
    (_F.tag, _O.isEmpty, '', false),
    (_F.tag, _O.equals, 'family', true),
    (_F.tag, _O.notEquals, 'family', false),
    (_F.tag, _O.contains, 'bea', true),
    (_F.tag, _O.notContains, 'bea', false),
    (_F.tag, _O.startsWith, 'fam', true),
    (_F.tag, _O.endsWith, 'ach', true),
    (_F.watched, _O.isTrue, '', true),
    (_F.inMyDrive, _O.isTrue, '', true),
    (_F.modifiedTime, _O.inLastDays, '3', true),
    (_F.modifiedTime, _O.inLastDays, '0', false),
    (_F.createdTime, _O.lessThan, '2026-04-02', true),
    (_F.createdTime, _O.lessOrEqual, '2026-04-01', true),
    (_F.modifiedTime, _O.greaterThan, '2026-04-30', true),
    (_F.modifiedTime, _O.greaterOrEqual, '2026-05-01', true),
    (_F.modifiedTime, _O.notEquals, '2026-05-01', false),
  ];

  for (final (field, op, value, expected) in cases) {
    test('${field.apiKey} ${op.apiKey} "$value" -> $expected', () {
      expect(run(field, op, value), expected);
    });
  }

  test('unparseable values fail the rule instead of matching', () {
    expect(run(_F.sizeBytes, _O.equals, 'big'), isFalse);
    expect(run(_F.durationMs, _O.equals, 'long'), isFalse);
    expect(run(_F.rating, _O.equals, 'many'), isFalse);
    expect(run(_F.resolution, _O.equals, 'wide'), isFalse);
    expect(run(_F.modifiedTime, _O.equals, '2026-02-31'), isFalse);
    expect(run(_F.modifiedTime, _O.inLastDays, '-1'), isFalse);
  });

  test('nested groups past one level throw', () {
    const deep = SmartFolderGroup(
      groups: [
        SmartFolderGroup(groups: [SmartFolderGroup()]),
      ],
    );
    expect(() => matchesSmartFolderGroup(file, deep), throwsArgumentError);
  });
}
