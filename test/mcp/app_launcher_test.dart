import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flox/src/mcp/app_launcher.dart';
import 'package:flox/src/mcp/server_tools.dart';
import 'package:flox/src/output/envelope.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// A `flutter run` that does what the test tells it to.
final class _FakeFlutter implements Process {
  final _exit = Completer<int>();
  final _stdout = StreamController<List<int>>();
  final typed = StringBuffer();
  bool killed = false;

  void prints(String text) => _stdout.add(utf8.encode(text));

  void exits(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
  }

  @override
  Future<int> get exitCode => _exit.future;

  @override
  int get pid => 4242;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => const Stream.empty();

  @override
  late final IOSink stdin = IOSink(_Typed(this));

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    exits(-15);
    return true;
  }
}

/// Quits the fake when `q` is typed, as `flutter run` does.
final class _Typed implements StreamConsumer<List<int>> {
  _Typed(this._flutter);

  final _FakeFlutter _flutter;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final bytes in stream) {
      _flutter.typed.write(utf8.decode(bytes));
      if (_flutter.typed.toString().contains('q')) {
        _flutter.exits(0);
      }
    }
  }

  @override
  Future<void> close() async {}
}

void main() {
  late Directory app;
  late _FakeFlutter flutter;
  late List<String> command;
  String? startedIn;

  setUp(() {
    app = Directory.systemTemp.createTempSync('flox_');
    flutter = _FakeFlutter();
    command = [];
    startedIn = null;
  });
  tearDown(() => app.deleteSync(recursive: true));

  File uriFile() =>
      File(p.join(app.path, '.dart_tool', 'flox', 'vm_service_uri'));

  AppLauncher launcher({bool starts = true}) => AppLauncher(
    environment: const {},
    pollInterval: const Duration(milliseconds: 5),
    quitGrace: const Duration(milliseconds: 50),
    start: (executable, arguments, {workingDirectory}) async {
      if (!starts) throw const ProcessException('flutter', [], 'not found');
      command = [executable, ...arguments];
      startedIn = workingDirectory;
      return flutter;
    },
  );

  /// Makes the fake write the URI file, as a running app does.
  void appComesUp() => Timer(const Duration(milliseconds: 20), () {
    uriFile().writeAsStringSync('http://127.0.0.1:1234/abc=/\n');
  });

  Matcher failure(FailureCode code) =>
      throwsA(isA<Failure>().having((f) => f.code, 'code', code));

  test('runs a profile build and returns once the app is up', () async {
    // A file left by an earlier run must not count.
    uriFile()
      ..createSync(recursive: true)
      ..writeAsStringSync('http://stale/');
    appComesUp();

    final evidence = await launcher().launch(
      directory: app.path,
      flutter: 'fvm flutter',
      flutterArguments: ['--flavor', 'dev'],
    );

    final path = p.normalize(p.absolute(uriFile().path));
    expect(command, [
      'fvm',
      'flutter',
      'run',
      '--profile',
      '--vmservice-out-file=$path',
      '--flavor',
      'dev',
    ]);
    expect(startedIn, p.normalize(p.absolute(app.path)));
    expect(evidence.metrics, containsPair('status', 'running'));
    expect(evidence.metrics, containsPair('uri_file', path));
    expect(evidence.metrics, containsPair('pid', 4242));
    expect(uriFile().readAsStringSync(), contains('1234'));
  });

  test('stop quits the app and removes the URI file', () async {
    appComesUp();
    final apps = launcher();
    await apps.launch(directory: app.path);

    final stopped = await apps.stop();

    expect(stopped.metrics, {'status': 'stopped'});
    expect(flutter.typed.toString(), 'q');
    expect(flutter.killed, isFalse);
    expect(uriFile().existsSync(), isFalse);
    expect((await apps.stop()).metrics, {'status': 'not_running'});
  });

  test('stop ends an app that does not quit when asked', () async {
    final apps = AppLauncher(
      environment: const {},
      pollInterval: const Duration(milliseconds: 5),
      quitGrace: const Duration(milliseconds: 30),
      start: (executable, arguments, {workingDirectory}) async => _Stubborn(),
    );
    appComesUp();
    await apps.launch(directory: app.path);

    final stopped = await apps.stop();

    expect(stopped.metrics, {'status': 'stopped'});
    expect(_Stubborn.killed, isTrue);
  });

  test('a second launch is refused while the first app runs', () async {
    appComesUp();
    final apps = launcher();
    await apps.launch(directory: app.path);

    await expectLater(
      apps.launch(directory: app.path),
      failure(FailureCode.invalidInput),
    );

    // Once it has exited by itself, another may start.
    flutter.exits(0);
    await Future<void>.delayed(Duration.zero);
    expect(uriFile().existsSync(), isFalse);
    flutter = _FakeFlutter();
    appComesUp();
    await apps.launch(directory: app.path);
    await apps.stop();
  });

  test('a build that fails reports the end of its output', () async {
    Timer(const Duration(milliseconds: 10), () {
      flutter
        ..prints('Gradle task assembleProfile failed with exit code 1\n')
        ..exits(1);
    });

    await expectLater(
      launcher().launch(directory: app.path),
      throwsA(
        isA<Failure>()
            .having((f) => f.code, 'code', FailureCode.unavailableCapability)
            .having((f) => f.message, 'message', contains('code 1'))
            .having(
              (f) => f.details['output_tail'],
              'output tail',
              contains('assembleProfile failed'),
            ),
      ),
    );
  });

  test('gives up after the timeout and stops the build', () async {
    await expectLater(
      launcher().launch(
        directory: app.path,
        timeout: const Duration(milliseconds: 30),
      ),
      failure(FailureCode.unavailableCapability),
    );
    expect(flutter.typed.toString(), 'q');
  });

  test('rejects what it cannot start', () async {
    await expectLater(
      launcher().launch(directory: app.path, flutterArguments: ['--release']),
      failure(FailureCode.invalidInput),
    );
    await expectLater(
      launcher().launch(directory: p.join(app.path, 'absent')),
      failure(FailureCode.missingOrChangedInput),
    );
    await expectLater(
      launcher(starts: false).launch(directory: app.path),
      failure(FailureCode.unavailableCapability),
    );
    expect(command, isEmpty);
  });

  group('the server tools', () {
    test('launch and stop_app answer with envelopes', () async {
      final tools = {
        for (final tool in serverTools(launcher())) tool.name: tool,
      };
      expect(tools.keys, ['launch', 'stop_app', 'guide']);
      appComesUp();

      final launched = await tools['launch']!.call({
        'directory': app.path,
        'flutter_args': ['-d', 'pixel'],
        'timeout': '30s',
      });
      expect(launched.ok, isTrue);
      final envelope = jsonDecode(launched.text) as Map<String, Object?>;
      expect(envelope['operation'], 'launch');
      expect(envelope['metrics'], containsPair('status', 'running'));
      expect(command, containsAllInOrder(['-d', 'pixel']));

      final stopped = await tools['stop_app']!.call(const {});
      expect(jsonDecode(stopped.text), containsPair('operation', 'stop_app'));
      expect(stopped.text, isNot(contains('\n')));

      final bad = await tools['launch']!.call({'flutter_args': 'x'});
      expect(bad.ok, isFalse);
      expect(
        (jsonDecode(bad.text) as Map<String, Object?>)['error'],
        containsPair('code', 'INVALID_INPUT'),
      );
    });

    test('guide returns the skill, introduced for tool callers', () async {
      final guide = serverTools(
        launcher(),
      ).firstWhere((tool) => tool.name == 'guide');

      final output = await guide.call(const {});

      expect(output.ok, isTrue);
      expect(output.text, startsWith('This guide is written for the flox'));
      expect(output.text, contains('cpu-packages'));
      expect(guide.readOnly, isTrue);
    });
  });
}

/// A process that ignores `q` and has to be killed.
final class _Stubborn implements Process {
  static bool killed = false;
  final _exit = Completer<int>();

  @override
  Future<int> get exitCode => _exit.future;

  @override
  int get pid => 1;

  @override
  Stream<List<int>> get stdout => const Stream.empty();

  @override
  Stream<List<int>> get stderr => const Stream.empty();

  @override
  late final IOSink stdin = IOSink(_Discard());

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    if (!_exit.isCompleted) _exit.complete(-15);
    return true;
  }
}

final class _Discard implements StreamConsumer<List<int>> {
  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.drain<void>();

  @override
  Future<void> close() async {}
}
