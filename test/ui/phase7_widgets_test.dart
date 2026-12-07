import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/analytics_view.dart';
import 'package:drive_glass/ui/widgets/cleanup_view.dart';
import 'package:drive_glass/ui/widgets/custom_thumbnail_sheet.dart';
import 'package:drive_glass/ui/widgets/duplicates_view.dart';
import 'package:drive_glass/ui/widgets/file_details_panel.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(
    theme: DriveGlassTheme.build(
      brightness: Brightness.dark,
      accentColor: const Color(0xFF007AFF),
    ),
    home: MotionScope(child: Scaffold(body: child)),
  );

  void setWindowSize(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  group('DuplicatesView', () {
    final groups = <DuplicateGroupItem>[
      const DuplicateGroupItem(
        id: 'g_confirmed',
        tier: DuplicateTier.confirmedIdentical,
        reclaimableBytes: 50 * 1024 * 1024,
        keeperReason: 'Shared & oldest copy',
        files: <DuplicateFileItem>[
          DuplicateFileItem(
            id: 'f1',
            name: 'Kyoto_Master.mov',
            relPath: 'Trips/Kyoto_Master.mov',
            sizeBytes: 50 * 1024 * 1024,
            modifiedTime: '2026-01-10T10:00:00Z',
            isRecommendedKeeper: true,
            keeperReason: 'Shared',
            shared: true,
          ),
          DuplicateFileItem(
            id: 'f2',
            name: 'Kyoto_Master (1).mov',
            relPath: 'Backups/Kyoto_Master (1).mov',
            sizeBytes: 50 * 1024 * 1024,
            modifiedTime: '2026-02-10T10:00:00Z',
          ),
        ],
      ),
      const DuplicateGroupItem(
        id: 'g_probable',
        tier: DuplicateTier.probable,
        reclaimableBytes: 25 * 1024 * 1024,
        keeperReason: 'Starred',
        canVerifyHash: true,
        files: <DuplicateFileItem>[
          DuplicateFileItem(
            id: 'f3',
            name: 'Drone_Shot.mp4',
            relPath: 'Aerial/Drone_Shot.mp4',
            sizeBytes: 25 * 1024 * 1024,
            isRecommendedKeeper: true,
            keeperReason: 'Starred',
            starred: true,
          ),
          DuplicateFileItem(
            id: 'f4',
            name: 'Drone_Shot_copy.mp4',
            relPath: 'Inbox/Drone_Shot_copy.mp4',
            sizeBytes: 25 * 1024 * 1024,
          ),
        ],
      ),
      const DuplicateGroupItem(
        id: 'g_visual',
        tier: DuplicateTier.visuallySimilar,
        reclaimableBytes: 12 * 1024 * 1024,
        keeperReason: 'Oldest copy',
        files: <DuplicateFileItem>[
          DuplicateFileItem(
            id: 'f5',
            name: 'Clip_A.mp4',
            relPath: 'Clips/Clip_A.mp4',
            sizeBytes: 14 * 1024 * 1024,
            isRecommendedKeeper: true,
          ),
          DuplicateFileItem(
            id: 'f6',
            name: 'Clip_A_reencode.mp4',
            relPath: 'Exports/Clip_A_reencode.mp4',
            sizeBytes: 12 * 1024 * 1024,
          ),
        ],
      ),
    ];

    testWidgets(
      'filters by confidence tier, queues hash check, and requires explicit named confirmation before trashing',
      (tester) async {
        setWindowSize(tester, const Size(960, 640));
        final trashed = <List<String>>[];
        final verified = <String>[];

        await tester.pumpWidget(
          wrap(
            DuplicatesView(
              hostBridge: (() {
                final h = FakeHostPlatformBridge();
                addTearDown(h.dispose);
                return h;
              })(),
              groups: groups,
              lastSynced: '2026-11-26T18:30:00Z',
              scanElapsedMs: 42,
              onVerifyHash: (g) => verified.add(g.id),
              onMoveToTrash: (ids) async => trashed.add(ids),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('duplicates_reclaimable_banner')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('dup_group_g_confirmed')), findsOneWidget);
        expect(find.byKey(const Key('dup_keeper_badge_f1')), findsOneWidget);
        await tester.tap(find.byKey(const Key('dup_select_f1')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('duplicates_trash_selected')),
          findsNothing,
        );

        // Filter to Visually Similar to confirm all 3 tiers filter accurately.
        await tester.tap(find.byKey(const Key('dup_filter_visuallySimilar')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('dup_group_g_visual')), findsOneWidget);
        expect(find.byKey(const Key('dup_group_g_confirmed')), findsNothing);

        // Filter to Probable only and verify hash check trigger.
        await tester.tap(find.byKey(const Key('dup_filter_probable')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('dup_group_g_confirmed')), findsNothing);
        expect(find.byKey(const Key('dup_group_g_probable')), findsOneWidget);
        expect(
          find.byKey(const Key('dup_trash_group_g_probable')),
          findsNothing,
        );
        await tester.tap(find.byKey(const Key('dup_verify_hash_g_probable')));
        await tester.pump();
        expect(verified, <String>['g_probable']);

        // Switch to Confirmed Identical and trigger Move to Trash….
        await tester.tap(
          find.byKey(const Key('dup_filter_confirmedIdentical')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('dup_trash_group_g_confirmed')));
        await tester.pumpAndSettle();

        // Confirmation dialog names the exact non-keeper file and never permanent-deletes.
        expect(find.byKey(const Key('trash_confirm_dialog')), findsOneWidget);
        expect(find.byKey(const Key('trash_confirm_item_f2')), findsOneWidget);
        expect(find.text('Kyoto_Master (1).mov'), findsWidgets);
        expect(trashed, isEmpty);

        // Cancel does not trash.
        await tester.tap(find.byKey(const Key('trash_confirm_cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('trash_confirm_dialog')), findsNothing);
        expect(trashed, isEmpty);

        // Confirm actually trashes non-keeper id only.
        await tester.tap(find.byKey(const Key('dup_trash_group_g_confirmed')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('trash_confirm_submit')));
        await tester.pumpAndSettle();
        expect(trashed, <List<String>>[
          <String>['f2'],
        ]);
      },
    );
  });

  group('AnalyticsView', () {
    testWidgets(
      'renders quota, CustomPaint charts, monthly caveat, freshness and zero overflow at 960x640',
      (tester) async {
        setWindowSize(tester, const Size(960, 640));
        var syncs = 0;

        const data = StorageAnalyticsData(
          totalIndexedBytes: 80 * 1024 * 1024 * 1024,
          totalFiles: 5000,
          totalFolders: 120,
          lastSynced: '2026-11-26T18:30:00Z',
          loadElapsedMs: 14,
          quota: StorageQuotaInfo(
            usedBytes: 85 * 1024 * 1024 * 1024,
            limitBytes: 200 * 1024 * 1024 * 1024,
            driveBytes: 80 * 1024 * 1024 * 1024,
            trashBytes: 5 * 1024 * 1024 * 1024,
            fetchedAt: '2026-11-26T18:30:00Z',
          ),
          categories: <StorageCategorySlice>[
            StorageCategorySlice(
              name: 'Videos',
              bytes: 60 * 1024 * 1024 * 1024,
              fileCount: 3200,
            ),
            StorageCategorySlice(
              name: 'Images',
              bytes: 15 * 1024 * 1024 * 1024,
              fileCount: 1400,
            ),
            StorageCategorySlice(
              name: 'Documents',
              bytes: 5 * 1024 * 1024 * 1024,
              fileCount: 400,
            ),
          ],
          resolutionTiers: <ResolutionTierSlice>[
            ResolutionTierSlice(
              label: '4K',
              bytes: 40 * 1024 * 1024 * 1024,
              fileCount: 800,
            ),
            ResolutionTierSlice(
              label: '1080p',
              bytes: 20 * 1024 * 1024 * 1024,
              fileCount: 2400,
            ),
          ],
          topFolders: <TopFolderSlice>[
            TopFolderSlice(
              folderId: 'folder_trips',
              name: 'Trips',
              relPath: 'Trips',
              bytes: 35 * 1024 * 1024 * 1024,
              fileCount: 1200,
            ),
          ],
          monthlyGrowth: <AnalyticsMonthlyPoint>[
            AnalyticsMonthlyPoint(
              month: '2026-09',
              bytes: 10 * 1024 * 1024 * 1024,
              fileCount: 400,
            ),
            AnalyticsMonthlyPoint(
              month: '2026-10',
              bytes: 18 * 1024 * 1024 * 1024,
              fileCount: 700,
            ),
            AnalyticsMonthlyPoint(
              month: '2026-11',
              bytes: 22 * 1024 * 1024 * 1024,
              fileCount: 950,
            ),
          ],
          dailySnapshots: <DailySnapshotPoint>[
            DailySnapshotPoint(
              date: '2026-11-24',
              totalBytes: 76 * 1024 * 1024 * 1024,
              fileCount: 4800,
            ),
            DailySnapshotPoint(
              date: '2026-11-25',
              totalBytes: 78 * 1024 * 1024 * 1024,
              fileCount: 4920,
            ),
            DailySnapshotPoint(
              date: '2026-11-26',
              totalBytes: 80 * 1024 * 1024 * 1024,
              fileCount: 5000,
            ),
          ],
        );

        await tester.pumpWidget(
          wrap(AnalyticsView(data: data, onSyncNow: () => syncs++)),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('analytics_freshness')), findsOneWidget);
        expect(find.byKey(const Key('analytics_quota_card')), findsOneWidget);
        expect(
          find.byKey(const Key('analytics_category_chart')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('analytics_monthly_chart')),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            'deleted files are invisible to past creation history',
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('analytics_snapshot_chart')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('analytics_sync_now')));
        await tester.pump();
        expect(syncs, 1);
      },
    );
  });

  group('CleanupView', () {
    testWidgets(
      'shows cleanup suggestions, informational-only Largest/Oldest, and explicit named confirmation for empty folders',
      (tester) async {
        setWindowSize(tester, const Size(960, 640));
        final trashed = <List<String>>[];
        var clearedVfs = 0;
        var reviewedDups = 0;

        const data = CleanupAssistantData(
          duplicateGroupCount: 3,
          duplicateRedundantCount: 4,
          duplicateReclaimableBytes: 120 * 1024 * 1024,
          emptyFolders: <EmptyFolderEntry>[
            EmptyFolderEntry(
              id: 'ef1',
              name: 'Old Scratch',
              relPath: 'Projects/Old Scratch',
            ),
            EmptyFolderEntry(
              id: 'ef2',
              name: 'Empty Exports',
              relPath: 'Exports/Empty Exports',
            ),
          ],
          vfsCacheBytes: 512 * 1024 * 1024,
          vfsCachePolicy: '24h sliding',
          thumbCacheBytes: 148 * 1024 * 1024,
          thumbFileCount: 320,
          driveTrashBytes: 2 * 1024 * 1024 * 1024,
          driveTrashCount: 15,
          lastSynced: '2026-11-26T18:30:00Z',
          largestFiles: <CleanupInfoFileEntry>[
            CleanupInfoFileEntry(
              id: 'big1',
              name: 'Feature_4K_Master.mov',
              relPath: 'Films/Feature_4K_Master.mov',
              sizeBytes: 12 * 1024 * 1024 * 1024,
              modifiedTime: '2026-10-01T12:00:00Z',
            ),
          ],
          oldestFiles: <CleanupInfoFileEntry>[
            CleanupInfoFileEntry(
              id: 'old1',
              name: 'Archive_2018.mp4',
              relPath: 'Archive/Archive_2018.mp4',
              sizeBytes: 400 * 1024 * 1024,
              modifiedTime: '2018-04-12T08:00:00Z',
            ),
          ],
        );

        await tester.pumpWidget(
          wrap(
            CleanupView(
              hostBridge: (() {
                final h = FakeHostPlatformBridge();
                addTearDown(h.dispose);
                return h;
              })(),
              data: data,
              onReviewDuplicates: () => reviewedDups++,
              onClearVfsCache: () => clearedVfs++,
              onMoveToTrash: (ids) async => trashed.add(ids),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('cleanup_duplicates_card')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('cleanup_empty_folders_card')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('cleanup_local_caches_card')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('cleanup_drive_trash_card')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('cleanup_review_duplicates')));
        await tester.pump();
        expect(reviewedDups, 1);

        // Move empty folders to Trash requires explicit confirmation naming every folder.
        await tester.ensureVisible(
          find.byKey(const Key('cleanup_trash_empty_folders')),
        );
        await tester.tap(find.byKey(const Key('cleanup_trash_empty_folders')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('trash_confirm_dialog')), findsOneWidget);
        expect(find.text('Old Scratch'), findsOneWidget);
        expect(find.text('Empty Exports'), findsOneWidget);
        await tester.tap(find.byKey(const Key('trash_confirm_submit')));
        await tester.pumpAndSettle();
        expect(trashed, <List<String>>[
          <String>['ef1', 'ef2'],
        ]);

        // Clear local VFS cache works.
        await tester.ensureVisible(
          find.byKey(const Key('cleanup_clear_vfs_cache')),
        );
        await tester.tap(find.byKey(const Key('cleanup_clear_vfs_cache')));
        await tester.pump();
        expect(clearedVfs, 1);

        // Largest & Oldest cards exist and are informational only (no Trash button inside).
        await tester.ensureVisible(
          find.byKey(const Key('cleanup_largest_card')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('cleanup_info_disclaimer')),
          findsOneWidget,
        );
        expect(find.text('Feature_4K_Master.mov'), findsOneWidget);
        expect(find.text('Archive_2018.mp4'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('cleanup_largest_card')),
            matching: find.textContaining('Trash'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('cleanup_oldest_card')),
            matching: find.textContaining('Trash'),
          ),
          findsNothing,
        );
      },
    );
  });

  group('CustomThumbnailSheet & FileDetailsPanel trigger', () {
    const video = DriveFile(
      id: 'v1',
      name: 'Sunset_Timelapse.mov',
      parentId: 'root',
      relPath: 'Sunset_Timelapse.mov',
      inMyDrive: true,
      mimeType: 'video/quicktime',
      size: 120 * 1024 * 1024,
      modifiedTime: '2026-11-20T10:00:00Z',
      durationMs: 120000,
      width: 3840,
      height: 2160,
      thumbStatus: 'ok',
      lastOpened: 0,
    );

    testWidgets(
      'shows quality score, 5-frame strip, scrubber, custom image picker, and Esc dismiss',
      (tester) async {
        setWindowSize(tester, const Size(960, 640));
        String? appliedPath;
        var closed = 0;

        await tester.pumpWidget(
          wrap(
            Center(
              child: CustomThumbnailSheet(
                hostBridge: (() {
                  final h = FakeHostPlatformBridge();
                  addTearDown(h.dispose);
                  return h;
                })(),
                file: video,
                thumbsDirPath: '',
                currentScore: 0.22,
                currentReason: 'Dark / flat opening frame',
                isBadQuality: true,
                onSampleCandidates: () async => const <ThumbnailCandidateFrame>[
                  ThumbnailCandidateFrame(
                    position: 0.10,
                    timestampMs: 12000,
                    imagePath: '/tmp/f0.jpg',
                    score: 0.30,
                  ),
                  ThumbnailCandidateFrame(
                    position: 0.25,
                    timestampMs: 30000,
                    imagePath: '/tmp/f1.jpg',
                    score: 0.88,
                    isBest: true,
                  ),
                  ThumbnailCandidateFrame(
                    position: 0.50,
                    timestampMs: 60000,
                    imagePath: '/tmp/f2.jpg',
                    score: 0.72,
                  ),
                  ThumbnailCandidateFrame(
                    position: 0.75,
                    timestampMs: 90000,
                    imagePath: '/tmp/f3.jpg',
                    score: 0.61,
                  ),
                  ThumbnailCandidateFrame(
                    position: 0.90,
                    timestampMs: 108000,
                    imagePath: '/tmp/f4.jpg',
                    score: 0.45,
                  ),
                ],
                onExtractFrameAt: (ms) async => '/tmp/extract_$ms.jpg',
                onPickCustomImage: () async => '/tmp/custom_poster.png',
                onApplyThumbnail: (path) async {
                  appliedPath = path;
                  return true;
                },
                onClose: () => closed++,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('custom_thumbnail_sheet')), findsOneWidget);
        expect(find.text('22 / 100'), findsOneWidget);
        expect(find.text('Low quality'), findsOneWidget);
        for (var i = 0; i < 5; i++) {
          expect(find.byKey(Key('thumb_candidate_$i')), findsOneWidget);
        }

        // Sample 5 frames selects the best candidate.
        await tester.tap(find.byKey(const Key('thumb_sample_frames')));
        await tester.pumpAndSettle();
        expect(find.text('Best'), findsOneWidget);

        // Pick custom image overrides selection and Apply submits it.
        await tester.tap(find.byKey(const Key('thumb_pick_image')));
        await tester.pumpAndSettle();
        expect(find.textContaining('custom_poster.png'), findsWidgets);

        await tester.tap(find.byKey(const Key('thumb_apply')));
        await tester.pumpAndSettle();
        expect(appliedPath, '/tmp/custom_poster.png');
        expect(closed, 1);

        // Escape also triggers onClose.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(closed, 2);
      },
    );

    testWidgets('FileDetailsPanel exposes Choose Thumbnail… trigger', (
      tester,
    ) async {
      var opened = 0;
      await tester.pumpWidget(
        wrap(
          FileDetailsPanel(
            hostBridge: (() {
              final h = FakeHostPlatformBridge();
              addTearDown(h.dispose);
              return h;
            })(),
            preview: const SizedBox(),
            item: const FileDetailsData(
              id: 'v1',
              name: 'Sunset_Timelapse.mov',
              location: 'My Drive',
              modified: 'Nov 20, 2026',
              sizeBytes: 120 * 1024 * 1024,
              thumbnailScore: 0.84,
              thumbnailScoreReason: 'Good',
            ),
            onChooseThumbnail: () => opened++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('details_choose_thumbnail')), findsOneWidget);
      expect(find.textContaining('84%'), findsOneWidget);
      await tester.tap(find.byKey(const Key('details_choose_thumbnail')));
      await tester.pump();
      expect(opened, 1);
    });
  });
}
