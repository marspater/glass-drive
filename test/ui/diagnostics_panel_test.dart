import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/network_path.dart';
import 'package:drive_glass/data/network_watch.dart';
import 'package:drive_glass/core/platform/rclone_rc_client.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/rclone_config.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/diagnostics_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  test('U-13: a log tail that starts mid-character still exports', () async {
    final dir = Directory.systemTemp.createTempSync('logtail');
    addTearDown(() => dir.deleteSync(recursive: true));
    final log = File('${dir.path}/app.log')
      // 2-byte characters plus one ASCII byte: the 256 KB tail starts mid-pair.
      ..writeAsStringSync('${'é' * (140 * 1024)}a');
    final tail = await readLogTail(log.path);
    expect(tail, isNotEmpty);
    expect(tail, endsWith('éa'));
  });

  test('report redacts tokens and replaces home with ~', () {
    final out = buildDiagnosticsReport(
      summary: {'lastError': 'Authorization: Bearer ya29.abcDEF-123'},
      appLog: 'opened /Users/me/Movies/a.mp4',
      mountLog: 'token = {"access_token":"ya29.secret","refresh_token":"1//x"}',
      home: '/Users/me',
    );
    expect(out, isNot(contains('ya29')));
    expect(out, isNot(contains('1//x')));
    expect(out, contains('[redacted]'));
    expect(out, contains('~/Movies/a.mp4'));
    expect(out, isNot(contains('/Users/me')));
  });

  test(
    'the app hands rc, the watch and the token manager to Diagnostics; '
    'a refresh before the token manager exists fails, never passes',
    () async {
      final rc = FakeRcClient();
      GoogleTokenManager? tokens;
      final src = buildDiagnosticsSource(rc: rc, tokens: () => tokens);
      expect(src.rc, same(rc));
      expect(src.watch, isNull);
      await expectLater(src.refreshToken!(), throwsStateError);
      tokens = GoogleTokenManager(rcloneConfPath: '/nonexistent/rclone.conf');
      // Now it really calls the manager, which fails on the missing conf.
      await expectLater(
        src.refreshToken!(),
        throwsA(
          isNot(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('not loaded'),
            ),
          ),
        ),
      );
      rc.close();
    },
  );

  group('panel', () {
    late FakeRcClient rc;
    late GalleryController c;
    late StreamController<NetworkPath> paths;
    late Directory tmp;
    late NetworkWatch watch;
    late File conf;
    var refreshOk = true;

    setUp(() => refreshOk = true);

    Future<void> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      tmp = Directory.systemTemp.createTempSync('diag');
      addTearDown(() => tmp.deleteSync(recursive: true));
      rc = FakeRcClient()
        ..replies['core/version'] = {
          'version': 'v1.76.0',
          'os': 'darwin',
          'arch': 'arm64',
        }
        ..replies['vfs/stats'] = {
          'diskCache': {'uploadsInProgress': 1, 'uploadsQueued': 2},
        }
        ..replies['core/stats'] = {'errors': 3, 'lastError': 'boom'};
      paths = StreamController<NetworkPath>.broadcast();
      final tasks = TaskCentre(runners: const []);
      watch = NetworkWatch(
        paths: paths.stream,
        probe: () async {},
        tasks: tasks,
        progressOf: (_) => null,
      );
      addTearDown(() {
        watch.dispose();
        unawaited(paths.close());
      });
      conf = File('${tmp.path}/rclone.conf')..writeAsStringSync('x');
      Process.runSync('chmod', ['644', conf.path]);
      final mount = FakeMountController(
        initialSettings: RcloneBackendSettings.defaults().copyWith(
          rcloneConfigPath: conf.path,
        ),
      );
      final host = FakeHostPlatformBridge();
      addTearDown(host.dispose);
      c = GalleryController(
        libraryService: FakeDriveLibraryService(),
        hostBridge: host,
        mountController: mount,
        taskCentre: tasks,
        transfers: TransferRunner(rc: rc),
      );
      addTearDown(c.dispose);
      c.diagnostics = DiagnosticsSource(
        rc: rc,
        watch: watch,
        refreshToken: () async {
          if (!refreshOk) throw StateError('invalid_grant');
        },
      );
      await c.app.loadBackendSettings();
      await c.app.refreshMountStatus();
      await tester.pumpWidget(
        MaterialApp(
          theme: DriveGlassTheme.build(
            brightness: Brightness.dark,
            accentColor: const Color(0xFF007AFF),
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: DiagnosticsPanel(
                controller: c,
                palette: DriveGlassPalette.dark(const Color(0xFF007AFF)),
                readAppLog: () async => 'app ya29.leaked /Users/me/x',
                exportDir: tmp.path,
                home: '/Users/me',
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
    }

    int aboutCalls() =>
        rc.calls.where((e) => e.$1 == 'operations/about').length;

    testWidgets('U-18: a second Refresh while one runs is ignored', (
      tester,
    ) async {
      await pump(tester);
      int versionCalls() =>
          rc.calls.where((e) => e.$1 == 'core/version').length;
      final before = versionCalls();
      rc.callGate = Completer<void>();
      await tester.tap(find.byKey(const Key('diagnostics_refresh')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('diagnostics_refresh')));
      await tester.pump();
      rc.callGate!.complete();
      await tester.pumpAndSettle();
      expect(versionCalls(), before + 1);
      expect(c.toasts.last.message, 'Mount health refreshed');
      await tester.pump(const Duration(seconds: 5)); // toast timer
    });

    test('values are toned: healthy green, failures red, unknown amber', () {
      expect(diagnosticTone('mounted', true), DiagnosticTone.good);
      expect(diagnosticTone('reachable', false), DiagnosticTone.bad);
      expect(diagnosticTone('watch', 'online'), DiagnosticTone.good);
      expect(
        diagnosticTone('core/stats', 'errors 0, last error none'),
        DiagnosticTone.good,
      );
      expect(
        diagnosticTone('core/stats', 'errors 3, last error boom'),
        DiagnosticTone.bad,
      );
      expect(
        diagnosticTone(
          'core/stats',
          "errors 2, last error couldn't list directory: context canceled",
        ),
        DiagnosticTone.warn,
      );
      expect(
        diagnosticTone(
          'core/stats',
          'errors 2 (fatal), last error x: context canceled',
        ),
        DiagnosticTone.bad,
      );
      expect(diagnosticTone('tokenRefresh', 'failed'), DiagnosticTone.bad);
      expect(diagnosticTone('status', 'testing…'), DiagnosticTone.warn);
      expect(diagnosticTone('interfaces', '[en0]'), DiagnosticTone.neutral);
    });

    testWidgets('shows mount health and network; remote is tested on open', (
      tester,
    ) async {
      await pump(tester);
      paths.add((reachable: true, interfaces: ['utun4', 'en0']));
      await tester.pumpAndSettle();
      expect(find.textContaining('vpn: true'), findsOneWidget);
      expect(find.textContaining('v1.76.0'), findsOneWidget);
      expect(
        find.textContaining('uploads in progress 1, queued 2'),
        findsOneWidget,
      );
      expect(find.textContaining('errors 3, last error boom'), findsOneWidget);
      expect(aboutCalls(), 3);
      expect(find.textContaining('not tested'), findsNothing);
      // Once under Network, once under Remote.
      expect(find.textContaining('reachable: true'), findsNWidgets(2));
      expect(find.textContaining('tokenRefresh: ok'), findsOneWidget);
    });

    testWidgets('Test remote runs 3 about calls and refreshes the token', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('diagnostics_test_remote')));
      await tester.pumpAndSettle();
      expect(aboutCalls(), 6); // three on open, three on the button
      expect(find.textContaining('reachable: true'), findsOneWidget);
      expect(find.textContaining('tokenRefresh: ok'), findsOneWidget);
    });

    testWidgets('failed remote test reports the failure class, not text', (
      tester,
    ) async {
      await pump(tester);
      rc.failWith = RcException(0, 'dial tcp x: i/o timeout');
      refreshOk = false;
      await tester.tap(find.byKey(const Key('diagnostics_test_remote')));
      await tester.pumpAndSettle();
      expect(find.textContaining('failure: transport'), findsOneWidget);
      refreshOk = true;
    });

    testWidgets('export writes one redacted file to the chosen folder', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('diagnostics_export')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Drive file and folder names stay in'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('diagnostics_export_confirm')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pumpAndSettle();
      final files = tmp.listSync();
      final out = files.where((f) => f.path.endsWith('.txt')).toList();
      expect(out, hasLength(1));
      final text = File(out.single.path).readAsStringSync();
      expect(text, contains('app [redacted] ~/x'));
      expect(text, contains('== Mount log =='));
      expect(text, isNot(contains('ya29')));
      expect(text, isNot(contains('/Users/me')));
    });

    testWidgets('conf mode other than 600 warns and is never changed', (
      tester,
    ) async {
      await pump(tester);
      expect(find.textContaining('not mode 600'), findsOneWidget);
      expect(
        find.textContaining(
          'readable by other accounts on this Mac (mode 644)',
        ),
        findsOneWidget,
      );
      expect(conf.statSync().mode & 0x1ff, 420); // 0644
    });
  });
}
