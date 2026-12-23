@TestOn('!windows')
library;

import 'dart:io';

import 'package:flox/src/flutter_tool.dart';
import 'package:test/test.dart';

void main() {
  test('runProcessWithin gives the exit code and both outputs', () async {
    final result = await runProcessWithin('/bin/sh', [
      '-c',
      'echo out; echo err >&2; exit 3',
    ], const Duration(seconds: 30));

    expect(result.exitCode, 3);
    expect(result.stdout, 'out\n');
    expect(result.stderr, 'err\n');
  });

  test('runProcessWithin stops a process that runs past its limit', () async {
    final temp = Directory.systemTemp.createTempSync('flox_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final marker = File('${temp.path}/next_line');

    final watch = Stopwatch()..start();
    await expectLater(
      runProcessWithin('/bin/sh', [
        '-c',
        "echo installing; sleep 30; echo ran > '${marker.path}'",
      ], const Duration(milliseconds: 300)),
      throwsA(
        isA<ProcessTimedOut>().having(
          (timedOut) => timedOut.output,
          'output',
          'installing',
        ),
      ),
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));

    // Neither the shell's next line nor the command it was running go on.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(marker.existsSync(), isFalse);
  });

  test('runProcessWithin says when the program is missing', () async {
    await expectLater(
      runProcessWithin(
        '/nonexistent/flox-test',
        [],
        const Duration(seconds: 1),
      ),
      throwsA(isA<ProcessException>()),
    );
  });
}
