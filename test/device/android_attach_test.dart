import 'dart:io';

import 'package:flox/src/device/android_attach.dart';
import 'package:flox/src/output/envelope.dart';
import 'package:test/test.dart';

const _package = 'com.example.app';
const _line =
    '12-23 09:16:09.647  3428  3496 I flutter : The Dart VM service is '
    'listening on http://127.0.0.1:42367/aBc_d-1=/\n';

/// A device as adb shows it. [calls] are the adb command lines asked for.
final class _Adb {
  _Adb({
    this.devices = const ['PHONE'],
    this.installed = true,
    this.pid,
    this.log = '',
    this.forwards = '',
    this.launcher = true,
    this.logAfterStart,
    this.startsAfterPolls = 0,
  });

  final List<String> devices;
  final bool installed;
  int? pid;
  String log;
  final String forwards;
  final bool launcher;

  /// What the app writes to the log once started, and after how many looks.
  final String? logAfterStart;
  final int startsAfterPolls;

  final calls = <String>[];
  var _looks = 0;

  Future<ProcessResult> run(String executable, List<String> arguments) async {
    expect(executable, 'adb');
    final line = arguments.join(' ');
    calls.add(line);
    ProcessResult result(String out, [int code = 0]) =>
        ProcessResult(1, code, out, '');
    final command = line.replaceFirst(RegExp(r'^-s \S+ '), '');
    if (command == 'devices') {
      return result(
        'List of devices attached\n'
        '${[for (final device in devices) '$device\tdevice\n'].join()}',
      );
    }
    if (command == 'shell pm path $_package') {
      return installed ? result('package:/data/app/base.apk\n') : result('', 1);
    }
    if (command == 'shell pidof $_package') {
      return pid == null ? result('', 1) : result('$pid\n');
    }
    if (command == 'shell am force-stop $_package') {
      pid = null;
      log = '';
      return result('');
    }
    if (command.startsWith('shell monkey -p $_package ')) {
      if (!launcher) {
        return result('** No activities found to run, monkey aborted.\n');
      }
      pid = 4000;
      return result('Events injected: 1\n');
    }
    if (command == 'logcat -d --pid=$pid') {
      if (logAfterStart != null &&
          pid == 4000 &&
          _looks++ >= startsAfterPolls) {
        return result(logAfterStart!);
      }
      return result(log);
    }
    if (command == 'forward --list') return result(forwards);
    if (command == 'forward tcp:0 tcp:42367') return result('55076\n');
    fail('unexpected adb $line');
  }
}

void main() {
  final slept = <Duration>[];
  Future<void> sleep(Duration duration) async => slept.add(duration);
  setUp(slept.clear);

  Future<AttachedApp> attach(
    _Adb adb, {
    String package = _package,
    String? serial,
    bool restart = false,
    Map<String, String> environment = const {},
  }) => attachAndroid(
    package: package,
    serial: serial,
    restart: restart,
    run: adb.run,
    environment: environment,
    wait: const Duration(seconds: 1),
    sleep: sleep,
  );

  Matcher fails(FailureCode code, String message) => throwsA(
    isA<Failure>()
        .having((f) => f.code, 'code', code)
        .having((f) => f.message, 'message', contains(message)),
  );

  test('finds a running app in the log and forwards its port', () async {
    final adb = _Adb(pid: 3428, log: 'other line\n$_line');

    final app = await attach(adb);

    expect(app, (
      serial: 'PHONE',
      pid: 3428,
      uri: Uri.parse('http://127.0.0.1:55076/aBc_d-1=/'),
      devicePort: 42367,
      hostPort: 55076,
      started: false,
    ));
    // The app is left alone.
    expect(adb.calls.join('\n'), isNot(contains('monkey')));
    expect(adb.calls.join('\n'), isNot(contains('force-stop')));
    expect(adb.calls.last, '-s PHONE forward tcp:0 tcp:42367');
  });

  test('uses a port that already forwards to the app', () async {
    final adb = _Adb(
      pid: 3428,
      log: _line,
      forwards:
          'OTHER tcp:50000 tcp:42367\n'
          'PHONE tcp:50001 tcp:1\n'
          'PHONE tcp:50002 tcp:42367\n',
    );

    final app = await attach(adb);

    expect(app.hostPort, 50002);
    expect(adb.calls.last, 'forward --list');
  });

  test('starts an app that is not running and waits for its line', () async {
    final adb = _Adb(logAfterStart: _line, startsAfterPolls: 2);

    final app = await attach(adb);

    expect(app.started, isTrue);
    expect(app.pid, 4000);
    expect(app.uri.port, 55076);
    expect(slept, hasLength(2));
    expect(
      adb.calls,
      contains(
        '-s PHONE shell monkey -p $_package '
        '-c android.intent.category.LAUNCHER 1',
      ),
    );
  });

  test('--restart stops a running app and reads its new line', () async {
    final old = _line.replaceFirst('42367', '11111');
    final adb = _Adb(pid: 3428, log: old, logAfterStart: _line);

    final app = await attach(adb, restart: true);

    expect((app.started, app.pid, app.devicePort), (true, 4000, 42367));
    expect(adb.calls, contains('-s PHONE shell am force-stop $_package'));
  });

  test('a running app whose line left the log needs a restart', () async {
    final adb = _Adb(pid: 3428, log: 'nothing about a service\n');

    await expectLater(
      attach(adb),
      throwsA(
        isA<Failure>()
            .having((f) => f.code, 'code', FailureCode.unavailableCapability)
            .having((f) => f.message, 'message', contains('process 3428'))
            .having((f) => f.remediation, 'remediation', contains('--restart')),
      ),
    );
    // It was looked for once, and the app was not touched.
    expect(slept, isEmpty);
    expect(adb.calls.join('\n'), isNot(contains('monkey')));
    expect(adb.calls.join('\n'), isNot(contains('force-stop')));
  });

  test('an app that starts without a VM Service is a release build', () async {
    final adb = _Adb();

    await expectLater(
      attach(adb),
      fails(FailureCode.unavailableCapability, 'A release build has none'),
    );
    expect(slept, isNotEmpty);
  });

  test('says when the app is not installed or cannot be opened', () async {
    await expectLater(
      attach(_Adb(installed: false)),
      fails(FailureCode.missingOrChangedInput, 'is not installed'),
    );
    await expectLater(
      attach(_Adb(launcher: false)),
      fails(FailureCode.unavailableCapability, 'could not be started'),
    );
  });

  test('lets only an application id reach the device\'s shell', () async {
    final adb = _Adb();
    for (final package in ['x; reboot', 'app', r'com.a.$(id)', 'com..a', '']) {
      await expectLater(
        attach(adb, package: package),
        fails(FailureCode.invalidInput, 'is not an Android application id'),
      );
    }
    expect(adb.calls, isEmpty);
  });

  test('needs one device, or to be told which', () async {
    await expectLater(
      attach(_Adb(devices: [])),
      fails(FailureCode.unavailableCapability, 'no connected device'),
    );
    await expectLater(
      attach(_Adb(devices: ['A', 'B'])),
      fails(FailureCode.invalidInput, '2 Android devices are connected'),
    );

    final named = _Adb(devices: ['A', 'B'], pid: 1, log: _line);
    expect((await attach(named, serial: 'B')).serial, 'B');
    expect(named.calls, isNot(contains('devices')));

    final fromEnvironment = _Adb(devices: ['A', 'B'], pid: 1, log: _line);
    expect(
      (await attach(
        fromEnvironment,
        environment: {'ANDROID_SERIAL': 'A'},
      )).serial,
      'A',
    );
  });

  test('says when adb is missing', () async {
    await expectLater(
      attachAndroid(
        package: _package,
        run: (_, _) async => throw const ProcessException('adb', []),
        environment: const {},
      ),
      fails(FailureCode.unavailableCapability, 'adb was not found'),
    );
  });

  test('parseVmServiceUri takes the last address a VM announced', () {
    expect(
      parseVmServiceUri(
        'I flutter : The Dart VM service is listening on '
        'http://127.0.0.1:1/old=/\n'
        'I flutter : Observatory listening on http://127.0.0.1:2/new=/\n',
      ),
      Uri.parse('http://127.0.0.1:2/new=/'),
    );
    expect(parseVmServiceUri('I flutter : hello\n'), isNull);
    expect(parseVmServiceUri(''), isNull);
  });

  test('parseForwards reads host ports by device and device port', () {
    expect(parseForwards('A tcp:5 tcp:6\nB tcp:7 tcp:6\n\njunk\n'), {
      ('A', 6): 5,
      ('B', 6): 7,
    });
  });
}
