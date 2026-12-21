import 'package:args/args.dart';
import 'package:args/command_runner.dart';

import '../output/envelope.dart';
import '../version.dart';

/// The `flox` command line.
///
/// Help and version are plain text. Everything else, including a rejected
/// command line, is one JSON envelope on [out].
final class FloxRunner extends CommandRunner<int> {
  FloxRunner({
    required StringSink out,
    required StringSink err,
    Iterable<Command<int>> commands = const [],
  }) : _out = out,
       _err = err,
       super(
         'flox',
         'Bounded runtime performance evidence for Flutter apps, '
             'built for coding agents.',
       ) {
    argParser.addFlag(
      'version',
      negatable: false,
      help: 'Print the flox version.',
    );
    commands.forEach(addCommand);
  }

  final StringSink _out;
  final StringSink _err;

  /// Runs [arguments] and returns the process exit code. Never throws.
  Future<int> execute(Iterable<String> arguments) async {
    try {
      return await run(arguments) ?? 0;
    } on UsageException catch (error) {
      return _fail(
        Failure(
          FailureCode.invalidInput,
          error.message,
          remediation: 'Run `flox --help` to list commands and options.',
        ),
      );
    } on Failure catch (failure) {
      return _fail(failure);
    } catch (error, stackTrace) {
      _err.writeln(stackTrace);
      return _fail(Failure(FailureCode.internal, error.toString()));
    }
  }

  @override
  Future<int?> runCommand(ArgResults topLevelResults) async {
    if (topLevelResults.flag('version')) {
      _out.writeln('flox $packageVersion');
      return 0;
    }
    return super.runCommand(topLevelResults);
  }

  @override
  void printUsage() => _out.writeln(usage);

  int _fail(Failure failure) {
    _out.writeln(encodeEnvelope(failure.toJson()));
    return failure.code.exitCode;
  }
}
