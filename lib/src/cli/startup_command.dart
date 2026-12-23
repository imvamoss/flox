import 'dart:convert';
import 'dart:io';

import '../flutter_tool.dart';
import '../output/envelope.dart';
import '../stats.dart';
import 'evidence_command.dart';
import 'options.dart';

/// Launches the app several times and reports how long each start took.
final class StartupCommand extends EvidenceCommand {
  StartupCommand(
    super.out, {
    BoundedProcessRunner run = runProcessWithin,
    Map<String, String>? environment,
    this.infoFile = 'build/start_up_info.json',
  }) : _run = run,
       _environment = environment ?? Platform.environment {
    argParser
      ..addOption(
        'flutter',
        help:
            'The Flutter command, e.g. "fvm flutter". '
            'Defaults to \$FLOX_FLUTTER, then "flutter".',
      )
      ..addOption(
        'runs',
        help: 'How many times to launch the app (1 to $_maxRuns).',
        defaultsTo: '5',
      )
      ..addOption(
        'timeout',
        help:
            'The longest one launch may take, build included, e.g. 30m. '
            'A launch that takes longer is stopped.',
        defaultsTo: '20m',
      );
  }

  static const _maxRuns = 20;
  static const _reserved = [
    '--debug',
    '--release',
    '--profile',
    '--trace-startup',
  ];

  /// What `flutter run --trace-startup` writes, and the name reported here.
  static const _timings = {
    'timeToFrameworkInitMicros': 'framework_init_us',
    'timeToFirstFrameMicros': 'first_frame_us',
    'timeToFirstFrameRasterizedMicros': 'first_frame_rasterized_us',
  };

  final BoundedProcessRunner _run;
  final Map<String, String> _environment;

  /// Where Flutter writes the startup timings, relative to the app.
  final String infoFile;

  @override
  String get name => 'startup';

  @override
  bool get takesArguments => true;

  @override
  String get description =>
      'Launch the app in the current directory in profile mode several '
      'times and report its startup times. Leaves the app running.';

  @override
  String get invocation =>
      'flox startup [options] [-- <flutter run arguments>]';

  @override
  Future<Evidence> collect() async {
    final results = argResults!;
    final runs = int.tryParse(results.option('runs')!);
    if (runs == null || runs < 1 || runs > _maxRuns) {
      throw Failure(
        FailureCode.invalidInput,
        '--runs must be a whole number from 1 to $_maxRuns, '
        'not "${results.option('runs')}".',
      );
    }
    final limit = parseDuration(
      results.option('timeout')!,
      option: '--timeout',
      max: maxLaunchTimeout,
    );
    final passthrough = results.rest;
    for (final argument in passthrough) {
      if (_reserved.contains(argument.split('=').first)) {
        throw Failure(
          FailureCode.invalidInput,
          '$argument cannot be passed to startup.',
          remediation:
              'startup always traces a profile build. Remove the argument.',
        );
      }
    }
    final flutter = FlutterTool.resolve(
      results.option('flutter'),
      _environment,
    );
    final arguments = flutter.arguments([
      'run',
      '--profile',
      '--trace-startup',
      ...passthrough,
    ]);

    final rows = <Map<String, Object?>>[];
    for (var run = 1; run <= runs; run++) {
      rows.add({'run': run, ...await _launch(flutter, arguments, run, limit)});
    }

    return Evidence(
      provenance: {'build_mode': 'profile', 'flutter_arguments': passthrough},
      metrics: {
        'runs': runs,
        for (final timing in _timings.values)
          timing: spreadOf([
            for (final row in rows) row[timing] as int,
          ], whole: true),
      },
      rows: rows,
      limitations: [
        'Times start when the Flutter engine starts. They leave out process '
            'creation and the native startup before it.',
        'The runs are consecutive launches on one device. The operating '
            'system keeps files cached between them, so the first run can be '
            'slower than the rest.',
        if (runs < 3)
          'With fewer than three runs the spread says little about how '
              'much the times vary.',
      ],
    );
  }

  /// Runs the app once and returns the timings Flutter measured.
  Future<Map<String, int>> _launch(
    FlutterTool flutter,
    List<String> arguments,
    int run,
    Duration limit,
  ) async {
    final file = File(infoFile);
    final ProcessResult result;
    try {
      // A file left by an earlier run must not pass for this one.
      if (file.existsSync()) file.deleteSync();
      result = await _run(flutter.executable, arguments, limit);
    } on ProcessTimedOut catch (timedOut) {
      final output = timedOut.output.split('\n');
      throw Failure(
        FailureCode.unavailableCapability,
        'Run $run had not finished after ${limit.inSeconds} seconds, so it '
        'was stopped.',
        remediation:
            'Look at the device: an install prompt or a permission dialog '
            'on its screen blocks a launch without any error. Read '
            'output_tail for what the launch was doing, and pass a longer '
            '--timeout if the build needs it.',
        details: {
          'output_tail':
              output.skip(output.length > 15 ? output.length - 15 : 0).toList(),
        },
      );
    } on ProcessException catch (error) {
      throw Failure(
        FailureCode.unavailableCapability,
        '`${flutter.display}` could not be started: ${error.message}',
        remediation:
            'Install Flutter, or point at it with --flutter "fvm flutter".',
      );
    } on FileSystemException catch (error) {
      throw Failure(
        FailureCode.ioFailure,
        'Could not remove ${file.path}: ${error.message}',
      );
    }
    if (result.exitCode != 0 || !file.existsSync()) {
      final output = '${result.stdout}\n${result.stderr}'.trim().split('\n');
      throw Failure(
        FailureCode.unavailableCapability,
        'Run $run did not produce startup timings: `${flutter.display} '
        '${arguments.skip(flutter.leadingArguments.length).join(' ')}` '
        'exited with code ${result.exitCode}.',
        remediation:
            'Run the same command yourself to see the whole output. Check '
            'that a device is connected and that this directory is a '
            'Flutter app.',
        details: {
          'output_tail':
              output.skip(output.length > 15 ? output.length - 15 : 0).toList(),
        },
      );
    }

    try {
      final info = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      return {
        for (final MapEntry(key: source, value: timing) in _timings.entries)
          timing: info[source] as int,
      };
    } catch (error) {
      // Not JSON, or a timing is missing or not an integer.
      throw Failure(
        FailureCode.decodeFailure,
        '${file.path} does not hold the startup timings flox expects: '
        '$error',
      );
    }
  }
}
