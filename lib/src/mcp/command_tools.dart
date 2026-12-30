import 'dart:convert';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';

import '../cli/commands.dart';
import '../cli/runner.dart';
import '../output/envelope.dart';
import 'mcp_tool.dart';
import 'tool_wording.dart';

/// An argument that the command line takes without an option name.
typedef _Positional =
    ({String name, String description, bool list, bool required});

const _positional = <String, _Positional>{
  'report': (
    name: 'recording',
    description: 'The recording directory that `record` reported.',
    list: false,
    required: true,
  ),
  'startup': (
    name: 'flutter_args',
    description:
        'Arguments for `flutter run`, one per item, such as '
        '["--flavor", "dev", "-d", "<device id>"].',
    list: true,
    required: false,
  ),
};

/// Commands that neither touch an app nor write a file.
const _readOnly = {'report', 'compare'};

/// Options that run a shell command, offered only when the person who
/// started the server allowed it.
const _shellOptions = {
  'record': {'run', 'repeat'},
};

/// One tool for each command that [commands] makes: same name, and one
/// argument for each option, with `-` written as `_`.
///
/// Without [allowRun], options that run a shell command are left out and
/// refused.
List<McpTool> commandTools(
  CommandFactory commands, {
  required bool allowRun,
  StringSink? err,
}) => [
  for (final command in commands(StringBuffer()))
    _commandTool(command, commands, allowRun: allowRun, err: err),
];

McpTool _commandTool(
  Command<int> command,
  CommandFactory commands, {
  required bool allowRun,
  StringSink? err,
}) {
  final name = command.name;
  final withheld = allowRun ? const <String>{} : _shellOptions[name] ?? {};
  final options = {
    for (final option in command.argParser.options.values)
      if (option.name != 'help' &&
          !option.hide &&
          !withheld.contains(option.name))
        option.name.replaceAll('-', '_'): option,
  };
  final positional = _positional[name];

  Future<ToolOutput> call(Map<String, Object?> arguments) async {
    final argv = <String>[name];
    final rest = <String>[];
    for (final MapEntry(:key, :value) in arguments.entries) {
      if (value == null) continue;
      if (positional != null && key == positional.name) {
        rest.addAll(_strings(key, value, list: positional.list));
        continue;
      }
      final option = options[key];
      if (option == null) {
        final withheldHere = withheld.contains(key.replaceAll('_', '-'));
        throw Failure(
          FailureCode.invalidInput,
          withheldHere
              ? 'The $key argument runs a shell command, which this server '
                  'was not started to allow.'
              : '$name has no argument "$key".',
          remediation:
              withheldHere
                  ? 'Whoever configured the server can start it as '
                      '`flox mcp --allow-run`.'
                  : 'Its arguments are: '
                      '${[if (positional != null) positional.name, ...options.keys].join(', ')}.',
        );
      }
      if (option.isFlag) {
        if (value is! bool) {
          throw Failure(
            FailureCode.invalidInput,
            '$key must be true or false, not ${_show(value)}.',
          );
        }
        if (value) {
          argv.add('--${option.name}');
        } else if (option.negatable ?? false) {
          argv.add('--no-${option.name}');
        }
      } else {
        for (final text in _strings(
          key,
          value,
          list: option.isMultiple,
          kind: _isCount(option) ? 'a whole number' : 'text',
        )) {
          // The command line would refuse it too, but refer to its help.
          if (option.allowed case final allowed? when !allowed.contains(text)) {
            throw Failure(
              FailureCode.invalidInput,
              '"$text" is not an allowed value for $key.',
              remediation: 'Its values are: ${allowed.join(', ')}.',
            );
          }
          argv.add('--${option.name}=$text');
        }
      }
    }
    if (positional != null && positional.required && rest.isEmpty) {
      throw Failure(
        FailureCode.invalidInput,
        '$name needs the ${positional.name} argument.',
      );
    }
    if (rest.isNotEmpty) argv.addAll(['--', ...rest]);

    final out = StringBuffer();
    final exitCode = await FloxRunner(
      out: out,
      err: err ?? StringBuffer(),
      commands: commands(out),
    ).execute(argv);
    return (text: _compact(out.toString().trimRight()), ok: exitCode == 0);
  }

  return McpTool(
    name: name,
    description: toolWording(command.description),
    readOnly: _readOnly.contains(name),
    inputSchema: {
      'type': 'object',
      'properties': {
        if (positional != null)
          positional.name: {
            'description': positional.description,
            if (positional.list) ...{
              'type': 'array',
              'items': {'type': 'string'},
            } else
              'type': 'string',
          },
        for (final MapEntry(:key, value: option) in options.entries)
          key: _schema(option),
      },
      if ([
            if (positional != null && positional.required) positional.name,
            for (final MapEntry(:key, value: option) in options.entries)
              if (option.mandatory) key,
          ]
          case final required when required.isNotEmpty)
        'required': required,
      'additionalProperties': false,
    },
    call: (arguments) async {
      try {
        return await call(arguments);
      } on Failure catch (failure) {
        return (
          text: compactEnvelope(toolEnvelope(failure.toJson(operation: name))),
          ok: false,
        );
      }
    },
  );
}

/// Whether [option] takes a whole number. An [ArgParser] knows text only, so
/// its default tells.
bool _isCount(Option option) =>
    option.isSingle && int.tryParse('${option.defaultsTo}') != null;

Map<String, Object?> _schema(Option option) => {
  if (option.help case final help?)
    'description': toolWording(
      [
        help,
        for (final MapEntry(:key, :value)
            in (option.allowedHelp ?? const {}).entries)
          '- $key: $value',
      ].join('\n'),
    ),
  if (option.isFlag) ...{
    'type': 'boolean',
    if (option.defaultsTo != null) 'default': option.defaultsTo,
  } else if (option.isMultiple) ...{
    'type': 'array',
    'items': {'type': 'string'},
  } else if (_isCount(option)) ...{
    'type': 'integer',
    'default': int.parse('${option.defaultsTo}'),
  } else ...{
    'type': 'string',
    if (option.allowed != null) 'enum': option.allowed,
    if (option.defaultsTo != null) 'default': option.defaultsTo,
  },
};

/// The text of [value] for the command line: one string, or one for each
/// item when [list]. A number may come as text, and text as a number;
/// [kind] is what the argument should have been.
List<String> _strings(
  String key,
  Object value, {
  required bool list,
  String kind = 'text',
}) {
  final values = value is List<Object?> ? value : [value];
  if (!list && value is List<Object?>) {
    throw Failure(
      FailureCode.invalidInput,
      '$key takes one value, not a list.',
    );
  }
  return [
    for (final item in values)
      if (item is String)
        item
      else if (item is num)
        // JSON has one kind of number: 3.0 is a whole one.
        '${item.isFinite && item == item.truncate() ? item.truncate() : item}'
      else
        throw Failure(
          FailureCode.invalidInput,
          '$key must be $kind, not ${_show(item)}.',
        ),
  ];
}

/// What a command printed, worded for tools and written by
/// [compactEnvelope].
String _compact(String printed) {
  try {
    return compactEnvelope(
      toolEnvelope(jsonDecode(printed) as Map<String, Object?>),
    );
  } on FormatException {
    // Usage text, which a command prints when asked for help.
    return printed;
  }
}

String _show(Object? value) => value is String ? '"$value"' : '$value';
