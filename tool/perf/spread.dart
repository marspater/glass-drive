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
    exitCode = 64;
    return;
  }
  final runs = [for (final path in args) _flatten(_readJsonObject(path))];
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

Map<String, Object?> _readJsonObject(String path) {
  final decoded = jsonDecode(File(path).readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    throw FormatException('Expected JSON object in $path');
  }
  return decoded;
}

/// Flat numeric keys: `scenario.build|raster|frame.pNN`, `scenario.frames`,
/// `scenario.over_budget_pct`, `latency_ms.*` and `memory_mb.*`.
Map<String, double> _flatten(Map<String, Object?> d) {
  final out = <String, double>{};
  final scenarios = d['scenarios'];
  if (scenarios is! Map<String, Object?>) {
    throw const FormatException('Expected "scenarios" object');
  }
  scenarios.forEach((s, raw) {
    if (raw is! Map<String, Object?>) {
      throw FormatException('Expected object for scenario "$s"');
    }
    raw.forEach((k, v) {
      if (v is Map<String, Object?>) {
        v.forEach((p, n) {
          if (n is! num) {
            throw FormatException('Expected number for "$s.$k.$p"');
          }
          out['$s.$k.$p'] = n.toDouble();
        });
      } else if (v is num) {
        out['$s.$k'] = v.toDouble();
      } else {
        throw FormatException('Expected number or object for "$s.$k"');
      }
    });
  });
  for (final group in <String>['latency_ms', 'memory_mb']) {
    final section = d[group];
    if (section == null) continue;
    if (section is! Map<String, Object?>) {
      throw FormatException('Expected "$group" object');
    }
    section.forEach((k, v) {
      if (v is! num) {
        throw FormatException('Expected number for "$group.$k"');
      }
      out['$group.$k'] = v.toDouble();
    });
  }
  return out;
}
