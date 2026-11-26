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
}
