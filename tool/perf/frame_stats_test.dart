import 'package:flutter_test/flutter_test.dart';

import '../../integration_test/support/frame_stats.dart';

void main() {
  test('nearest-rank percentile', () {
    final v = <double>[for (var i = 1; i <= 100; i++) i.toDouble()];
    expect(percentile(v, 50), 50);
    expect(percentile(v, 90), 90);
    expect(percentile(v, 99), 99);
    expect(percentile(v, 100), 100);
    expect(percentile(<double>[7], 90), 7);
    expect(percentile(const <double>[], 90), 0);
  });

  test('median and spread', () {
    expect(median(<double>[3, 1, 2]), 2);
    expect(median(<double>[4, 1, 3, 2]), 2.5);
    expect(spreadPct(<double>[9, 10, 11]), closeTo(20, 1e-9));
    expect(spreadPct(<double>[0, 0]), 0);
  });

  test('summarizeFrames uses the slower thread per frame', () {
    final s = summarizeFrames(<double>[2, 20, 5, 1], <double>[10, 3, 30, 1]);
    expect(s['frames'], 4);
    expect(s['over_budget_pct'], 50.0);
    expect((s['frame']! as Map<String, double>)['max'], 30);
    expect((s['build']! as Map<String, double>)['max'], 20);
  });

  test('summarizeFrames sums build and raster per frame', () {
    // Sums: 12, 23, 35, 2 -> two of four fit the 16.7 ms budget.
    final s = summarizeFrames(<double>[2, 20, 5, 1], <double>[10, 3, 30, 1]);
    expect((s['frame_sum']! as Map<String, double>)['max'], 35);
    expect((s['frame_sum']! as Map<String, double>)['p50'], 12);
    expect(s['under_budget_sum_pct'], 50.0);
    // Each thread fits alone (10 + 10), the sum does not.
    expect(
      summarizeFrames(<double>[10], <double>[10])['under_budget_sum_pct'],
      0.0,
    );
    expect(
      summarizeFrames(<double>[], <double>[])['under_budget_sum_pct'],
      0.0,
    );
  });
}
