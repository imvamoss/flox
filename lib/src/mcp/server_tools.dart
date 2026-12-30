import '../cli/options.dart';
import '../output/envelope.dart';
import '../skill/flutter_perf_skill.dart';
import 'app_launcher.dart';
import 'mcp_tool.dart';
import 'tool_wording.dart';

/// What the client shows the model about this server.
const mcpInstructions = '''
flox measures the performance of a Flutter app running in profile mode on a device, and answers with bounded JSON evidence.

Every tool returns one JSON envelope. Read `ok` first. When it is true, `metrics` and `rows` hold the answer, `rows_truncated` says that more rows exist than were listed, `complete` is false when part of the data was lost, and `limitations` says what the numbers do not mean. When it is false, `error` has a code, a message and a remediation.

The usual order: `doctor` checks the setup; `launch` builds and runs the app and reports a `uri_file`, or `attach` finds an app already installed on an Android device, without a build, and reports one too; `record` captures frames, CPU samples and the timeline while the app is used, and reports the frames; `report` reads a recording again through another view (cpu-packages, cpu-top, cpu-callers, slices, widgets); `compare` says whether a change made a difference larger than the variation between runs; `memory` shows which classes hold the heap and what grew since an earlier snapshot; `startup` measures time to first frame.

Tools take the options of the command line with `-` written as `_`. Call `guide` once before diagnosing: it explains how to read each view and what to do next.''';

/// The tools that exist only in the server: running the app, and the guide.
List<McpTool> serverTools(AppLauncher launcher) => [
  McpTool(
    name: 'launch',
    description:
        'Build and run the Flutter app in profile mode, and return once it '
        'is running. Reports uri_file, which the tools that read from the '
        'app take. A first build can take minutes.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'directory': {
          'type': 'string',
          'description':
              'The Flutter app\'s directory. Defaults to where the server '
              'was started.',
        },
        'flutter': {
          'type': 'string',
          'description':
              'The Flutter command, e.g. "fvm flutter". Defaults to '
              '\$FLOX_FLUTTER, then "flutter".',
        },
        'flutter_args': {
          'type': 'array',
          'items': {'type': 'string'},
          'description':
              'Arguments for `flutter run`, one per item, such as '
              '["--flavor", "dev", "-d", "<device id>"].',
        },
        'timeout': {
          'type': 'string',
          'description': 'How long to wait for the app, e.g. 10m, 300s.',
          'default': '10m',
        },
      },
      'additionalProperties': false,
    },
    call:
        (arguments) => _envelope('launch', () {
          final flutterArguments = arguments['flutter_args'];
          return launcher.launch(
            directory: _text(arguments, 'directory'),
            flutter: _text(arguments, 'flutter'),
            flutterArguments: switch (flutterArguments) {
              null => const [],
              final List<Object?> list when list.every((a) => a is String) =>
                list.cast<String>(),
              _ =>
                throw const Failure(
                  FailureCode.invalidInput,
                  'flutter_args must be a list of text items.',
                ),
            },
            timeout: parseDuration(
              _text(arguments, 'timeout') ?? '10m',
              option: 'timeout',
              max: maxLaunchTimeout,
            ),
          );
        }),
  ),
  McpTool(
    name: 'stop_app',
    description: 'Stop the app that launch started.',
    inputSchema: const {
      'type': 'object',
      'properties': <String, Object?>{},
      'additionalProperties': false,
    },
    call: (_) => _envelope('stop_app', launcher.stop),
  ),
  McpTool(
    name: 'guide',
    description:
        'How to find and fix a performance problem with these tools: what '
        'to record, how to read each view, how to confirm a fix. Read it '
        'before diagnosing.',
    readOnly: true,
    inputSchema: const {
      'type': 'object',
      'properties': <String, Object?>{},
      'additionalProperties': false,
    },
    call:
        (_) async => (
          text:
              'This guide is written for the flox command line. Each '
              'command is a tool of the same name here, and each option an '
              'argument with `-` written as `_`. Use the `launch` and '
              '`stop_app` tools where it starts the app in a terminal.\n\n'
              '$flutterPerfSkill',
          ok: true,
        ),
  ),
];

String? _text(
  Map<String, Object?> arguments,
  String key,
) => switch (arguments[key]) {
  null => null,
  final String text => text,
  final other =>
    throw Failure(FailureCode.invalidInput, '$key must be text, not $other.'),
};

Future<ToolOutput> _envelope(
  String operation,
  Future<Evidence> Function() run,
) async {
  try {
    final evidence = await run();
    return (
      text: compactEnvelope(
        toolEnvelope(evidence.toJson(operation: operation)),
      ),
      ok: true,
    );
  } on Failure catch (failure) {
    return (
      text: compactEnvelope(toolEnvelope(failure.toJson(operation: operation))),
      ok: false,
    );
  }
}
