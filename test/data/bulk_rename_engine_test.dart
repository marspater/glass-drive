import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/bulk_rename_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DriveFile f(String name) => DriveFile(
    id: name,
    name: name,
    parentId: 'p',
    relPath: name,
    inMyDrive: true,
    mimeType: 'video/mp4',
    size: 1,
    modifiedTime: '',
    durationMs: 0,
    width: 0,
    height: 0,
    thumbStatus: 'ok',
    lastOpened: 0,
  );

  String rename(String name, BulkRenameRule rule) =>
      BulkRenameEngine.preview([f(name)], rule).single.newName;

  test('outer whitespace is rejected before a bulk rename can be applied', () {
    final item = BulkRenameEngine.preview([
      f('clip.mp4'),
    ], const BulkRenameRule(prefix: ' ')).single;
    expect(item.error, isNotNull);
  });

  test(r'regex replace expands $1, ${1} and $$', () {
    const swap = BulkRenameRule(
      find: r'^(\w+)-(\w+)$',
      replace: r'$2-${1} $$5',
      useRegex: true,
    );
    expect(rename('clip-2026.mp4', swap), r'2026-clip $5.mp4');
    // A literal find/replace stays literal.
    expect(
      rename('a-b.mp4', const BulkRenameRule(find: 'a', replace: r'$1')),
      r'$1-b.mp4',
    );
  });

  test('Title Case knows non-ASCII letters and keeps apostrophes inside '
      'words', () {
    const title = BulkRenameRule(
      caseTransform: BulkRenameCaseTransform.titleCase,
    );
    expect(rename("élan vital don't.mp4", title), "Élan Vital Don't.mp4");
    expect(rename('über_straße-weg.mp4', title), 'Über_Straße-Weg.mp4');
    expect(
      rename(
        'a.b c.mp4',
        const BulkRenameRule(
          caseTransform: BulkRenameCaseTransform.titleCase,
          preserveExtension: false,
        ),
      ),
      'A.B C.Mp4',
    );
  });
}
