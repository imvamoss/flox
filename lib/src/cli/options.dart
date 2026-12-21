import 'package:args/args.dart';

import '../output/envelope.dart';

const _maxDuration = Duration(minutes: 10);
const _maxTop = 200;

void addTopOption(ArgParser parser) => parser.addOption(
  'top',
  help: 'How many rows to list (0 to $_maxTop).',
  defaultsTo: '10',
);

int parseTop(ArgResults results) {
  final text = results.option('top')!;
  final top = int.tryParse(text);
  if (top == null || top < 0 || top > _maxTop) {
    throw Failure(
      FailureCode.invalidInput,
      '--top must be a whole number from 0 to $_maxTop, not "$text".',
    );
  }
  return top;
}

/// Parses `15s`, `500ms`, `2m`, or a bare number of seconds.
Duration parseDuration(String text) {
  final match = RegExp(r'^(\d+)(ms|s|m)?$').firstMatch(text.trim());
  final amount = match == null ? null : int.tryParse(match.group(1)!);
  final duration = switch ((amount, match?.group(2))) {
    (final int n, 'ms') => Duration(milliseconds: n),
    (final int n, 'm') => Duration(minutes: n),
    (final int n, _) => Duration(seconds: n),
    _ => null,
  };
  if (duration == null ||
      duration <= Duration.zero ||
      duration > _maxDuration) {
    throw Failure(
      FailureCode.invalidInput,
      '--duration must be between 1ms and ${_maxDuration.inMinutes}m, '
      'not "$text".',
      remediation: 'Use a value such as 15s, 500ms or 2m.',
    );
  }
  return duration;
}
