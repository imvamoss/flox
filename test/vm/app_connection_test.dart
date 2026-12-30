import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flox/src/output/envelope.dart';
import 'package:flox/src/vm/app_connection.dart';
import 'package:test/test.dart';

import '../support/perfetto_trace.dart';

/// A VM Service that answers as a Flutter app in profile mode does, until
/// a test stops it.
final class _FakeVm {
  _FakeVm._(this._server);

  static Future<_FakeVm> start() async {
    final vm = _FakeVm._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    vm._server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      vm._sockets.add(socket);
      socket.listen((message) {
        final call = jsonDecode(message as String) as Map<String, Object?>;
        final method = call['method']! as String;
        vm.asked.add(method);
        if (!vm.answering) return;
        if (vm.uiThreadBlocked && _byApp.contains(method)) return;
        final result =
            vm.answers[(method, _argument(call))] ??
            vm.answers[(method, null)] ??
            vm._answer(method);
        socket.add(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': call['id'],
            if (result == null)
              'error': {'code': -32601, 'message': 'Method not found'}
            else
              'result': result,
          }),
        );
      });
    });
    addTearDown(vm.hangUp);
    return vm;
  }

  final HttpServer _server;
  final _sockets = <WebSocket>[];

  /// Every method asked for, in order.
  final asked = <String>[];

  /// Answers of a test's own, by method and, where that is not enough, by
  /// the id of the object asked for.
  final answers = <(String, String?), Map<String, Object?>>{};

  static String? _argument(Map<String, Object?> call) =>
      (call['params'] as Map<String, Object?>?)?['objectId'] as String?;

  /// False for an app its system has stopped: it reads and says nothing.
  bool answering = true;

  /// True for an app whose UI thread is held up: the VM's own service
  /// answers, the app's main isolate does not.
  bool uiThreadBlocked = false;

  static const _byApp = {
    'getIsolate',
    'clearCpuSamples',
    'getCpuSamples',
    'getPerfettoCpuSamples',
    'getAllocationProfile',
    'ext.flutter.profileWidgetBuilds',
  };

  /// False for an app whose VM is up while Flutter is still starting.
  bool flutterStarted = true;

  /// Whether the VM's CPU profiler is off, as in an app opened by hand.
  bool profilerOff = false;

  Uri get uri => Uri.parse('http://127.0.0.1:${_server.port}/token=/');

  /// What an app that exits does.
  Future<void> hangUp() async {
    for (final socket in _sockets) {
      await socket.close();
    }
    _sockets.clear();
    await _server.close(force: true);
  }

  Map<String, Object?>? _answer(String method) => switch (method) {
    'getVM' => {
      'type': 'VM',
      'name': 'vm',
      'operatingSystem': 'android',
      'targetCPU': 'arm64',
      'version': '3.7.2 (stable)',
      'pid': 42,
      'isolates': [
        {'type': '@Isolate', 'id': 'isolates/1', 'number': '1', 'name': 'main'},
      ],
    },
    'getIsolate' => {
      'type': 'Isolate',
      'id': 'isolates/1',
      'number': '1',
      'name': 'main',
      'extensionRPCs': [if (flutterStarted) 'ext.flutter.profileWidgetBuilds'],
    },
    'getVersion' => {'type': 'Version', 'major': 4, 'minor': 16},
    'getVMTimelineMicros' => {'type': 'Timestamp', 'timestamp': 123},
    'getVMTimelineFlags' => {
      'type': 'TimelineFlags',
      'recorderName': 'ring',
      'availableStreams': <String>[],
      'recordedStreams': ['Dart', 'Embedder', 'GC'],
    },
    'getFlagList' => {
      'type': 'FlagList',
      'flags': [
        {
          'name': 'profiler',
          'comment': '',
          'modified': false,
          'valueAsString': '${!profilerOff}',
        },
      ],
    },
    'setFlag' ||
    'clearVMTimeline' ||
    'clearCpuSamples' ||
    'setVMTimelineFlags' => {'type': 'Success'},
    // The engine's private methods, absent on this one.
    _ => null,
  };
}

void main() {
  Future<AppConnection> connect(_FakeVm vm) => VmServiceAppConnection.connect(
    vm.uri,
    answerTimeout: const Duration(milliseconds: 200),
    longAnswerTimeout: const Duration(milliseconds: 400),
  );

  Matcher lost(String message, {String? remediation}) => throwsA(
    isA<Failure>()
        .having((f) => f.code, 'code', FailureCode.unavailableCapability)
        .having((f) => f.message, 'message', contains(message))
        .having(
          (f) => f.remediation,
          'remediation',
          contains(remediation ?? 'Keep the app on screen'),
        ),
  );

  test('asks a running app', () async {
    final vm = await _FakeVm.start();
    final app = await connect(vm);

    expect(app.buildMode, BuildMode.profile);
    expect(app.pid, 42);
    expect(await app.clockMicros(), 123);
    await app.beginCapture();
    expect(app.startedCpuProfiler, isFalse);
    await app.close();
  });

  test('waits for an app that is still starting', () async {
    final vm = await _FakeVm.start();
    vm.flutterStarted = false;
    Timer(const Duration(milliseconds: 600), () => vm.flutterStarted = true);

    final app = await connect(vm);

    expect(app.buildMode, BuildMode.profile);
    expect(
      vm.asked.where((method) => method == 'getVM').length,
      greaterThan(1),
    );
    await app.close();
  });

  test('gives up on a VM in which Flutter never starts', () async {
    final vm = await _FakeVm.start();
    vm.flutterStarted = false;

    final watch = Stopwatch()..start();
    await expectLater(
      VmServiceAppConnection.connect(
        vm.uri,
        timeout: const Duration(milliseconds: 600),
      ),
      throwsA(
        isA<Failure>().having(
          (f) => f.message,
          'message',
          'The VM has no Flutter isolate, 600 ms after it was first asked.',
        ),
      ),
    );
    expect(watch.elapsed, greaterThan(const Duration(milliseconds: 550)));
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('a request the app does not know is not a lost app', () async {
    final vm = await _FakeVm.start();
    final app = await connect(vm);

    expect(await app.displayRefreshRate(), isNull);
    expect(await app.clockMicros(), 123);
    await app.close();
  });

  test('an app that stops answering is lost, and not asked again', () async {
    final vm = await _FakeVm.start();
    final app = await connect(vm);
    vm.answering = false;

    final watch = Stopwatch()..start();
    await expectLater(
      app.clockMicros(),
      lost(
        'The app stopped answering: `getVMTimelineMicros` got no answer '
        'within 200 ms.',
      ),
    );
    final askedBefore = vm.asked.length;

    // Every later request fails with the same words, without waiting.
    await expectLater(app.beginCapture(), lost('`getVMTimelineMicros`'));
    await expectLater(app.memory(gc: true), lost('`getVMTimelineMicros`'));
    await expectLater(
      app.timelineEvents(startUs: 0, endUs: 1),
      lost('`getVMTimelineMicros`'),
    );
    await app.close();

    expect(vm.asked, hasLength(askedBefore));
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('a slow answer gets the long limit only where one is due', () async {
    final vm = await _FakeVm.start();
    final app = await connect(vm);
    vm.answering = false;

    final watch = Stopwatch()..start();
    await expectLater(
      app.cpuProfile(startUs: 0, endUs: 1),
      lost('`getPerfettoCpuSamples` got no answer within 400 ms'),
    );
    expect(watch.elapsed, greaterThan(const Duration(milliseconds: 350)));
    await app.close();
  });

  test('a blocked UI thread is told apart from a lost app', () async {
    final vm = await _FakeVm.start();
    vm.profilerOff = true;
    final app = await connect(vm);
    await app.beginCapture();
    vm.uiThreadBlocked = true;

    Matcher blocked() => throwsA(
      isA<Failure>()
          .having(
            (f) => f.message,
            'message',
            'The app is running, but its UI thread does not answer: '
                '`getPerfettoCpuSamples` got no answer within 400 ms, while '
                'the VM of the app still answers.',
          )
          .having(
            (f) => f.remediation,
            'remediation',
            allOf(
              contains('Something holds the UI thread'),
              isNot(contains('could not switch')),
            ),
          ),
    );
    await expectLater(app.cpuProfile(startUs: 0, endUs: 1), blocked());
    final askedBefore = vm.asked.length;

    // What the app itself answers is not asked again; the VM still is.
    await expectLater(app.memory(gc: false), blocked());
    expect(vm.asked, hasLength(askedBefore));
    expect(await app.clockMicros(), 123);

    // So the profiler flox switched on can be switched off again.
    await app.close();
    expect(vm.asked.where((method) => method == 'setFlag'), hasLength(2));
  });

  test(
    'says so when the UI thread is blocked at the time of connecting',
    () async {
      final vm = await _FakeVm.start();
      vm.uiThreadBlocked = true;

      await expectLater(
        VmServiceAppConnection.connect(
          vm.uri,
          timeout: const Duration(milliseconds: 300),
        ),
        throwsA(
          isA<Failure>()
              .having(
                (f) => f.message,
                'message',
                'The app is running, but its UI thread does not answer: '
                    '`getIsolate` got no answer within 300 ms, while the VM '
                    'of the app still answers.',
              )
              .having(
                (f) => f.remediation,
                'remediation',
                isNot(contains('background')),
              ),
        ),
      );
    },
  );

  group('CPU samples', () {
    Map<String, Object?> perfetto({int? sampleCount}) => {
      'type': 'PerfettoCpuSamples',
      'samplePeriod': 1000,
      'maxStackDepth': 128,
      'sampleCount': sampleCount ?? 1,
      'timeOriginMicros': 10,
      'timeExtentMicros': 1,
      'pid': 42,
      'samples': base64Encode(
        perfettoTrace(
          functions: const [
            ('Tile.build.<anonymous closure>', 'file:///me/lib/tile.dart'),
            ('Tile.build', 'file:///me/lib/tile.dart'),
            ('helper', 'file:///me/lib/part.dart'),
            ('Ticker.tick', 'file:///me/lib/ticker.dart'),
            ('new Tile.wide', 'file:///me/lib/tile.dart'),
            ('[Native] /data/app/x==/lib/arm64/libapp.so+0x1f', null),
            ('<unknown Dart function>', null),
          ],
          samples: const [
            (timestampUs: 10, stack: [5, 0, 1, 2, 3, 4, 6]),
          ],
        ),
      ),
    };

    Map<String, Object?> function(String name, String uri, int line) => {
      'type': '@Function',
      'id': 'functions/$name',
      'name': name,
      'static': false,
      'const': false,
      'location': {
        'type': 'SourceLocation',
        'tokenPos': -1,
        'line': line,
        'script': {'type': '@Script', 'id': 'scripts/$uri', 'uri': uri},
      },
    };

    Map<String, Object?> ref(String type, String id, [String? uri]) => {
      'type': type,
      'id': id,
      'name': id.split('/').last,
      if (uri != null) 'uri': uri,
    };

    /// `tile.dart` with a part, and a mixin compiled into the library that
    /// the compiler has for them.
    void describe(_FakeVm vm) {
      vm.answers.addAll({
        ('getIsolate', null): {
          ...vm._answer('getIsolate')!,
          'libraries': [
            ref('@Library', 'libraries/1', 'package:app/tile.dart'),
            ref('@Library', 'libraries/2', 'package:app/ticker.dart'),
            ref('@Library', 'libraries/3', 'dart:mixin_deduplication'),
            ref('@Library', 'libraries/4', 'package:app/unsampled.dart'),
          ],
        },
        ('getPerfettoCpuSamples', null): perfetto(),
        ('lookupPackageUris', null): {
          'type': 'UriList',
          'uris': [
            'package:app/tile.dart',
            'package:app/part.dart',
            'package:app/ticker.dart',
          ],
        },
        ('getScripts', null): {
          'type': 'ScriptList',
          'scripts': [
            ref('@Script', 'scripts/part', 'package:app/part.dart'),
            ref('@Script', 'scripts/tile', 'package:app/tile.dart'),
          ],
        },
        ('getObject', 'scripts/part'): {
          ...ref('Script', 'scripts/part', 'package:app/part.dart'),
          'library': ref('@Library', 'libraries/1', 'package:app/tile.dart'),
        },
        ('getObject', 'libraries/1'): {
          ...ref('Library', 'libraries/1', 'package:app/tile.dart'),
          'dependencies': <Object?>[],
          'functions': [function('helper', 'package:app/part.dart', 5)],
          'classes': [
            ref('@Class', 'classes/Tile'),
            ref('@Class', 'classes/Unsampled'),
          ],
        },
        ('getObject', 'libraries/2'): {
          ...ref('Library', 'libraries/2', 'package:app/ticker.dart'),
          'dependencies': <Object?>[],
          'functions': <Object?>[],
          'classes': <Object?>[],
        },
        ('getObject', 'libraries/3'): {
          ...ref('Library', 'libraries/3', 'dart:mixin_deduplication'),
          'dependencies': <Object?>[],
          'functions': <Object?>[],
          'classes': [ref('@Class', 'classes/_Mixin1&State&Ticker')],
        },
        ('getObject', 'classes/Tile'): {
          ...ref('Class', 'classes/Tile'),
          'functions': [
            function('build', 'package:app/tile.dart', 12),
            function('Tile.wide', 'package:app/tile.dart', 3),
            function('unsampled', 'package:app/tile.dart', 99),
          ],
        },
        ('getObject', 'classes/_Mixin1&State&Ticker'): {
          ...ref('Class', 'classes/_Mixin1&State&Ticker'),
          'functions': [function('tick', 'package:app/ticker.dart', 21)],
        },
      });
    }

    test(
      'asks for the small answer, and looks up only what it needs',
      () async {
        final vm = await _FakeVm.start();
        describe(vm);
        final app = await connect(vm);

        final profile = (await app.cpuProfile(startUs: 0, endUs: 100))!;

        expect(
          [for (final f in profile.functions) (f.name, f.kind, f.uri, f.line)],
          [
            ('[Native] libapp.so+0x1f', 'Native', null, null),
            // A closure is found by the member it is written in.
            (
              'Tile.build.<anonymous closure>',
              'Dart',
              'package:app/tile.dart',
              12,
            ),
            ('Tile.build', 'Dart', 'package:app/tile.dart', 12),
            ('helper', 'Dart', 'package:app/part.dart', 5),
            ('Ticker.tick', 'Dart', 'package:app/ticker.dart', 21),
            ('new Tile.wide', 'Dart', 'package:app/tile.dart', 3),
            ('<unknown Dart function>', 'Collected', null, null),
          ],
        );
        expect(profile.samplePeriodUs, 1000);
        expect(profile.samples.single.timestampUs, 10);
        expect(profile.untimedStackless, 0);
        expect(profile.locationsIncomplete, isFalse);
        expect(vm.asked, isNot(contains('getCpuSamples')));
        // Three libraries, two classes and the script of the part.
        expect(vm.asked.where((method) => method == 'getObject'), hasLength(6));
        await app.close();
      },
    );

    test('counts the samples the VM left out for having no stack', () async {
      final vm = await _FakeVm.start();
      describe(vm);
      vm.answers[('getPerfettoCpuSamples', null)] = perfetto(sampleCount: 4);
      final app = await connect(vm);

      final profile = (await app.cpuProfile(startUs: 0, endUs: 100))!;

      expect(profile.untimedStackless, 3);
      await app.close();
    });

    test('keeps the samples when nothing can be looked up', () async {
      final vm = await _FakeVm.start();
      vm.answers[('getPerfettoCpuSamples', null)] = perfetto();
      final app = await connect(vm);

      final profile = (await app.cpuProfile(startUs: 0, endUs: 100))!;

      expect(profile.functions[1].name, 'Tile.build.<anonymous closure>');
      expect(profile.functions[1].kind, 'Dart');
      expect(profile.locationsIncomplete, isTrue);
      // Not the path on the machine that built the app.
      expect(profile.functions.map((f) => f.uri), everyElement(isNull));
      await app.close();
    });

    test('keeps the samples when an answer about them is unreadable', () async {
      final vm = await _FakeVm.start();
      describe(vm);
      vm.answers[('getObject', 'libraries/1')] = {
        'type': 'Library',
        'id': 'libraries/1',
      };
      final app = await connect(vm);

      final profile = (await app.cpuProfile(startUs: 0, endUs: 100))!;

      expect([
        for (final f in profile.functions) (f.name, f.line),
      ], containsAll([('Tile.build', null), ('Ticker.tick', 21)]));
      expect(profile.locationsIncomplete, isTrue);
      await app.close();
    });

    test('falls back to getCpuSamples', () async {
      for (final answer in [
        // A VM without Perfetto refuses; one from the future may write
        // what flox cannot read.
        null,
        {
          ...perfetto(),
          'samples': base64Encode(const [0xff]),
        },
        {...perfetto(), 'samples': 'not base64!'},
      ]) {
        final vm = await _FakeVm.start();
        if (answer != null) {
          vm.answers[('getPerfettoCpuSamples', null)] = answer;
        }
        vm.answers[('getCpuSamples', null)] = {
          'type': 'CpuSamples',
          'samplePeriod': 250,
          'maxStackDepth': 128,
          'sampleCount': 0,
          'timeOriginMicros': 0,
          'timeExtentMicros': 1,
          'pid': 42,
          'functions': <Object?>[],
          'samples': <Object?>[],
        };
        final app = await connect(vm);

        final profile = await app.cpuProfile(startUs: 0, endUs: 100);

        expect(profile!.samplePeriodUs, 250);
        await app.close();
      }
    });
  });

  test('an app that exits is lost', () async {
    final vm = await _FakeVm.start();
    final app = await connect(vm);
    var gone = false;
    unawaited(app.gone.then((_) => gone = true));

    await vm.hangUp();
    await app.gone.timeout(const Duration(seconds: 5));

    expect(gone, isTrue);
    await expectLater(
      app.clockMicros(),
      lost('The connection to the app closed'),
    );
    await app.close();
  });

  test('notices a lost app while nothing is being asked', () async {
    final vm = await _FakeVm.start();
    final app = await VmServiceAppConnection.connect(
      vm.uri,
      answerTimeout: const Duration(milliseconds: 200),
      watchInterval: const Duration(milliseconds: 100),
    );
    var gone = false;
    unawaited(app.gone.then((_) => gone = true));

    // The VM answers each check, so the app is not given up.
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(gone, isFalse);
    expect(vm.asked.where((m) => m == 'getVMTimelineMicros'), isNotEmpty);

    // The connection stays open, as behind the service of `flutter run`.
    vm.answering = false;
    await app.gone.timeout(const Duration(seconds: 5));

    await expectLater(app.clockMicros(), lost('The app stopped answering'));
    await app.close();
  });

  test('a blocked UI thread does not pass for a lost app', () async {
    final vm = await _FakeVm.start();
    final app = await VmServiceAppConnection.connect(
      vm.uri,
      answerTimeout: const Duration(milliseconds: 200),
      watchInterval: const Duration(milliseconds: 100),
    );
    var gone = false;
    unawaited(app.gone.then((_) => gone = true));

    vm.uiThreadBlocked = true;
    await Future<void>.delayed(const Duration(milliseconds: 600));

    expect(gone, isFalse);
    expect(await app.clockMicros(), 123);
    await app.close();
  });

  test('leaves the CPU profiler alone when no samples are wanted', () async {
    final vm = await _FakeVm.start();
    vm.profilerOff = true;
    final app = await connect(vm);

    await app.beginCapture(cpuSamples: false);

    expect(app.startedCpuProfiler, isFalse);
    expect(vm.asked, isNot(contains('setFlag')));
    expect(vm.asked, isNot(contains('clearCpuSamples')));
    expect(vm.asked, contains('clearVMTimeline'));
    await app.close();
  });

  test('says what it could not switch off in a lost app', () async {
    final vm = await _FakeVm.start();
    vm.profilerOff = true;
    final app = await connect(vm);
    await app.beginCapture();
    expect(app.startedCpuProfiler, isTrue);
    expect(await app.traceWidgets(), isFalse);

    vm.answering = false;

    await expectLater(
      app.clockMicros(),
      lost(
        'stopped answering',
        remediation:
            'flox had switched the CPU profiler on in the app and could '
            'not switch it off again',
      ),
    );
    await app.close();
  });

  test('gives up on an app that connects but does not answer', () async {
    final vm = await _FakeVm.start();
    vm.answering = false;

    final watch = Stopwatch()..start();
    await expectLater(
      VmServiceAppConnection.connect(
        vm.uri,
        timeout: const Duration(milliseconds: 300),
      ),
      throwsA(
        isA<Failure>()
            .having((f) => f.code, 'code', FailureCode.unavailableCapability)
            .having((f) => f.message, 'message', contains('does not answer'))
            .having((f) => f.remediation, 'remediation', contains('front')),
      ),
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('gives up on a port that accepts and says nothing', () async {
    // What the forwarded port of an app Android has stopped looks like.
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = <Socket>[];
    server.listen(accepted.add);
    addTearDown(() async {
      for (final socket in accepted) {
        socket.destroy();
      }
      await server.close();
    });

    final watch = Stopwatch()..start();
    await expectLater(
      VmServiceAppConnection.connect(
        Uri.parse('http://127.0.0.1:${server.port}/token=/'),
        timeout: const Duration(milliseconds: 300),
      ),
      throwsA(
        isA<Failure>().having(
          (f) => f.message,
          'message',
          contains('accepted the connection but does not answer'),
        ),
      ),
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('says so when nothing listens at the URI', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    await server.close(force: true);

    await expectLater(
      VmServiceAppConnection.connect(Uri.parse('http://127.0.0.1:$port/t=/')),
      throwsA(
        isA<Failure>().having(
          (f) => f.message,
          'message',
          startsWith('Could not connect to the VM Service'),
        ),
      ),
    );
  });
}
