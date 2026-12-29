import '../device/cool_down.dart';
import '../device/device_capture.dart';
import '../device/device_report.dart';
import '../output/envelope.dart';
import '../stats.dart';
import 'frame_report.dart';

/// One recording of a scenario that was recorded several times over, with
/// what the device said of it when that was read.
typedef RecordedRun =
    ({
      String recording,
      Map<String, Object?> metrics,
      int scenarioElapsedUs,
      DeviceCapture? device,
      CoolDown? coolDown,
    });

/// The metrics watched for drift: the two that vary least between runs of
/// an app left alone.
const driftMetrics = ['build_us.p50', 'raster_us.p50'];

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

  final drifts = <String, Drift>{};
  for (final metric in driftMetrics) {
    final [phase, name] = metric.split('.');
    final values = [
      for (final run in runs)
        if (percentile(run.metrics, phase, name) case final value?) value,
    ];
    if (values.length != runs.length) continue;
    if (driftOf(values) case final drift?) drifts[metric] = drift;
  }
  final steady = {
    for (final MapEntry(:key, :value) in drifts.entries)
      if (isDrift(value)) key: value,
  };
  final first = runs.first.device?.thermalStart;
  final last = runs.last.device?.thermalEnd;
  final cpuLimits = [
    for (final run in runs)
      if (run.device?.cpuLimitPercent case final limit?) limit,
  ];

  final warm = [
    for (final (index, run) in runs.indexed)
      if (run.coolDown?.stillWarm case final reason?) (index + 1, reason),
  ];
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
      'drift':
          drifts.isEmpty
              ? null
              : {
                for (final MapEntry(:key, :value) in drifts.entries)
                  key: {
                    'first': value.first,
                    'last': value.last,
                    'change_percent':
                        value.first == 0
                            ? null
                            : ((value.last - value.first) * 100 / value.first)
                                .round(),
                    // Runs that merely happen to be in order did not
                    // get slower or faster.
                    'direction': switch (value.rising) {
                      true when isDrift(value) => 'slower',
                      false when isDrift(value) => 'faster',
                      _ => 'none',
                    },
                    'by_chance_percent': value.byChancePercent,
                  },
              },
      if (first != null && last != null)
        'thermal': {
          'status': {'first': first.status, 'last': last.status},
          if (first.skinCelsius != null && last.skinCelsius != null)
            'skin_c': {'first': first.skinCelsius, 'last': last.skinCelsius},
          if (first.batteryCelsius != null && last.batteryCelsius != null)
            'battery_c': {
              'first': first.batteryCelsius,
              'last': last.batteryCelsius,
            },
          if (cpuLimits.isNotEmpty)
            'cpu_limit_percent': cpuLimits.reduce((a, b) => a < b ? a : b),
        },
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
          if ((run.metrics['unpainted_frames']
                  as Map<String, Object?>?)?['frame_percent']
              case final unpainted?)
            'unpainted_frame_percent': unpainted,
          if (run.device?.thermalStatus case final status?)
            'thermal_status': status,
          if (run.device?.thermalEnd?.skinCelsius case final skin?)
            'skin_c': skin,
          if (run.device?.cpuLimitPercent case final limit?)
            'cpu_limit_percent': limit,
          if (run.coolDown case final coolDown?)
            'cool_down_us': coolDown.waited.inMicroseconds,
        },
    ],
    rowsObserved: runs.length,
    limitations: [
      ...limitations,
      if (steady.isNotEmpty)
        [
          'From run to run, ${describeDrifts(steady)}. This looks like '
              'drift and not the variation between runs: the min, median '
              'and max here describe a device or an app that was changing.',
          'What drifts is usually the device warming up or cooling down, '
              'or something that builds up in the app with each run.',
          if (first != null && last != null)
            _deviceChange(first, last, cpuLimits),
          'Let the device rest and record again, with --cool-down on '
              'Android, before comparing these runs with others.',
        ].join(' '),
      if (cpuLimits.any((limit) => limit < 100))
        cpuLimitLimitation(cpuLimits.reduce((a, b) => a < b ? a : b)),
      if (warm.isNotEmpty)
        '${warm.length} of the ${runs.length} runs began without the device '
            'known to be cool (--cool-down): in run ${warm.first.$1}, '
            '${warm.first.$2}.',
      if ([
            for (final (index, run) in runs.indexed)
              if (run.coolDown?.leftScreen ?? false) index + 1,
          ]
          case final left when left.isNotEmpty)
        appLeftScreen(
          left.length == 1
              ? 'run ${left.single}'
              : 'each of the runs ${left.join(', ')}',
        ),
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

/// How the device changed from [first], before the first run, to [last],
/// after the last one, with the CPU limits seen in between.
String _deviceChange(ThermalState first, ThermalState last, List<int> limits) {
  final lowest = limits.isEmpty ? null : limits.reduce((a, b) => a < b ? a : b);
  final changes = [
    first.status == last.status
        ? 'the thermal status stayed at ${first.status}'
        : 'the thermal status went from ${first.status} to ${last.status}',
    if ((first.skinCelsius, last.skinCelsius) case (final from?, final to?))
      'the skin temperature went from $from to $to °C',
    if (lowest != null)
      lowest < 100
          ? 'the system limited CPU cores to as little as $lowest% of their '
              'top frequency'
          : 'the system did not limit the CPU cores',
  ];
  return 'Over these runs ${changes.join(', ')}.';
}

/// The metrics of [drifts] in words: which way each went, from what to
/// what, and how often chance orders runs as steadily.
String describeDrifts(Map<String, Drift> drifts) {
  final moves = [
    for (final MapEntry(key: metric, value: drift) in drifts.entries)
      '$metric ${drift.rising! ? 'rose' : 'fell'} from ${drift.first} to '
          '${drift.last}',
  ];
  final chances = [
    for (final drift in drifts.values) '${drift.byChancePercent}%',
  ];
  return '${moves.join(' and ')} (as steadily as chance orders runs '
      '${chances.join(' and ')} of the time)';
}
