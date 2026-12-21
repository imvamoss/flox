import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../flutter_tool.dart';
import '../output/envelope.dart';
import '../vm/app_connection.dart';

/// Runs the app in profile mode and leaves its VM Service URI in a file for
/// the other commands. Stays in the foreground until the app stops.
final class LaunchCommand extends Command<int> {
  LaunchCommand(
    this._out, {
    ProcessLauncher launch = launchProcess,
    Map<String, String>? environment,
  }) : _launch = launch,
       _environment = environment ?? Platform.environment {
    argParser
      ..addOption(
        'flutter',
        help:
            'The Flutter command, e.g. "fvm flutter". '
            'Defaults to \$FLOX_FLUTTER, then "flutter".',
      )
      ..addOption(
        'uri-file',
        help: 'Where to write the VM Service URI.',
        defaultsTo: defaultServiceUriFile,
      );
  }

  final StringSink _out;
  final ProcessLauncher _launch;
  final Map<String, String> _environment;

  @override
  String get name => 'launch';

  @override
  String get description =>
      'Run the app in the current directory in profile mode.';

  @override
  String get invocation => 'flox launch [options] [-- <flutter run arguments>]';

  @override
  Future<int> run() async {
    final passthrough = argResults!.rest;
    rejectReservedArguments(passthrough);

    final flutter = FlutterTool.resolve(
      argResults!.option('flutter'),
      _environment,
    );
    final uriFile = File(p.absolute(argResults!.option('uri-file')!));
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

    try {
      return await _launch(
        flutter.executable,
        flutter.arguments([
          'run',
          '--profile',
          '--vmservice-out-file=${uriFile.path}',
          ...passthrough,
        ]),
      );
    } on ProcessException catch (error) {
      throw Failure(
        FailureCode.unavailableCapability,
        '`${flutter.display}` could not be started: ${error.message}',
        remediation:
            'Install Flutter, or point at it with --flutter "fvm flutter".',
      );
    } finally {
      if (uriFile.existsSync()) uriFile.deleteSync();
    }
  }

  @override
  void printUsage() => _out.writeln(usage);
}

const _reserved = ['--debug', '--release', '--profile', '--vmservice-out-file'];

/// Throws when [flutterArguments] set what a launch decides for itself.
void rejectReservedArguments(Iterable<String> flutterArguments) {
  for (final argument in flutterArguments) {
    if (_reserved.contains(argument.split('=').first)) {
      throw Failure(
        FailureCode.invalidInput,
        '$argument cannot be passed to launch.',
        remediation:
            'launch always runs a profile build and manages the VM Service '
            'URI file itself. Remove the argument.',
      );
    }
  }
}
