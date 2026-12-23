import '../frames/frame_report.dart';
import '../frames/frame_timing.dart';
import '../frames/runs_report.dart';
import '../output/envelope.dart';
import '../stats.dart';

/// The frame metrics a comparison looks at. Lower is better for all of them.
const comparedMetrics = [
  'build_us.p50',
  'build_us.p90',
  'build_us.p99',
  'raster_us.p50',
  'raster_us.p90',
  'raster_us.p99',
  'janky_frame_percent',
];

/// The frame metrics of one recording.
final class Run {
  Run._(this.recording, this.frameCount, this._values);

  /// Summarizes [frames] exactly as the frame report does.
  factory Run.of(
    String recording,
    List<FrameTiming> frames,
    double? refreshRateHz,
  ) {
    if (frames.isEmpty) {
      throw Failure(
        FailureCode.invalidInput,
        'The recording $recording has no frames, so there is nothing to '
        'compare.',
        remediation: 'Leave it out, or record again while using the app.',
      );
    }
    final metrics =
        frameReport(
          frames: frames,
          refreshRateHz: refreshRateHz,
          top: 0,
        ).metrics;
    return Run._(recording, frames.length, {
      for (final metric in comparedMetrics)
        metric:
            metric
                    .split('.')
                    .fold<Object?>(
                      metrics,
                      (node, key) => (node as Map<String, Object?>)[key],
                    )
                as num,
    });
  }

  final String recording;
  final int frameCount;
  final Map<String, num> _values;

  num operator [](String metric) => _values[metric]!;
}

/// Compares the frame metrics of [candidate] runs with [baseline] runs.
///
/// A metric improved or regressed only when the two sides do not overlap:
/// every candidate run is better, or worse, than every baseline run. That
/// needs at least two runs a side; with fewer the verdict is unknown.
Evidence frameComparison({
  required List<Run> baseline,
  required List<Run> candidate,
  List<InputRef> inputs = const [],
  Map<String, Object?> provenance = const {},
  List<String> differences = const [],
}) {
  final repeated = baseline.length > 1 && candidate.length > 1;
  final chancePercent =
      repeated
          ? _round(
            200 /
                _combinations(
                  baseline.length + candidate.length,
                  baseline.length,
                ),
            2,
          )
          : null;

  final rows = [
    for (final metric in comparedMetrics)
      _compare(
        metric,
        [for (final run in baseline) run[metric]],
        [for (final run in candidate) run[metric]],
        repeated: repeated,
      ),
  ];
  List<String> withVerdict(String verdict) => [
    for (final row in rows)
      if (row['verdict'] == verdict) row['metric'] as String,
  ];
  final frameCounts = [
    for (final run in [...baseline, ...candidate]) run.frameCount,
  ]..sort();
  final framesBefore =
      _spread([for (final run in baseline) run.frameCount], whole: true).median;
  final framesAfter =
      _spread([
        for (final run in candidate) run.frameCount,
      ], whole: true).median;
  final framesChange =
      ((framesAfter - framesBefore) * 100 / framesBefore).round();

  return Evidence(
    inputs: inputs,
    provenance: provenance,
    metrics: {
      'baseline_runs': baseline.length,
      'candidate_runs': candidate.length,
      'baseline_frame_counts': [for (final run in baseline) run.frameCount],
      'candidate_frame_counts': [for (final run in candidate) run.frameCount],
      'improved': withVerdict('improved'),
      'regressed': withVerdict('regressed'),
      'separation_by_chance_percent': chancePercent,
    },
    rows: rows,
    limitations: [
      'flox cannot tell whether the runs exercised the same screens '
          'with the same gestures. A difference in what was done shows up as '
          'a difference in the metrics.',
      'A metric is improved or regressed only when every candidate run is '
          'on one side of every baseline run. When the runs overlap the '
          'verdict is no_clear_change, whatever the medians say.',
      if (!repeated)
        'With one run on a side there is no measure of how much the metrics '
            'vary between runs, so every verdict is unknown. Record at least '
            'two runs a side, and four for a verdict worth trusting.'
      else if (chancePercent! > 5)
        'With ${baseline.length} baseline and ${candidate.length} candidate '
            'runs, two sets of recordings of the same build separate this '
            'cleanly on a metric about $chancePercent% of the time by chance '
            '(separation_by_chance_percent). Four runs a side bring that '
            'under 5%.',
      if (framesChange.abs() > 20)
        'The candidate runs rendered ${framesChange.abs()}% '
            '${framesChange > 0 ? 'more' : 'fewer'} frames than the baseline '
            'runs (medians $framesAfter and $framesBefore). Their percentiles '
            'describe a different mix of frames, so a small shift in one can '
            'come from that alone.',
      for (final (side, runs) in [
        ('baseline', baseline),
        ('candidate', candidate),
      ])
        if ({
              for (final metric in driftMetrics)
                if (driftOf([for (final run in runs) run[metric]])
                    case final drift? when isDrift(drift))
                  metric: drift,
            }
            case final drifts when drifts.isNotEmpty)
          'The $side runs drifted in the order given: '
              '${describeDrifts(drifts)}. The device or the app was '
              'changing while they were recorded, so the two sides may '
              'differ by when they were recorded as much as by the change '
              'under test.',
      if (frameCounts.first < 100)
        'The shortest run has ${frameCounts.first} frames. With fewer than '
            '100 frames, p99 is the single slowest frame.',
      ...differences,
    ],
  );
}

Map<String, Object?> _compare(
  String metric,
  List<num> baseline,
  List<num> candidate, {
  required bool repeated,
}) {
  final whole = metric != 'janky_frame_percent';
  final before = _spread(baseline, whole: whole);
  final after = _spread(candidate, whole: whole);
  final delta = _round(after.median - before.median, 1);
  return {
    'metric': metric,
    'unit': whole ? 'us' : 'percent',
    'baseline': before.toJson(baseline),
    'candidate': after.toJson(candidate),
    'delta': whole ? delta.round() : delta,
    'delta_percent':
        before.median == 0 ? null : _round(delta * 100 / before.median, 1),
    'verdict':
        !repeated
            ? 'unknown'
            : after.max < before.min
            ? 'improved'
            : after.min > before.max
            ? 'regressed'
            : 'no_clear_change',
  };
}

typedef _Spread = ({num min, num median, num max});

_Spread _spread(List<num> values, {required bool whole}) {
  final sorted = [...values]..sort();
  final middle = sorted.length ~/ 2;
  final median =
      sorted.length.isOdd
          ? sorted[middle]
          : (sorted[middle - 1] + sorted[middle]) / 2;
  return (
    min: sorted.first,
    median: whole ? median.round() : _round(median, 1),
    max: sorted.last,
  );
}

extension on _Spread {
  Map<String, Object?> toJson(List<num> runs) => {
    'runs': runs,
    'min': min,
    'median': median,
    'max': max,
  };
}

/// The number of ways to choose [k] of [n].
int _combinations(int n, int k) {
  var result = 1;
  for (var i = 1; i <= k; i++) {
    result = result * (n - k + i) ~/ i;
  }
  return result;
}

double _round(num value, int digits) =>
    double.parse(value.toStringAsFixed(digits));
