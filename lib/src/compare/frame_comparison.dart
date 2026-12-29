import 'dart:math' as math;

import '../frames/frame_pauses.dart';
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
  _jankyShare,
];

const _jankyShare = 'janky_frame_percent';

/// The fewest frames drawn without a pause that a run needs for its metrics
/// over those frames to be compared.
const minContinuousFrames = 30;

/// The frame metrics of one recording.
final class Run {
  Run._(
    this.recording, {
    required this.frameCount,
    required this.afterPauseCount,
    required this.perSecond,
    required this.cpuLimitPercent,
    required this.thermalStatus,
    required Map<String, num> values,
    required Map<String, num>? continuous,
  }) : _values = values,
       _continuous = continuous;

  /// Summarizes [frames] exactly as the frame report does.
  factory Run.of(
    String recording,
    List<FrameTiming> frames,
    double? refreshRateHz, {
    int? recordedDurationUs,
    int? cpuLimitPercent,
    int? thermalStatus,
  }) {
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
          recordedDurationUs: recordedDurationUs,
          top: 0,
        ).metrics;
    Map<String, num> read(Map<String, Object?> from) => {
      for (final metric in comparedMetrics)
        metric:
            metric
                    .split('.')
                    .fold<Object?>(
                      from,
                      (node, key) => (node as Map<String, Object?>)[key],
                    )
                as num,
    };
    final continuous = metrics['continuous'] as Map<String, Object?>;
    final continuousCount = continuous['frame_count'] as int;
    return Run._(
      recording,
      frameCount: frames.length,
      afterPauseCount: frames.length - continuousCount,
      perSecond: (metrics['per_second'] as Map<String, Object?>?)?.cast(),
      cpuLimitPercent: cpuLimitPercent,
      thermalStatus: thermalStatus,
      values: read(metrics),
      continuous:
          continuousCount < minContinuousFrames ? null : read(continuous),
    );
  }

  final String recording;
  final int frameCount;

  /// How many of the frames came right after a pause of the app.
  final int afterPauseCount;

  /// Frames, and build and raster time, for each second of the recording;
  /// null when its length is not known.
  final Map<String, num>? perSecond;

  /// The smallest share of its top frequency that the system allowed any
  /// group of CPU cores; null when the device did not say.
  final int? cpuLimitPercent;

  /// The higher of the thermal statuses at the two ends of the recording;
  /// null when the device did not say.
  final int? thermalStatus;

  final Map<String, num> _values;

  /// The same metrics over the frames drawn without a pause; null when there
  /// are fewer than [minContinuousFrames].
  final Map<String, num>? _continuous;

  num operator [](String metric) => _values[metric]!;
}

/// Compares the frame metrics of [candidate] runs with [baseline] runs.
///
/// A metric improved or regressed only when the two sides do not overlap:
/// every candidate run is better, or worse, than every baseline run. That
/// needs at least two runs a side; with fewer the verdict is unknown. When
/// the device held its CPU back more on the slower side, the verdict is
/// device_limited.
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

  final runs = [...baseline, ...candidate];
  final comparable = runs.every((run) => run._continuous != null);
  Map<String, Object?> change(String metric, num Function(Run) read) =>
      _change(baseline, candidate, read, time: metric != _jankyShare);
  final rows = [
    for (final metric in comparedMetrics)
      {
        'metric': metric,
        'unit': metric == _jankyShare ? 'percent' : 'us',
        ...change(metric, (run) => run[metric]),
        'continuous':
            comparable
                ? change(metric, (run) => run._continuous![metric]!)
                : null,
      },
  ];
  // The metrics whose verdict changes without the frames after pauses, by
  // the verdict they had and the one they get.
  final changed = <(String, String), List<String>>{};
  for (final row in rows) {
    final verdict = row['verdict'] as String;
    if (row['continuous'] case {'verdict': final String continuous}) {
      if (continuous == verdict) continue;
      (changed[(verdict, continuous)] ??= []).add(row['metric'] as String);
    }
  }
  List<String> withVerdict(String verdict) => [
    for (final row in rows)
      if (row['verdict'] == verdict) row['metric'] as String,
  ];
  final deviceLimited = withVerdict('device_limited');
  final shortest = runs.map((run) => run.frameCount).reduce(math.min);
  final before = _spread([
    for (final run in baseline) run.frameCount,
  ], whole: true);
  final after = _spread([
    for (final run in candidate) run.frameCount,
  ], whole: true);
  final framesChange =
      ((after.median - before.median) * 100 / before.median).round();
  // Runs of one build differ in their frame counts too, so a smaller change
  // counts only when the two sides do not overlap.
  final framesDiffer =
      framesChange.abs() > 20 ||
      repeated &&
          framesChange.abs() >= 10 &&
          (after.max < before.min || after.min > before.max);
  final shortestContinuous = runs
      .map((run) => run.frameCount - run.afterPauseCount)
      .reduce(math.min);

  return Evidence(
    inputs: inputs,
    provenance: provenance,
    metrics: {
      'baseline_runs': baseline.length,
      'candidate_runs': candidate.length,
      'baseline_frame_counts': [for (final run in baseline) run.frameCount],
      'candidate_frame_counts': [for (final run in candidate) run.frameCount],
      'baseline_after_pause_counts': [
        for (final run in baseline) run.afterPauseCount,
      ],
      'candidate_after_pause_counts': [
        for (final run in candidate) run.afterPauseCount,
      ],
      'per_second':
          runs.any((run) => run.perSecond == null)
              ? null
              : {
                for (final key in ['frames', 'build_us', 'raster_us'])
                  key: {
                    for (final (side, of) in [
                      ('baseline', baseline),
                      ('candidate', candidate),
                    ])
                      side:
                          _spread([
                            for (final run in of) run.perSecond![key]!,
                          ], whole: key != 'frames').toJson(),
                  },
              },
      for (final (key, read) in <(String, int? Function(Run))>[
        ('cpu_limit_percent', (run) => run.cpuLimitPercent),
        ('thermal_status', (run) => run.thermalStatus),
      ])
        key:
            runs.any((run) => read(run) == null)
                ? null
                : {
                  'baseline': [for (final run in baseline) read(run)],
                  'candidate': [for (final run in candidate) read(run)],
                },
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
      if (deviceLimited.isNotEmpty)
        'The sides separate on ${deviceLimited.join(', ')}, but the system '
            'held the device back more on the slower one '
            '(cpu_limit_percent, thermal_status), which makes frames slower '
            'whatever the code. The verdict is device_limited: nothing '
            'follows about the change. Record both sides again with '
            '`record --cool-down`.',
      if (framesDiffer)
        'The candidate runs rendered ${framesChange.abs()}% '
            '${framesChange > 0 ? 'more' : 'fewer'} frames than the baseline '
            'runs (medians ${after.median} and ${before.median}). Their '
            'percentiles describe a different mix of frames, so a small '
            'shift in one can come from that alone. per_second has the '
            'frames and the total build and raster time of a second. '
            'Fewer frames can be needless drawing that stopped or '
            'smoothness that was lost; flox cannot tell which was meant.',
      if (changed.isNotEmpty)
        'Without the frames within ${pauseSettlingUs ~/ 1000} ms of a pause '
            '(continuous in each row) some verdicts change: ${[for (final MapEntry(key: (from, to), value: metrics) in changed.entries) '${metrics.join(', ')} from $from to $to'].join('; ')}. '
            '${_afterPauses('baseline', baseline)} and '
            '${_afterPauses('candidate', candidate)} came right after a '
            'pause. Frames there can be slower for the same work, so how '
            'often the app paused is part of the difference between the '
            'two sides, beside what a frame costs.',
      if (shortestContinuous < minContinuousFrames)
        'A run has $shortestContinuous frames drawn without a pause, fewer '
            'than the $minContinuousFrames needed to compare those on their '
            'own, so continuous is null in every row.',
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
      if (shortest < 100)
        'The shortest run has $shortest frames. With fewer than '
            '100 frames, p99 is the single slowest frame.',
      ...differences,
    ],
  );
}

/// The share of the frames of a side that came right after a pause.
String _afterPauses(String side, List<Run> runs) {
  final frames = runs.fold(0, (sum, run) => sum + run.frameCount);
  final after = runs.fold(0, (sum, run) => sum + run.afterPauseCount);
  return '${(after * 100 / frames).round()}% of the $side frames';
}

/// How what [read] gives for the [candidate] runs differs from the
/// [baseline] ones, and the verdict on it. [time] is whether it is a time, not
/// a share of the frames.
Map<String, Object?> _change(
  List<Run> baseline,
  List<Run> candidate,
  num Function(Run) read, {
  required bool time,
}) {
  final valuesBefore = [for (final run in baseline) read(run)];
  final valuesAfter = [for (final run in candidate) read(run)];
  final before = _spread(valuesBefore, whole: time);
  final after = _spread(valuesAfter, whole: time);
  final delta = _round(after.median - before.median, 1);
  return {
    'baseline': before.toJson(valuesBefore),
    'candidate': after.toJson(valuesAfter),
    'delta': time ? delta.round() : delta,
    'delta_percent':
        before.median == 0 ? null : _round(delta * 100 / before.median, 1),
    'verdict':
        baseline.length < 2 || candidate.length < 2
            ? 'unknown'
            : after.max < before.min
            ? _heldBack(slower: baseline, faster: candidate)
                ? 'device_limited'
                : 'improved'
            : after.min > before.max
            ? _heldBack(slower: candidate, faster: baseline)
                ? 'device_limited'
                : 'regressed'
            : 'no_clear_change',
  };
}

/// Whether the device held the CPU back more in the [slower] runs than in the
/// [faster] ones, so that nothing follows from their being slower.
///
/// How much a limit slows a frame cannot be worked out and allowed for: an app
/// that falls behind draws fewer frames and builds more in each, so at half
/// the frequency the median build of a scrolled list took not twice but
/// fifteen times as long. So the runs have to include two on each side among which no
/// slower one was held back more. The limits decide where every run has one,
/// and the thermal statuses otherwise.
bool _heldBack({required List<Run> slower, required List<Run> faster}) {
  final all = [...slower, ...faster];
  if (all.every((run) => run.cpuLimitPercent != null)) {
    List<int> limits(List<Run> runs) =>
        [for (final run in runs) run.cpuLimitPercent!]..sort();
    final leastHeld = limits(slower).reversed.elementAt(1);
    final mostHeld = limits(faster)[1];
    return leastHeld * (100 + _limitTolerancePercent) < mostHeld * 100;
  }
  if (all.every((run) => run.thermalStatus != null)) {
    List<int> statuses(List<Run> runs) =>
        [for (final run in runs) run.thermalStatus!]..sort();
    return statuses(slower)[1] > statuses(faster).reversed.elementAt(1);
  }
  return false;
}

/// CPU limits this close count as the same: they flicker between neighbouring
/// steps on a device that is barely warm.
const _limitTolerancePercent = 10;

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
  Map<String, Object?> toJson([List<num>? runs]) => {
    if (runs != null) 'runs': runs,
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
