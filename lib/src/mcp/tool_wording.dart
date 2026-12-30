import '../cli/commands.dart';

/// Names of the options that tools take as arguments.
final _options = {
  for (final command in evidenceCommands(StringBuffer()))
    ...command.argParser.options.keys,
}..remove('help');

/// Names of the commands that are tools, `launch` among them although the
/// server has its own.
final _tools = {
  for (final command in evidenceCommands(StringBuffer())) command.name,
  'launch',
};

/// A code span, or an option outside of one.
final _spanOrOption = RegExp(r'`([^`]*)`|(?<![\w-])--([a-z]+(?:-[a-z]+)*)');

/// An option inside a code span, with the value written after it.
final _optionInSpan = RegExp(r' --([a-z]+(?:-[a-z]+)*)(?: (?!--)(\S+))?');

/// [text], written for the command line, as a client of the tools needs it.
///
/// It may have no shell, and its tools have arguments and no options:
/// `flox report --view slices` becomes `report view=slices`, and
/// --no-device-stats becomes `device_stats=false`. Commands of other
/// programs, and flox commands that are no tool, stay as they are.
String toolWording(String text) =>
    text.replaceAllMapped(_spanOrOption, (match) {
      final option = match[2];
      if (option != null) {
        final argument = _argument(option);
        return argument == null ? match[0]! : '`$argument`';
      }
      var command = match[1]!;
      if (command.startsWith('flox ')) command = command.substring(5);
      if (!_tools.contains(command.split(' ').first)) return match[0]!;
      final call = command.replaceAllMapped(_optionInSpan, (match) {
        final argument = _argument(match[1]!);
        if (argument == null) return match[0]!;
        final value = match[2];
        return value == null ? ' $argument' : ' $argument=$value';
      });
      return '`$call`';
    });

/// The argument that the option named [option] is, or null when no tool has
/// it.
String? _argument(String option) {
  if (_options.contains(option)) return option.replaceAll('-', '_');
  if (!option.startsWith('no-')) return null;
  final negated = option.substring(3);
  return _options.contains(negated)
      ? '${negated.replaceAll('-', '_')}=false'
      : null;
}

/// [envelope] with [toolWording] in the parts that advise the reader: the
/// failure, the limitations and what `doctor` found. Measured data is left
/// alone.
Map<String, Object?> toolEnvelope(Map<String, Object?> envelope) => {
  ...envelope,
  if (envelope['error'] case final Map<String, Object?> error)
    'error': _reworded(error, const ['message', 'remediation']),
  if (envelope['limitations'] case final List<Object?> limitations)
    'limitations': [
      for (final text in limitations) text is String ? toolWording(text) : text,
    ],
  if (envelope['rows'] case final List<Object?> rows)
    'rows': [
      for (final row in rows)
        row is Map<String, Object?> && row.containsKey('remediation')
            ? _reworded(row, const ['detail', 'remediation'])
            : row,
    ],
};

Map<String, Object?> _reworded(Map<String, Object?> map, List<String> keys) => {
  for (final MapEntry(:key, :value) in map.entries)
    key: value is String && keys.contains(key) ? toolWording(value) : value,
};
