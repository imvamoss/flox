import 'dart:io';

import '../flutter_tool.dart';
import 'device_capture.dart';
import 'device_channel.dart';

/// A [DeviceChannel] to an Android device, through `adb`.
final class AndroidDevice implements DeviceChannel {
  AndroidDevice._(
    this._run,
    this._serial,
    this._pid,
    this.package,
    this.provenance,
  );

  static const _timeout = Duration(seconds: 10);

  /// Finds the connected device that runs process [pid]. [serial] names it
  /// when more than one is connected; otherwise `ANDROID_SERIAL` does.
  static Future<AndroidDevice> connect({
    required String? os,
    required int? pid,
    String? serial,
    ProcessRunner run = runProcess,
    Map<String, String>? environment,
  }) async {
    if (os != 'android') {
      throw const DeviceUnavailable(
        'they are read through adb, from Android devices only',
      );
    }
    if (pid == null) {
      throw const DeviceUnavailable('the app did not report its process id');
    }
    final named =
        serial ?? (environment ?? Platform.environment)['ANDROID_SERIAL'];
    final List<String> serials;
    if (named != null) {
      serials = [named];
    } else {
      final listed = await _adb(run, const ['devices']);
      if (listed == null) {
        throw const DeviceUnavailable('adb was not found or did not answer');
      }
      serials = parseDevices(listed);
      if (serials.isEmpty) {
        throw const DeviceUnavailable('adb lists no connected device');
      }
    }

    final running = <String, String>{};
    for (final candidate in serials) {
      final commandLine = await _adb(run, [
        '-s',
        candidate,
        'shell',
        'cat',
        '/proc/$pid/cmdline',
      ]);
      final package = commandLine?.split('\u0000').first.trim() ?? '';
      if (package.isNotEmpty) running[candidate] = package;
    }
    if (running.isEmpty) {
      throw DeviceUnavailable(
        'no connected Android device runs the app\'s process ($pid)',
      );
    }
    if (running.length > 1) {
      throw DeviceUnavailable(
        '${running.length} connected devices have a process $pid; pass '
        '--device with the serial of the one that runs the app',
      );
    }
    final device = running.keys.single;
    Future<String?> property(String name) async =>
        (await _adb(run, ['-s', device, 'shell', 'getprop', name]))?.trim();
    return AndroidDevice._(run, device, pid, running.values.single, {
      'device_model': await property('ro.product.model'),
      'os_version': await property('ro.build.version.release'),
    });
  }

  final ProcessRunner _run;
  final String _serial;
  final int _pid;

  /// The app's package name, which its surfaces are named after.
  final String package;

  @override
  final Map<String, Object?> provenance;

  Future<String?> _shell(List<String> command) =>
      _adb(_run, ['-s', _serial, 'shell', ...command]);

  ThermalState? _thermalStart;
  Map<int, ThreadTimes>? _threadsStart;
  final _threadsWatch = Stopwatch();

  @override
  Future<void> begin() async {
    _thermalStart = await thermal();
    _threadsStart = await threadTimes();
    _threadsWatch
      ..reset()
      ..start();
    await beginDisplayStats();
  }

  @override
  Future<DeviceCapture> end() async {
    // The device goes on counting until it is asked, so these go first.
    final displayRead = endDisplayStats();
    final threadsEnd = await threadTimes();
    _threadsWatch.stop();
    final threadsStart = _threadsStart;
    final measured = threadsStart != null && threadsEnd != null;
    return DeviceCapture(
      source: 'adb',
      thermalStart: _thermalStart,
      thermalEnd: await thermal(),
      display: await displayRead,
      threads:
          measured
              ? DeviceCapture.threadsBetween(threadsStart, threadsEnd)
              : null,
      threadsIntervalUs: measured ? _threadsWatch.elapsedMicroseconds : null,
    );
  }

  Future<ThermalState?> thermal() async {
    final status = parseThermalStatus(
      await _shell(const ['dumpsys', 'thermalservice']) ?? '',
    );
    if (status == null) return null;
    return ThermalState(
      status: status,
      batteryCelsius: parseBatteryCelsius(
        await _shell(const ['dumpsys', 'battery']) ?? '',
      ),
    );
  }

  /// Starts the compositor's count of the app's frames from zero.
  Future<void> beginDisplayStats() => _shell(const [
    'dumpsys',
    'SurfaceFlinger',
    '--timestats',
    '-clear',
    '-enable',
  ]);

  /// What the compositor counted since [beginDisplayStats].
  Future<DisplayStats?> endDisplayStats() async {
    final dump = await _shell(const [
      'dumpsys',
      'SurfaceFlinger',
      '--timestats',
      '-dump',
    ]);
    // The count is off unless something asks for it.
    await _shell(const [
      'dumpsys',
      'SurfaceFlinger',
      '--timestats',
      '-disable',
    ]);
    return dump == null ? null : parseTimeStats(dump, package);
  }

  /// The running totals of every thread of the app, by thread id.
  Future<Map<int, ThreadTimes>?> threadTimes() async {
    final listing = await _shell([
      // The shell's own `read`, not `cat`: starting a process for each
      // file takes seconds, and the readings would be that far apart.
      'for t in /proc/$_pid/task/*; do c=; s=; '
          r'read -r c < $t/comm; read -r s < $t/schedstat; '
          r'echo "${t##*/}|$c|$s"; done 2>/dev/null',
    ]);
    final threads = listing == null ? null : parseThreadTimes(listing);
    return threads == null || threads.isEmpty ? null : threads;
  }

  @override
  Future<Map<String, int>?> processMemory() async {
    final dump = await _shell(['dumpsys', 'meminfo', '$_pid']);
    return dump == null ? null : parseProcessMemory(dump);
  }

  /// The standard output of `adb` with [arguments]; null when it could not
  /// run, failed, or took too long.
  static Future<String?> _adb(ProcessRunner run, List<String> arguments) async {
    try {
      final result = await run('adb', arguments).timeout(_timeout);
      return result.exitCode == 0 ? result.stdout as String : null;
    } on Exception {
      return null;
    }
  }
}

/// The serials of the devices that `adb devices` lists as ready.
List<String> parseDevices(String output) => [
  for (final line in output.split('\n').skip(1))
    if (line.trim().split(RegExp(r'\s+')) case [final serial, 'device']) serial,
];

/// The status in the output of `dumpsys thermalservice`.
int? parseThermalStatus(String output) {
  final match = RegExp(
    r'^Thermal Status:\s*(\d+)',
    multiLine: true,
  ).firstMatch(output);
  return match == null ? null : int.parse(match[1]!);
}

/// The battery temperature in the output of `dumpsys battery`, which
/// reports tenths of a degree.
double? parseBatteryCelsius(String output) {
  final match = RegExp(
    r'^\s*temperature:\s*(-?\d+)',
    multiLine: true,
  ).firstMatch(output);
  return match == null ? null : int.parse(match[1]!) / 10;
}

/// The statistics of [package]'s busiest surface in the output of
/// `dumpsys SurfaceFlinger --timestats -dump`; null when it has none.
DisplayStats? parseTimeStats(String output, String package) {
  int? number(String block, String name) {
    final match = RegExp('^$name = (\\d+)', multiLine: true).firstMatch(block);
    return match == null ? null : int.parse(match[1]!);
  }

  final blocks = output.split(RegExp(r'^(?=layerName = )', multiLine: true));
  DisplayStats? busiest;
  for (final block in blocks.skip(1)) {
    final layer =
        block.substring('layerName = '.length).split('\n').first.trim();
    final presented = number(block, 'totalFrames');
    if (!layer.contains(package) || presented == null) continue;
    if (busiest != null && busiest.presentedFrames >= presented) continue;

    final histogram =
        RegExp(
          r'^present2present histogram is as below:\n(.*)$',
          multiLine: true,
        ).firstMatch(block)?[1];
    final buckets = [
      for (final match in RegExp(r'(\d+)ms=(\d+)').allMatches(histogram ?? ''))
        (int.parse(match[1]!), int.parse(match[2]!)),
    ];
    busiest = DisplayStats(
      layer: layer,
      presentedFrames: presented,
      droppedFrames: number(block, 'droppedFrames') ?? 0,
      refreshRateSwitches: number(blocks.first, 'refreshRateSwitches') ?? 0,
      presentIntervals: [
        for (final (index, (fromMs, count)) in buckets.indexed)
          if (count > 0)
            (
              fromMs: fromMs,
              toMs: index + 1 < buckets.length ? buckets[index + 1].$1 : null,
              count: count,
            ),
      ],
    );
  }
  return busiest;
}

/// Each thread's totals from lines of `tid|name|run_ns wait_ns slices`,
/// the last part being the kernel's `schedstat`.
Map<int, ThreadTimes> parseThreadTimes(String output) {
  final threads = <int, ThreadTimes>{};
  for (final line in output.split('\n')) {
    final first = line.indexOf('|');
    final last = line.lastIndexOf('|');
    if (first < 0 || last == first) continue;
    final tid = int.tryParse(line.substring(0, first));
    final times = line.substring(last + 1).trim().split(RegExp(r'\s+'));
    final runNs = times.isEmpty ? null : int.tryParse(times[0]);
    final waitNs = times.length < 2 ? null : int.tryParse(times[1]);
    // A thread that ended while it was being read leaves a line of gaps.
    if (tid == null || runNs == null || waitNs == null) continue;
    threads[tid] = (
      name: line.substring(first + 1, last),
      cpuUs: runNs ~/ 1000,
      waitUs: waitNs ~/ 1000,
    );
  }
  return threads;
}

const _memoryCategories = {
  'Java Heap': 'java_heap_bytes',
  'Native Heap': 'native_heap_bytes',
  'Code': 'code_bytes',
  'Stack': 'stack_bytes',
  'Graphics': 'graphics_bytes',
  'Private Other': 'private_other_bytes',
  'System': 'system_bytes',
  'TOTAL PSS': 'total_pss_bytes',
};

/// The proportional set size of each category in the App Summary of
/// `dumpsys meminfo <pid>`, in bytes; null when there is no summary.
Map<String, int>? parseProcessMemory(String output) {
  final memory = <String, int>{};
  for (final MapEntry(key: label, value: name) in _memoryCategories.entries) {
    final match = RegExp(
      '^\\s*${RegExp.escape(label)}:\\s+(\\d+)',
      multiLine: true,
    ).firstMatch(output);
    if (match != null) memory[name] = int.parse(match[1]!) * 1024;
  }
  return memory.containsKey('total_pss_bytes') ? memory : null;
}
