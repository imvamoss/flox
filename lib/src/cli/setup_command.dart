import 'dart:io';

import 'package:path/path.dart' as p;

import '../output/envelope.dart';
import '../skill/flutter_perf_skill.dart';
import '../version.dart';
import 'evidence_command.dart';

/// Installs the agent skill that teaches how to investigate with flox.
final class SetupCommand extends EvidenceCommand {
  SetupCommand(
    super.out, {
    Map<String, String>? environment,
    Directory? workingDirectory,
  }) : _environment = environment ?? Platform.environment,
       _workingDirectory = workingDirectory ?? Directory.current {
    argParser
      ..addFlag(
        'user',
        negatable: false,
        help:
            'Install for every project of this user, in ~/.claude/skills, '
            'instead of this project\'s .claude/skills.',
      )
      ..addOption(
        'dir',
        help:
            'Install into this skills directory instead, for an agent that '
            'reads skills from somewhere else.',
        valueHelp: 'skills directory',
      );
  }

  static const _skillName = 'flutter-perf';

  final Map<String, String> _environment;
  final Directory _workingDirectory;

  @override
  String get name => 'setup';

  @override
  String get description =>
      'Install the $_skillName agent skill, which teaches a coding agent to '
      'investigate Flutter performance with flox. Replaces an earlier '
      'copy.';

  @override
  Future<Evidence> collect() async {
    final results = argResults!;
    if (results.rest.isNotEmpty) {
      throw Failure(
        FailureCode.invalidInput,
        'setup takes no arguments, but got "${results.rest.first}".',
      );
    }
    final file = File(p.join(_skillsDirectory(), _skillName, 'SKILL.md'));

    final String status;
    try {
      if (!file.existsSync()) {
        status = 'created';
      } else if (file.readAsStringSync() == flutterPerfSkill) {
        status = 'unchanged';
      } else {
        status = 'updated';
      }
      if (status != 'unchanged') {
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(flutterPerfSkill);
      }
    } on FileSystemException catch (error) {
      throw Failure(
        FailureCode.ioFailure,
        'Could not write ${file.path}: ${error.message}',
      );
    }

    return Evidence(
      provenance: const {'flox_version': packageVersion},
      metrics: {
        'skill': _skillName,
        'path': p.normalize(file.absolute.path),
        'status': status,
      },
      limitations: const [
        'The skill is installed where Claude Code looks for skills. Another '
            'agent may read them from a different directory; pass --dir.',
        'An agent loads its skills when a session starts. Start a new '
            'session to use this one.',
      ],
    );
  }

  String _skillsDirectory() {
    final results = argResults!;
    final dir = results.option('dir');
    if (dir != null && results.flag('user')) {
      throw const Failure(
        FailureCode.invalidInput,
        '--user and --dir both say where to install. Pass one.',
      );
    }
    if (dir != null) return dir;
    if (!results.flag('user')) {
      return p.join(_workingDirectory.path, '.claude', 'skills');
    }
    final home = _environment['HOME'] ?? _environment['USERPROFILE'];
    if (home == null || home.isEmpty) {
      throw const Failure(
        FailureCode.invalidInput,
        'The home directory is unknown, so --user has nowhere to install.',
        remediation: 'Pass --dir with the skills directory instead.',
      );
    }
    return p.join(home, '.claude', 'skills');
  }
}
