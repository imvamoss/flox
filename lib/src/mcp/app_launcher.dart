import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../cli/launch_command.dart';
import '../flutter_tool.dart';
import '../output/envelope.dart';
import '../vm/app_connection.dart';

/// Starts a process whose output is read through pipes.
typedef ProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      String? workingDirectory,
    });

/// Runs one app in profile mode for as long as the server lives.
///
/// The command line's `launch` hands the terminal to Flutter. A server
/// cannot: its standard output carries the protocol.
final class AppLauncher {
  AppLauncher({
    ProcessStarter start = Process.start,
    Map<String, String>? environment,
    Duration pollInterval = const Duration(milliseconds: 250),
    Duration quitGrace = const Duration(seconds: 5),
  }) : _start = start,
       _environment = environment ?? Platform.environment,
       _pollInterval = pollInterval,
       _quitGrace = quitGrace;

  static const _outputTailLength = 4000;

  final ProcessStarter _start;
  final Map<String, String> _environment;
  final Duration _pollInterval;
  final Duration _quitGrace;

  Process? _process;
  File? _uriFile;
  String _output = '';

  /// Builds and runs the app in [directory], and returns once its VM
  /// Service URI is in a file, or throws a [Failure].
  Future<Evidence> launch({
    String? directory,
    String? flutter,
    List<String> flutterArguments = const [],
    Duration timeout = const Duration(minutes: 10),
  }) async {
    if (_process != null) {
      throw Failure(
        FailureCode.invalidInput,
        'The app this server launched is still running.',
        remediation: 'Call stop_app first, or go on using it.',
        details: {'uri_file': _uriFile?.path},
      );
    }
    rejectReservedArguments(flutterArguments);
    final tool = FlutterTool.resolve(flutter, _environment);
    final appDirectory = p.normalize(
      p.absolute(directory ?? Directory.current.path),
    );
    if (!Directory(appDirectory).existsSync()) {
      throw Failure(
        FailureCode.missingOrChangedInput,
        '$appDirectory is not a directory.',
        remediation: 'Pass the directory of the Flutter app as directory.',
      );
    }
    final uriFile = File(p.join(appDirectory, defaultServiceUriFile));
    try {
      // A URI left by an earlier run would point at a dead app.
      if (uriFile.existsSync()) uriFile.deleteSync();
      uriFile.parent.createSync(recursive: true);
    } on FileSystemException catch (error) {
      throw Failure(
        FailureCode.ioFailure,
        'Could not prepare ${uriFile.path}: ${error.message}',
      );
    }

    final arguments = tool.arguments([
      'run',
      '--profile',
      '--vmservice-out-file=${uriFile.path}',
      ...flutterArguments,
    ]);
    final watch = Stopwatch()..start();
    final Process process;
    try {
      process = await _start(
        tool.executable,
        arguments,
        workingDirectory: appDirectory,
      );
    } on ProcessException catch (error) {
      throw Failure(
        FailureCode.unavailableCapability,
        '`${tool.display}` could not be started: ${error.message}',
        remediation: 'Install Flutter, or pass flutter as "fvm flutter".',
      );
    }
    _output = '';
    for (final stream in [process.stdout, process.stderr]) {
      stream.transform(const Utf8Decoder(allowMalformed: true)).listen((text) {
        _output += text;
        if (_output.length > _outputTailLength) {
          _output = _output.substring(_output.length - _outputTailLength);
        }
      }, onError: (Object _) {});
    }
    _process = process;
    _uriFile = uriFile;
    int? exitCode;
    unawaited(
      process.exitCode.then((code) {
        exitCode = code;
        // The app stopped by itself, or was stopped.
        if (identical(_process, process)) _forget();
      }),
    );

    while (!_hasUri(uriFile)) {
      if (exitCode != null) {
        throw Failure(
          FailureCode.unavailableCapability,
          '`${tool.display} run --profile` exited with code $exitCode before '
          'the app was running.',
          remediation:
              'Read output_tail for the cause. Run `flutter devices` to '
              'check that a device is connected, and pass it as -d.',
          details: {'output_tail': _output.trim()},
        );
      }
      if (watch.elapsed > timeout) {
        await stop();
        throw Failure(
          FailureCode.unavailableCapability,
          'The app was not running after ${timeout.inSeconds} seconds, so '
          'the launch was stopped.',
          remediation:
              'Read output_tail for what it was doing, and pass a longer '
              'timeout if the build needs it.',
          details: {'output_tail': _output.trim()},
        );
      }
      await Future<void>.delayed(_pollInterval);
    }

    return Evidence(
      provenance: {
        'directory': appDirectory,
        'command': [tool.executable, ...arguments].join(' '),
      },
      metrics: {
        'status': 'running',
        'uri_file': uriFile.path,
        'pid': process.pid,
        'launch_duration_us': watch.elapsedMicroseconds,
      },
      limitations: const [
        'The app runs until stop_app is called or this server exits. Pass '
            'uri_file to the tools that read from the app.',
      ],
    );
  }

  /// Stops the app that [launch] started, if it is still running.
  Future<Evidence> stop() async {
    final process = _process;
    if (process == null) {
      return const Evidence(metrics: {'status': 'not_running'});
    }
    final exited = process.exitCode;
    try {
      // What a person would type into `flutter run`.
      process.stdin.write('q');
      await process.stdin.flush();
    } on Object {
      // The process is already going away.
    }
    await exited.timeout(
      _quitGrace,
      onTimeout: () {
        process.kill();
        return exited;
      },
    );
    _forget();
    return const Evidence(metrics: {'status': 'stopped'});
  }

  void _forget() {
    final uriFile = _uriFile;
    _process = null;
    _uriFile = null;
    try {
      if (uriFile != null && uriFile.existsSync()) uriFile.deleteSync();
    } on FileSystemException {
      // A stale file is replaced by the next launch.
    }
  }

  static bool _hasUri(File file) {
    try {
      return file.existsSync() && file.readAsStringSync().trim().isNotEmpty;
    } on FileSystemException {
      return false;
    }
  }
}
