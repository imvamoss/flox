import '../output/envelope.dart';
import '../stats.dart';

/// One recording of a scenario that was recorded several times over.
typedef RecordedRun =
    ({String recording, Map<String, Object?> metrics, int scenarioElapsedUs});

/// The frame metrics that vary between runs of one scenario.
const _percentiles = ['p50', 'p90', 'p99'];

/// Summarizes [runs], each with the metrics of its frame report: one row a
/// run, and the spread of every metric across the runs.
Evidence runsReport({
  required List<RecordedRun> runs,
  required int top,
  List<InputRef> inputs = const [],
  Map<String, Object?> provenance = const {},
  List<String> limitations = const [],
}) {
  Map<String, num>? spread(num? Function(Map<String, Object?>) read) {
    final values = [
      for (final run in runs)
        if (read(run.metrics) case final value?) value,
    ];
    return values.isEmpty
        ? null
        : spreadOf(values, whole: values.every((value) => value is int));
  }

  num? percentile(Map<String, Object?> metrics, String phase, String name) =>
      (metrics[phase] as Map<String, Object?>?)?[name] as num?;

  final empty = runs.where((run) => run.metrics['frame_count'] == 0).length;
  return Evidence(
    inputs: inputs,
    provenance: provenance,
    metrics: {
      'runs': runs.length,
      'refresh_rate_hz': runs.first.metrics['refresh_rate_hz'],
      'frame_budget_us': runs.first.metrics['frame_budget_us'],
      'frame_count': spread((metrics) => metrics['frame_count'] as num?),
      for (final phase in ['build_us', 'raster_us'])
        phase: {
          for (final name in _percentiles)
            name: spread((metrics) => percentile(metrics, phase, name)),
        },
      'janky_frame_percent': spread(
        (metrics) => metrics['janky_frame_percent'] as num?,
      ),
    },
    rows: [
      for (final (index, run) in runs.indexed.take(top))
        {
          'run': index + 1,
          'recording': run.recording,
          'scenario_elapsed_us': run.scenarioElapsedUs,
          'frame_count': run.metrics['frame_count'],
          for (final phase in ['build_us', 'raster_us'])
            phase: {
              for (final name in _percentiles)
                name: percentile(run.metrics, phase, name),
            },
          'janky_frame_percent': run.metrics['janky_frame_percent'],
        },
    ],
    rowsObserved: runs.length,
    limitations: [
      ...limitations,
      'Every run starts where the one before ended, so the command has to '
          'leave the app as it found it.',
      'The spread between runs is how much these numbers vary with nothing '
          'changed. `report` reads any one run in detail, and `compare` '
          'takes the whole directory as one side.',
      if (empty > 0)
        '$empty of the ${runs.length} runs rendered no frame: the command '
            'did not make the app draw anything while it ran.',
    ],
  );
}
