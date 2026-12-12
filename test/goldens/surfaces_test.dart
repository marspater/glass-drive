import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/file_artwork.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/main_pane_header.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../ui/fakes.dart';
import 'golden_matrix.dart';

void main() {
  testWidgets('toolbar pill', skip: !goldenBaselinesSupported, (
    WidgetTester tester,
  ) async {
    await expectGoldenMatrix(
      tester,
      surface: 'toolbar_pill',
      size: const Size(240, 64),
      build: (BuildContext context) => GlassPill(
        key: const Key('golden_pill'),
        icon: Icons.layers_rounded,
        label: 'Include Subfolders',
        tooltip: 'Include videos from nested subfolders',
        semanticLabel: 'Include Subfolders',
        action: true,
        toggled: false,
        onTap: () {},
      ),
    );
  });

  testWidgets('file type badge', skip: !goldenBaselinesSupported, (
    WidgetTester tester,
  ) async {
    await expectGoldenMatrix(
      tester,
      surface: 'file_type_badge',
      size: const Size(120, 48),
      build: (BuildContext context) => Center(
        child: GlassFileTypeBadge(
          spec: FileArtworkSpec.resolve(
            mimeType: 'video/mp4',
            fileName: 'clip.mp4',
          ),
          palette: DriveGlassPalette.of(context),
        ),
      ),
    );
  });

  testWidgets('hairline divider', skip: !goldenBaselinesSupported, (
    WidgetTester tester,
  ) async {
    await expectGoldenMatrix(
      tester,
      surface: 'hairline_divider',
      size: const Size(200, 40),
      build: (BuildContext context) => Container(
        key: const Key('golden_divider'),
        height: GlassControl.hairlineOf(context),
        color: DriveGlassPalette.of(context).hairlineBorder,
      ),
    );
  });

  testWidgets('pane header', skip: !goldenBaselinesSupported, (
    WidgetTester tester,
  ) async {
    final host = FakeHostPlatformBridge();
    addTearDown(host.dispose);
    await expectGoldenMatrix(
      tester,
      surface: 'pane_header',
      size: const Size(460, 132),
      padding: EdgeInsets.zero,
      build: (BuildContext context) => MainPaneHeader(
        hostBridge: host,
        breadcrumb: const <BreadcrumbSegment>[
          BreadcrumbSegment('My Drive'),
          BreadcrumbSegment('Videos'),
        ],
        title: 'Videos',
        itemCount: 3885,
        onTypeChanged: (_) {},
        onModifiedChanged: (_) {},
      ),
    );
  });

  testWidgets('icon tile', skip: !goldenBaselinesSupported, (
    WidgetTester tester,
  ) async {
    await expectGoldenMatrix(
      tester,
      surface: 'icon_tile',
      size: const Size(96, 96),
      build: (BuildContext context) => GlassFileArtwork(
        file: const DriveFile(
          id: 'golden',
          name: 'golden.mp4',
          parentId: 'root',
          relPath: 'golden.mp4',
          inMyDrive: true,
          mimeType: 'video/mp4',
          size: 1024,
          modifiedTime: '2026-01-01T00:00:00.000Z',
          durationMs: 60000,
          width: 1920,
          height: 1080,
          thumbStatus: 'ready',
          lastOpened: 0,
        ),
        palette: DriveGlassPalette.of(context),
        compact: true,
      ),
    );
  });
}
