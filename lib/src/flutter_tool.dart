import 'dart:async';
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

/// Runs a process to its end, unless it takes longer than [limit]: then it
/// is stopped and a [ProcessTimedOut] is thrown.
typedef BoundedProcessRunner =
    Future<ProcessResult> Function(
      String executable,
      List<String> arguments,
      Duration limit,
    );

/// A process was stopped because it ran past its limit.
final class ProcessTimedOut implements Exception {
  const ProcessTimedOut(this.output);

  /// What it had printed, standard output then standard error.
  final String output;
}

Future<ProcessResult> runProcessWithin(
  String executable,
  List<String> arguments,
  Duration limit,
) async {
  final process = await Process.start(executable, arguments);
  // As Process.run does: a process that reads input must not wait for it.
  unawaited(process.stdin.close().catchError((Object _) {}));
  final output = [StringBuffer(), StringBuffer()];
  final drained = Future.wait([
    for (final (index, stream) in [process.stdout, process.stderr].indexed)
      stream
          .transform(const Utf8Decoder(allowMalformed: true))
          .forEach(output[index].write),
  ]).then((_) {}, onError: (Object _) {});

  final exitCode = await Future.any<int?>([
    process.exitCode,
    Future<int?>.delayed(limit),
  ]);
  if (exitCode == null) {
    await stopProcessTree(process);
    throw ProcessTimedOut('${output[0]}\n${output[1]}'.trim());
  }
  // Whatever the process left running keeps the pipes open; do not wait
  // for it.
  await drained.timeout(const Duration(seconds: 2), onTimeout: () {});
  return ProcessResult(
    process.pid,
    exitCode,
    output[0].toString(),
    output[1].toString(),
  );
}

/// Stops [process] and the processes it started itself.
///
/// The process goes first: a shell would start its next command the moment
/// the one in progress ended.
Future<void> stopProcessTree(Process process) async {
  var children = const <int>[];
  if (!Platform.isWindows) {
    try {
      final found = await Process.run('pgrep', ['-P', '${process.pid}']);
      children = [
        for (final line in '${found.stdout}'.split('\n'))
          if (int.tryParse(line.trim()) case final pid?) pid,
      ];
    } on ProcessException {
      // Without pgrep, what the process started runs to its end.
    }
  }
  process.kill();
  for (final pid in children) {
    Process.killPid(pid);
  }
}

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
