import 'dart:typed_data';

import 'package:flox/src/cpu/perfetto_samples.dart';
import 'package:test/test.dart';

import '../support/perfetto_trace.dart';

void main() {
  final trace = perfettoTrace(
    functions: const [
      ('never sampled', 'file:///home/someone/app/lib/other.dart'),
      ('Tile.build', 'file:///home/someone/app/lib/tile.dart'),
      ('memcpy', null),
      ('phở', 'file:///home/someone/app/lib/tile.dart'),
    ],
    samples: const [
      (timestampUs: 366336898, stack: [2, 1]),
      (timestampUs: 366337898, stack: [3, 1]),
      (timestampUs: 366338898, stack: [2, 1]),
    ],
  );

  test('reads the stacks innermost first, and only sampled functions', () {
    final decoded = PerfettoSamples.decode(trace);

    expect(decoded.functions.map((f) => f.name), [
      'memcpy',
      'Tile.build',
      'phở',
    ]);
    expect(decoded.functions.map((f) => f.path), [
      null,
      'file:///home/someone/app/lib/tile.dart',
      'file:///home/someone/app/lib/tile.dart',
    ]);
    expect(decoded.samples.map((s) => s.stack), [
      [0, 1],
      [2, 1],
      // The third refers to the stack that came with the first.
      [0, 1],
    ]);
    expect(decoded.samples.map((s) => s.timestampUs), [
      366336898,
      366337898,
      366338898,
    ]);
  });

  test('a trace without samples is empty', () {
    final decoded = PerfettoSamples.decode(
      perfettoTrace(functions: const [('a', null)], samples: const []),
    );

    expect(decoded.functions, isEmpty);
    expect(decoded.samples, isEmpty);
  });

  test('refuses what is cut short, or is no trace', () {
    for (final bytes in [
      Uint8List.sublistView(trace, 0, trace.length - 3),
      Uint8List.fromList('{"type":"CpuSamples"}'.codeUnits),
      Uint8List.fromList(List.filled(20, 0xff)),
    ]) {
      expect(() => PerfettoSamples.decode(bytes), throwsFormatException);
    }
  });

  test('passes over fixed-size fields, and refuses unknown ones', () {
    final fixed = Uint8List.fromList([
      ...[0x09, 1, 2, 3, 4, 5, 6, 7, 8],
      ...[0x0d, 1, 2, 3, 4],
      ...trace,
    ]);

    expect(PerfettoSamples.decode(fixed).samples, hasLength(3));
    // Wire type 3, the start of a group.
    expect(
      () => PerfettoSamples.decode(Uint8List.fromList([0x0b])),
      throwsFormatException,
    );
  });

  test('refuses a sample whose stack it does not have', () {
    // One packet, with one sample, of stack 9.
    final bytes = Uint8List.fromList([0x0a, 5, 0x92, 0x04, 2, 0x20, 9]);

    expect(() => PerfettoSamples.decode(bytes), throwsFormatException);
  });
}
