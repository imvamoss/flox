import 'dart:io';

/// Copies the agent skill into the Dart source `flox setup` installs it
/// from, so the command works however flox itself was installed.
///
/// Run from the repository root after editing the skill:
/// `dart run tool/embed_skill.dart`.
void main() {
  final skill = File('skills/flutter-perf/SKILL.md').readAsStringSync();
  if (skill.contains("'''")) {
    stderr.writeln("The skill cannot contain ''' while it is embedded raw.");
    exitCode = 1;
    return;
  }
  File('lib/src/skill/flutter_perf_skill.dart').writeAsStringSync('''
// Generated from skills/flutter-perf/SKILL.md by tool/embed_skill.dart.
// Edit the skill, then run `dart run tool/embed_skill.dart`.

/// The flutter-perf agent skill, as `flox setup` installs it.
const flutterPerfSkill = r\'\'\'
$skill\'\'\';
''');
}
