import 'dart:io';

import '../device/android_device.dart';
import '../device/ios_device.dart';
import '../flutter_tool.dart';
import '../output/envelope.dart';
import '../vm/app_connection.dart';
import 'evidence_command.dart';

/// Reports whether this machine and the running app are ready to measure.
final class DoctorCommand extends EvidenceCommand {
  DoctorCommand(
    super.out, {
    ProcessRunner run = runProcess,
    AppConnector connect = VmServiceAppConnection.connect,
    Map<String, String>? environment,
  }) : _run = run,
       _connect = connect,
       _environment = environment ?? Platform.environment {
    argParser
      ..addOption(
        'flutter',
        help:
            'The Flutter command, e.g. "fvm flutter". '
            'Defaults to \$FLOX_FLUTTER, then "flutter".',
      )
      ..addOption('uri', help: 'VM Service URI of the running app.')
      ..addOption(
        'uri-file',
        help: 'File holding the VM Service URI.',
        defaultsTo: defaultServiceUriFile,
      );
  }

  final ProcessRunner _run;
  final AppConnector _connect;
  final Map<String, String> _environment;

  @override
  String get name => 'doctor';

  @override
  String get description =>
      'Check the Flutter tool, the connected devices, adb, xctrace and '
      'the running app.';

  @override
  Future<Evidence> collect() async {
    final flutter = FlutterTool.resolve(
      argResults!.option('flutter'),
      _environment,
    );
    final checks = [
      await _checkFlutter(flutter),
      await _checkDevices(flutter),
      await _checkAdb(),
      await _checkXctrace(),
      await _checkApp(),
    ];
    return Evidence(
      metrics: {
        for (final status in ['ok', 'warn', 'fail', 'skipped'])
          status: checks.where((check) => check['status'] == status).length,
      },
      rows: checks,
    );
  }

  Future<Map<String, Object?>> _checkFlutter(FlutterTool flutter) async {
    try {
      final version = await flutter.machine(_run, ['--version', '--machine']);
      final fields = version as Map<String, Object?>;
      return _check(
        'flutter',
        'ok',
        'Flutter ${fields['frameworkVersion']}, '
            'Dart ${fields['dartSdkVersion']}.',
      );
    } on FlutterToolException catch (error) {
      return _check(
        'flutter',
        'fail',
        error.message,
        'Install Flutter, or point at it with --flutter "fvm flutter".',
      );
    }
  }

  Future<Map<String, Object?>> _checkDevices(FlutterTool flutter) async {
    final List<Map<String, Object?>> mobile;
    try {
      final devices = await flutter.machine(_run, ['devices', '--machine']);
      mobile = [
        for (final device
            in (devices as List<Object?>).cast<Map<String, Object?>>())
          if (_isMobile(device['targetPlatform'])) device,
      ];
    } on FlutterToolException catch (error) {
      return _check('device', 'fail', error.message);
    }

    final names = mobile.map((device) => device['name']).join(', ');
    if (mobile.isEmpty) {
      return _check(
        'device',
        'fail',
        'No Android or iOS device is connected.',
        'Connect a physical device and enable developer mode.',
      );
    }
    if (mobile.every((device) => device['emulator'] == true)) {
      return _check(
        'device',
        'warn',
        'Only emulators are connected: $names. Their timings do not '
            'represent a physical device.',
        'Connect a physical device before trusting the numbers.',
      );
    }
    return _check('device', 'ok', 'Connected: $names.');
  }

  Future<Map<String, Object?>> _checkApp() async {
    final Uri serviceUri;
    try {
      serviceUri = resolveServiceUri(
        uri: argResults!.option('uri'),
        uriFile: argResults!.option('uri-file')!,
      );
    } on Failure catch (failure) {
      return failure.code == FailureCode.unavailableCapability
          ? _check('app', 'skipped', failure.message, failure.remediation)
          : _check('app', 'fail', failure.message, failure.remediation);
    }

    final AppConnection app;
    try {
      app = await _connect(serviceUri);
    } on Failure catch (failure) {
      return _check('app', 'fail', failure.message, failure.remediation);
    }
    try {
      return switch (app.buildMode) {
        BuildMode.profile => _check('app', 'ok', 'A profile build is running.'),
        BuildMode.debug => _check(
          'app',
          'fail',
          'A debug build is running. Its timings are not representative.',
          debugBuildRemediation,
        ),
      };
    } finally {
      await app.close();
    }
  }

  /// Whether `record` and `memory` can also ask an Android device itself.
  /// Never a failure: everything else works without adb.
  Future<Map<String, Object?>> _checkAdb() async {
    const adds =
        'what an Android device itself reports: frames shown late, '
        'thermal status, thread times, process memory';
    List<String>? serials;
    try {
      final listed = await _run('adb', const [
        'devices',
      ]).timeout(const Duration(seconds: 10));
      if (listed.exitCode == 0) serials = parseDevices(listed.stdout as String);
    } on Exception {
      // Not installed, or not answering.
    }
    if (serials == null) {
      return _check(
        'adb',
        'skipped',
        'adb was not found, so record and memory leave out $adds.',
        'Put the Android platform tools on PATH. Not needed for iOS.',
      );
    }
    if (serials.isEmpty) {
      return _check(
        'adb',
        'skipped',
        'adb lists no connected device, so record and memory leave out '
            '$adds.',
      );
    }
    return _check(
      'adb',
      'ok',
      'adb lists ${serials.length} connected '
          '${serials.length == 1 ? 'device' : 'devices'}; record and memory '
          'add $adds.',
    );
  }

  /// Whether `record` and `memory` can also ask an iOS device itself.
  /// Never a failure: everything else works without Xcode.
  Future<Map<String, Object?>> _checkXctrace() async {
    const adds =
        'what an iOS device itself reports: frames shown a second, thermal '
        'state, CPU time and memory of the process';
    var found = false;
    try {
      final version = await _run('xcrun', const [
        'xctrace',
        'version',
      ]).timeout(const Duration(seconds: 10));
      found = version.exitCode == 0;
    } on Exception {
      // Not a Mac, or no Xcode.
    }
    final devices = found ? await IosDevice.listDevices(_run) : null;
    if (devices == null) {
      return _check(
        'xctrace',
        'skipped',
        'Xcode\'s xctrace was not found, so record and memory leave out '
            '$adds.',
        'Install Xcode, on a Mac. Not needed for Android.',
      );
    }
    if (devices.isEmpty) {
      return _check(
        'xctrace',
        'skipped',
        'Xcode lists no connected iOS device, so record and memory leave '
            'out $adds.',
      );
    }
    if (devices.every((device) => !device.developerMode)) {
      return _check(
        'xctrace',
        'warn',
        'Developer Mode is off on the connected iOS device, so record and '
            'memory leave out $adds.',
        'Turn on Developer Mode under Settings, Privacy & Security.',
      );
    }
    return _check(
      'xctrace',
      'ok',
      'Xcode lists ${devices.length} connected iOS '
          '${devices.length == 1 ? 'device' : 'devices'}; record and memory '
          'add $adds. Each recording takes about ten seconds longer for it.',
    );
  }

  static bool _isMobile(Object? targetPlatform) =>
      targetPlatform is String &&
      (targetPlatform.startsWith('android') || targetPlatform == 'ios');

  static Map<String, Object?> _check(
    String check,
    String status,
    String detail, [
    String? remediation,
  ]) => {
    'check': check,
    'status': status,
    'detail': detail,
    'remediation': remediation,
  };
}

const debugBuildRemediation =
    'Stop it and start a profile build with `flox launch`.';
