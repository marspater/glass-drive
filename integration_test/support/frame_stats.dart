// Pure-Dart frame statistics shared by the on-device benchmark and the
// host-side spread script (no Flutter imports on purpose).

/// Frame budget at 60 Hz, in milliseconds.
const double kFrameBudgetMs = 1000 / 60;

/// Nearest-rank percentile of [values] (0 < [p] <= 100). Empty input gives 0.
double percentile(List<double> values, double p) {
  if (values.isEmpty) return 0;
  final sorted = List<double>.of(values)..sort();
  final rank = (p / 100 * sorted.length).ceil().clamp(1, sorted.length);
  return sorted[rank - 1];
}

/// Median using the mean of the two middle values for even counts.
double median(List<double> values) {
  if (values.isEmpty) return 0;
  final sorted = List<double>.of(values)..sort();
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid]
      : (sorted[mid - 1] + sorted[mid]) / 2;
}

/// (max - min) / median, as a percentage. 0 when the median is 0.
double spreadPct(List<double> values) {
  final m = median(values);
  if (values.isEmpty || m == 0) return 0;
  final sorted = List<double>.of(values)..sort();
  return (sorted.last - sorted.first) / m * 100;
}

Map<String, double> _dist(List<double> v) => <String, double>{
  'p50': _r(percentile(v, 50)),
  'p90': _r(percentile(v, 90)),
  'p99': _r(percentile(v, 99)),
  'max': _r(percentile(v, 100)),
};

double _r(double v) => (v * 100).roundToDouble() / 100;

/// Summarises per-frame UI-thread build and raster-thread durations (ms).
///
/// `frame` is max(build, raster) per frame: the thread that set the pace.
/// `over_budget_pct` counts frames whose build OR raster exceeded 16.7 ms.
/// `frame_sum` is build + raster per frame (the acceptance metric), and
/// `under_budget_sum_pct` the share of frames whose sum fits 16.7 ms (0 when
/// there are no frames, so a gate cannot pass on an empty run).
Map<String, Object> summarizeFrames(
  List<double> buildMs,
  List<double> rasterMs,
) {
  assert(buildMs.length == rasterMs.length);
  final frame = <double>[
    for (var i = 0; i < buildMs.length; i++)
      buildMs[i] > rasterMs[i] ? buildMs[i] : rasterMs[i],
  ];
  final over = frame.where((f) => f > kFrameBudgetMs).length;
  final sum = <double>[
    for (var i = 0; i < buildMs.length; i++) buildMs[i] + rasterMs[i],
  ];
  final underSum = sum.where((f) => f <= kFrameBudgetMs).length;
  return <String, Object>{
    'frames': frame.length,
    'build': _dist(buildMs),
    'raster': _dist(rasterMs),
    'frame': _dist(frame),
    'over_budget_pct': frame.isEmpty ? 0.0 : _r(over / frame.length * 100),
    'frame_sum': _dist(sum),
    'under_budget_sum_pct': sum.isEmpty ? 0.0 : _r(underSum / sum.length * 100),
  };
}
