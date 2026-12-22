import 'dart:io';

import 'package:flox/src/device/device_channel.dart';
import 'package:flox/src/device/ios_device.dart';
import 'package:flox/src/device/xctrace_table.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

String _fixture(String name) =>
    File('test/fixtures/ios/$name').readAsStringSync();

XctraceTable _table(String schema) =>
    XctraceTable.parse(_fixture('$schema.xml'));

const _udid = '00000000-0000000000000001';

/// The memory at the last sample of the fixture.
const _memory = {
  'physical_footprint_bytes': 229722000,
  'resident_bytes': 156680192,
  'anonymous_bytes': 94044160,
  'compressed_bytes': 7602176,
  'purgeable_bytes': 2342912,
};

final class _Session implements TraceSession {
  _Session(this.saved);

  final bool saved;
  var stopped = false;

  @override
  Future<bool> stop() async {
    stopped = true;
    return saved;
  }
}

/// Stands in for Xcode: answers devicectl with [devices], `xctrace export`
/// with the fixture of the table asked for, and records every call.
final class _Xcode {
  _Xcode({String? devices, this.recordExitCodes = const []})
    : devices = devices ?? _fixture('devices.json');

  /// What devicectl lists; empty for a devicectl that fails.
  final String devices;

  /// The exit code of each `xctrace record` run to its end, in turn; 0
  /// once they run out.
  final List<int> recordExitCodes;

  /// What each trace start gives, in turn: a session that saves, one that
  /// does not, or none. A session that saves once they run out.
  final starts = <_Session?>[];

  /// How many of the next exports of a table come back without rows.
  final emptyExports = <String, int>{};

  /// How many of the next exports of a table end in a crash of xctrace.
  final crashedExports = <String, int>{};

  /// How many exports were running as each one started, itself counted.
  final exportsAtOnce = <int>[];
  var _exporting = 0;

  final calls = <String>[];
  final exports = <String>[];
  final traces = <List<String>>[];
  final sessions = <_Session>[];
  var _records = 0;

  Future<ProcessResult> run(String executable, List<String> arguments) async {
    ProcessResult result(String out, [int code = 0]) =>
        ProcessResult(1, code, out, '');
    calls.add(arguments.take(2).join(' '));
    switch (arguments) {
      case ['devicectl', ...]:
        if (devices.isEmpty) return result('', 1);
        File(arguments.last).writeAsStringSync(devices);
        return result('');
      case ['xctrace', 'record', ...]:
        traces.add(arguments.sublist(2));
        final index = _records++;
        return result(
          '',
          index < recordExitCodes.length ? recordExitCodes[index] : 0,
        );
      case ['xctrace', 'export', ...]:
        final schema =
            RegExp(r'schema="([^"]+)"').firstMatch(arguments.last)?[1] ?? '';
        exports.add(schema);
        final crashes = (crashedExports[schema] ?? 0) > 0;
        final empty = !crashes && (emptyExports[schema] ?? 0) > 0;
        if (crashes) crashedExports[schema] = crashedExports[schema]! - 1;
        if (empty) emptyExports[schema] = emptyExports[schema]! - 1;
        exportsAtOnce.add(++_exporting);
        await Future<void>.delayed(Duration.zero);
        _exporting--;
        if (crashes) return result('', -11);
        if (empty) {
          return result(
            '<trace-query-result><node><schema name="$schema"><col>'
            '<mnemonic>start</mnemonic></col></schema></node>'
            '</trace-query-result>',
          );
        }
        final file = File('test/fixtures/ios/$schema.xml');
        return file.existsSync()
            ? result(file.readAsStringSync())
            : result('', 1);
      default:
        return result('', 1);
    }
  }

  Future<TraceSession?> start(List<String> arguments) async {
    final index = traces.length;
    traces.add(arguments);
    final session = index < starts.length ? starts[index] : _Session(true);
    if (session != null) sessions.add(session);
    return session;
  }

  Future<DeviceChannel> connect({int? pid = 919, String? serial}) =>
      IosDevice.connect(pid: pid, serial: serial, run: run, start: start);
}

String _output(List<String> arguments) =>
    arguments[arguments.indexOf('--output') + 1];

void main() {
  group('parseIosDevices', () {
    test('keeps physical iOS devices that are paired and running', () {
      expect(parseIosDevices(_fixture('devices.json')), [
        (
          udid: _udid,
          model: 'iPhone 15 Pro Max',
          osVersion: '27.4',
          developerMode: true,
        ),
      ]);
    });

    test('text that is not the list lists nothing', () {
      expect(parseIosDevices(''), isEmpty);
      expect(parseIosDevices('{"result": {}}'), isEmpty);
      expect(parseIosDevices('{"result": {"devices": [1, {}]}}'), isEmpty);
    });
  });

  group('tables of a trace of the example app', () {
    test('thermal states', () {
      final states = parseThermalStates(
        _table('device-thermal-state-intervals'),
      );

      expect(states.single.toJson(), {
        'status': 0,
        'battery_c': null,
        'name': 'nominal',
      });
    });

    test('frames a second, without the sample that only marks the start', () {
      final rate = parseDisplayRate(_table('core-animation-fps-estimate'))!;

      expect(rate, hasLength(7));
      expect(rate.first, (
        startUs: 1793,
        durationUs: 1014202,
        framesPerSecond: 53.0,
      ));
      expect(
        [for (final sample in rate) sample.framesPerSecond],
        [53, 56, 60, 58, 57, 52, 57],
      );
    });

    test('CPU time and memory of the process', () {
      final process = parseProcessSamples(_table('sysmon-process'), 919)!;

      // Counted from the same file by a script that shares no code.
      expect(process.cpuUs, 1950588);
      expect(process.intervalUs, 7164356);
      expect(process.memory, _memory);
    });

    test('another process has no samples', () {
      expect(parseProcessSamples(_table('sysmon-process'), 1), isNull);
      // Nor has a table of something else.
      expect(
        parseProcessSamples(_table('core-animation-fps-estimate'), 919),
        isNull,
      );
      expect(parseDisplayRate(_table('sysmon-process')), isNull);
      expect(parseThermalStates(_table('sysmon-process')), isEmpty);
    });
  });

  group('IosDevice.connect', () {
    Future<String> reason(Future<DeviceChannel> connecting) async {
      try {
        await connecting;
      } on DeviceUnavailable catch (unavailable) {
        return unavailable.reason;
      }
      fail('connected');
    }

    String devices(List<(String, String)> udidAndDeveloperMode) =>
        '{"result": {"devices": [${[for (final (udid, mode) in udidAndDeveloperMode) '{"hardwareProperties": {"platform": "iOS", "udid": "$udid", "reality": "physical"}, "deviceProperties": {"bootState": "booted", "developerModeStatus": "$mode"}, "connectionProperties": {"pairingState": "paired"}}'].join(',')}]}}';

    test('finds the one connected device', () async {
      final xcode = _Xcode();

      final device = await xcode.connect();

      expect(device.provenance, {
        'device_model': 'iPhone 15 Pro Max',
        'os_version': '27.4',
      });
      expect(xcode.calls, ['devicectl list']);
    });

    test('says why there is no device to ask', () async {
      expect(
        await reason(_Xcode().connect(pid: null)),
        'the app did not report its process id',
      );
      expect(
        await reason(_Xcode(devices: '').connect()),
        contains('devicectl was not found'),
      );
      expect(
        await reason(_Xcode(devices: devices([])).connect()),
        'Xcode lists no connected iOS device',
      );
      expect(
        await reason(_Xcode().connect(serial: 'OTHER')),
        'Xcode lists no connected iOS device with UDID OTHER',
      );
      expect(
        await reason(
          _Xcode(
            devices: devices([('A', 'enabled'), ('B', 'enabled')]),
          ).connect(),
        ),
        startsWith('2 iOS devices are connected; pass --device'),
      );
      expect(
        await reason(_Xcode(devices: devices([('A', 'disabled')])).connect()),
        'Developer Mode is off on the device',
      );
    });

    test('--device picks one of several', () async {
      final xcode = _Xcode(
        devices: devices([('A', 'enabled'), ('B', 'enabled')]),
      );

      final device = await xcode.connect(serial: 'B');
      await device.begin();

      expect(xcode.traces.single, containsAllInOrder(['--device', 'B']));
      await device.end();
    });
  });

  group('IosDevice', () {
    test('traces from begin to end and reads the trace', () async {
      final xcode = _Xcode();
      final device = await xcode.connect();

      await device.begin();

      final arguments = xcode.traces.single;
      expect(
        arguments,
        containsAllInOrder([
          '--instrument',
          'Core Animation FPS',
          '--instrument',
          'Thermal State',
          '--instrument',
          'Activity Monitor',
          '--device',
          _udid,
          '--attach',
          '919',
          '--output',
        ]),
      );
      // xctrace would otherwise wait for a key or record for ever.
      expect(arguments, containsAll(['--no-prompt', '--time-limit']));
      final directory = Directory(p.dirname(_output(arguments)));
      expect(directory.existsSync(), isTrue);
      expect(xcode.sessions.single.stopped, isFalse);

      final capture = await device.end();

      expect(xcode.sessions.single.stopped, isTrue);
      expect(capture.source, 'xctrace');
      expect(capture.thermalStart!.name, 'nominal');
      expect(capture.thermalEnd!.status, 0);
      expect(capture.thermalStatus, 0);
      expect(capture.displayRate, hasLength(7));
      expect(capture.display, isNull);
      expect(capture.threads, isNull);
      expect(capture.processCpuUs, 1950588);
      expect(capture.processIntervalUs, 7164356);
      expect(xcode.exports, [
        'device-thermal-state-intervals',
        'core-animation-fps-estimate',
        'sysmon-process',
      ]);
      // Each export spends over a second opening the trace.
      expect(xcode.exportsAtOnce, [1, 2, 3]);
      expect(
        directory.existsSync(),
        isFalse,
        reason: 'the trace is tens of megabytes',
      );
    });

    test('asks once more for a table that comes back empty', () async {
      const thermal = 'device-thermal-state-intervals';
      final xcode = _Xcode()..emptyExports[thermal] = 1;
      final device = await xcode.connect();

      await device.begin();
      final capture = await device.end();

      expect(capture.thermalStatus, 0);
      expect(xcode.exports, [
        thermal,
        'core-animation-fps-estimate',
        'sysmon-process',
        thermal,
      ]);

      // Twice empty is empty: the trace holds no thermal state.
      final without = _Xcode()..emptyExports[thermal] = 2;
      final other = await without.connect();
      await other.begin();
      final rest = await other.end();
      expect(rest.thermalStatus, isNull);
      expect(rest.displayRate, hasLength(7));
      expect(without.exports, hasLength(4));
    });

    test('asks again, one at a time, for tables xctrace crashed on', () async {
      final xcode =
          _Xcode()
            ..crashedExports['core-animation-fps-estimate'] = 1
            ..crashedExports['sysmon-process'] = 1;
      final device = await xcode.connect();

      await device.begin();
      final capture = await device.end();

      expect(capture.displayRate, hasLength(7));
      expect(capture.processCpuUs, 1950588);
      expect(xcode.exports.sublist(3), [
        'core-animation-fps-estimate',
        'sysmon-process',
      ]);
      expect(xcode.exportsAtOnce, [1, 2, 3, 1, 1]);

      // It may crash twice running, as it has been seen to.
      final twice = _Xcode()..crashedExports['sysmon-process'] = 2;
      final second = await twice.connect();
      await second.begin();
      expect((await second.end()).processCpuUs, 1950588);
      expect(twice.exports, hasLength(5));

      // A third crash leaves that table out and keeps the others.
      final thrice = _Xcode()..crashedExports['sysmon-process'] = 3;
      final third = await thrice.connect();
      await third.begin();
      final rest = await third.end();
      expect(rest.processCpuUs, isNull);
      expect(rest.displayRate, hasLength(7));
      expect(rest.thermalStatus, 0);
      expect(thrice.exports, hasLength(5));
    });

    test('tries once more when the trace does not start', () async {
      final xcode = _Xcode()..starts.addAll([null]);
      final device = await xcode.connect();

      await device.begin();
      final capture = await device.end();

      expect(xcode.traces, hasLength(2));
      expect(capture.displayRate, hasLength(7));
    });

    test('a trace that never started or was not saved gives nothing', () async {
      for (final starts in [
        <_Session?>[null, null],
        [_Session(false)],
      ]) {
        final xcode = _Xcode()..starts.addAll(starts);
        final device = await xcode.connect();

        await device.begin();
        final directory = Directory(p.dirname(_output(xcode.traces.first)));
        final capture = await device.end();

        expect(capture.source, 'xctrace');
        expect(capture.thermalStatus, isNull);
        expect(capture.displayRate, isNull);
        expect(capture.processCpuUs, isNull);
        expect(xcode.calls, isNot(contains('xctrace export')));
        expect(directory.existsSync(), isFalse);
      }
    });

    test('reads the memory of the process from a short trace', () async {
      final xcode = _Xcode();
      final device = await xcode.connect();

      expect(await device.processMemory(), _memory);

      final arguments = xcode.traces.single;
      expect(
        arguments,
        containsAllInOrder(['--instrument', 'Activity Monitor', '--attach']),
      );
      expect(arguments, isNot(contains('Core Animation FPS')));
      expect(Directory(p.dirname(_output(arguments))).existsSync(), isFalse);
    });

    test('reads the memory once more when the trace fails', () async {
      final once = _Xcode(recordExitCodes: [1]);
      expect(await (await once.connect()).processMemory(), _memory);
      expect(once.traces, hasLength(2));

      final twice = _Xcode(recordExitCodes: [1, 1]);
      expect(await (await twice.connect()).processMemory(), isNull);
      expect(twice.traces, hasLength(2));
    });
  });
}
