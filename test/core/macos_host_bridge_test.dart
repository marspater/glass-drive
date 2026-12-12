import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/core/platform/macos_host_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('drive_glass/host_bridge');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late Future<Object?> Function(MethodCall call) reply;
  const a11yChannel = EventChannel('drive_glass/accessibility');

  setUp(() {
    MacosHostBridge.debugForceNativePlatformViews = true;
    // Every bridge subscribes on construction; the host side must exist so
    // dispose can cancel. Kept installed: the bridge cancels after tearDown.
    messenger.setMockStreamHandler(
      a11yChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    calls.clear();
    reply = (_) async => null;
    messenger.setMockMethodCallHandler(channel, (call) {
      calls.add(call);
      return reply(call);
    });
  });

  tearDown(() {
    MacosHostBridge.debugForceNativePlatformViews = false;
    messenger.setMockMethodCallHandler(channel, null);
  });

  group('accessibility', () {
    test('follows the host event channel', () async {
      late MockStreamHandlerEventSink sink;
      messenger.setMockStreamHandler(
        a11yChannel,
        MockStreamHandler.inline(
          onListen: (_, events) {
            sink = events;
            events.success(<String, bool>{
              'increaseContrast': true,
              'reduceMotion': false,
              'reduceTransparency': false,
              'differentiateWithoutColor': false,
            });
          },
        ),
      );
      final bridge = MacosHostBridge();
      addTearDown(bridge.dispose);
      await pumpEventQueue();
      expect(
        bridge.accessibility.value,
        const HostAccessibility(increaseContrast: true),
      );

      sink.success(<String, bool>{
        'increaseContrast': false,
        'reduceMotion': true,
        'reduceTransparency': true,
        'differentiateWithoutColor': false,
      });
      await pumpEventQueue();
      expect(
        bridge.accessibility.value,
        const HostAccessibility(reduceMotion: true, reduceTransparency: true),
      );

      sink.success('not a map');
      await pumpEventQueue();
      expect(
        bridge.accessibility.value,
        const HostAccessibility(reduceMotion: true, reduceTransparency: true),
      );
    });

    test('a stream error leaves the last value in place', () async {
      messenger.setMockStreamHandler(
        a11yChannel,
        MockStreamHandler.inline(
          onListen: (_, events) => events.error(code: 'boom'),
        ),
      );
      final bridge = MacosHostBridge();
      addTearDown(bridge.dispose);
      await pumpEventQueue();
      expect(bridge.accessibility.value, HostAccessibility.none);
    });

    test('stays at none without the native host', () async {
      MacosHostBridge.debugForceNativePlatformViews = false;
      final bridge = MacosHostBridge();
      addTearDown(bridge.dispose);
      await pumpEventQueue();
      expect(bridge.accessibility.value, HostAccessibility.none);
    });
  });

  group('getOpenWithAppsForExtension', () {
    test('strips the dot and drops apps without a path', () async {
      reply = (_) async => <Object?>[
        <Object?, Object?>{
          'name': 'IINA',
          'path': '/Applications/IINA.app',
          'bundleId': 'com.colliderli.iina',
          'isDefault': true,
        },
        <Object?, Object?>{'name': 'Ghost', 'path': ''},
        'not a map',
      ];
      final apps = await MacosHostBridge().getOpenWithAppsForExtension('.mp4');
      expect(calls.single.arguments, <String, dynamic>{'extension': 'mp4'});
      expect(apps.map((a) => a.name), <String>['IINA']);
      expect(apps.single.isDefault, isTrue);
    });

    test('blank extension skips the channel', () async {
      expect(
        await MacosHostBridge().getOpenWithAppsForExtension(' . '),
        isEmpty,
      );
      expect(await MacosHostBridge().getOpenWithAppsForExtension(''), isEmpty);
      expect(calls, isEmpty);
    });

    test('null reply and platform errors yield no apps', () async {
      expect(
        await MacosHostBridge().getOpenWithAppsForExtension('mov'),
        isEmpty,
      );
      reply = (_) async => throw PlatformException(code: 'boom');
      expect(
        await MacosHostBridge().getOpenWithAppsForExtension('mov'),
        isEmpty,
      );
    });

    test('returns nothing without the native host', () async {
      MacosHostBridge.debugForceNativePlatformViews = false;
      expect(
        await MacosHostBridge().getOpenWithAppsForExtension('mp4'),
        isEmpty,
      );
      expect(calls, isEmpty);
    });
  });

  test('openWithApp forwards alreadyVerified only when set', () async {
    reply = (_) async => true;
    final bridge = MacosHostBridge();
    expect(
      await bridge.openWithApp('/v/a.mp4', '/A.app', alreadyVerified: true),
      isTrue,
    );
    expect(await bridge.openWithApp('/v/a.mp4', '/A.app'), isTrue);
    expect(calls[0].arguments, containsPair('alreadyVerified', true));
    expect((calls[1].arguments as Map).containsKey('alreadyVerified'), isFalse);
    reply = (_) async => throw PlatformException(code: 'boom');
    expect(await bridge.openWithApp('/v/a.mp4', '/A.app'), isFalse);
  });

  test('openInPlayer forwards alreadyVerified and the player path', () async {
    reply = (_) async => true;
    final bridge = MacosHostBridge();
    expect(
      await bridge.openInPlayer(
        '/v/a.mp4',
        playerAppPath: '/IINA.app',
        alreadyVerified: true,
      ),
      isTrue,
    );
    expect(calls.single.arguments, <String, dynamic>{
      'filePath': '/v/a.mp4',
      'playerAppPath': '/IINA.app',
      'alreadyVerified': true,
    });
    reply = (_) async => throw PlatformException(code: 'boom');
    expect(await bridge.openInPlayer('/v/a.mp4'), isFalse);
  });

  test('dropped files carry the copy or move operation', () async {
    final bridge = MacosHostBridge();
    addTearDown(bridge.dispose);
    final events = <DroppedFilesEvent>[];
    bridge.droppedFilesEvents.listen(events.add);

    Future<void> drop(Object? arguments) => messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('onFilesDropped', arguments)),
      (_) {},
    );
    await drop(<String, Object>{
      'filePaths': <String>['/a', ' '],
      'operation': 'move',
    });
    await drop(<String, Object>{
      'filePaths': <String>['/b'],
      'operation': 'copy',
    });
    await drop(<String, Object>{
      'filePaths': <String>['/c'],
    });
    await drop(<String>['/d']);
    await drop('nonsense');
    await pumpEventQueue();

    expect(events, const <DroppedFilesEvent>[
      DroppedFilesEvent(
        filePaths: <String>['/a'],
        operation: DropOperation.move,
      ),
      DroppedFilesEvent(
        filePaths: <String>['/b'],
        operation: DropOperation.copy,
      ),
      DroppedFilesEvent(
        filePaths: <String>['/c'],
        operation: DropOperation.copy,
      ),
      DroppedFilesEvent(
        filePaths: <String>['/d'],
        operation: DropOperation.copy,
      ),
    ]);
    expect(events.map((e) => e.isMove), <bool>[true, false, false, false]);
    expect(events.toSet(), hasLength(4));
  });

  test('closeWindow calls the host and ignores its errors', () async {
    final bridge = MacosHostBridge();
    addTearDown(bridge.dispose);
    await bridge.closeWindow();
    expect(calls.single.method, 'closeWindow');
    reply = (_) async => throw PlatformException(code: 'boom');
    await bridge.closeWindow();
  });

  test('atomicWriteBytes forwards its arguments and fails closed', () async {
    final bridge = MacosHostBridge();
    addTearDown(bridge.dispose);
    final bytes = Uint8List.fromList(<int>[1, 2]);
    Future<bool> write(String dest) =>
        bridge.atomicWriteBytes(destinationPath: dest, bytes: bytes);

    reply = (_) async => true;
    expect(await write('/dst'), isTrue);
    expect(calls.last.arguments, <String, Object>{
      'destinationPath': '/dst',
      'bytes': bytes,
      'trashExisting': false,
    });
    expect(await write(''), isFalse);
    expect(calls, hasLength(1), reason: 'an empty path skips the channel');

    reply = (_) async => null;
    expect(await write('/dst'), isFalse);
    reply = (_) async => throw PlatformException(code: 'boom');
    expect(await write('/dst'), isFalse);
  });

  test(
    'recoverableReplace maps each native outcome and fails closed',
    () async {
      final bridge = MacosHostBridge();
      addTearDown(bridge.dispose);
      Future<ReplaceOutcome> replace(String dest) => bridge.recoverableReplace(
        sourcePath: '/src',
        destinationPath: dest,
        moveSource: true,
      );

      reply = (_) async => 'replaced';
      expect(await replace('/dst'), ReplaceOutcome.replaced);
      expect(calls.last.arguments, <String, Object>{
        'sourcePath': '/src',
        'destinationPath': '/dst',
        'moveSource': true,
      });
      // The replacement is in place: a caller must not treat this as a failure.
      reply = (_) async => 'replacedSourceKept';
      expect(await replace('/dst'), ReplaceOutcome.replacedSourceKept);
      expect(await replace(''), ReplaceOutcome.failed);
      expect(calls, hasLength(2), reason: 'an empty path skips the channel');

      for (final Object? unknown in <Object?>['failed', true, null]) {
        reply = (_) async => unknown;
        expect(await replace('/dst'), ReplaceOutcome.failed);
      }
      reply = (_) async => throw PlatformException(code: 'boom');
      expect(await replace('/dst'), ReplaceOutcome.failed);
    },
  );

  test('inspectPathCapabilities maps the reply', () async {
    final bridge = MacosHostBridge();
    addTearDown(bridge.dispose);
    reply = (_) async => <Object?, Object?>{
      'exists': true,
      'isWritable': false,
      'isCaseSensitiveVolume': true,
      'hasCaseOnlyCollision': true,
      'collidingName': 'A.txt',
      'availableBytes': 42,
    };
    const expected = DestinationCapabilities(
      exists: true,
      isWritable: false,
      isCaseSensitiveVolume: true,
      hasCaseOnlyCollision: true,
      collidingName: 'A.txt',
      availableBytes: 42,
    );
    final got = await bridge.inspectPathCapabilities('/dst/a.txt');
    expect(got, expected);
    expect(got.hashCode, expected.hashCode);

    reply = (_) async => null;
    expect((await bridge.inspectPathCapabilities('/dst')).exists, isFalse);
    reply = (_) async => throw PlatformException(code: 'boom');
    expect((await bridge.inspectPathCapabilities('/dst')).exists, isFalse);
  });
}
