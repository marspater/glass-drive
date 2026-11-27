import 'package:drive_glass/core/platform/network_path.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

const _wifi = '''
Network information

IPv4 network interface information
     en0 : flags      : 0x5 (IPv4,DNS)
           address    : 192.168.1.23
           reach      : 0x00000002 (Reachable)

   REACH : flags 0x00000002 (Reachable)

IPv6 network interface information
   No IPv6 states found


   REACH : flags 0x00000000 (Not Reachable)

Network interfaces: en0
''';

const _vpn = '''
Network information

IPv4 network interface information
   utun4 : flags      : 0x5 (IPv4,DNS)
           VPN server : 203.0.113.7
           address    : 10.8.0.2
           reach      : 0x00000003 (Reachable,Transient Connection)
     en0 : flags      : 0x5 (IPv4,DNS)
           address    : 192.168.1.23
           reach      : 0x00000002 (Reachable)

   REACH : flags 0x00000003 (Reachable,Transient Connection)

IPv6 network interface information
   No IPv6 states found


   REACH : flags 0x00000000 (Not Reachable)

Network interfaces: utun4 en0
''';

const _none = '''
Network information

IPv4 network interface information
   No IPv4 states found


   REACH : flags 0x00000000 (Not Reachable)

IPv6 network interface information
   No IPv6 states found


   REACH : flags 0x00000000 (Not Reachable)

Network interfaces:
''';

void main() {
  test('scutil --nwi samples parse to reachability and interfaces', () {
    final wifi = parseScutilNwi(_wifi)!;
    expect(wifi.reachable, isTrue);
    expect(wifi.interfaces, ['en0']);
    expect(hasVpn(wifi), isFalse);
    final vpn = parseScutilNwi(_vpn)!;
    expect(vpn.reachable, isTrue);
    expect(vpn.interfaces, ['utun4', 'en0']);
    expect(hasVpn(vpn), isTrue);
    final none = parseScutilNwi(_none)!;
    expect(none.reachable, isFalse);
    expect(none.interfaces, isEmpty);
    expect(parseScutilNwi('scutil: command not found'), isNull);
  });

  test('the source emits only changes and nothing when scutil fails', () {
    fakeAsync((async) {
      final outputs = [_wifi, _wifi, 'boom', _vpn, _vpn, _wifi];
      var i = 0;
      final source = NetworkPathSource(
        readNwi: () async {
          final o = outputs[i++ % outputs.length];
          if (o == 'boom') throw StateError('scutil failed');
          return o;
        },
      );
      final seen = <List<String>>[];
      source.paths.listen((p) => seen.add(p.interfaces));
      source.start();
      async.elapse(const Duration(seconds: 25)); // 6 polls
      expect(seen, [
        ['en0'],
        ['utun4', 'en0'],
        ['en0'],
      ]);
      source.dispose();
    });
  });
}
