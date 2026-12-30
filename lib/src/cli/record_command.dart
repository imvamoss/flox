import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../cpu/cpu_profile.dart';
import '../device/cool_down.dart';
import '../device/device_capture.dart';
import '../device/device_channel.dart';
import '../device/device_connect.dart';
import '../device/ios_device.dart';
import '../frames/frame_report.dart';
import '../frames/frame_timing.dart';
import '../output/envelope.dart';
import '../frames/runs_report.dart';
import '../recording/recording.dart';
import '../scenario.dart';
import '../vm/app_connection.dart';
import '../window.dart';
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
    Duration coolDownPoll = const Duration(seconds: 3),
    Duration resumeDelay = const Duration(seconds: 2),
    ScenarioRunner scenario = runScenario,
    DeviceConnector device = connectDevice,
  }) : _connect = connect,
       _device = device,
       _scenario = scenario,
       _timelineInterval = timelineInterval,
       _coolDownPoll = coolDownPoll,
       _resumeDelay = resumeDelay,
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
            'The device that runs the app, when several are connected: '
            'the serial `adb devices` lists, or the UDID of an iOS device.',
      )
      ..addFlag(
        'device-stats',
        defaultsTo: true,
        help:
            'Also read what the device itself reports: frames shown late, '
            'thermal status, CPU time. Through adb on Android; through '
            'Xcode\'s xctrace on iOS, which adds some seconds to every '
            'recording.',
      );
    argParser.addOption(
      'cool-down',
      valueHelp: 'longest wait',
      help:
          'Before each recording, wait until the device is not slowing '
          'itself down, for at most this long, e.g. 5m. Recordings to '
          'compare then start alike. The app is in the background '
          'meanwhile, so that it does not keep the device warm, and comes '
          'back by itself. Android only.',
    );
    argParser.addFlag(
      'cpu-samples',
      defaultsTo: true,
      help:
          'Also save the CPU samples, which the cpu views of `report` '
          'read. The app stands still while it hands them over, after the '
          'recording: for a moment, or for seconds in a large app. Runs '
          'that only `compare` will read can go without them.',
    );
    argParser.addFlag(
      'timeline-chunks',
      negatable: false,
      help:
          'Read the timeline every second while recording, so that the '
          'slices view covers a recording longer than the few seconds the '
          'app keeps. Each read costs the app about one slow frame.',
    );
    argParser.addFlag(
      'trace-widgets',
      negatable: false,
      help:
          'Have the app name in its timeline every widget it builds and '
          'every render object it lays out or paints, for `report --view '
          'widgets`. Reads the timeline as --timeline-chunks does. The '
          'tracing slows the frames it records, so use it to find the '
          'widget, not to measure.',
    );
    addTopOption(argParser);
  }

  /// How often the timeline is read while recording, at most. The app's
  /// buffer holds about 32,000 events, three seconds of a busy 120 Hz
  /// screen; a second between reads leaves room for the read itself.
  final Duration _timelineInterval;

  /// How often the device is asked whether it has cooled.
  final Duration _coolDownPoll;

  /// How long an app that came back to the screen gets to draw itself there
  /// before it is recorded.
  final Duration _resumeDelay;

  /// The events one read should find: half of what the app's buffer holds,
  /// so that the read itself can take as long again.
  static const _eventsPerRead = 16000;

  /// How long to wait for the next read after one that found [events] in
  /// [spanUs]: until the app has written [_eventsPerRead] more, but no
  /// longer than [_timelineInterval] and no shorter than a tenth of it.
  Duration _nextTimelineRead(int events, int spanUs) {
    if (events == 0 || spanUs <= 0) return _timelineInterval;
    final waitUs = spanUs * _eventsPerRead ~/ events;
    return Duration(
      microseconds: waitUs.clamp(
        _timelineInterval.inMicroseconds ~/ 10,
        _timelineInterval.inMicroseconds,
      ),
    );
  }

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
    final longestWait = _parseCoolDown();
    final serviceUri = resolveServiceUri(
      uri: argResults!.option('uri'),
      uriFile: argResults!.option('uri-file')!,
    );
    final createdAt = _now();
    final directory = Directory(
      argResults!.option('out') ?? _defaultDirectory(createdAt),
    );

    final traceWidgets = argResults!.flag('trace-widgets');
    var app = await _connect(serviceUri);
    var connected = true;
    Future<void> prepare() async {
      if (traceWidgets && !await app.traceWidgets()) {
        throw const Failure(
          FailureCode.unavailableCapability,
          'The app did not switch widget tracing on.',
          remediation:
              'Record without --trace-widgets. The slices view still shows '
              'the build, layout and paint time of each frame.',
        );
      }
    }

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
      await prepare();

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

      // Android stops an app that is off the screen for a while, and the
      // connection with it. So there is none during the wait.
      Future<CoolDown> cool(Duration longest, String label) => _coolDown(
        device,
        label,
        longest,
        leave: () async {
          connected = false;
          await app.close();
          await device!.sendToBack();
        },
        comeBack: () async {
          if (!await device!.bringToFront()) {
            throw const Failure(
              FailureCode.unavailableCapability,
              'The app did not come back to the screen after the device had '
              'cooled.',
              remediation:
                  'Look at the device: unlock it, or close what covers the '
                  'app. When the app is gone, start it again. Then record '
                  'again.',
            );
          }
          await Future<void>.delayed(_resumeDelay);
          app = await _connect(serviceUri);
          connected = true;
          await prepare();
        },
      );

      Future<_Take> take(Directory into, String label) async {
        final cooled =
            longestWait == null ? null : await cool(longestWait, label);
        // `app` is another connection after a wait.
        return _take(
          app,
          cooled: cooled,
          device: device,
          deviceUnavailable: deviceUnavailable,
          into: into,
          label: label,
          duration: duration,
          command: command,
          refreshRateHz: refreshRateHz,
          traceWidgets: traceWidgets,
          cpuSamples: argResults!.flag('cpu-samples'),
          createdAt: _now(),
          top: top,
        );
      }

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
              device: take.capture,
              coolDown: take.coolDown,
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
          if (slowCpuSamplesRead(
                takes
                    .map((take) => take.recording.cpuSamplesReadUs ?? 0)
                    .reduce(max),
                eachRun: true,
              )
              case final note?)
            note,
          for (final (index, take) in takes.indexed)
            if (take.recording.cpuSamplesUnavailable case final why?)
              missingCpuSamples(why, recording: 'Run ${index + 1}'),
        ],
      );
    } finally {
      if (connected) await app.close();
    }
  }

  static const _cutShort =
      'The --run command was still running when the recording reached '
      '--duration, and was stopped there.';

  Duration? _parseCoolDown() {
    final text = argResults!.option('cool-down');
    if (text == null) return null;
    if (!argResults!.flag('device-stats')) {
      throw const Failure(
        FailureCode.invalidInput,
        '--cool-down asks the device how warm it is, which '
        '--no-device-stats forbids.',
        remediation: 'Remove one of the two.',
      );
    }
    return parseDuration(text, option: '--cool-down');
  }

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
    required bool traceWidgets,
    required bool cpuSamples,
    required CoolDown? cooled,
    required DateTime createdAt,
    required int top,
  }) async {
    final received = <FrameTiming>[];
    final subscription = (await app.frames()).listen(received.add);
    // What a recording that fails half-way must not leave behind.
    _Window? opened;
    Future<Object>? running;
    var watching = false;
    Future<DeviceCapture>? ending;
    try {
      await device?.begin();
      watching = device != null;
      await app.beginCapture(cpuSamples: cpuSamples);
      final clockStartUs = await app.clockMicros();
      final stopwatch = Stopwatch()..start();
      final window = opened = _Window(duration);
      // Nothing more can be recorded from an app that is gone. The next
      // request says what happened.
      unawaited(app.gone.then((_) => window.close()));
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
          running =
              command == null
                  ? null
                  : _scenario(command, window.closed)
                      .then<Object>(
                        (result) => result,
                        onError: (Object e) => e,
                      )
                      .whenComplete(window.close);

      // The timeline is a ring buffer of a few seconds. Reading it in
      // pieces while recording keeps what a longer recording would lose.
      List<Map<String, Object?>>? timeline = [];
      var timelineReadUs = clockStartUs;
      final timelineReadSpans = <Window>[];
      // With every widget traced, a large app fills the buffer in well
      // under a second: read early, then as often as the app writes.
      final chunks = argResults!.flag('timeline-chunks') || traceWidgets;
      if (chunks && clockStartUs != null) {
        var interval =
            traceWidgets ? _timelineInterval ~/ 4 : _timelineInterval;
        // No read starts too close to the end to finish before it.
        while (timeline != null &&
            duration - stopwatch.elapsed > interval * 1.3) {
          if (await _endsWithin(window.closed, interval)) break;
          final nowUs = await app.clockMicros();
          if (nowUs == null) break;
          final read = Stopwatch()..start();
          final events = await app.timelineEvents(
            startUs: timelineReadUs!,
            endUs: nowUs,
            keepRecording: true,
          );
          // The app stops while it writes its answer.
          timelineReadSpans.add(
            Window(
              nowUs - clockStartUs,
              nowUs - clockStartUs + read.elapsedMicroseconds,
            ),
          );
          timeline = events == null ? null : (timeline..addAll(events));
          interval = _nextTimelineRead(
            events?.length ?? 0,
            nowUs - timelineReadUs,
          );
          timelineReadUs = nowUs;
        }
      }
      await window.closed;
      stopwatch.stop();
      final clockEndUs = await app.clockMicros();
      _progress?.writeln('Recording stopped. Reading what the app captured.');
      // The device goes on counting until it is asked, so ask now, while the
      // timeline is being read.
      final captureRead = ending = device?.end();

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
      if (captureRead != null && device is IosDevice) {
        _progress?.writeln('Reading what the device traced.');
      }
      final capture = await captureRead;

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

      // The app lists every function it holds with its samples, and its
      // UI thread stands still meanwhile.
      final cpuRead = Stopwatch()..start();
      CpuProfile? cpu;
      String? cpuSamplesUnavailable;
      if (hasClock && cpuSamples) {
        try {
          cpu = await app.cpuProfile(startUs: clockStartUs, endUs: clockEndUs);
        } on Failure catch (failure) {
          // The rest has been read by now. An app lost over its CPU samples
          // does not take the frames and the timeline with it.
          // What to do about it goes along: it says when flox could not
          // switch off something it had switched on in the app.
          cpuSamplesUnavailable = [
            failure.message,
            if (failure.remediation case final remediation?) remediation,
          ].join(' ');
        }
      }
      cpuRead.stop();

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
          if (capture?.cpuLimitPercent case final limit?)
            'cpu_limit_percent': limit,
          if (deviceUnavailable != null)
            'device_unavailable': deviceUnavailable,
          if (cooled != null) 'cool_down': cooled.toJson(),
          if (app.startedCpuProfiler) 'cpu_profiler_started': true,
          if (!cpuSamples) 'cpu_samples': false,
          if (cpuSamplesUnavailable != null)
            'cpu_samples_unavailable': cpuSamplesUnavailable,
          if (cpu != null) 'cpu_samples_read_us': cpuRead.elapsedMicroseconds,
          if (traceWidgets) 'widget_tracing': true,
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
        timelineReads: timelineReadSpans.length,
        timelineReadSpans: timelineReadSpans,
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
        capture: capture,
        coolDown: cooled,
        report: frameReport(
          frames: frames,
          refreshRateHz: refreshRateHz,
          clockStartUs: clockStartUs,
          recordedDurationUs: recording.recordedDurationUs,
          timelineReads: timelineReadSpans.length,
          scenarioCutShort: recording.scenarioCutShort,
          cpuProfilerStarted: recording.cpuProfilerStarted,
          cpuSamplesReadUs: recording.cpuSamplesReadUs,
          cpuSamplesUnavailable: recording.cpuSamplesUnavailable,
          widgetTracing: recording.widgetTracing,
          device: capture,
          deviceUnavailable: recording.deviceUnavailable,
          stillWarm: recording.stillWarm,
          leftScreen: recording.leftScreen,
          timeline: timeline,
          top: top,
          inputs: [
            framesFile,
            // The report's display metrics come from this file.
            if (capture != null) Recording.open(into).device().$2,
            // And what it says of the UI thread from this one.
            if (timeline != null) Recording.open(into).timeline().$2,
          ],
          provenance: recordingProvenance(recording, into, 'frames', [
            ArtifactRole.frames,
            if (cpu != null) ArtifactRole.cpu,
            if (timeline != null) ArtifactRole.timeline,
            if (capture != null) ArtifactRole.device,
          ]),
        ),
      );
    } on Object {
      // The app was lost, most likely. End the wait for Ctrl-C and the
      // --run command, and the watch on the device.
      opened?.close();
      await running;
      await subscription.cancel();
      try {
        await (ending ?? (watching ? device?.end() : null));
      } on Object {
        // The failure that led here is the one to report.
      }
      rethrow;
    }
  }

  /// Waits for the device to cool, for [longest] at most or until Ctrl-C.
  Future<CoolDown> _coolDown(
    DeviceChannel? device,
    String label,
    Duration longest, {
    required Future<void> Function() leave,
    required Future<void> Function() comeBack,
  }) async {
    // The limitations say why there is no device to ask.
    if (device == null) {
      return const CoolDown(
        waited: Duration.zero,
        stillWarm: 'it could not be asked',
      );
    }
    final wait = _Window(longest);
    try {
      return await coolDown(
        device,
        giveUp: wait.closed,
        leave: leave,
        comeBack: comeBack,
        poll: _coolDownPoll,
        onWait:
            (reason) => _progress?.writeln(
              '$label waits until the device has cooled, for '
              '${argResults!.option('cool-down')} at most: $reason. The app '
              'leaves the screen meanwhile and comes back by itself; Ctrl-C '
              'records now.',
            ),
      );
    } finally {
      wait.close();
    }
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
    required this.capture,
    required this.coolDown,
    required this.report,
  });

  final Directory directory;
  final Recording recording;

  /// Null when nothing was run.
  final ScenarioResult? scenario;

  /// Null when the device's own statistics were not read.
  final DeviceCapture? capture;

  /// Null when it was not asked for.
  final CoolDown? coolDown;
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
