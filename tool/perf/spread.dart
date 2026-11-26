// Usage: dart run tool/perf/spread.dart <run1.json> <run2.json> ...
// Prints the median and run-to-run spread ((max-min)/median) of every metric
// and exits 1 when the gate metric (scroll frame p90) spreads more than 10%.
import 'dart:convert';
import 'dart:io';

import '../../integration_test/support/frame_stats.dart';

const String gateMetric = 'scroll.frame.p90';
const double gateMaxSpreadPct = 10;

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: dart run tool/perf/spread.dart <run.json>...');
    exit(64);
  }
  final runs = [
    for (final path in args)
      _flatten(
        jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>,
      ),
  ];
  stdout.writeln(
    '${'metric'.padRight(34)} ${'median'.padLeft(9)} '
    '${'min'.padLeft(9)} ${'max'.padLeft(9)} ${'spread%'.padLeft(8)}',
  );
  for (final key in runs.first.keys) {
    final v = [
      for (final r in runs)
        if (r[key] != null) r[key]!,
    ];
    if (v.length != runs.length) continue;
    v.sort();
    stdout.writeln(
      '${key.padRight(34)} ${_f(median(v))} ${_f(v.first)} '
      '${_f(v.last)} ${spreadPct(v).toStringAsFixed(1).padLeft(8)}',
    );
  }
  final gate = [for (final r in runs) r[gateMetric]!];
  final spread = spreadPct(gate);
  final ok = spread <= gateMaxSpreadPct;
  stdout.writeln(
    'GATE $gateMetric spread ${spread.toStringAsFixed(1)}% '
    '(limit $gateMaxSpreadPct%, ${runs.length} runs): ${ok ? 'PASS' : 'FAIL'}',
  );
  if (!ok) exitCode = 1;
}

String _f(double v) => v.toStringAsFixed(2).padLeft(9);

/// Flat numeric keys: `scenario.build|raster|frame.pNN`, `scenario.frames`,
/// `scenario.over_budget_pct`, `latency_ms.*` and `memory_mb.*`.
Map<String, double> _flatten(Map<String, dynamic> d) {
  final out = <String, double>{};
  (d['scenarios'] as Map<String, dynamic>).forEach((s, raw) {
    (raw as Map<String, dynamic>).forEach((k, v) {
      if (v is Map) {
        v.forEach((p, n) => out['$s.$k.$p'] = (n as num).toDouble());
      } else {
        out['$s.$k'] = (v as num).toDouble();
      }
    });
  });
  for (final group in <String>['latency_ms', 'memory_mb']) {
    (d[group] as Map<String, dynamic>? ?? const {}).forEach(
      (k, v) => out['$group.$k'] = (v as num).toDouble(),
    );
  }
  return out;
}
