import 'package:flox/src/mcp/tool_wording.dart';
import 'package:test/test.dart';

void main() {
  void rewords(String text, String expected) =>
      test('"$text"', () => expect(toolWording(text), expected));

  group('names arguments instead of options:', () {
    rewords('Pass it as --uri-file.', 'Pass it as `uri_file`.');
    rewords('--top must be 0 or more.', '`top` must be 0 or more.');
    rewords(
      'The device was warm (--cool-down): 40 °C.',
      'The device was warm (`cool_down`): 40 °C.',
    );
    rewords(
      'Recorded with --no-cpu-samples.',
      'Recorded with `cpu_samples=false`.',
    );
  });

  group('names tools instead of commands:', () {
    rewords('Start it with `flox launch`.', 'Start it with `launch`.');
    rewords('`report` reads one run.', '`report` reads one run.');
    rewords(
      'Run `flox report --view cpu-top` on it.',
      'Run `report view=cpu-top` on it.',
    );
    rewords(
      'Use `flox attach --package <id> --restart`.',
      'Use `attach package=<id> restart`.',
    );
    rewords(
      'Leave them out (`record --no-cpu-samples`).',
      'Leave them out (`record cpu_samples=false`).',
    );
  });

  group('leaves alone what no tool has:', () {
    for (final text in [
      'The URI that `flutter run --profile` printed.',
      'Check `adb forward --list`.',
      'Start the server as `flox mcp --allow-run`.',
      'Pass --flavor dev to Flutter.',
      'Build it with `launch --flavor dev`.',
      'Install it with `flox setup --user`.',
      'flox started the app.',
      'See build/a--top.json.',
    ]) {
      rewords(text, text);
    }
  });

  test('rewords the advice of an envelope and none of its data', () {
    expect(
      toolEnvelope({
        'ok': true,
        'provenance': {'command': 'sh swipe.sh --top'},
        'rows': [
          {'function': 'parse --top', 'detail': 'as --top'},
          {'check': 'app', 'detail': 'No --uri.', 'remediation': null},
        ],
        'limitations': ['Made with --trace-widgets.'],
      }),
      {
        'ok': true,
        'provenance': {'command': 'sh swipe.sh --top'},
        'rows': [
          {'function': 'parse --top', 'detail': 'as --top'},
          {'check': 'app', 'detail': 'No `uri`.', 'remediation': null},
        ],
        'limitations': ['Made with `trace_widgets`.'],
      },
    );
    expect(
      toolEnvelope({
        'ok': false,
        'error': {
          'code': 'INVALID_INPUT',
          'message': '--run is empty.',
          'remediation': 'Pass --run.',
          'details': {'output_tail': 'unknown option --run'},
        },
      })['error'],
      {
        'code': 'INVALID_INPUT',
        'message': '`run` is empty.',
        'remediation': 'Pass `run`.',
        'details': {'output_tail': 'unknown option --run'},
      },
    );
  });
}
