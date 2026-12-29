import 'dart:convert';
import 'dart:io';

import 'package:flox/src/cli/compare_command.dart';
import 'package:flox/src/cli/memory_command.dart';
import 'package:flox/src/cli/report_command.dart';
import 'package:flox/src/cli/runner.dart';
import 'package:test/test.dart';

/// Each golden file is the report of a real recording. See fixtures/README.md.
const _goldens = {
  'build_jank.report.json': ['--top=3', 'test/fixtures/build_jank'],
  'animated_images.report.json': ['--top=3', 'test/fixtures/animated_images'],
  'build_jank_short.cpu_top.json': [
    '--view=cpu-top',
    '--top=5',
    'test/fixtures/build_jank_short',
  ],
  'build_jank_short.cpu_packages.json': [
    '--view=cpu-packages',
    '--top=6',
    'test/fixtures/build_jank_short',
  ],
  'build_jank_short.cpu_callers.json': [
    '--view=cpu-callers',
    '--function=expensiveChecksum',
    '--top=5',
    'test/fixtures/build_jank_short',
  ],
  'build_jank_short.slices.json': [
    '--view=slices',
    '--top=8',
    'test/fixtures/build_jank_short',
  ],
};

void main() {
  test('compare of the two fixtures matches fixtures.compare.json', () async {
    final out = StringBuffer();

    final exitCode = await FloxRunner(
      out: out,
      err: StringBuffer(),
      commands: [CompareCommand(out)],
    ).execute([
      'compare',
      '--baseline=test/fixtures/build_jank',
      '--candidate=test/fixtures/build_jank_short',
    ]);

    expect(exitCode, 0);
    expect(
      // The only machine-specific value is where the checkout is.
      jsonDecode(out.toString().replaceAll(Directory.current.path, '<repo>')),
      jsonDecode(
        File('test/fixtures/fixtures.compare.json').readAsStringSync(),
      ),
    );
  });

  test('memory growth between the two snapshots matches its golden', () async {
    final out = StringBuffer();

    final exitCode = await FloxRunner(
      out: out,
      err: StringBuffer(),
      commands: [MemoryCommand(out)],
    ).execute([
      'memory',
      '--snapshot=test/fixtures/memory/after.json',
      '--baseline=test/fixtures/memory/before.json',
      '--top=5',
    ]);

    expect(exitCode, 0);
    expect(
      jsonDecode(out.toString().replaceAll(Directory.current.path, '<repo>')),
      jsonDecode(File('test/fixtures/memory.growth.json').readAsStringSync()),
    );
  });

  for (final MapEntry(key: golden, value: arguments) in _goldens.entries) {
    test('report ${arguments.join(' ')} matches $golden', () async {
      final out = StringBuffer();

      final exitCode = await FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [ReportCommand(out)],
      ).execute(['report', ...arguments]);

      final report = jsonDecode(out.toString()) as Map<String, Object?>;
      // The only machine-specific values.
      final provenance = report['provenance'] as Map<String, Object?>;
      provenance['recording'] = '<recording>';
      for (final input
          in (report['inputs'] as List<Object?>).cast<Map<String, Object?>>()) {
        input['path'] =
            '<recording>/${(input['path'] as String).split('/').last}';
      }

      expect(exitCode, 0);
      expect(
        report,
        jsonDecode(File('test/fixtures/$golden').readAsStringSync()),
      );
    });
  }
}
