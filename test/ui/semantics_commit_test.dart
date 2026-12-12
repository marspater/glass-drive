import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../pinned_sdk.dart';
import 'fakes.dart';
import 'semantics_commit_check.dart';

SemanticsCommitNode _node(
  List<int> children, {
  String value = '',
  bool lockedTextField = false,
}) => (
  label: '',
  children: children,
  traversalParent: -1,
  value: value,
  lockedTextField: lockedTextField,
);

/// 0 > [1 > 3 > 4], 2 — the shape a move has to carry across.
final Map<int, SemanticsCommitNode> _nestedTree = <int, SemanticsCommitNode>{
  0: _node(<int>[1, 2]),
  1: _node(<int>[3]),
  2: _node(<int>[]),
  3: _node(<int>[4]),
  4: _node(<int>[]),
};

/// The same tree with node 3 moved under node 2.
final Map<int, SemanticsCommitNode> _movedNestedTree =
    <int, SemanticsCommitNode>{
      1: _node(<int>[]),
      2: _node(<int>[3]),
      3: _node(<int>[4]),
      4: _node(<int>[]),
    };

void main() {
  requireFrameworkWithAccessibilityFix();
  final binding = SemanticsCommitCheckBinding.ensureInitialized();

  group('SemanticsCommitLedger', () {
    late SemanticsCommitLedger ledger;

    setUp(() => ledger = SemanticsCommitLedger()..startSession());

    test('accepts a full tree and a move that resends the moved child', () {
      ledger
        ..replay(<int, SemanticsCommitNode>{
          0: _node(<int>[1, 2]),
          1: _node(<int>[3]),
          2: _node(<int>[]),
          3: _node(<int>[]),
        })
        ..replay(<int, SemanticsCommitNode>{
          1: _node(<int>[]),
          2: _node(<int>[3]),
          3: _node(<int>[]),
        });

      expect(ledger.violations, isEmpty);
      expect(ledger.commits, 2);
    });

    test('flags a node that no parent claims', () {
      ledger.replay(<int, SemanticsCommitNode>{
        0: _node(<int>[1]),
        1: _node(<int>[]),
        5: _node(<int>[]),
      });

      expect(ledger.violations, <String>[
        'commit 1: node 5 is sent but unclaimed',
      ]);
    });

    test('flags a child that is neither sent nor in the tree', () {
      ledger.replay(<int, SemanticsCommitNode>{
        0: _node(<int>[1]),
      });

      expect(ledger.violations, <String>[
        'commit 1: node 0 claims 1, which is neither sent nor in the tree',
      ]);
    });

    test('flags a child moved to a new parent without being resent', () {
      ledger
        ..replay(<int, SemanticsCommitNode>{
          0: _node(<int>[1, 2]),
          1: _node(<int>[3]),
          2: _node(<int>[]),
          3: _node(<int>[]),
        })
        ..replay(<int, SemanticsCommitNode>{
          1: _node(<int>[]),
          2: _node(<int>[3]),
        });

      expect(ledger.violations, <String>[
        'commit 2: node 3 moved from node 1 to node 2 without being sent',
      ]);
    });

    test('flags a moved subtree whose descendants are not resent', () {
      ledger
        ..replay(_nestedTree)
        ..replay(Map<int, SemanticsCommitNode>.of(_movedNestedTree)..remove(4));

      expect(ledger.violations, <String>[
        'commit 2: node 3 claims 4, which is neither sent nor in the tree',
      ]);
    });

    test('accepts a moved subtree that resends its descendants', () {
      ledger
        ..replay(_nestedTree)
        ..replay(_movedNestedTree);

      expect(ledger.violations, isEmpty);
    });

    test('flags a read-only text field whose value changes', () {
      ledger
        ..replay(<int, SemanticsCommitNode>{
          0: _node(<int>[1]),
          1: _node(<int>[], value: 'a.mov', lockedTextField: true),
        })
        ..replay(<int, SemanticsCommitNode>{
          1: _node(<int>[], value: 'b.mov', lockedTextField: true),
        });

      expect(ledger.violations, <String>[
        'commit 2: node 1 is a read-only or disabled text field whose value '
            'changed',
      ]);
    });

    test('accepts an editable text field whose value changes', () {
      ledger
        ..replay(<int, SemanticsCommitNode>{
          0: _node(<int>[1]),
          1: _node(<int>[], value: 'a'),
        })
        ..replay(<int, SemanticsCommitNode>{1: _node(<int>[], value: 'ab')});

      expect(ledger.violations, isEmpty);
    });

    test('flags a child claimed by two parents', () {
      ledger.replay(<int, SemanticsCommitNode>{
        0: _node(<int>[1, 2]),
        1: _node(<int>[3]),
        2: _node(<int>[3]),
        3: _node(<int>[]),
      });

      expect(
        ledger.violations.single,
        startsWith('commit 1: node 3 claimed by both'),
      );
    });
  });

  group('Shell semantics commits after an AX client attaches', () {
    late GalleryController controller;
    late FakeMountController mount;

    Future<void> pumpShell(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final library = FakeDriveLibraryService();
      final host = FakeHostPlatformBridge();
      final centre = TaskCentre(runners: const []);
      controller = GalleryController(
        libraryService: library,
        hostBridge: host,
        mountController: mount = FakeMountController(),
        taskCentre: centre,
        createFileServices: () => (
          ops: FakeFileOps(),
          uploads: FakeUploads(),
          drive: FakeShareDrive(),
        ),
        chooseUploadItems: () async => <String>[],
      );
      addTearDown(() async {
        controller.dispose();
        centre.dispose();
        await library.dispose();
        await host.dispose();
      });
      unawaited(controller.initialize());
      await tester.pumpWidget(
        MaterialApp(
          theme: DriveGlassTheme.build(
            brightness: Brightness.dark,
            accentColor: const Color(0xFF007AFF),
          ),
          home: ListenableBuilder(
            listenable: controller,
            builder: (context, _) =>
                DriveGlassShell(controller: controller, hostBridge: host),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// Turns semantics on in a running window, as AppKit does when an
    /// assistive client sets AXEnhancedUserInterface, and checks the first
    /// full commit the fresh engine bridge receives before running [body].
    /// The handle is disposed even when a check fails, so one failure does
    /// not leave semantics on for the next test.
    Future<void> withAssistiveClient(
      WidgetTester tester,
      Future<void> Function() body,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        binding.ledger.startSession();
        await tester.pump();
        expect(binding.ledger.commits, 1);
        expect(binding.ledger.violations, isEmpty, reason: 'first commit');
        await body();
      } finally {
        handle.dispose();
      }
    }

    Future<void> expectValidCommits(
      String step,
      Future<void> Function() act,
    ) async {
      binding.ledger.clearViolations();
      await act();
      expect(binding.ledger.violations, isEmpty, reason: step);
    }

    testWidgets(
      'the toolbar thumbnail slider keeps its value-indicator graft claimed',
      semanticsEnabled: false,
      (tester) async {
        await pumpShell(tester);
        await withAssistiveClient(tester, () async {
          final container = tester.getSemantics(
            find.byKey(const Key('toolbar_size_slider')),
          );
          expect(container.label, isNotEmpty);
          final sliders = <SemanticsNode>[];
          bool collect(SemanticsNode node) {
            if (node.getSemanticsData().flagsCollection.isSlider) {
              sliders.add(node);
            }
            node.visitChildren(collect);
            return true;
          }

          container.visitChildren(collect);
          expect(sliders, isNotEmpty);
          expect(
            sliders.where(
              (semantics) => semantics.value.startsWith(
                '${controller.browser.cardMinWidth.value.round()} ',
              ),
            ),
            isNotEmpty,
          );

          await expectValidCommits('resize thumbnails', () async {
            controller.setCardMinWidth(
              controller.browser.cardMinWidth.value + 10,
            );
            await tester.pumpAndSettle();
          });
          await expectValidCommits('drop the slider below 540 pt', () async {
            tester.view.physicalSize = const Size(520, 900);
            await tester.pumpAndSettle();
          });
          await expectValidCommits('bring the slider back', () async {
            tester.view.physicalSize = const Size(1440, 900);
            await tester.pumpAndSettle();
          });
        });
      },
    );

    testWidgets(
      'opening and closing the search popover, a modal and a menu',
      semanticsEnabled: false,
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      (tester) async {
        await pumpShell(tester);
        await withAssistiveClient(tester, () async {
          await expectValidCommits('open search popover', () async {
            await tester.tap(find.byKey(const Key('toolbar_search_field')));
            await tester.pumpAndSettle();
          });
          await expectValidCommits('close search popover', () async {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pumpAndSettle();
          });
          await expectValidCommits('open settings over the toolbar', () async {
            controller.openSettings();
            await tester.pump();
            await tester.pumpAndSettle();
          });
          await expectValidCommits('close settings', () async {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pumpAndSettle();
          });
          await expectValidCommits('open sort menu', () async {
            await tester.tap(find.byKey(const Key('toolbar_sort_button')));
            await tester.pumpAndSettle();
          });
          await expectValidCommits('close sort menu', () async {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pumpAndSettle();
          });
        });
      },
    );

    testWidgets(
      'every tooltip in the window opens and closes with valid commits',
      semanticsEnabled: false,
      (tester) async {
        await pumpShell(tester);
        await withAssistiveClient(tester, () async {
          final tooltips = tester.stateList<TooltipState>(find.byType(Tooltip));
          expect(tooltips, isNotEmpty);
          for (final tooltip in tooltips) {
            if (!tooltip.mounted) continue;
            final message = tooltip.widget.message;
            await expectValidCommits('show "$message"', () async {
              expect(tooltip.ensureTooltipVisible(), isTrue, reason: message);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 300));
            });
            await expectValidCommits('hide "$message"', () async {
              Tooltip.dismissAllToolTips();
              await tester.pump(const Duration(milliseconds: 300));
              await tester.pumpAndSettle();
            });
          }
        });
      },
    );

    testWidgets(
      'selectable text that changes under an attached client stays static text',
      semanticsEnabled: false,
      (tester) async {
        await pumpShell(tester);
        await withAssistiveClient(tester, () async {
          final [first, second, ...] = FakeDriveLibraryService.sampleVideos;
          await expectValidCommits('inspect the first file', () async {
            controller.openInspector(first);
            await tester.pumpAndSettle();
          });
          expect(find.byKey(const Key('details_name')), findsOneWidget);
          await expectValidCommits('inspect the second file', () async {
            controller.openInspector(second);
            await tester.pumpAndSettle();
          });
          expect(
            tester.getSemantics(find.byKey(const Key('details_name'))),
            isSemantics(label: second.name, isTextField: false),
          );

          await expectValidCommits('open the diagnostics logs', () async {
            controller.openSettings();
            await tester.pumpAndSettle();
            await tester.tap(
              find.descendant(
                of: find.byKey(const Key('settings_tab_bar')),
                matching: find.text('Diagnostics'),
              ),
            );
            await tester.pumpAndSettle();
          });
          expect(find.byKey(const Key('settings_mount_logs')), findsOneWidget);
          await expectValidCommits('refresh the mount logs', () async {
            mount.status = MountStatus(
              mounted: mount.status.mounted,
              mountDir: mount.status.mountDir,
              mountHost: mount.status.mountHost,
              vfsCacheBytes: mount.status.vfsCacheBytes,
              vfsCachePolicy: mount.status.vfsCachePolicy,
              launchAgentLoaded: mount.status.launchAgentLoaded,
              recentLogTail: 'NOTICE: remounted',
            );
            await controller.refreshRecentMountLogs();
            await tester.pumpAndSettle();
          });
          expect(find.text('NOTICE: remounted'), findsOneWidget);
        });
      },
    );
  });
}
