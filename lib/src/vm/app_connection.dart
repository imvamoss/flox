import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:vm_service/utils.dart';
import 'package:vm_service/vm_service.dart';

import '../cpu/cpu_profile.dart';
import '../cpu/perfetto_samples.dart';
import '../frames/frame_timing.dart';
import '../memory/memory_snapshot.dart';
import '../output/envelope.dart';
import 'function_locations.dart';

enum BuildMode { debug, profile }

/// Opens a connection to the app whose VM Service is at the given URI.
typedef AppConnector = Future<AppConnection> Function(Uri serviceUri);

/// What flox needs from a running Flutter app.
abstract interface class AppConnection {
  BuildMode get buildMode;

  /// Operating system, CPU and Dart version of the app's VM.
  Map<String, Object?> get provenance;

  /// The app's process id on its device; null when the VM does not say.
  int? get pid;

  /// Null when the engine does not report it.
  Future<double?> displayRefreshRate();

  /// The app's monotonic clock in microseconds; null when unavailable.
  Future<int?> clockMicros();

  /// Frames the engine reports from now on. Cancel to stop. May be called
  /// again for a later capture.
  Future<Stream<FrameTiming>> frames();

  /// Empties the VM's CPU sample and timeline buffers, so a capture has
  /// their whole capacity, and makes sure CPU samples are taken and
  /// timeline events recorded. Without [cpuSamples] the CPU profiler is
  /// left as it is.
  Future<void> beginCapture({bool cpuSamples = true});

  /// Whether [beginCapture] found the VM's CPU profiler off and switched it
  /// on. It is off in an app that `flutter run` did not start, one opened
  /// from the launcher for instance. [close] switches it off again.
  bool get startedCpuProfiler;

  /// Has the framework name every widget it builds and every render object
  /// it lays out or paints in the timeline, until [close]. False when the
  /// app does not offer that.
  Future<bool> traceWidgets();

  /// CPU samples between two readings of [clockMicros]; null when the VM
  /// cannot provide them.
  Future<CpuProfile?> cpuProfile({required int startUs, required int endUs});

  /// Chrome-format trace events between two readings of [clockMicros]; null
  /// when the VM cannot provide them. Call this as soon as the window
  /// closes: the app keeps only its most recent events.
  ///
  /// The recorder stops while its buffer is read, so that the events asked
  /// for are not overwritten meanwhile. With [keepRecording] it goes on,
  /// for a read in the middle of a recording.
  Future<List<Map<String, Object?>>?> timelineEvents({
    required int startUs,
    required int endUs,
    bool keepRecording = false,
  });

  /// The Dart heap of the app's main isolate, by class; null when the VM
  /// cannot provide it. With [gc], garbage is collected first.
  Future<MemorySnapshot?> memory({required bool gc});

  /// Completes when the connection to the app has closed: the app exited
  /// or its device went away, or [close] was called.
  Future<void> get gone;

  Future<void> close();
}

/// [AppConnection] over the Dart VM Service protocol.
///
/// No request waits without limit. An app that does not answer in time, or
/// whose connection closes, is lost: that request and every later one fail
/// with the same [Failure], and nothing more is sent.
final class VmServiceAppConnection implements AppConnection {
  VmServiceAppConnection._(
    this._service,
    this._isolateId,
    this.buildMode,
    this.provenance,
    this.pid, {
    required Duration answerTimeout,
    required Duration longAnswerTimeout,
    required Duration watchInterval,
  }) : _answerTimeout = answerTimeout,
       _longAnswerTimeout = longAnswerTimeout {
    unawaited(_service.onDone.then((_) => _markGone()));
    _watch = Timer.periodic(watchInterval, (_) => _checkOnApp());
  }

  @override
  final int? pid;

  /// The timeline streams the slice report reads.
  static const _timelineStreams = ['Dart', 'Embedder', 'GC'];

  static const _connectTimeout = Duration(seconds: 10);

  /// How often an app that is still starting is asked again.
  static const _startingPoll = Duration(milliseconds: 250);

  /// How long the app may take over a small answer.
  static const defaultAnswerTimeout = Duration(seconds: 10);

  /// How long it may take over an answer it has to gather: the CPU samples
  /// of a large app took 8 seconds. An app that has stopped is noticed
  /// sooner than this, through [defaultPingInterval].
  static const defaultLongAnswerTimeout = Duration(minutes: 2);

  /// The connection closes when a ping is still unanswered at the next
  /// one, so a stopped app is lost within two of these.
  static const defaultPingInterval = Duration(seconds: 15);

  /// How often the VM is asked whether it is still there. The connection
  /// alone does not tell: `flutter run` puts a service of its own between
  /// flox and the app, which stays up and answers pings when the app is
  /// gone.
  static const defaultWatchInterval = Duration(seconds: 5);

  /// Connects to the VM Service at [serviceUri], an `http` or `ws` URI as
  /// printed by `flutter run`.
  ///
  /// Gives up when the app has not answered within [timeout].
  static Future<AppConnection> connect(
    Uri serviceUri, {
    Duration timeout = _connectTimeout,
    Duration answerTimeout = defaultAnswerTimeout,
    Duration longAnswerTimeout = defaultLongAnswerTimeout,
    Duration pingInterval = defaultPingInterval,
    Duration watchInterval = defaultWatchInterval,
  }) async {
    final wsUri =
        serviceUri.isScheme('ws') || serviceUri.isScheme('wss')
            ? serviceUri
            : convertToWebSocketUrl(serviceProtocolUrl: serviceUri);

    // A client of its own, so that an attempt given up can be ended: left
    // open, it keeps this process from exiting.
    final client = HttpClient();
    final WebSocket socket;
    try {
      socket = await WebSocket.connect(
        wsUri.toString(),
        customClient: client,
      ).timeout(timeout);
    } on TimeoutException {
      // The forwarded port of an app its system has stopped accepts the
      // connection and then says nothing.
      client.close(force: true);
      throw _notAnswering(serviceUri);
    } on Exception catch (error) {
      // SocketException or WebSocketException.
      client.close(force: true);
      throw Failure(
        FailureCode.unavailableCapability,
        'Could not connect to the VM Service at $serviceUri: $error',
        remediation:
            'Check that the app is still running. Start it with '
            '`flox launch`, or pass the URI that `flutter run` printed '
            'as --uri.',
      );
    }
    socket.pingInterval = pingInterval;
    final messages = StreamController<Object?>();
    final closed = Completer<void>();
    socket.listen(
      messages.add,
      // A broken connection ends the stream as well.
      onError: (Object _) {},
      onDone: closed.complete,
    );
    final service = VmService(
      messages.stream,
      socket.add,
      // A stopped app never answers the closing handshake.
      disposeHandler:
          () => socket.close().timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          ),
      streamClosed: closed.future,
    );

    // The VM's own service answers for the VM, each isolate for itself.
    var vmAnswered = false;
    // An app that has just started has its VM Service up before Flutter
    // is: seconds before, on a slow phone.
    final waited = Stopwatch()..start();
    try {
      while (true) {
        final vm = await service.getVM().timeout(timeout);
        vmAnswered = true;
        for (final ref in vm.isolates ?? const <IsolateRef>[]) {
          final isolate = await service.getIsolate(ref.id!).timeout(timeout);
          final extensions = isolate.extensionRPCs ?? const <String>[];
          if (!extensions.any((name) => name.startsWith('ext.flutter.'))) {
            continue;
          }
          return VmServiceAppConnection._(
            service,
            ref.id!,
            // Registered inside an assert, so it exists only in debug
            // builds.
            extensions.contains('ext.flutter.debugPaint')
                ? BuildMode.debug
                : BuildMode.profile,
            {
              'os': vm.operatingSystem,
              'cpu': vm.targetCPU,
              'dart_version': vm.version?.split(' ').first,
            },
            vm.pid,
            answerTimeout: answerTimeout,
            longAnswerTimeout: longAnswerTimeout,
            watchInterval: watchInterval,
          );
        }
        if (waited.elapsed >= timeout) {
          throw Failure(
            FailureCode.unavailableCapability,
            'The VM has no Flutter isolate, ${_span(timeout)} after it was '
            'first asked.',
            remediation:
                'Wait for the app to finish starting, then try again. An '
                'app that is not a Flutter app has none.',
          );
        }
        await Future<void>.delayed(_startingPoll);
      }
    } on Failure {
      await service.dispose();
      rethrow;
    } on TimeoutException {
      await service.dispose();
      throw vmAnswered
          ? _uiThreadBlocked('getIsolate', _span(timeout))
          : _notAnswering(serviceUri);
    } on Exception catch (error) {
      await service.dispose();
      throw Failure(
        FailureCode.unavailableCapability,
        'The VM Service at $serviceUri did not answer as expected: $error',
      );
    }
  }

  static Failure _notAnswering(Uri serviceUri) => Failure(
    FailureCode.unavailableCapability,
    'The app at $serviceUri accepted the connection but does not answer.',
    remediation:
        'Bring the app to the front of its device: Android and iOS stop '
        'an app that is in the background. If it is on screen, restart it.',
  );

  static String _span(Duration limit) =>
      limit < const Duration(seconds: 1)
          ? '${limit.inMilliseconds} ms'
          : '${limit.inSeconds} seconds';

  static Failure _uiThreadBlocked(
    String method,
    String waited, {
    String left = '',
  }) => Failure(
    FailureCode.unavailableCapability,
    'The app is running, but its UI thread does not answer: `$method` got '
    'no answer within $waited, while the VM of the app still answers.',
    remediation:
        'Something holds the UI thread: a long synchronous call, or a '
        'deadlock. If the app is frozen on its device too, that is the '
        'problem to look into. Otherwise restart the app and run this '
        'again.$left',
  );

  final Duration _answerTimeout;
  final Duration _longAnswerTimeout;

  final _gone = Completer<void>();
  late final Timer _watch;
  bool _checking = false;

  @override
  Future<void> get gone => _gone.future;

  void _markGone() {
    _watch.cancel();
    if (!_gone.isCompleted) _gone.complete();
  }

  /// Asks the VM a small question, so that a lost app is noticed while
  /// nothing else is being asked, as in the middle of a recording.
  Future<void> _checkOnApp() async {
    if (_checking || _lost != null) return;
    _checking = true;
    try {
      await _ask('getVMTimelineMicros', _service.getVMTimelineMicros);
    } on Failure {
      _markGone();
    } on Exception {
      // It answered, if only to refuse.
    } finally {
      _checking = false;
    }
  }

  /// Why the app can no longer be asked anything; null while it can.
  Failure? _lost;

  /// Why the app's own threads no longer answer, though its VM does; null
  /// while they do.
  Failure? _blocked;

  /// How long the VM gets to show that it still answers, at most.
  static const _probeTimeout = Duration(seconds: 2);

  /// Sends one request, named [method] to whoever reads the failure.
  ///
  /// [byApp] marks a request that the app's main isolate or its engine
  /// answers, where the others are answered by the VM's own service.
  Future<T> _ask<T>(
    String method,
    Future<T> Function() request, {
    bool long = false,
    bool byApp = false,
  }) async {
    if (_lost case final lost?) throw lost;
    if (_blocked case final blocked? when byApp) throw blocked;
    final limit = long ? _longAnswerTimeout : _answerTimeout;
    try {
      return await request().timeout(limit);
    } on TimeoutException {
      final waited = _span(limit);
      if (byApp && await _vmAnswers()) {
        throw _blocked ??= _blockedFailure(method, waited);
      }
      throw _lost ??= _lostFailure(
        'The app stopped answering: `$method` got no answer within $waited.',
      );
    } on RPCError catch (error) {
      if (!error.message.contains('connection disposed')) rethrow;
      throw _lost ??= _lostFailure(
        'The connection to the app closed: `$method` got no answer.',
      );
    } on StateError {
      // Written to a socket that had just closed.
      throw _lost ??= _lostFailure(
        'The connection to the app closed: `$method` could not be sent.',
      );
    }
  }

  Future<bool> _vmAnswers() async {
    try {
      await _service.getVersion().timeout(
        _answerTimeout < _probeTimeout ? _answerTimeout : _probeTimeout,
      );
      return true;
    } on Object {
      return false;
    }
  }

  Failure _blockedFailure(String method, String waited) => _uiThreadBlocked(
    method,
    waited,
    left:
        _tracingToRestore.isEmpty
            ? ''
            : ' flox had switched widget tracing on in the app and could '
                'not switch it off again: restart the app before measuring '
                'it another way.',
  );

  Failure _lostFailure(String message) {
    final left = [
      if (startedCpuProfiler) 'the CPU profiler',
      if (_tracingToRestore.isNotEmpty) 'widget tracing',
    ];
    return Failure(
      FailureCode.unavailableCapability,
      message,
      remediation:
          'The app exited, its device was disconnected, or its system '
          'stopped it: Android and iOS stop an app that is in the '
          'background or behind a locked screen. Keep the app on screen '
          'and the device awake, then run this again.'
          '${left.isEmpty ? '' : ' flox had switched ${left.join(' and ')} '
                  'on in the app and could not switch it off again: restart '
                  'the app before measuring it another way.'}',
    );
  }

  final VmService _service;
  final String _isolateId;

  /// The streams that were recording before [beginCapture] added to them.
  List<String>? _streamsToRestore;

  @override
  bool startedCpuProfiler = false;
  bool _profilerChecked = false;

  @override
  final BuildMode buildMode;

  @override
  final Map<String, Object?> provenance;

  @override
  Future<double?> displayRefreshRate() async {
    try {
      final views = await _ask(
        '_flutter.listViews',
        () => _service.callMethod('_flutter.listViews'),
        byApp: true,
      );
      final view =
          (views.json?['views'] as List<Object?>?)
              ?.cast<Map<String, Object?>>()
              .firstOrNull;
      if (view == null) return null;
      final rate = await _ask(
        '_flutter.getDisplayRefreshRate',
        () => _service.callMethod(
          '_flutter.getDisplayRefreshRate',
          args: {'viewId': view['id']},
        ),
        byApp: true,
      );
      final fps = rate.json?['fps'];
      return fps is num && fps > 0 ? fps.toDouble() : null;
    } on Failure {
      rethrow;
    } on Exception {
      // Engine-private methods: absent on some embedders and versions.
      return null;
    }
  }

  @override
  Future<int?> clockMicros() async {
    try {
      final clock = await _ask(
        'getVMTimelineMicros',
        _service.getVMTimelineMicros,
      );
      return clock.timestamp;
    } on Failure {
      rethrow;
    } on Exception {
      return null;
    }
  }

  @override
  Future<Stream<FrameTiming>> frames() async {
    final frames = _service.onExtensionEvent
        .where((event) => event.extensionKind == 'Flutter.Frame')
        .map((event) => FrameTiming.fromFrameEvent(event.extensionData!.data));
    // The VM refuses a second subscription, and one lasts as long as the
    // connection.
    if (!_listening) {
      await _ask(
        'streamListen',
        () => _service.streamListen(EventStreams.kExtension),
      );
      _listening = true;
    }
    return frames;
  }

  bool _listening = false;

  @override
  Future<MemorySnapshot?> memory({required bool gc}) async {
    try {
      final profile = await _ask(
        'getAllocationProfile',
        () => _service.getAllocationProfile(_isolateId, gc: gc),
        long: true,
        byApp: true,
      );
      final usage = profile.memoryUsage;
      final members = profile.members;
      if (usage == null || members == null) return null;
      return MemorySnapshot(
        heapUsedBytes: usage.heapUsage ?? 0,
        heapCapacityBytes: usage.heapCapacity ?? 0,
        externalBytes: usage.externalUsage ?? 0,
        afterGc: gc,
        classes: [
          for (final member in members)
            if ((member.instancesCurrent ?? 0) > 0 ||
                (member.bytesCurrent ?? 0) > 0)
              ClassUsage(
                name: member.classRef?.name ?? '',
                library: member.classRef?.library?.uri,
                instances: member.instancesCurrent ?? 0,
                bytes: member.bytesCurrent ?? 0,
              ),
        ],
      );
    } on Failure {
      rethrow;
    } on Exception {
      return null;
    }
  }

  @override
  Future<void> beginCapture({bool cpuSamples = true}) async {
    if (cpuSamples) await _startCpuProfiler();
    try {
      final recorded = await _recordedStreams();
      if (!_timelineStreams.every(recorded.contains)) {
        _streamsToRestore = recorded;
        await _setRecordedStreams({...recorded, ..._timelineStreams}.toList());
      }
      await _ask('clearVMTimeline', _service.clearVMTimeline);
      if (cpuSamples) {
        await _ask(
          'clearCpuSamples',
          () => _service.clearCpuSamples(_isolateId),
          byApp: true,
        );
      }
    } on Failure {
      rethrow;
    } on Exception {
      // The capture then reads whatever the buffers hold.
    }
  }

  Future<List<String>> _recordedStreams() async =>
      (await _ask(
        'getVMTimelineFlags',
        _service.getVMTimelineFlags,
      )).recordedStreams ??
      const [];

  Future<void> _setRecordedStreams(List<String> streams) =>
      _ask('setVMTimelineFlags', () => _service.setVMTimelineFlags(streams));

  /// Reads the widget tracing named [extension], or sets it with [enabled].
  Future<Response> _tracing(String extension, {bool? enabled}) => _ask(
    extension,
    () => _service.callServiceExtension(
      extension,
      isolateId: _isolateId,
      args: enabled == null ? null : {'enabled': '$enabled'},
    ),
    byApp: true,
  );

  /// What the framework writes to the timeline only when asked.
  static const _widgetTracing = [
    'ext.flutter.profileWidgetBuilds',
    'ext.flutter.profileRenderObjectLayouts',
    'ext.flutter.profileRenderObjectPaints',
  ];

  /// The tracing that [traceWidgets] switched on, to switch off again.
  final _tracingToRestore = <String>[];

  @override
  Future<bool> traceWidgets() async {
    try {
      for (final extension in _widgetTracing) {
        final before = await _tracing(extension);
        if ('${before.json?['enabled']}' == 'true') continue;
        await _tracing(extension, enabled: true);
        _tracingToRestore.add(extension);
      }
      return true;
    } on Failure {
      rethrow;
    } on Exception {
      // A framework too old to have them, or an app that is gone.
      return false;
    }
  }

  /// Only Flutter's tool asks the engine for the profiler when it starts
  /// an app. Without it the VM refuses to give CPU samples.
  Future<void> _startCpuProfiler() async {
    if (_profilerChecked) return;
    _profilerChecked = true;
    try {
      final flags =
          (await _ask('getFlagList', _service.getFlagList)).flags ??
          const <Flag>[];
      final off = flags.any(
        (flag) => flag.name == 'profiler' && flag.valueAsString == 'false',
      );
      if (!off) return;
      startedCpuProfiler = await _setProfiler('true') is Success;
    } on Failure {
      rethrow;
    } on Exception {
      // The recording then has no CPU samples.
    }
  }

  Future<Response> _setProfiler(String value) =>
      _ask('setFlag', () => _service.setFlag('profiler', value));

  @override
  Future<CpuProfile?> cpuProfile({
    required int startUs,
    required int endUs,
  }) async {
    try {
      final int samplePeriodUs;
      final int sampleCount;
      final PerfettoSamples perfetto;
      try {
        final answer = await _ask(
          'getPerfettoCpuSamples',
          () => _service.getPerfettoCpuSamples(
            _isolateId,
            timeOriginMicros: startUs,
            timeExtentMicros: endUs - startUs,
          ),
          long: true,
          byApp: true,
        );
        samplePeriodUs = answer.samplePeriod!;
        sampleCount = answer.sampleCount!;
        perfetto = PerfettoSamples.decode(base64Decode(answer.samples!));
      } on Failure {
        rethrow;
      } on Object {
        // A VM built without Perfetto, or a trace that is not understood.
        return await _cpuProfileFromJson(startUs, endUs);
      }
      final locations = FunctionLocations(
        _service,
        _isolateId,
        <T>(method, send) => _ask(method, send, long: true, byApp: true),
      );
      final functions = await locations.locate(perfetto.functions);
      return CpuProfile(
        samplePeriodUs: samplePeriodUs,
        functions: functions,
        locationsIncomplete: locations.incomplete,
        samples: perfetto.samples,
        untimedStackless: max(0, sampleCount - perfetto.samples.length),
      );
    } on Failure {
      rethrow;
    } on Exception {
      return null;
    }
  }

  /// The same samples the older way. The VM describes every function of the
  /// program in its answer: hundreds of megabytes for a large app, gathered
  /// in the memory of the device.
  Future<CpuProfile> _cpuProfileFromJson(int startUs, int endUs) async {
    final samples = await _ask(
      'getCpuSamples',
      () => _service.getCpuSamples(_isolateId, startUs, endUs - startUs),
      long: true,
      byApp: true,
    );
    return CpuProfile.fromVmService(samples.json!);
  }

  @override
  Future<List<Map<String, Object?>>?> timelineEvents({
    required int startUs,
    required int endUs,
    bool keepRecording = false,
  }) async {
    try {
      Future<Timeline> read() => _ask(
        'getVMTimeline',
        () => _service.getVMTimeline(
          timeOriginMicros: startUs,
          timeExtentMicros: endUs - startUs,
        ),
        long: true,
      );
      final Timeline timeline;
      if (keepRecording) {
        timeline = await read();
      } else {
        // The timeline is a ring buffer that a rendering app refills
        // within seconds. Stop the recorder while reading, or the events
        // of the window are overwritten by the ones that follow it.
        final recorded = await _recordedStreams();
        await _setRecordedStreams(const []);
        try {
          timeline = await read();
        } finally {
          await _setRecordedStreams(recorded);
        }
      }
      return [
        for (final event in timeline.traceEvents ?? const <TimelineEvent>[])
          event.json!,
      ];
    } on Failure {
      rethrow;
    } on Exception {
      return null;
    }
  }

  @override
  Future<void> close() async {
    _watch.cancel();
    // Each of these fails at once when the app cannot answer it.
    final streams = _streamsToRestore;
    if (streams != null) {
      try {
        await _setRecordedStreams(streams);
      } on Exception {
        // The app is gone; there is nothing left to restore.
      }
    }
    for (final extension in _tracingToRestore) {
      try {
        await _tracing(extension, enabled: false);
      } on Exception {
        // Gone as well.
      }
    }
    if (startedCpuProfiler) {
      try {
        await _setProfiler('false');
      } on Exception {
        // Gone as well.
      }
    }
    await _service.dispose();
  }
}

/// Where `flox launch` asks Flutter to write the VM Service URI.
const defaultServiceUriFile = '.dart_tool/flox/vm_service_uri';

/// The VM Service URI from [uri], or else from the file at [uriFile].
Uri resolveServiceUri({String? uri, required String uriFile}) {
  final text = uri ?? _readUriFile(uriFile);
  final parsed = Uri.tryParse(text.trim());
  if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
    throw Failure(
      FailureCode.invalidInput,
      '"$text" is not a VM Service URI.',
      remediation: 'Pass the http:// or ws:// URI that `flutter run` printed.',
    );
  }
  return parsed;
}

String _readUriFile(String path) {
  try {
    return File(path).readAsStringSync();
  } on FileSystemException {
    throw Failure(
      FailureCode.unavailableCapability,
      'No running app was found: $path does not exist.',
      remediation:
          'Start the app with `flox launch`, attach to one installed on '
          'an Android device with `flox attach --package <id>`, or pass '
          'the URI that `flutter run --profile` printed as --uri.',
    );
  }
}
