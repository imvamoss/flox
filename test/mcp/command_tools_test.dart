import 'dart:convert';
import 'dart:io';

import 'package:flox/src/cli/commands.dart';
import 'package:flox/src/cli/memory_command.dart';
import 'package:flox/src/cli/record_command.dart';
import 'package:flox/src/cli/report_command.dart';
import 'package:flox/src/cli/startup_command.dart';
import 'package:flox/src/mcp/command_tools.dart';
import 'package:flox/src/mcp/mcp_tool.dart';
import 'package:flox/src/memory/memory_snapshot.dart';
import 'package:flox/src/scenario.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/fake_app.dart';

void main() {
  late Directory temp;
  late FakeApp app;
  final scenarios = <String>[];
  final flutterRuns = <List<String>>[];

  setUp(() {
    temp = Directory.systemTemp.createTempSync('flox_');
    app = FakeApp(
      frames_: [frame(1, startUs: 2000)],
      heap: const MemorySnapshot(
        heapUsedBytes: 10,
        heapCapacityBytes: 20,
        externalBytes: 0,
        afterGc: true,
        classes: [],
      ),
    );
    scenarios.clear();
    flutterRuns.clear();
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Map<String, McpTool> tools({bool allowRun = false}) => {
    for (final tool in commandTools(
      (out) => [
        MemoryCommand(out, connect: (_) async => app),
        RecordCommand(
          out,
          connect: (_) async => app,
          scenario: (command, _) async {
            scenarios.add(command);
            return const ScenarioResult(exitCode: 0, elapsed: Duration.zero);
          },
        ),
        ReportCommand(out),
        StartupCommand(
          out,
          run: (executable, arguments, limit) async {
            flutterRuns.add(arguments);
            return ProcessResult(1, 1, '', 'no device');
          },
        ),
      ],
      allowRun: allowRun,
    ))
      tool.name: tool,
  };

  Future<Map<String, Object?>> call(
    McpTool tool,
    Map<String, Object?> arguments, {
    bool ok = true,
  }) async {
    final output = await tool.call(arguments);
    expect(output.ok, ok, reason: output.text);
    // One line: a model pays for the indentation the command line prints.
    expect(output.text, isNot(contains('\n')));
    return jsonDecode(output.text) as Map<String, Object?>;
  }

  Map<String, Object?> properties(McpTool tool) =>
      tool.inputSchema['properties'] as Map<String, Object?>;

  test('the commands shared with the command line all become tools', () {
    expect(
      commandTools(evidenceCommands, allowRun: false).map((tool) => tool.name),
      ['attach', 'compare', 'doctor', 'memory', 'record', 'report', 'startup'],
    );
  });

  test('an option the command cannot do without is required', () {
    final attach = commandTools(
      evidenceCommands,
      allowRun: false,
    ).firstWhere((tool) => tool.name == 'attach');

    expect(attach.inputSchema['required'], ['package']);
    expect((attach.inputSchema['properties'] as Map<String, Object?>).keys, [
      'package',
      'device',
      'restart',
      'uri_file',
    ]);
  });

  test('describes each option as an argument', () {
    final report = tools()['report']!;

    expect(report.description, contains('one view at a time'));
    expect(report.readOnly, isTrue);
    expect(report.inputSchema['required'], ['recording']);
    expect(report.inputSchema['additionalProperties'], isFalse);
    expect(properties(report).keys, [
      'recording',
      'view',
      'window',
      'package',
      'sort',
      'function',
      'top',
    ]);
    expect(properties(report)['view'], {
      'description': allOf(
        startsWith('What to report.\n- frames: Frame timings'),
        contains('\n- cpu-callers: Direct callers of `function`.'),
        contains('needs `record trace_widgets`.'),
      ),
      'type': 'string',
      'enum': [
        'frames',
        'cpu-packages',
        'cpu-top',
        'cpu-callers',
        'slices',
        'widgets',
        'device',
      ],
      'default': 'frames',
    });

    expect(properties(report)['top'], {
      'description': 'How many rows to list (0 to 200).',
      'type': 'integer',
      'default': 10,
    });

    final record = tools()['record']!;
    expect(record.readOnly, isFalse);
    expect(properties(record)['uri_file'], containsPair('type', 'string'));
    expect(properties(record)['timeline_chunks'], {
      'description': startsWith('Read the timeline every second'),
      'type': 'boolean',
      'default': false,
    });
    expect(properties(tools()['memory']!)['gc'], containsPair('default', true));
    expect(properties(tools()['startup']!)['flutter_args'], {
      'description': startsWith('Arguments for `flutter run`'),
      'type': 'array',
      'items': {'type': 'string'},
    });
  });

  test('every value a view or a sort can take is in its schema, and every '
      'count is a whole number', () {
    final types = <String, Object?>{};
    for (final tool in commandTools(evidenceCommands, allowRun: true)) {
      for (final MapEntry(:key, :value) in properties(tool).entries) {
        final schema = value as Map<String, Object?>;
        if (schema['type'] == 'integer') types['${tool.name}.$key'] = schema;
        // A default that is a number belongs to a count.
        expect(int.tryParse('${schema['default']}') is int, switch (schema) {
          {'type': 'integer'} => isTrue,
          _ => isFalse,
        }, reason: '${tool.name}.$key');
      }
    }
    expect(types.keys, [
      'memory.top',
      'record.repeat',
      'record.top',
      'report.top',
      'startup.runs',
    ]);

    final view = properties(tools()['report']!)['view'] as Map<String, Object?>;
    for (final name in view['enum'] as Iterable<Object?>) {
      expect(view['description'], contains('\n- $name: '));
    }
  });

  test('describes itself without the command line', () {
    final options = {
      for (final command in evidenceCommands(StringBuffer()))
        ...command.argParser.options.keys,
    };
    for (final tool in commandTools(evidenceCommands, allowRun: true)) {
      final text = jsonEncode(tool.toJson());
      expect(text, isNot(contains('`flox ')), reason: tool.name);
      for (final option in options) {
        expect(
          text,
          isNot(matches(RegExp('--(no-)?$option(?![a-z-])'))),
          reason: tool.name,
        );
      }
    }
  });

  test('runs the command with the arguments as options', () async {
    final envelope = await call(tools()['report']!, {
      'recording': 'test/fixtures/build_jank_short',
      'view': 'cpu-top',
      'package': 'flox_example',
      // A whole number, however the client writes it.
      'top': 1.0,
      'window': null,
    });

    expect(envelope['ok'], isTrue);
    expect(envelope['operation'], 'report');
    expect(
      ((envelope['rows'] as List<Object?>).single
          as Map<String, Object?>)['function'],
      'expensiveChecksum',
    );
    expect(envelope['rows_truncated'], isFalse);
  });

  test('turns flags on and off, and passes lists on', () async {
    await call(tools()['memory']!, {'uri': 'ws://127.0.0.1:1/ws', 'gc': false});
    expect(app.memoryCalls, [false]);

    await call(tools()['record']!, {
      'uri': 'ws://127.0.0.1:1/ws',
      'duration': '5ms',
      'out': p.join(temp.path, 'rec'),
      'timeline_chunks': false,
    });
    expect(app.calls, contains('beginCapture'));

    await call(tools()['startup']!, {
      'runs': '1',
      'flutter_args': ['--flavor', 'dev'],
    }, ok: false);
    expect(flutterRuns.single, containsAllInOrder(['--flavor', 'dev']));
  });

  test('a failing command is an error envelope', () async {
    final envelope = await call(tools()['report']!, {
      'recording': p.join(temp.path, 'absent'),
    }, ok: false);

    expect(envelope['ok'], isFalse);
    expect(envelope['error'], containsPair('code', 'MISSING_OR_CHANGED_INPUT'));
  });

  test('refuses arguments it does not have, or of the wrong kind', () async {
    Future<Map<String, Object?>> error(
      String tool,
      Map<String, Object?> arguments,
    ) async =>
        (await call(tools()[tool]!, arguments, ok: false))['error']
            as Map<String, Object?>;

    final unknown = await error('report', {'recording': 'r', 'colour': 'red'});
    expect(unknown['code'], 'INVALID_INPUT');
    expect(unknown['message'], 'report has no argument "colour".');
    expect(unknown['remediation'], contains('recording, view, window'));

    expect(
      (await error('report', {'view': 'frames'}))['message'],
      'report needs the recording argument.',
    );
    expect(
      (await error('memory', {'gc': 'no'}))['message'],
      'gc must be true or false, not "no".',
    );
    expect(
      (await error('report', {'recording': 'r', 'top': true}))['message'],
      'top must be a whole number, not true.',
    );
    for (final top in ['many', 2.5]) {
      expect(
        (await error('report', {'recording': 'r', 'top': top}))['message'],
        '`top` must be a whole number from 0 to 200, not "$top".',
      );
    }
    expect(
      (await error('report', {'recording': 'r', 'package': true}))['message'],
      'package must be text, not true.',
    );
    expect(
      (await error('report', {
        'recording': ['a', 'b'],
      }))['message'],
      'recording takes one value, not a list.',
    );
  });

  test('advises in terms of tools and arguments, not of a shell', () async {
    final value = await call(tools()['report']!, {
      'recording': 'r',
      'view': 'heap',
    }, ok: false);
    expect(value['operation'], 'report');
    expect(value['error'], {
      'code': 'INVALID_INPUT',
      'message': '"heap" is not an allowed value for view.',
      'remediation':
          'Its values are: frames, cpu-packages, cpu-top, cpu-callers, '
          'slices, widgets, device.',
      'details': <String, Object?>{},
    });

    // What a command itself says is reworded on the way out.
    final callers = await call(tools()['report']!, {
      'recording': 'test/fixtures/build_jank_short',
      'view': 'cpu-callers',
    }, ok: false);
    expect(
      callers['error'],
      containsPair('message', '`view` cpu-callers needs `function`.'),
    );

    final absent = p.join(temp.path, 'absent');
    final noApp = await commandTools(
      evidenceCommands,
      allowRun: false,
    ).firstWhere((tool) => tool.name == 'record').call({'uri_file': absent});
    expect(noApp.ok, isFalse);
    expect(
      (jsonDecode(noApp.text) as Map<String, Object?>)['error'],
      containsPair(
        'remediation',
        allOf(
          startsWith('Start the app with `launch`'),
          contains('`attach package=<id>`'),
          contains('`flutter run --profile`'),
          endsWith('as `uri`.'),
        ),
      ),
    );
  });

  test('running a shell command is offered only when allowed', () async {
    final closed = tools()['record']!;
    expect(properties(closed).keys, isNot(contains('run')));
    expect(properties(closed).keys, isNot(contains('repeat')));
    final refused = await call(closed, {
      'uri': 'ws://127.0.0.1:1/ws',
      'run': 'rm -rf /',
    }, ok: false);
    expect(
      (refused['error'] as Map<String, Object?>)['message'],
      contains('runs a shell command'),
    );
    expect(scenarios, isEmpty);
    expect(app.calls, isEmpty);

    final open = tools(allowRun: true)['record']!;
    expect(properties(open).keys, containsAll(['run', 'repeat']));
    await call(open, {
      'uri': 'ws://127.0.0.1:1/ws',
      'out': p.join(temp.path, 'rec'),
      'run': 'swipe.sh',
      'repeat': 2,
    });
    expect(scenarios, ['swipe.sh', 'swipe.sh']);
  });
}
