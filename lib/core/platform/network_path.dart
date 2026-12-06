import 'dart:async';
import 'dart:io';

/// The Mac's network path: whether any route is reachable, and its interfaces
/// (`utun*` means a VPN tunnel is up).
typedef NetworkPath = ({bool reachable, List<String> interfaces});

bool hasVpn(NetworkPath p) => p.interfaces.any((i) => i.startsWith('utun'));

final _reach = RegExp(r'REACH\s*:\s*flags\s+0x([0-9a-fA-F]+)');
final _interfaces = RegExp(r'^Network interfaces:(.*)$', multiLine: true);

/// Parses `scutil --nwi`; null when the output has neither a REACH nor an
/// interfaces line.
NetworkPath? parseScutilNwi(String output) {
  final reach = _reach.allMatches(output).toList();
  final ifs = _interfaces.firstMatch(output);
  if (reach.isEmpty && ifs == null) return null;
  return (
    // Bit 0x2 is kSCNetworkReachabilityFlagsReachable, IPv4 or IPv6.
    reachable: reach.any((m) => int.parse(m[1]!, radix: 16) & 0x2 != 0),
    interfaces: (ifs?[1] ?? '').trim().split(RegExp(r'\s+'))
      ..removeWhere((s) => s.isEmpty),
  );
}

/// Polls `scutil --nwi` every [interval] (and on [pollNow]) and emits the path
/// when it changes. Emits nothing under `flutter test` or when scutil fails.
class NetworkPathSource {
  NetworkPathSource({
    Future<String> Function()? readNwi,
    this.interval = const Duration(seconds: 5),
  }) : _read = readNwi ?? _runScutil;

  final Future<String> Function() _read;
  final Duration interval;
  final _out = StreamController<NetworkPath>.broadcast();
  Timer? _timer;
  String? _lastKey;
  bool _started = false;
  bool _disposed = false;
  bool _windowActive = true;

  Stream<NetworkPath> get paths => _out.stream;

  void start() {
    if (_readIsReal && Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    _started = true;
    _timer?.cancel();
    _timer = null;
    if (_windowActive) {
      _startTimerAndPoll();
    }
  }

  /// Gates periodic polling on window activity.
  ///
  /// When [active] becomes `false`, periodic polling is paused. When [active]
  /// becomes `true` after having started, polling resumes with an immediate
  /// refresh.
  void setWindowActive(bool active) {
    if (_windowActive == active) return;
    _windowActive = active;
    if (!_started || _disposed) return;
    if (!active) {
      _timer?.cancel();
      _timer = null;
    } else {
      _startTimerAndPoll();
    }
  }

  void _startTimerAndPoll() {
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => pollNow());
    pollNow();
  }

  bool get _readIsReal => identical(_read, _runScutil);

  void pollNow() => unawaited(_poll());

  Future<void> _poll() async {
    final String out;
    try {
      out = await _read();
    } on Object {
      return; // scutil missing or failed: keep the last known path.
    }
    final p = parseScutilNwi(out);
    if (p == null || !_started || _disposed || _out.isClosed) return;
    // Lists are not ==, so compare by value.
    final key = '${p.reachable} ${p.interfaces.join(' ')}';
    if (key == _lastKey) return;
    _lastKey = key;
    _out.add(p);
  }

  void dispose() {
    _disposed = true;
    _started = false;
    _timer?.cancel();
    _timer = null;
    unawaited(_out.close());
  }

  static Future<String> _runScutil() async =>
      (await Process.run('/usr/sbin/scutil', ['--nwi'])).stdout as String;
}
