@TestOn('!windows')
library;

import 'dart:async';

import 'package:flox/src/scenario.dart';
import 'package:test/test.dart';

void main() {
  final never = Completer<void>().future;

  test('runs the command through the shell and reports how it ended', () async {
    final result = await runScenario('echo out; echo err >&2; exit 3', never);

    expect(result.exitCode, 3);
    expect(result.output.split('\n'), unorderedEquals(['out', 'err']));
  });

  test('keeps only the end of a long output', () async {
    final result = await runScenario(
      'i=0; while [ \$i -lt 400 ]; do echo line-\$i; i=\$((i+1)); done',
      never,
    );

    expect(result.exitCode, 0);
    expect(result.output.length, lessThanOrEqualTo(2000));
    expect(result.output, endsWith('line-399'));
  });

  test('stops a command that is still running when told to', () async {
    final watch = Stopwatch()..start();

    final result = await runScenario(
      'sleep 30',
      Future<void>.delayed(const Duration(milliseconds: 200)),
    );

    expect(result.exitCode, isNull);
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('does not wait for what the command left in the background', () async {
    final watch = Stopwatch()..start();

    final result = await runScenario('sleep 20 & echo started', never);

    expect(result.exitCode, 0);
    expect(result.output, 'started');
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });
}
