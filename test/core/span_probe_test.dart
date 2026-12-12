import 'package:drive_glass/core/perf/span_probe.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('is inert in a build that did not ask for spans', () {
    // Release and test builds carry no GD_PERF_SPANS define, so every call
    // site must cost one branch and record nothing.
    expect(SpanProbe.enabled, isFalse);
    expect(SpanProbe.begin('anything'), isNull);
    SpanProbe.count('anything');
    expect(SpanProbe.dump(), isEmpty);
  });
}
