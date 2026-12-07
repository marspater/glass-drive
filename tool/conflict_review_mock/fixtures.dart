import 'package:drive_glass/data/file_operations_service.dart';

enum const Scenario(final String label) {
  nested('Nested folders'),
  large('5,000 files in one folder');

  List<NameConflict> get conflicts => switch (this) {
    nested => [
      folder('Holiday 2025', [
        file('IMG_0412.heic', 4200, 3900, newer: true),
        file('IMG_0413.heic', 3800, 3800, identical: true),
        folder('Raw', [
          file('DSC_1180.arw', 48200, 51600, newer: true),
          folder('Edits', [
            file('sunset-final.psd', 212000, 187000, newer: true),
          ]),
        ]),
      ]),
      folder('Invoices', [file('2025-11.pdf', 182, 240)]),
      file('notes.txt', 12, 9, newer: true),
    ],
    large => [
      folder('Camera Roll', [
        for (var i = 0; i < 5000; i++)
          file('IMG_$i.heic', 4000 + i, 4100, newer: i.isEven),
      ]),
      file('notes.txt', 12, 9, newer: true),
    ],
  };
}

NameConflict folder(String name, List<NameConflict> children) => NameConflict(
  id: name,
  name: name,
  destFolderId: 'dest',
  existingId: 'existing-$name',
  existingIsFolder: true,
  incomingIsFolder: true,
  children: children,
  remaining: 0,
);

NameConflict file(
  String name,
  int incomingKb,
  int existingKb, {
  bool newer = false,
  bool identical = false,
}) {
  final existing = DateTime(2025, 11, 20);
  return NameConflict(
    id: name,
    name: name,
    destFolderId: 'dest',
    existingId: 'existing-$name',
    existingIsFolder: false,
    incomingIsFolder: false,
    incomingSize: incomingKb * 1024,
    existingSize: existingKb * 1024,
    existingModifiedTime: existing,
    incomingModifiedTime: identical
        ? existing
        : existing.add(Duration(days: newer ? 3 : -3)),
    isIdentical: identical,
    remaining: 0,
  );
}
