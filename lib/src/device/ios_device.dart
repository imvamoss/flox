import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../flutter_tool.dart';
import 'device_capture.dart';
import 'device_channel.dart';
import 'xctrace_table.dart';

/// A running `xctrace record`.
abstract interface class TraceSession {
  /// Ends the recording and waits for the trace to be saved. False when it
  /// was not.
  Future<bool> stop();
}

/// Starts `xcrun xctrace record` with [arguments] and returns once it is
/// recording; null when it does not get that far.
typedef TraceStarter = Future<TraceSession?> Function(List<String> arguments);

/// A [DeviceChannel] to an iPhone or iPad, through Xcode's `xctrace`.
///
/// Unlike adb, xctrace cannot be asked a question: it records the whole
/// span into a trace of tens of megabytes, which is read afterwards and
/// then deleted.
final class IosDevice implements DeviceChannel {
  IosDevice._(this._run, this._start, this._udid, this._pid, this.provenance);

  static const _exportTimeout = Duration(seconds: 60);

  /// A recording nobody stops must still end.
  static const _safetyLimit = '15m';

  /// Not the Display instrument, which would time every frame shown:
  /// xctrace often crashes as it ends a recording made with it, and the
  /// trace is then unreadable.
  static const _instruments = [
    'Core Animation FPS',
    'Thermal State',
    'Activity Monitor',
  ];

  /// Finds the connected device to ask about process [pid]. [serial] names
  /// it by UDID when more than one is connected.
  static Future<DeviceChannel> connect({
    required int? pid,
    String? serial,
    ProcessRunner run = runProcess,
    TraceStarter start = startTrace,
  }) async {
    if (pid == null) {
      throw const DeviceUnavailable('the app did not report its process id');
    }
    final listed = await listDevices(run);
    if (listed == null) {
      throw const DeviceUnavailable(
        'Xcode\'s devicectl was not found or did not answer',
      );
    }
    final devices = [
      for (final device in listed)
        if (serial == null || device.udid == serial) device,
    ];
    if (devices.isEmpty) {
      throw DeviceUnavailable(
        serial == null
            ? 'Xcode lists no connected iOS device'
            : 'Xcode lists no connected iOS device with UDID $serial',
      );
    }
    if (devices.length > 1) {
      throw DeviceUnavailable(
        '${devices.length} iOS devices are connected; pass --device with '
        'the UDID of the one that runs the app',
      );
    }
    final device = devices.single;
    if (!device.developerMode) {
      throw const DeviceUnavailable('Developer Mode is off on the device');
    }
    return IosDevice._(run, start, device.udid, pid, {
      'device_model': device.model,
      'os_version': device.osVersion,
    });
  }

  /// The iOS devices Xcode can reach; null when it cannot be asked.
  static Future<List<IosDeviceInfo>?> listDevices(ProcessRunner run) async {
    // devicectl writes its JSON to a file only.
    final directory = Directory.systemTemp.createTempSync('flox_devices_');
    try {
      final file = File('${directory.path}/devices.json');
      final result = await run('xcrun', [
        'devicectl',
        'list',
        'devices',
        '--quiet',
        '--json-output',
        file.path,
      ]).timeout(const Duration(seconds: 30));
      return result.exitCode == 0
          ? parseIosDevices(file.readAsStringSync())
          : null;
    } on Exception {
      return null;
    } finally {
      _delete(directory);
    }
  }

  final ProcessRunner _run;
  final TraceStarter _start;
  final String _udid;
  final int _pid;

  @override
  final Map<String, Object?> provenance;

  Directory? _directory;
  TraceSession? _session;

  String get _trace => '${_directory!.path}/flox.trace';

  List<String> _record(Iterable<String> instruments) => [
    for (final instrument in instruments) ...['--instrument', instrument],
    '--device',
    _udid,
    '--attach',
    '$_pid',
    '--output',
    _trace,
    '--no-prompt',
  ];

  @override
  Future<void> begin() async {
    _directory = Directory.systemTemp.createTempSync('flox_xctrace_');
    final arguments = [..._record(_instruments), '--time-limit', _safetyLimit];
    // Nothing is being measured yet, so a start that failed costs only a
    // second try.
    _session = await _start(arguments) ?? await _start(arguments);
  }

  @override
  Future<DeviceCapture> end() async {
    try {
      final saved = await _session?.stop() ?? false;
      if (!saved) return const DeviceCapture(source: 'xctrace');
      final [thermal, rate, samples] = await _tables(const [
        'device-thermal-state-intervals',
        'core-animation-fps-estimate',
        'sysmon-process',
      ]);
      final states =
          thermal == null
              ? const <ThermalState>[]
              : parseThermalStates(thermal);
      final process =
          samples == null ? null : parseProcessSamples(samples, _pid);
      return DeviceCapture(
        source: 'xctrace',
        thermalStart: states.firstOrNull,
        // The worst state of the rest, so that a recording that ran hot in
        // the middle does not pass for a cool one.
        thermalEnd:
            states.length < 2
                ? states.firstOrNull
                : states.skip(1).reduce((a, b) => b.status >= a.status ? b : a),
        displayRate: rate == null ? null : parseDisplayRate(rate),
        processCpuUs: process?.cpuUs,
        processIntervalUs: process?.intervalUs,
      );
    } finally {
      _session = null;
      _clear();
    }
  }

  /// xctrace records a span; it cannot be asked how things are now.
  @override
  Future<ThermalState?> thermal() async => null;

  @override
  Future<bool?> screenOn() async => null;

  /// Nothing on the Mac presses a button of an iPhone.
  @override
  Future<void> sendToBack() async {}

  @override
  Future<bool> bringToFront() async => false;

  @override
  Future<Map<String, int>?> processMemory() async =>
      await _memory() ?? await _memory();

  Future<Map<String, int>?> _memory() async {
    _directory = Directory.systemTemp.createTempSync('flox_xctrace_');
    try {
      // Activity Monitor samples once a second.
      final recorded = await _xcrun([
        'xctrace',
        'record',
        ..._record(const ['Activity Monitor']),
        '--time-limit',
        '3s',
      ]);
      if (recorded == null) return null;
      final [samples] = await _tables(const ['sysmon-process']);
      return samples == null
          ? null
          : parseProcessSamples(samples, _pid)?.memory;
    } finally {
      _clear();
    }
  }

  /// The tables of the trace with these [schemas], read at the same time:
  /// an export spends most of its time opening the trace. Now and then
  /// xctrace crashes on an export, alone or beside others, so a table that
  /// did not come is asked for again, twice at most. One that came without
  /// rows is asked for once more.
  Future<List<XctraceTable?>> _tables(List<String> schemas) async {
    final tables = await Future.wait(schemas.map(_export));
    for (var again = 1; again <= 2; again++) {
      for (final (index, table) in tables.indexed) {
        if (table == null || (again == 1 && table.rows.isEmpty)) {
          tables[index] = await _export(schemas[index]);
        }
      }
    }
    return tables;
  }

  Future<XctraceTable?> _export(String schema) async {
    final xml = await _xcrun([
      'xctrace',
      'export',
      '--input',
      _trace,
      '--xpath',
      '/trace-toc/run[@number="1"]/data/table[@schema="$schema"]',
    ]);
    try {
      return xml == null ? null : XctraceTable.parse(xml);
    } on FormatException {
      return null;
    }
  }

  Future<String?> _xcrun(List<String> arguments) async {
    try {
      final result = await _run('xcrun', arguments).timeout(_exportTimeout);
      return result.exitCode == 0 ? result.stdout as String : null;
    } on Exception {
      return null;
    }
  }

  void _clear() {
    if (_directory case final directory?) _delete(directory);
    _directory = null;
  }

  static void _delete(Directory directory) {
    try {
      directory.deleteSync(recursive: true);
    } on FileSystemException {
      // The system clears its temporary directory in time.
    }
  }
}

/// The default [TraceStarter].
Future<TraceSession?> startTrace(List<String> arguments) async {
  final Process process;
  try {
    process = await Process.start('xcrun', ['xctrace', 'record', ...arguments]);
  } on ProcessException {
    return null;
  }
  final recording = Completer<bool>();
  void watch(Stream<List<int>> output) {
    output.transform(utf8.decoder).listen((text) {
      // What xctrace prints once it is recording.
      if (text.contains('Ctrl-C') && !recording.isCompleted) {
        recording.complete(true);
      }
    }, onError: (Object _) {});
  }

  watch(process.stdout);
  watch(process.stderr);
  unawaited(
    process.exitCode.then((_) {
      if (!recording.isCompleted) recording.complete(false);
    }),
  );
  final started = await recording.future.timeout(
    const Duration(seconds: 30),
    onTimeout: () => false,
  );
  if (!started) {
    process.kill();
    return null;
  }
  return _RunningTrace(process);
}

final class _RunningTrace implements TraceSession {
  _RunningTrace(this._process);

  final Process _process;

  @override
  Future<bool> stop() async {
    // An interrupt is how xctrace is told to finish and save.
    _process.kill(ProcessSignal.sigint);
    try {
      return await _process.exitCode.timeout(const Duration(seconds: 90)) == 0;
    } on TimeoutException {
      _process.kill(ProcessSignal.sigkill);
      return false;
    }
  }
}

typedef IosDeviceInfo =
    ({String udid, String? model, String? osVersion, bool developerMode});

/// The physical iOS devices that are paired and running, from the JSON of
/// `devicectl list devices`.
List<IosDeviceInfo> parseIosDevices(String json) {
  final Object? document;
  try {
    document = jsonDecode(json);
  } on FormatException {
    return const [];
  }
  final devices = switch (document) {
    {'result': {'devices': final List<Object?> devices}} => devices,
    _ => const <Object?>[],
  };
  return [
    for (final device in devices)
      if (device
          case {
            'hardwareProperties':
                {'platform': 'iOS', 'udid': final String udid} &&
                final Map<String, Object?> hardware,
            'deviceProperties': final Map<String, Object?> properties,
            'connectionProperties': {'pairingState': 'paired'},
          }
          when hardware['reality'] != 'virtual' &&
              properties['bootState'] == 'booted')
        (
          udid: udid,
          model: hardware['marketingName'] as String?,
          osVersion: properties['osVersionNumber'] as String?,
          developerMode: properties['developerModeStatus'] == 'enabled',
        ),
  ];
}

const _thermalStates = {'Nominal': 0, 'Fair': 1, 'Serious': 2, 'Critical': 3};

/// The thermal states the device went through, in order.
List<ThermalState> parseThermalStates(XctraceTable table) => [
  for (final row in table.rows)
    if (_thermalStates[row.string('thermal-state')] case final status?)
      ThermalState(
        status: status,
        name: row.string('thermal-state')!.toLowerCase(),
      ),
];

/// How many frames a second the display showed, from the samples of the
/// Core Animation FPS instrument; null when there are none.
List<DisplayRateSample>? parseDisplayRate(XctraceTable table) {
  final samples = [
    for (final row in table.rows)
      if ((
            row.number('interval'),
            row.number('period'),
            double.tryParse(row.string('fps') ?? ''),
          )
          case (final start?, final period?, final fps?)
          // The first sample only marks the start: it spans no time.
          when period >= _shortestSampleNs)
        (
          startUs: start ~/ 1000,
          durationUs: period ~/ 1000,
          framesPerSecond: fps,
        ),
  ];
  return samples.isEmpty ? null : samples;
}

const _shortestSampleNs = 500000000;

const _memoryColumns = {
  'memory-physical-footprint': 'physical_footprint_bytes',
  'memory-resident-size': 'resident_bytes',
  'memory-anonymous': 'anonymous_bytes',
  'memory-compressed': 'compressed_bytes',
  'memory-purgeable': 'purgeable_bytes',
};

/// What the Activity Monitor samples say of process [pid]: the CPU time it
/// used between the first and the last of them, and its memory at the last.
({int? cpuUs, int? intervalUs, Map<String, int>? memory})? parseProcessSamples(
  XctraceTable table,
  int pid,
) {
  int? cpuNs(Map<String, XmlElement?> row) => switch ((
    row.number('cpu-total-user'),
    row.number('cpu-total-system'),
  )) {
    (final user?, final system?) => user + system,
    _ => null,
  };

  final rows = [
    for (final row in table.rows)
      if (row.number('pid') == pid) row,
  ];
  if (rows.isEmpty) return null;
  final first = rows.first;
  final last = rows.last;
  final memory = {
    for (final MapEntry(key: column, value: name) in _memoryColumns.entries)
      if (last.number(column) case final bytes?) name: bytes,
  };
  final measured = switch ((
    cpuNs(first),
    cpuNs(last),
    first.number('time'),
    last.number('time'),
  )) {
    (final from?, final to?, final start?, final end?) when end > start => (
      cpuUs: (to - from) ~/ 1000,
      intervalUs: (end - start) ~/ 1000,
    ),
    _ => null,
  };
  return (
    cpuUs: measured?.cpuUs,
    intervalUs: measured?.intervalUs,
    memory: memory.containsKey('physical_footprint_bytes') ? memory : null,
  );
}
