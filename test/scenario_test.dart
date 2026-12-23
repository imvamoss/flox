@TestOn('!windows')
library;

import 'dart:async';
import 'dart:io';

import 'package:flox/src/scenario.dart';
import 'package:test/test.dart';

void main() {
  final never = Completer<void>().future;

  test('runs the command through the shell and reports how it ended', () async {
    final result = await runScenario('echo out; echo err >&2; exit 3', never);

    expect(result.exitCode, 3);
    expect(result.output.split('\n'), unorderedEquals(['out', 'err']));
  });

  test(
    'returns when the command exits, and counts its time to there',
    () async {
      final watch = Stopwatch()..start();

      final result = await runScenario('echo done', never);

      // Waiting for output that had already ended used to cost a second.
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 800)));
      expect(result.elapsed, lessThan(const Duration(milliseconds: 800)));
      expect(result.output, 'done');
    },
  );

  test('counts the time of the command, not of what it left behind', () async {
    final result = await runScenario('sleep 20 & echo started', never);

    expect(result.elapsed, lessThan(const Duration(milliseconds: 800)));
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

  test('a stopped command does not go on to its next line', () async {
    final temp = Directory.systemTemp.createTempSync('flox_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final marker = File('${temp.path}/next_line');

    // Several times: the shell used to win this race only now and then.
    for (var attempt = 0; attempt < 5; attempt++) {
      final stop = Completer<void>();
      Timer(const Duration(milliseconds: 100), stop.complete);
      final result = await runScenario(
        "sleep 30; echo ran > '${marker.path}'",
        stop.future,
      );
      expect(result.exitCode, isNull);
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(marker.existsSync(), isFalse);
  });

  test('does not wait for what the command left in the background', () async {
    final watch = Stopwatch()..start();

    final result = await runScenario('sleep 20 & echo started', never);

    expect(result.exitCode, 0);
    expect(result.output, 'started');
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });
}
