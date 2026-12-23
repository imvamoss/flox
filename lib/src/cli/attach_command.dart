import 'dart:io';

import 'package:path/path.dart' as p;

import '../device/android_attach.dart';
import '../output/envelope.dart';
import '../vm/app_connection.dart';
import 'doctor_command.dart';
import 'evidence_command.dart';

/// Finds, or starts, an app that is installed on an Android device, and
/// leaves its VM Service URI in a file for the other commands.
final class AttachCommand extends EvidenceCommand {
  AttachCommand(
    super.out, {
    AppConnector connect = VmServiceAppConnection.connect,
    Future<AttachedApp> Function({
      required String package,
      String? serial,
      bool restart,
    })?
    attach,
  }) : _connect = connect,
       _attach = attach ?? attachAndroid {
    argParser
      ..addOption(
        'package',
        help:
            'The application id of the installed app, such as '
            'com.example.app. Android only.',
        mandatory: true,
      )
      ..addOption(
        'device',
        help:
            'The serial of the device, when several are connected. '
            'Defaults to \$ANDROID_SERIAL.',
      )
      ..addFlag(
        'restart',
        negatable: false,
        help:
            'Stop the app and start it again when it is already running. '
            'It loses what it had in memory. Needed when the app has run '
            'for a while: the address of its VM Service is then no longer '
            'in the device\'s log.',
      )
      ..addOption(
        'uri-file',
        help: 'Where to write the VM Service URI.',
        defaultsTo: defaultServiceUriFile,
      );
  }

  final AppConnector _connect;
  final Future<AttachedApp> Function({
    required String package,
    String? serial,
    bool restart,
  })
  _attach;

  @override
  String get name => 'attach';

  @override
  String get description =>
      'Find or start an app installed on an Android device, without '
      'building it, and make it the app the other commands measure.';

  @override
  Future<Evidence> collect() async {
    final results = argResults!;
    if (!results.wasParsed('package')) {
      throw const Failure(
        FailureCode.invalidInput,
        'attach needs --package.',
        remediation:
            'Pass the application id of the installed app, such as '
            'com.example.app.',
      );
    }
    final package = results.option('package')!;
    final uriFile = File(p.absolute(results.option('uri-file')!));
    try {
      // A URI left by an earlier run would point at another app.
      if (uriFile.existsSync()) uriFile.deleteSync();
    } on FileSystemException catch (error) {
      throw Failure(
        FailureCode.ioFailure,
        'Could not prepare ${uriFile.path}: ${error.message}',
      );
    }

    final attached = await _attach(
      package: package,
      serial: results.option('device'),
      restart: results.flag('restart'),
    );
    final app = await _connect(attached.uri);
    final BuildMode buildMode;
    try {
      buildMode = app.buildMode;
    } finally {
      await app.close();
    }

    try {
      uriFile.parent.createSync(recursive: true);
      uriFile.writeAsStringSync('${attached.uri}\n');
    } on FileSystemException catch (error) {
      throw Failure(
        FailureCode.ioFailure,
        'Could not write ${uriFile.path}: ${error.message}',
      );
    }

    return Evidence(
      metrics: {
        'package': package,
        'pid': attached.pid,
        'started': attached.started,
        'build_mode': buildMode.name,
        'device_port': attached.devicePort,
        'host_port': attached.hostPort,
        'uri_file': uriFile.path,
      },
      limitations: [
        if (attached.started)
          'flox started the app, so it shows its first screen. Bring it to '
              'the screen to measure before recording.',
        if (buildMode == BuildMode.debug)
          'This is a debug build, which `record` refuses: its timings are '
              'not representative. $debugBuildRemediation',
        'Port ${attached.hostPort} of this machine stays forwarded to the '
            'device until `adb forward --remove tcp:${attached.hostPort}` '
            'or until adb restarts.',
      ],
    );
  }
}
