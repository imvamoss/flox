import 'dart:convert';
import 'dart:io';

import 'package:flox/src/cli/runner.dart';
import 'package:flox/src/cli/setup_command.dart';
import 'package:flox/src/skill/flutter_perf_skill.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late StringBuffer out;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('flox_setup_');
    out = StringBuffer();
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Future<int> setup(
    List<String> arguments, {
    Map<String, String> environment = const {},
  }) {
    return FloxRunner(
      out: out,
      err: StringBuffer(),
      commands: [
        SetupCommand(
          out,
          environment: environment,
          workingDirectory: Directory(p.join(temp.path, 'app')),
        ),
      ],
    ).execute(['setup', ...arguments]);
  }

  Map<String, Object?> envelope() =>
      jsonDecode(out.toString()) as Map<String, Object?>;
  Map<String, Object?> metrics() =>
      envelope()['metrics'] as Map<String, Object?>;

  test('the embedded skill is the one in skills/', () {
    expect(
      flutterPerfSkill,
      File('skills/flutter-perf/SKILL.md').readAsStringSync(),
      reason: 'Run `dart run tool/embed_skill.dart` after editing the skill.',
    );
  });

  test('the skill has the front matter an agent needs to find it', () {
    final lines = const LineSplitter().convert(flutterPerfSkill);

    expect(lines.first, '---');
    expect(lines[1], 'name: flutter-perf');
    expect(lines[2], startsWith('description:'));
    expect(lines.skip(1), contains('---'));
  });

  test('installs into the project by default', () async {
    final path = p.join(
      temp.path,
      'app',
      '.claude',
      'skills',
      'flutter-perf',
      'SKILL.md',
    );

    expect(await setup([]), 0);

    expect(File(path).readAsStringSync(), flutterPerfSkill);
    expect(metrics(), {
      'skill': 'flutter-perf',
      'path': path,
      'status': 'created',
    });
  });

  test('says when the installed copy is current or was replaced', () async {
    await setup([]);
    out.clear();

    await setup([]);
    expect(metrics()['status'], 'unchanged');

    File(metrics()['path'] as String).writeAsStringSync('an older skill');
    out.clear();
    await setup([]);
    expect(metrics()['status'], 'updated');
    expect(
      File(metrics()['path'] as String).readAsStringSync(),
      flutterPerfSkill,
    );
  });

  test('--user installs under the home directory', () async {
    final home = p.join(temp.path, 'home');

    expect(await setup(['--user'], environment: {'HOME': home}), 0);

    expect(
      metrics()['path'],
      p.join(home, '.claude', 'skills', 'flutter-perf', 'SKILL.md'),
    );
  });

  test('--user without a known home directory is invalid input', () async {
    expect(await setup(['--user']), 64);
  });

  test('--dir installs into another skills directory', () async {
    final skills = p.join(temp.path, 'agent', 'skills');

    expect(await setup(['--dir=$skills']), 0);

    expect(metrics()['path'], p.join(skills, 'flutter-perf', 'SKILL.md'));
  });

  test('rejects --user with --dir, and stray arguments', () async {
    expect(
      await setup(['--user', '--dir=x'], environment: {'HOME': temp.path}),
      64,
    );
    out.clear();
    expect(await setup(['somewhere']), 64);
  });

  test('a directory that cannot be written is an I/O failure', () async {
    final blocker = File(p.join(temp.path, 'file'))..writeAsStringSync('');

    expect(await setup(['--dir=${blocker.path}']), 74);
  });
}
