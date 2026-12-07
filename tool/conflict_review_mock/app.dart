import 'dart:async';

import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/conflict_review.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'fixtures.dart';

/// The app's real review screen on made-up conflicts.
GoRouter createMockRouter(
  HostPlatformBridge hostBridge, {
  String initialLocation = '/',
}) => GoRouter(
  initialLocation: initialLocation,
  routes: [
    GoRoute(
      path: '/',
      builder: (_, _) => const _ScenarioPage(),
      routes: [
        for (final scenario in Scenario.values)
          GoRoute(
            path: scenario.name,
            builder: (context, _) => Scaffold(
              backgroundColor: Theme.of(context).colorScheme.surface,
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(GlassSpace.xl),
                  child: ConflictReview(
                    hostBridge: hostBridge,
                    conflicts: scenario.conflicts,
                    onCancel: () => context.pop(),
                    onResolve: (answers) => context.pop(answers),
                    onOpen: (_, {required existing}) {},
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  ],
);

class const ConflictReviewMockApp({
  super.key,
  required final GoRouter router,
  final ThemeMode themeMode = ThemeMode.system,
}) extends StatelessWidget {
  static const _accent = Color(0xFF007AFF);

  @override
  Widget build(BuildContext context) => MaterialApp.router(
    title: 'Conflict review mock',
    debugShowCheckedModeBanner: false,
    themeMode: themeMode,
    theme: DriveGlassTheme.build(
      brightness: Brightness.light,
      accentColor: _accent,
    ),
    darkTheme: DriveGlassTheme.build(
      brightness: Brightness.dark,
      accentColor: _accent,
    ),
    routerConfig: router,
  );
}

class const _ScenarioPage() extends StatefulWidget {
  @override
  State<_ScenarioPage> createState() => _ScenarioPageState();
}

class _ScenarioPageState extends State<_ScenarioPage> {
  String _result = 'Nothing here touches Drive.';

  Future<void> _open(Scenario scenario) async {
    final answers = await context.push<Map<String, ConflictAction>>(
      '/${scenario.name}',
    );
    if (!mounted) return;
    setState(
      () => _result = answers == null
          ? 'Cancelled'
          : 'Would apply: ${summarizeConflictActions(answers.values)}',
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Theme.of(context).colorScheme.surface,
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: GlassSpace.sm,
        children: [
          for (final scenario in Scenario.values)
            GlassPill(
              label: scenario.label,
              action: true,
              onTap: () => unawaited(_open(scenario)),
            ),
          Text(
            _result,
            style: GlassText.callout(
              color: DriveGlassPalette.of(context).textSecondary,
            ),
          ),
        ],
      ),
    ),
  );
}
