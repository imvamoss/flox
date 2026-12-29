import 'dart:io';

import 'package:path/path.dart' as p;

import '../compare/frame_comparison.dart';
import '../output/envelope.dart';
import '../recording/recording.dart';
import 'evidence_command.dart';

/// Compares the frame metrics of two sets of recordings.
final class CompareCommand extends EvidenceCommand {
  CompareCommand(super.out) {
    argParser
      ..addMultiOption(
        'baseline',
        help:
            'A recording made before the change, or the directory of runs '
            'that `record --repeat` wrote. Repeat for each run.',
        valueHelp: 'recording directory',
        splitCommas: false,
      )
      ..addMultiOption(
        'candidate',
        help:
            'A recording made after the change, or a directory of runs. '
            'Repeat for each run.',
        valueHelp: 'recording directory',
        splitCommas: false,
      );
  }

  static const _maxRuns = 20;

  /// Provenance that should match between recordings worth comparing.
  static const _conditions = [
    'os',
    'cpu',
    'dart_version',
    'device_model',
    'os_version',
  ];

  static final _runDirectory = RegExp(r'^run_(\d+)$');

  /// The recordings that [path] stands for: itself, or when it is what
  /// `record --repeat` wrote, the runs inside it in order.
  static List<String> _runsIn(String path) {
    final directory = Directory(path);
    if (!directory.existsSync() ||
        File(p.join(path, 'manifest.json')).existsSync()) {
      return [path];
    }
    final runs = {
      for (final entry in directory.listSync().whereType<Directory>())
        if (_runDirectory.firstMatch(p.basename(entry.path)) case final match?)
          int.parse(match[1]!): entry.path,
    };
    return runs.isEmpty
        ? [path]
        : [for (final number in runs.keys.toList()..sort()) runs[number]!];
  }

  @override
  String get name => 'compare';

  // Rejected below, with what to pass instead.
  @override
  bool get takesArguments => true;

  @override
  String get description =>
      'Compare the frame metrics of recordings made before and after a '
      'change, and say which differences are larger than the variation '
      'between runs.';

  @override
  String get invocation =>
      'flox compare --baseline <dir> [--baseline <dir> ...] '
      '--candidate <dir> [--candidate <dir> ...]';

  @override
  Future<Evidence> collect() async {
    final results = argResults!;
    if (results.rest.isNotEmpty) {
      throw Failure(
        FailureCode.invalidInput,
        'compare takes recordings only through --baseline and --candidate, '
        'not "${results.rest.first}".',
      );
    }
    final sides = {
      for (final side in ['baseline', 'candidate'])
        side: [
          for (final path in results.multiOption(side))
            ..._runsIn(p.normalize(p.absolute(path))),
        ],
    };
    for (final MapEntry(key: side, value: paths) in sides.entries) {
      if (paths.isEmpty || paths.length > _maxRuns) {
        throw Failure(
          FailureCode.invalidInput,
          'compare needs 1 to $_maxRuns --$side recordings, '
          'not ${paths.length}.',
          remediation:
              'Pass --$side once for each recording directory that '
              '`flox record` printed.',
        );
      }
    }
    final all = [...sides['baseline']!, ...sides['candidate']!];
    for (final path in all) {
      if (all.where((other) => other == path).length > 1) {
        throw Failure(
          FailureCode.invalidInput,
          'The recording $path is listed more than once.',
          remediation:
              'A recording counts as one run. Record again for another run.',
        );
      }
    }

    final inputs = <InputRef>[];
    final recordings = <Recording>[];
    List<Run> load(String side) => [
      for (final path in sides[side]!)
        () {
          final saved = Recording.open(Directory(path));
          final (frames, framesFile) = saved.frames();
          inputs.add(framesFile);
          recordings.add(saved.metadata);
          return Run.of(
            path,
            frames,
            saved.metadata.refreshRateHz,
            recordedDurationUs: saved.metadata.recordedDurationUs,
            cpuLimitPercent:
                saved.metadata.provenance['cpu_limit_percent'] as int?,
            thermalStatus: saved.metadata.provenance['thermal_status'] as int?,
          );
        }(),
    ];
    final baseline = load('baseline');
    final candidate = load('candidate');

    final refreshRates = {for (final r in recordings) r.refreshRateHz};
    if (refreshRates.length > 1) {
      throw Failure(
        FailureCode.invalidInput,
        'The recordings were made at different refresh rates '
        '(${refreshRates.map((hz) => hz ?? 'unknown').join(', ')} Hz), so '
        'their frame budgets differ.',
        remediation:
            'Record both sides on the same device with the same display '
            'settings.',
      );
    }

    return frameComparison(
      baseline: baseline,
      candidate: candidate,
      inputs: inputs,
      provenance: {
        'baseline': sides['baseline'],
        'candidate': sides['candidate'],
        'refresh_rate_hz': refreshRates.single,
      },
      differences: [
        for (final condition in _conditions)
          // A recording made without the device's own statistics does not
          // know the device; that is not a difference.
          if ({
                for (final r in recordings)
                  if (r.provenance[condition] case final value?) value,
              }
              case final values when values.length > 1)
            'The recordings differ in $condition '
                '(${values.join(', ')}), so the change under test is not the '
                'only difference between them.',
        if ({
              for (final r in recordings)
                (r.provenance['scenario'] as Map<String, Object?>?)?['command'],
            }.length >
            1)
          'The recordings were not all driven by the same --run command, '
              'so they may not show the same interaction.',
        // Where the CPU limits are known they say more than the status, and
        // are mentioned below.
        if ({
              for (final r in recordings)
                if (r.provenance['thermal_status'] case final int status)
                  status,
            }
            case final statuses
            when statuses.length > 1 &&
                recordings.any(
                  (r) => r.provenance['cpu_limit_percent'] == null,
                ))
          'The recordings were made at different thermal statuses '
              '(${(statuses.toList()..sort()).join(', ')}). A device that '
              'limits its own speed renders slower whatever the code, so '
              'record both sides again on a cool device '
              '(`record --cool-down`).',
        if ([
              for (final r in recordings)
                if (r.provenance['cpu_limit_percent'] case final int limit)
                  limit,
            ]
            case final limits when limits.any((limit) => limit < 100))
          'Some recordings were made while the system allowed CPU cores '
              'as little as ${limits.reduce((a, b) => a < b ? a : b)}% of '
              'their top frequency (cpu_limit_percent), as it does on a '
              'warm device. The limit moves from minute to minute, so the '
              'runs did not all have the same speed whatever the code. '
              'Record both sides again on a device that has cooled '
              '(`record --cool-down`) before trusting a small difference.',
        if (recordings.any((r) => r.widgetTracing))
          'Some of these recordings were made with --trace-widgets. The '
              'tracing takes the UI thread time that depends on how many '
              'widgets a frame touches, so compare recordings made '
              'without it.'
        else if ({for (final r in recordings) r.timelineReads > 0}.length > 1)
          'Some recordings were made with --timeline-chunks and some '
              'without. Reading the timeline costs the app about a frame '
              'each time, so record both sides the same way.',
      ],
    );
  }
}
