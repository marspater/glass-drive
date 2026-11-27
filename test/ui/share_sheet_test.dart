import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/share_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  testWidgets('owner has no remove, add sends role and notify', (tester) async {
    final added = <(String, ShareRole, bool)>[];
    final removed = <String>[];
    var copied = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: ShareSheet(
            hostBridge: FakeHostPlatformBridge(),
            itemName: 'Trip.mov',
            linkUrl: 'https://x',
            onCopyLink: () => copied++,
            people: const <SharePerson>[
              SharePerson(id: 'o', name: 'Me', isOwner: true),
              SharePerson(id: 'p', name: 'Pat', email: 'p@x.io'),
            ],
            onAddPerson: (e, r, n) => added.add((e, r, n)),
            onRemove: removed.add,
            onClose: () {},
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('share_remove_o')), findsNothing);
    await tester.tap(find.byKey(const Key('share_remove_p')));
    expect(removed, <String>['p']);
    await tester.tap(find.byKey(const Key('share_copy_link')));
    expect(copied, 1);

    await tester.enterText(
      find.byKey(const Key('share_email_field')),
      'bob@x.io',
    );
    await tester.tap(find.byKey(const Key('share_notify')));
    await tester.tap(find.byKey(const Key('share_role_picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Editor').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('share_add')));
    expect(added, <(String, ShareRole, bool)>[
      ('bob@x.io', ShareRole.editor, false),
    ]);
  });
}
