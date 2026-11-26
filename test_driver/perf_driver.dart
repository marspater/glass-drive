// Host side of the perf benchmarks: saves the report the app sends back to
// build/perf/<timestamp>.json and prints a one-screen summary.
import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver(
  responseDataCallback: (Map<String, dynamic>? data) async {
    if (data == null) return;
    data['revision'] = Platform.environment['GD_PERF_REV'] ?? 'unknown';
    final ts = DateTime.now().toIso8601String().replaceAll(':', '-');
    final file = File('build/perf/${ts.substring(0, 19)}.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(const JsonEncoder.withIndent('  ').convert(data));
    stdout
      ..writeln(formatSummary(data))
      ..writeln('PERF_JSON=${file.path}');
  },
);

String formatSummary(Map<String, dynamic> d) {
  final b = StringBuffer()
    ..writeln(
      '== ${d['name']} @ ${d['revision']} (${d['mode']}) '
      'window ${d['window']} ==',
    )
    ..writeln(
      'scenario     frames  build p50/p90/p99/max       '
      'raster p50/p90/p99/max      >16.7ms',
    );
  String q(Map<String, dynamic> m) =>
      ['p50', 'p90', 'p99', 'max'].map((k) => '${m[k]}').join('/');
  (d['scenarios'] as Map<String, dynamic>).forEach((name, raw) {
    final s = raw as Map<String, dynamic>;
    b.writeln(
      '${name.padRight(12)} ${'${s['frames']}'.padLeft(6)}  '
      '${q(s['build'] as Map<String, dynamic>).padRight(26)}  '
      '${q(s['raster'] as Map<String, dynamic>).padRight(26)}  '
      '${s['over_budget_pct']}%',
    );
  });
  b
    ..writeln('latency ${d['latency_ms']}')
    ..write('memory  ${d['memory_mb']}');
  return b.toString();
}
