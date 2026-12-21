import 'package:args/command_runner.dart';

import '../output/envelope.dart';

/// A command whose whole stdout is one JSON envelope.
///
/// Subclasses return [Evidence] from [collect] or throw [Failure]; the exit
/// code follows from which of the two happened.
abstract class EvidenceCommand extends Command<int> {
  EvidenceCommand(this.out);

  final StringSink out;

  Future<Evidence> collect();

  /// Most commands read options only. The runner then rejects anything
  /// else, so that a mistyped option is not silently ignored.
  @override
  bool get takesArguments => false;

  @override
  Future<int> run() async {
    try {
      final evidence = await collect();
      out.writeln(encodeEnvelope(evidence.toJson(operation: name)));
      return 0;
    } on Failure catch (failure) {
      out.writeln(encodeEnvelope(failure.toJson(operation: name)));
      return failure.code.exitCode;
    }
  }

  @override
  void printUsage() => out.writeln(usage);
}
