import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// How a scenario command ended.
final class ScenarioResult {
  const ScenarioResult({
    required this.exitCode,
    required this.elapsed,
    this.output = '',
  });

  /// Null when the command was stopped before it exited.
  final int? exitCode;

  final Duration elapsed;

  /// The end of what the command printed, standard output and error mixed.
  final String output;
}

/// Runs a shell command that drives the app, until it exits or [stop]
/// completes. Throws [ProcessException] when it cannot be started.
typedef ScenarioRunner =
    Future<ScenarioResult> Function(String command, Future<void> stop);

const _outputTailLength = 2000;

/// Runs [command] through the system shell.
Future<ScenarioResult> runScenario(String command, Future<void> stop) async {
  final watch = Stopwatch()..start();
  final process =
      Platform.isWindows
          ? await Process.start('cmd', ['/c', command])
          : await Process.start('/bin/sh', ['-c', command]);
  // A command that reads input would otherwise wait for it forever.
  unawaited(process.stdin.close().catchError((Object _) {}));

  var output = '';
  final streams = [
    for (final stream in [process.stdout, process.stderr])
      stream.transform(const Utf8Decoder(allowMalformed: true)).listen((text) {
        output += text;
        if (output.length > _outputTailLength) {
          output = output.substring(output.length - _outputTailLength);
        }
      }),
  ];
  // Asked for now: a stream that has already ended when it is asked never
  // answers, and a command's output usually ends before its exit is known.
  final drained = Future.wait([
    for (final stream in streams) stream.asFuture<void>(),
  ]).then((_) {}, onError: (Object _) {});

  final exitCode = await Future.any<int?>([
    process.exitCode,
    stop.then((_) => null),
  ]);
  final elapsed = watch.elapsed;
  if (exitCode == null) {
    // Stopping the shell alone would leave the command it is running.
    if (!Platform.isWindows) {
      try {
        await Process.run('pkill', ['-TERM', '-P', '${process.pid}']);
      } on ProcessException {
        // Without pkill, the command in progress runs to its end.
      }
    }
    process.kill();
  } else {
    // Whatever the command left running keeps the pipes open; do not wait
    // for it.
    await drained.timeout(const Duration(seconds: 1), onTimeout: () {});
  }
  for (final stream in streams) {
    unawaited(stream.cancel());
  }
  return ScenarioResult(
    exitCode: exitCode,
    elapsed: elapsed,
    output: output.trim(),
  );
}
