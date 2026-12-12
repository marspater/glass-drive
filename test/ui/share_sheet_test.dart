import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/share_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  testWidgets('owner has no remove, add sends role and notify', (tester) async {
    final semantics = tester.ensureSemantics();
    final added = <(String, ShareRole, bool)>[];
    final removed = <String>[];
    var copied = 0;
    final host = FakeHostPlatformBridge();
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: ShareSheet(
            hostBridge: host,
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
    final notify = find.byKey(const Key('share_notify'));
    expect(tester.getSemantics(notify).label, 'Notify people');
    expect(
      tester.getSemantics(notify),
      isSemantics(hasCheckedState: true, isChecked: true),
    );
    await tester.tap(notify);
    await tester.pump();
    expect(
      tester.getSemantics(notify),
      isSemantics(hasCheckedState: true, isChecked: false),
    );
    // The role menu is the host's native menu now; the fake answers with it.
    host.nextContextMenuResult = 'editor';
    await tester.tap(find.byKey(const Key('share_role_picker')));
    await tester.pumpAndSettle();
    final roleMenu = host.contextMenuCalls.last;
    expect(
      roleMenu.items.where((e) => e.checked).map((e) => e.title).toList(),
      <String>['Viewer'],
    );
    expect(roleMenu.items.map((e) => e.title).toList(), <String>[
      'Viewer',
      'Commenter',
      'Editor',
    ]);
    await tester.tap(find.byKey(const Key('share_add')));
    expect(added, <(String, ShareRole, bool)>[
      ('bob@x.io', ShareRole.editor, false),
    ]);
    semantics.dispose();
  });

  testWidgets('F-12: busy blocks remove, raw roles show, email kept on fail', (
    tester,
  ) async {
    final removed = <String>[];
    Widget sheet({required bool busy, List<SharePerson> extra = const []}) =>
        MaterialApp(
          theme: DriveGlassTheme.build(
            brightness: Brightness.dark,
            accentColor: const Color(0xFF007AFF),
          ),
          home: Scaffold(
            body: ShareSheet(
              hostBridge: (() {
                final h = FakeHostPlatformBridge();
                addTearDown(h.dispose);
                return h;
              })(),
              itemName: 'Trip.mov',
              people: <SharePerson>[
                const SharePerson(
                  id: 'p',
                  name: 'Pat',
                  email: 'p@x.io',
                  roleLabel: 'fileOrganizer',
                ),
                ...extra,
              ],
              busy: busy,
              onAddPerson: (_, _, _) {},
              onRemove: removed.add,
              onClose: () {},
            ),
          ),
        );
    await tester.pumpWidget(sheet(busy: true));
    await tester.tap(find.byKey(const Key('share_remove_p')));
    expect(removed, isEmpty);
    expect(find.text('fileOrganizer'), findsOneWidget);
    expect(find.text('Editor'), findsNothing);

    await tester.pumpWidget(sheet(busy: false));
    await tester.enterText(
      find.byKey(const Key('share_email_field')),
      'bob@x.io',
    );
    await tester.tap(find.byKey(const Key('share_add')));
    await tester.pumpWidget(sheet(busy: true));
    await tester.pumpWidget(sheet(busy: false)); // the add failed
    expect(find.text('bob@x.io'), findsOneWidget);

    await tester.tap(find.byKey(const Key('share_add')));
    await tester.pumpWidget(
      sheet(
        busy: false,
        extra: const <SharePerson>[
          SharePerson(id: 'b', name: 'Bob', email: 'bob@x.io'),
        ],
      ),
    );
    final field = tester.widget<TextField>(
      find.byKey(const Key('share_email_field')),
    );
    expect(field.controller!.text, isEmpty);
  });
}
