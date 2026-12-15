import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/platform/rclone_rc_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('a malformed byte in an rc reply does not fail the call', () async {
    final tmp = Directory.systemTemp.createTempSync('dg_rc_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final socketPath = p.join(tmp.path, 'rc.sock');
    final server = await ServerSocket.bind(
      InternetAddress(socketPath, type: InternetAddressType.unix),
      0,
    );
    addTearDown(server.close);
    final client = RcloneRcClient(socketPath);
    addTearDown(client.close);
    final subscriptions = <StreamSubscription<Object?>>[];
    addTearDown(() async {
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    });
    subscriptions.add(
      server.listen((socket) {
        subscriptions.add(socket.listen((_) {}));
        // 0xFF inside the JSON string is not valid UTF-8.
        socket.add(<int>[
          ...utf8.encode(
            'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n'
            'Connection: close\r\n\r\n{"v":12,"note":"',
          ),
          0xFF,
          ...utf8.encode('"}'),
        ]);
        unawaited(socket.close());
      }),
    );

    final reply = await client.call('core/version');
    expect(reply['v'], 12);
    expect(reply['note'], '\uFFFD');
  });
}
