import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../device/android_device.dart';
import '../device/device_capture.dart';
import '../device/device_channel.dart';
import '../frames/frame_report.dart';
import '../frames/frame_timing.dart';
import '../output/envelope.dart';
import '../frames/runs_report.dart';
import '../recording/recording.dart';
import '../scenario.dart';
import '../vm/app_connection.dart';
import 'doctor_command.dart';
import 'evidence_command.dart';
import 'options.dart';
import 'report_command.dart';

/// Records the frames a running profile build renders, then reports on them.
final class RecordCommand extends EvidenceCommand {
  RecordCommand(
    super.out, {
    AppConnector connect = VmServiceAppConnection.connect,
    Map<String, String>? environment,
    DateTime Function() now = DateTime.now,
    StringSink? progress,
    Duration timelineInterval = const Duration(seconds: 1),
    ScenarioRunner scenario = runScenario,
    DeviceConnector device = AndroidDevice.connect,
  }) : _connect = connect,
       _device = device,
       _scenario = scenario,
       _timelineInterval = timelineInterval,
       _environment = environment ?? Platform.environment,
       _now = now,
       _progress = progress {
    argParser
      ..addOption('uri', help: 'VM Service URI of the running app.')
      ..addOption(
        'uri-file',
        help: 'File holding the VM Service URI.',
        defaultsTo: defaultServiceUriFile,
      )
      ..addOption(
        'duration',
        help: 'How long to record, e.g. 15s, 500ms, 2m. Ctrl-C stops early.',
        defaultsTo: '15s',
      )
      ..addOption(
        'run',
        valueHelp: 'command',
        help:
            'A shell command that drives the app, such as a script of adb '
            'gestures. It starts when the recording does, and the recording '
            'ends when it exits, or at --duration if that comes first.',
      )
      ..addOption(
        'repeat',
        valueHelp: 'count',
        help:
            'With --run: record this many times over (1 to $_maxRepeat), '
            'into run_1, run_2 and so on under --out. `compare` takes that '
            'directory as one side.',
        defaultsTo: '1',
      )
      ..addOption(
        'out',
        help:
            'Directory for the recording. Defaults to a new directory under '
            '\$FLOX_DATA_DIR, or ~/.flox.',
      );
    argParser
      ..addOption(
        'device',
        valueHelp: 'serial',
        help:
            'The Android device that runs the app, as `adb devices` lists '
            'it. Needed only when several have a process with the same id.',
      )
      ..addFlag(
        'device-stats',
        defaultsTo: true,
        help:
            'Also read what the device itself reports through adb: frames '
            'the compositor showed late, thermal status, CPU time of each '
            'thread. Android only.',
      );
    argParser.addFlag(
      'timeline-chunks',
      negatable: false,
      help:
          'Read the timeline every second while recording, so that the '
          'slices view covers a recording longer than the few seconds the '
          'app keeps. Each read costs the app about one slow frame.',
    );
    addTopOption(argParser);
  }

  /// How often the timeline is read while recording. The app's buffer
  /// holds about 32,000 events, three seconds of a busy 120 Hz screen; a
  /// second between reads leaves room for the read itself.
  final Duration _timelineInterval;

  /// Frame timings reach the VM Service in batches; wait this long for the
  /// last batch after the recording window closes.
  static const _flushDelay = Duration(milliseconds: 300);

  static const _maxRepeat = 20;

  final AppConnector _connect;
  final DeviceConnector _device;
  final ScenarioRunner _scenario;
  final Map<String, String> _environment;
  final DateTime Function() _now;

  /// Where to say that the recording window opened and closed.
  final StringSink? _progress;

  @override
  String get name => 'record';

  @override
  String get description =>
      'Record frames, CPU samples and the timeline of a running profile '
      'build, and report the frames.';

  @override
  Future<Evidence> collect() async {
    final duration = parseDuration(argResults!.option('duration')!);
    final top = parseTop(argResults!);
    final command = argResults!.option('run');
    final repeat = _parseRepeat(command);
    final serviceUri = resolveServiceUri(
      uri: argResults!.option('uri'),
      uriFile: argResults!.option('uri-file')!,
    );
    final createdAt = _now();
    final directory = Directory(
      argResults!.option('out') ?? _defaultDirectory(createdAt),
    );

    final app = await _connect(serviceUri);
    try {
      if (app.buildMode == BuildMode.debug) {
        throw const Failure(
          FailureCode.unavailableCapability,
          'The app is a debug build. Its timings are not representative, so '
          'nothing was recorded.',
          remediation: debugBuildRemediation,
        );
      }
      final refreshRateHz = await app.displayRefreshRate();

      DeviceChannel? device;
      String? deviceUnavailable;
      if (argResults!.flag('device-stats')) {
        try {
          device = await _device(
            os: app.provenance['os'] as String?,
            pid: app.pid,
            serial: argResults!.option('device'),
          );
        } on DeviceUnavailable catch (unavailable) {
          deviceUnavailable = unavailable.reason;
        }
      }

      Future<_Take> take(Directory into, String label) => _take(
        app,
        device: device,
        deviceUnavailable: deviceUnavailable,
        into: into,
        label: label,
        duration: duration,
        command: command,
        refreshRateHz: refreshRateHz,
        createdAt: _now(),
        top: top,
      );

      if (repeat == 1) return (await take(directory, 'Recording')).report;

      final takes = [
        for (var run = 1; run <= repeat; run++)
          await take(
            Directory(p.join(directory.path, 'run_$run')),
            'Run $run of $repeat: recording',
          ),
      ];
      return runsReport(
        runs: [
          for (final take in takes)
            (
              recording: p.absolute(take.directory.path),
              metrics: take.report.metrics,
              scenarioElapsedUs: take.scenario!.elapsed.inMicroseconds,
            ),
        ],
        top: top,
        inputs: [for (final take in takes) ...take.report.inputs],
        provenance: {
          ...takes.first.recording.provenance,
          'recordings': p.absolute(directory.path),
        },
        limitations: [
          if (takes.any((take) => take.scenario!.exitCode == null)) _cutShort,
        ],
      );
    } finally {
      await app.close();
    }
  }

  static const _cutShort =
      'The --run command was still running when the recording reached '
      '--duration, and was stopped there.';

  int _parseRepeat(String? command) {
    final text = argResults!.option('repeat')!;
    final repeat = int.tryParse(text);
    if (repeat == null || repeat < 1 || repeat > _maxRepeat) {
      throw Failure(
        FailureCode.invalidInput,
        '--repeat must be a whole number from 1 to $_maxRepeat, '
        'not "$text".',
      );
    }
    if (command != null && command.trim().isEmpty) {
      throw const Failure(FailureCode.invalidInput, '--run is empty.');
    }
    if (repeat > 1 && command == null) {
      throw const Failure(
        FailureCode.invalidInput,
        '--repeat needs --run: without a command to drive the app, the '
        'runs would not show the same thing.',
        remediation:
            'Pass the gestures as --run, for example '
            '--run "adb shell input swipe 540 1800 540 600 150".',
      );
    }
    return repeat;
  }

  /// Records one window into [into].
  Future<_Take> _take(
    AppConnection app, {
    required DeviceChannel? device,
    required String? deviceUnavailable,
    required Directory into,
    required String label,
    required Duration duration,
    required String? command,
    required double? refreshRateHz,
    required DateTime createdAt,
    required int top,
  }) async {
    final received = <FrameTiming>[];
    final subscription = (await app.frames()).listen(received.add);
    final thermalStart = await device?.thermal();
    final threadsStart = await device?.threadTimes();
    final threadsWatch = Stopwatch()..start();
    await device?.beginDisplayStats();
    await app.beginCapture();
    final clockStartUs = await app.clockMicros();
    final stopwatch = Stopwatch()..start();
    final window = _Window(duration);
    // Whoever drives the app, a person or a script, needs to know when
    // the window opens. Standard output is reserved for the envelope.
    final length = argResults!.option('duration');
    _progress?.writeln(
      command == null
          ? '$label for $length. Use the app now; Ctrl-C stops early.'
          : '$label while the --run command runs, for $length at most.',
    );
    // The command's end closes the window; so does a failure to start it.
    final outcome =
        command == null
            ? null
            : _scenario(command, window.closed)
                .then<Object>((result) => result, onError: (Object e) => e)
                .whenComplete(window.close);

    // The timeline is a ring buffer of a few seconds. Reading it in
    // pieces while recording keeps what a longer recording would lose.
    List<Map<String, Object?>>? timeline = [];
    var timelineReadUs = clockStartUs;
    var timelineReads = 0;
    if (argResults!.flag('timeline-chunks') && clockStartUs != null) {
      // No read starts too close to the end to finish before it.
      while (timeline != null &&
          duration - stopwatch.elapsed > _timelineInterval * 1.3) {
        if (await _endsWithin(window.closed, _timelineInterval)) break;
        final nowUs = await app.clockMicros();
        if (nowUs == null) break;
        final events = await app.timelineEvents(
          startUs: timelineReadUs!,
          endUs: nowUs,
          keepRecording: true,
        );
        timeline = events == null ? null : (timeline..addAll(events));
        timelineReadUs = nowUs;
        timelineReads++;
      }
    }
    await window.closed;
    stopwatch.stop();
    final clockEndUs = await app.clockMicros();
    _progress?.writeln('Recording stopped. Reading what the app captured.');
    // The device goes on counting until it is asked, so ask now, while the
    // timeline is being read.
    final displayRead = device?.endDisplayStats();
    final threadsRead = device?.threadTimes().whenComplete(threadsWatch.stop);

    // CPU samples and timeline events are read by clock range. The rest
    // of the timeline goes first, before anything else takes time:
    // reading the CPU samples of a large app takes longer than the
    // timeline buffer lasts.
    final hasClock = clockStartUs != null && clockEndUs != null;
    if (hasClock && timeline != null) {
      final events = await app.timelineEvents(
        startUs: timelineReadUs!,
        endUs: clockEndUs,
      );
      timeline = events == null ? null : (timeline..addAll(events));
    } else {
      timeline = null;
    }
    await Future<void>.delayed(_flushDelay);
    await subscription.cancel();
    final threadsEnd = await threadsRead;
    final capture =
        device == null
            ? null
            : DeviceCapture(
              thermalStart: thermalStart,
              thermalEnd: await device.thermal(),
              display: await displayRead,
              threads:
                  threadsStart == null || threadsEnd == null
                      ? null
                      : DeviceCapture.threadsBetween(threadsStart, threadsEnd),
              threadsIntervalUs:
                  threadsStart == null || threadsEnd == null
                      ? null
                      : threadsWatch.elapsedMicroseconds,
            );

    final scenario = switch (await outcome) {
      null => null,
      final ScenarioResult result => result,
      final Object error => throw _scenarioFailure(command!, error: error),
    };
    if (scenario != null &&
        scenario.exitCode != null &&
        scenario.exitCode != 0) {
      throw _scenarioFailure(command!, result: scenario);
    }

    final cpu =
        hasClock
            ? await app.cpuProfile(startUs: clockStartUs, endUs: clockEndUs)
            : null;

    // Keep the frames that began inside the recording window. More arrive
    // while waiting for the last batch.
    final frames = [
      for (final frame in received)
        if ((clockStartUs == null || frame.startUs >= clockStartUs) &&
            (clockEndUs == null || frame.startUs < clockEndUs))
          frame,
    ];
    final recording = Recording(
      provenance: {
        'build_mode': app.buildMode.name,
        ...app.provenance,
        ...?device?.provenance,
        if (capture != null) 'thermal_status': capture.thermalStatus,
        if (deviceUnavailable != null) 'device_unavailable': deviceUnavailable,
        if (scenario != null)
          'scenario': {
            'command': command,
            'exit_code': scenario.exitCode,
            'elapsed_us': scenario.elapsed.inMicroseconds,
            'stopped_at_duration': scenario.exitCode == null,
          },
      },
      createdAt: createdAt,
      recordedDurationUs: stopwatch.elapsedMicroseconds,
      refreshRateHz: refreshRateHz,
      clockStartUs: clockStartUs,
      timelineReads: timelineReads,
    );
    final framesFile = recording.write(
      into,
      frames: frames,
      cpu: cpu,
      timeline: timeline,
      device: capture,
    );
    return _Take(
      directory: into,
      recording: recording,
      scenario: scenario,
      report: frameReport(
        frames: frames,
        refreshRateHz: refreshRateHz,
        clockStartUs: clockStartUs,
        timelineReads: timelineReads,
        scenarioCutShort: recording.scenarioCutShort,
        device: capture,
        deviceUnavailable: recording.deviceUnavailable,
        top: top,
        inputs: [
          framesFile,
          // The report's display metrics come from this file.
          if (capture != null) Recording.open(into).device().$2,
        ],
        provenance: recordingProvenance(recording, into, 'frames', [
          ArtifactRole.frames,
          if (cpu != null) ArtifactRole.cpu,
          if (timeline != null) ArtifactRole.timeline,
          if (capture != null) ArtifactRole.device,
        ]),
      ),
    );
  }

  Failure _scenarioFailure(
    String command, {
    ScenarioResult? result,
    Object? error,
  }) => Failure(
    FailureCode.unavailableCapability,
    result == null
        ? 'The --run command could not be started: $error'
        : 'The --run command exited with code ${result.exitCode}, so the '
            'app was not driven as intended and nothing was saved for this '
            'run.',
    remediation:
        'Run the command on its own until it succeeds, then record again.',
    details: {
      'command': command,
      if (result != null) 'exit_code': result.exitCode,
      if (result != null) 'output_tail': result.output,
    },
  );

  /// Whether [stopped] completes before [interval] has passed.
  Future<bool> _endsWithin(Future<void> stopped, Duration interval) {
    final result = Completer<bool>();
    final timer = Timer(interval, () {
      if (!result.isCompleted) result.complete(false);
    });
    stopped.then((_) {
      timer.cancel();
      if (!result.isCompleted) result.complete(true);
    });
    return result.future;
  }

  String _defaultDirectory(DateTime createdAt) {
    final dataDirectory =
        _environment['FLOX_DATA_DIR'] ??
        p.join(
          _environment['HOME'] ?? _environment['USERPROFILE'] ?? '.',
          '.flox',
        );
    final stamp =
        createdAt
            .toUtc()
            .toIso8601String()
            .replaceAll(RegExp(r'[-:]'), '')
            .split('.')
            .first;
    final base = p.join(dataDirectory, 'recordings', '${stamp}Z');
    var candidate = base;
    for (var suffix = 2; Directory(candidate).existsSync(); suffix++) {
      candidate = '$base-$suffix';
    }
    return candidate;
  }
}

/// One recording as it was saved, and the frame report on it.
final class _Take {
  const _Take({
    required this.directory,
    required this.recording,
    required this.scenario,
    required this.report,
  });

  final Directory directory;
  final Recording recording;

  /// Null when nothing was run.
  final ScenarioResult? scenario;
  final Evidence report;
}

/// The time a recording lasts: its duration, or less on Ctrl-C or when
/// closed.
final class _Window {
  _Window(Duration duration) {
    _timer = Timer(duration, close);
    _signals = ProcessSignal.sigint.watch().listen((_) => close());
  }

  final _closed = Completer<void>();
  late final Timer _timer;
  late final StreamSubscription<ProcessSignal> _signals;

  Future<void> get closed => _closed.future;

  void close() {
    if (_closed.isCompleted) return;
    _timer.cancel();
    unawaited(_signals.cancel());
    _closed.complete();
  }
}
