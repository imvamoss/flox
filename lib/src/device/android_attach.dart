import 'dart:io';

import '../flutter_tool.dart';
import '../output/envelope.dart';
import 'android_device.dart';

/// An installed Android app with its VM Service reachable from this
/// machine: [uri] is on [hostPort] here, forwarded to [devicePort] there.
typedef AttachedApp =
    ({
      String serial,
      int pid,
      Uri uri,
      int devicePort,
      int hostPort,
      bool started,
    });

/// Waits between two looks at the device.
typedef Sleeper = Future<void> Function(Duration duration);

const _adbTimeout = Duration(seconds: 10);

/// An application id: letters, digits, underscores and dots. It goes into
/// commands that the device's shell reads, so nothing else is let through.
final _packagePattern = RegExp(r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$');

/// Finds the VM Service of the installed app [package] on an Android
/// device and forwards its port to this machine.
///
/// An app that is not running is started. One that is running is left
/// alone, unless [restart]: it is then stopped and started again, which
/// loses what it had in memory. The address of the VM Service, with the
/// token that opens it, exists only as a line the app wrote to the
/// device's log when it started; that log is small, so the line of an app
/// that has run for a while is gone and only a restart brings it back.
Future<AttachedApp> attachAndroid({
  required String package,
  String? serial,
  bool restart = false,
  ProcessRunner run = runProcess,
  Map<String, String>? environment,
  Duration wait = const Duration(seconds: 20),
  Duration poll = const Duration(milliseconds: 500),
  Sleeper sleep = Future<void>.delayed,
}) async {
  if (!_packagePattern.hasMatch(package)) {
    throw Failure(
      FailureCode.invalidInput,
      '"$package" is not an Android application id.',
      remediation:
          'Pass the applicationId of the app, such as com.example.app. '
          '`adb shell pm list packages` lists the installed ones.',
    );
  }

  Future<String?> adb(List<String> arguments) async {
    try {
      final result = await run('adb', arguments).timeout(_adbTimeout);
      return result.exitCode == 0 ? result.stdout as String : null;
    } on Exception {
      return null;
    }
  }

  final device = await _device(
    adb,
    serial ?? (environment ?? Platform.environment)['ANDROID_SERIAL'],
  );
  Future<String?> shell(List<String> command) =>
      adb(['-s', device, 'shell', ...command]);
  Future<int?> pidOf() async => int.tryParse(
    (await shell(['pidof', package]))?.trim().split(' ').first ?? '',
  );

  if ((await shell(['pm', 'path', package]))?.trim().isEmpty ?? true) {
    throw Failure(
      FailureCode.missingOrChangedInput,
      'The app $package is not installed on the device.',
      remediation:
          'Install a profile build of it, for example with `flutter install '
          '--profile`, or check the id with `adb shell pm list packages`.',
    );
  }

  var pid = await pidOf();
  if (pid != null && restart) {
    await shell(['am', 'force-stop', package]);
    pid = null;
  }
  final started = pid == null;
  if (started) {
    final launched = await shell([
      'monkey',
      '-p',
      package,
      '-c',
      'android.intent.category.LAUNCHER',
      '1',
    ]);
    if (launched == null || launched.contains('No activities found')) {
      throw Failure(
        FailureCode.unavailableCapability,
        'The app $package could not be started: it has no activity that '
        'the launcher opens.',
        remediation: 'Open the app on the device, then run this again.',
      );
    }
  }

  // An app that was already running wrote its line long ago: look once.
  Uri? onDevice;
  final waited = Stopwatch()..start();
  do {
    pid ??= await pidOf();
    if (pid != null) {
      onDevice = parseVmServiceUri(
        await adb(['-s', device, 'logcat', '-d', '--pid=$pid']) ?? '',
      );
    }
    if (onDevice != null || !started) break;
    await sleep(poll);
  } while (waited.elapsed < wait);

  if (onDevice == null) {
    throw started
        ? Failure(
          FailureCode.unavailableCapability,
          'The app $package was started but reported no VM Service within '
          '${wait.inSeconds} seconds. A release build has none.',
          remediation: 'Install a profile build of the app and run this again.',
        )
        : Failure(
          FailureCode.unavailableCapability,
          'The app $package is running (process $pid), but the line with '
          'the address of its VM Service is no longer in the device\'s log. '
          'The log is small and the app wrote that line when it started.',
          remediation:
              'Run this again with --restart. That stops the app and starts '
              'it again, so it loses what it had in memory, such as a '
              'screen you had opened.',
        );
  }

  final hostPort = await _forward(adb, device, onDevice.port);
  return (
    serial: device,
    pid: pid!,
    uri: onDevice.replace(port: hostPort),
    devicePort: onDevice.port,
    hostPort: hostPort,
    started: started,
  );
}

/// The one device to use: [named], or the only one connected.
Future<String> _device(
  Future<String?> Function(List<String>) adb,
  String? named,
) async {
  if (named != null) return named;
  final listed = await adb(const ['devices']);
  if (listed == null) {
    throw const Failure(
      FailureCode.unavailableCapability,
      'adb was not found or did not answer.',
      remediation:
          'Install the Android platform tools and put adb on PATH. '
          '`flox doctor` checks it.',
    );
  }
  final serials = parseDevices(listed);
  if (serials.isEmpty) {
    throw const Failure(
      FailureCode.unavailableCapability,
      'adb lists no connected device.',
      remediation: 'Connect the device and allow USB debugging on it.',
    );
  }
  if (serials.length > 1) {
    throw Failure(
      FailureCode.invalidInput,
      '${serials.length} Android devices are connected.',
      remediation:
          'Pass --device with the serial of the one that has the app. '
          '`adb devices` lists them.',
    );
  }
  return serials.single;
}

/// The port on this machine that reaches [devicePort] on [device]: one
/// that already forwards there, or a free one that adb picks.
Future<int> _forward(
  Future<String?> Function(List<String>) adb,
  String device,
  int devicePort,
) async {
  final existing =
      parseForwards(await adb(const ['forward', '--list']) ?? '')[(
        device,
        devicePort,
      )];
  if (existing != null) return existing;
  final chosen = int.tryParse(
    (await adb([
          '-s',
          device,
          'forward',
          'tcp:0',
          'tcp:$devicePort',
        ]))?.trim() ??
        '',
  );
  if (chosen == null) {
    throw Failure(
      FailureCode.unavailableCapability,
      'adb could not forward a port to the app\'s VM Service on port '
      '$devicePort of the device.',
      remediation: 'Check `adb forward --list`, and reconnect the device.',
    );
  }
  return chosen;
}

/// The address in the last line of [log] in which a Dart VM said where its
/// service listens; null when there is none.
Uri? parseVmServiceUri(String log) {
  final matches = RegExp(
    r'(?:Dart VM service|Observatory) (?:is )?listening on '
    r'(http://127\.0\.0\.1:\d+/\S*)',
  ).allMatches(log);
  return matches.isEmpty ? null : Uri.tryParse(matches.last[1]!);
}

/// The host port of each forward in the output of `adb forward --list`,
/// by device serial and device port.
Map<(String, int), int> parseForwards(String output) => {
  for (final line in output.split('\n'))
    if (RegExp(r'^(\S+) tcp:(\d+) tcp:(\d+)\s*$').firstMatch(line)
        case final match?)
      (match[1]!, int.parse(match[3]!)): int.parse(match[2]!),
};
