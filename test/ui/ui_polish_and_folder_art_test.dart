import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/ui/state/app_state.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/analytics_view.dart';
import 'package:drive_glass/ui/widgets/cleanup_view.dart';
import 'package:drive_glass/ui/widgets/file_details_panel.dart';
import 'package:drive_glass/ui/widgets/subfolder_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  Widget wrap(Widget child) {
    return MaterialApp(
      theme: DriveGlassTheme.build(
        brightness: Brightness.dark,
        accentColor: const Color(0xFF007AFF),
      ),
      home: Scaffold(body: child),
    );
  }

  group('Per-folder generic artwork & UI polish', () {
    test('UiPreferences round-trips genericArtFolderIds in JSON', () {
      const prefs = UiPreferences(
        genericArtFolderIds: <String>{'folder_b', 'folder_a'},
      );
      final encoded = prefs.toJson();
      expect(encoded['genericArtFolderIds'], <String>['folder_a', 'folder_b']);

      final decoded = UiPreferences.fromJson(encoded);
      expect(decoded, equals(prefs));
      expect(decoded.hashCode, equals(prefs.hashCode));
      expect(decoded.useGenericFolderArt, isFalse);
      expect(decoded.genericArtFolderIds, containsAll(<String>['folder_a', 'folder_b']));
    });

    test('GalleryToast resolves explicit and fallback severities', () {
      const ok = GalleryToast(id: 1, message: 'Done');
      const err = GalleryToast(id: 2, message: 'Boom', isError: true);
      const warn = GalleryToast(
        id: 3,
        message: 'Partial',
        severity: ToastSeverity.warning,
      );
      const info = GalleryToast(
        id: 4,
        message: 'Switched',
        severity: ToastSeverity.info,
      );

      expect(ok.resolvedSeverity, ToastSeverity.success);
      expect(err.resolvedSeverity, ToastSeverity.error);
      expect(warn.resolvedSeverity, ToastSeverity.warning);
      expect(info.resolvedSeverity, ToastSeverity.info);
    });

    testWidgets(
      'SubfolderMosaicCard renders generic art only for chosen folders',
      (tester) async {
        const folderA = SubfolderCard(
          id: 'fa',
          name: 'Private',
          relPath: 'Private',
          videoCount: 4,
        );
        const folderB = SubfolderCard(
          id: 'fb',
          name: 'Trips',
          relPath: 'Trips',
          videoCount: 2,
        );

        await tester.pumpWidget(
          wrap(
            Row(
              children: <Widget>[
                SizedBox(
                  width: 240,
                  height: 180,
                  child: SubfolderMosaicCard(
                    folder: folderA,
                    thumbsDirPath: '/tmp',
                    targetCardWidth: 240,
                    useGenericArt: true,
                    onTap: () {},
                  ),
                ),
                SizedBox(
                  width: 240,
                  height: 180,
                  child: SubfolderMosaicCard(
                    folder: folderB,
                    thumbsDirPath: '/tmp',
                    targetCardWidth: 240,
                    onTap: () {},
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pump();

        expect(find.byKey(const Key('folder_generic_art_fa')), findsOneWidget);
        expect(find.byKey(const Key('folder_generic_art_fb')), findsNothing);
      },
    );

    testWidgets(
      'FileDetailsPanel exposes per-folder generic artwork toggle',
      (tester) async {
        var toggled = 0;
        await tester.pumpWidget(
          wrap(
            FileDetailsPanel(
              hostBridge: FakeHostPlatformBridge(),
              preview: const SizedBox.expand(),
              item: const FileDetailsData(
                id: 'f1',
                name: 'Archive',
                location: 'My Drive',
                modified: 'Nov 27, 2026',
                isFolder: true,
              ),
              onToggleGenericFolderArt: () => toggled++,
            ),
          ),
        );
        await tester.pump();

        final button = find.byKey(const Key('details_toggle_generic_art'));
        expect(button, findsOneWidget);
        expect(find.text('Use Generic Artwork'), findsOneWidget);
        await tester.tap(button);
        await tester.pump();
        expect(toggled, 1);
      },
    );

    testWidgets(
      'AnalyticsView and CleanupView show progress strips while refreshing',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            const AnalyticsView(
              data: StorageAnalyticsData(
                totalIndexedBytes: 1024,
                totalFiles: 1,
                totalFolders: 1,
                categories: <StorageCategorySlice>[],
              ),
              isRefreshing: true,
              onRefresh: _noop,
            ),
          ),
        );
        await tester.pump();
        expect(find.byKey(const Key('analytics_refresh_strip')), findsOneWidget);
        expect(find.text('Refreshing…'), findsOneWidget);

        await tester.pumpWidget(
          wrap(
            CleanupView(
              hostBridge: FakeHostPlatformBridge(),
              data: const CleanupAssistantData(
                duplicateGroupCount: 0,
                duplicateRedundantCount: 0,
                duplicateReclaimableBytes: 0,
                emptyFolders: <EmptyFolderEntry>[],
                vfsCacheBytes: 0,
                thumbCacheBytes: 0,
                driveTrashBytes: 0,
              ),
              isRefreshing: true,
              onRefresh: _noop,
              onMoveToTrash: (_) async {},
            ),
          ),
        );
        await tester.pump();
        expect(find.byKey(const Key('cleanup_progress_strip')), findsOneWidget);
        expect(find.text('Refreshing…'), findsOneWidget);
      },
    );
  });
}

void _noop() {}
