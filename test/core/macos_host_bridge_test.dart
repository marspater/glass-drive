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

  setUp(() {
    MacosHostBridge.debugForceNativePlatformViews = true;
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
}
