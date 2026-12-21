import 'dart:convert';
import 'dart:io';

import 'output/envelope.dart';

/// Runs a process to completion and returns its result.
typedef ProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);

/// Starts a process attached to this terminal and returns its exit code.
typedef ProcessLauncher =
    Future<int> Function(String executable, List<String> arguments);

Future<ProcessResult> runProcess(String executable, List<String> arguments) =>
    Process.run(executable, arguments);

Future<int> launchProcess(String executable, List<String> arguments) async {
  final process = await Process.start(
    executable,
    arguments,
    mode: ProcessStartMode.inheritStdio,
  );
  // Outlive Ctrl-C and termination so the caller can clean up once the
  // child has exited.
  final signals = [
    for (final signal in [
      ProcessSignal.sigint,
      if (!Platform.isWindows) ProcessSignal.sigterm,
    ])
      signal.watch().listen(process.kill),
  ];
  try {
    return await process.exitCode;
  } finally {
    for (final subscription in signals) {
      await subscription.cancel();
    }
  }
}

/// The argv that invokes Flutter, e.g. `flutter` or `fvm flutter`.
final class FlutterTool {
  const FlutterTool(this.executable, [this.leadingArguments = const []]);

  /// Splits [command] on whitespace. Quoting is not interpreted.
  factory FlutterTool.parse(String command) {
    final words = command.trim().split(RegExp(r'\s+'));
    if (words.first.isEmpty) {
      throw const Failure(
        FailureCode.invalidInput,
        'The Flutter command is empty.',
        remediation: 'Pass --flutter flutter, or --flutter "fvm flutter".',
      );
    }
    return FlutterTool(words.first, words.sublist(1));
  }

  /// From [option], else the `FLOX_FLUTTER` variable, else `flutter`.
  factory FlutterTool.resolve(
    String? option,
    Map<String, String> environment,
  ) => FlutterTool.parse(option ?? environment['FLOX_FLUTTER'] ?? 'flutter');

  final String executable;
  final List<String> leadingArguments;

  String get display => [executable, ...leadingArguments].join(' ');

  List<String> arguments(List<String> rest) => [...leadingArguments, ...rest];

  /// Runs a `--machine` subcommand and decodes the JSON it prints.
  Future<Object?> machine(ProcessRunner run, List<String> rest) async {
    final ProcessResult result;
    try {
      result = await run(executable, arguments(rest));
    } on ProcessException catch (error) {
      throw FlutterToolException(
        '`$display` could not be started: ${error.message}',
      );
    }
    if (result.exitCode != 0) {
      throw FlutterToolException(
        '`$display ${rest.join(' ')}` exited with code ${result.exitCode}.',
      );
    }
    try {
      return jsonDecode(result.stdout as String);
    } on FormatException {
      throw FlutterToolException(
        '`$display ${rest.join(' ')}` did not print JSON.',
      );
    }
  }
}

final class FlutterToolException implements Exception {
  const FlutterToolException(this.message);

  final String message;
}
