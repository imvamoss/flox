import 'dart:convert';

import 'package:flox/src/cli/evidence_command.dart';
import 'package:flox/src/cli/runner.dart';
import 'package:flox/src/output/envelope.dart';
import 'package:flox/src/version.dart';
import 'package:test/test.dart';

void main() {
  late StringBuffer out;
  late StringBuffer err;

  setUp(() {
    out = StringBuffer();
    err = StringBuffer();
  });

  Future<int> run(
    List<String> arguments, {
    Future<Evidence> Function()? probe,
  }) {
    return FloxRunner(
      out: out,
      err: err,
      commands: [if (probe != null) _ProbeCommand(out, probe)],
    ).execute(arguments);
  }

  Map<String, Object?> envelope() =>
      jsonDecode(out.toString()) as Map<String, Object?>;

  test('--version prints the package version', () async {
    expect(await run(['--version']), 0);
    expect(out.toString().trim(), 'flox $packageVersion');
  });

  test('--help prints usage as text', () async {
    expect(await run(['--help']), 0);
    expect(out.toString(), contains('Usage: flox <command> [arguments]'));
  });

  test('an unknown command is an INVALID_INPUT envelope', () async {
    expect(await run(['nope']), 64);
    expect(envelope(), containsPair('ok', false));
    expect(envelope()['error'], containsPair('code', 'INVALID_INPUT'));
  });

  test('a command prints its evidence and exits 0', () async {
    final exitCode = await run([
      'probe',
    ], probe: () async => const Evidence(metrics: {'frame_count': 3}));

    expect(exitCode, 0);
    expect(envelope(), containsPair('operation', 'probe'));
    expect(envelope()['metrics'], {'frame_count': 3});
  });

  test('a Failure becomes an envelope with its exit code', () async {
    final exitCode = await run(
      ['probe'],
      probe:
          () =>
              throw const Failure(
                FailureCode.unavailableCapability,
                'No device is connected.',
              ),
    );

    expect(exitCode, 69);
    expect(envelope(), containsPair('operation', 'probe'));
    expect(envelope()['error'], containsPair('code', 'UNAVAILABLE_CAPABILITY'));
  });

  test('an unexpected error is INTERNAL with the stack on stderr', () async {
    final exitCode = await run([
      'probe',
    ], probe: () => throw StateError('boom'));

    expect(exitCode, 70);
    expect(envelope()['error'], containsPair('code', 'INTERNAL'));
    expect(err.toString(), contains('runner_test.dart'));
  });

  test('command help goes to the injected sink', () async {
    expect(
      await run(['probe', '--help'], probe: () async => const Evidence()),
      0,
    );
    expect(out.toString(), contains('Usage: flox probe'));
  });
}

final class _ProbeCommand extends EvidenceCommand {
  _ProbeCommand(super.out, this._collect);

  final Future<Evidence> Function() _collect;

  @override
  String get name => 'probe';

  @override
  String get description => 'Test command.';

  @override
  Future<Evidence> collect() => _collect();
}
