import 'dart:async';
import 'dart:io';

import 'package:vm_service/utils.dart';
import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

import '../cpu/cpu_profile.dart';
import '../frames/frame_timing.dart';
import '../memory/memory_snapshot.dart';
import '../output/envelope.dart';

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
  /// timeline events recorded.
  Future<void> beginCapture();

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

  Future<void> close();
}

/// [AppConnection] over the Dart VM Service protocol.
final class VmServiceAppConnection implements AppConnection {
  VmServiceAppConnection._(
    this._service,
    this._isolateId,
    this.buildMode,
    this.provenance,
    this.pid,
  );

  @override
  final int? pid;

  /// The timeline streams the slice report reads.
  static const _timelineStreams = ['Dart', 'Embedder', 'GC'];

  static const _connectTimeout = Duration(seconds: 10);

  /// Connects to the VM Service at [serviceUri], an `http` or `ws` URI as
  /// printed by `flutter run`.
  ///
  /// Gives up when the app has not answered within [timeout].
  static Future<AppConnection> connect(
    Uri serviceUri, {
    Duration timeout = _connectTimeout,
  }) async {
    final wsUri =
        serviceUri.isScheme('ws') || serviceUri.isScheme('wss')
            ? serviceUri
            : convertToWebSocketUrl(serviceProtocolUrl: serviceUri);

    final VmService service;
    try {
      service = await vmServiceConnectUri(wsUri.toString()).timeout(timeout);
    } on Exception catch (error) {
      // SocketException, WebSocketException or TimeoutException.
      throw Failure(
        FailureCode.unavailableCapability,
        'Could not connect to the VM Service at $serviceUri: $error',
        remediation:
            'Check that the app is still running. Start it with '
            '`flox launch`, or pass the URI that `flutter run` printed '
            'as --uri.',
      );
    }

    try {
      final vm = await service.getVM().timeout(timeout);
      for (final ref in vm.isolates ?? const <IsolateRef>[]) {
        final isolate = await service.getIsolate(ref.id!).timeout(timeout);
        final extensions = isolate.extensionRPCs ?? const <String>[];
        if (!extensions.any((name) => name.startsWith('ext.flutter.'))) {
          continue;
        }
        return VmServiceAppConnection._(
          service,
          ref.id!,
          // Registered inside an assert, so it exists only in debug builds.
          extensions.contains('ext.flutter.debugPaint')
              ? BuildMode.debug
              : BuildMode.profile,
          {
            'os': vm.operatingSystem,
            'cpu': vm.targetCPU,
            'dart_version': vm.version?.split(' ').first,
          },
          vm.pid,
        );
      }
      throw const Failure(
        FailureCode.unavailableCapability,
        'The VM has no Flutter isolate.',
        remediation: 'Wait for the app to finish starting, then try again.',
      );
    } on Failure {
      await service.dispose();
      rethrow;
    } on TimeoutException {
      // The port forward of a stopped process still accepts connections.
      await service.dispose();
      throw Failure(
        FailureCode.unavailableCapability,
        'The app at $serviceUri accepted the connection but does not answer.',
        remediation:
            'Bring the app to the front of its device: Android stops an app '
            'that is in the background. If it is on screen, restart it.',
      );
    } on Exception catch (error) {
      await service.dispose();
      throw Failure(
        FailureCode.unavailableCapability,
        'The VM Service at $serviceUri did not answer as expected: $error',
      );
    }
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
      final views = await _service.callMethod('_flutter.listViews');
      final view =
          (views.json?['views'] as List<Object?>?)
              ?.cast<Map<String, Object?>>()
              .firstOrNull;
      if (view == null) return null;
      final rate = await _service.callMethod(
        '_flutter.getDisplayRefreshRate',
        args: {'viewId': view['id']},
      );
      final fps = rate.json?['fps'];
      return fps is num && fps > 0 ? fps.toDouble() : null;
    } on Exception {
      // Engine-private methods: absent on some embedders and versions.
      return null;
    }
  }

  @override
  Future<int?> clockMicros() async {
    try {
      return (await _service.getVMTimelineMicros()).timestamp;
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
      await _service.streamListen(EventStreams.kExtension);
      _listening = true;
    }
    return frames;
  }

  bool _listening = false;

  @override
  Future<MemorySnapshot?> memory({required bool gc}) async {
    try {
      final profile = await _service.getAllocationProfile(_isolateId, gc: gc);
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
    } on Exception {
      return null;
    }
  }

  @override
  Future<void> beginCapture() async {
    await _startCpuProfiler();
    try {
      final recorded =
          (await _service.getVMTimelineFlags()).recordedStreams ?? const [];
      if (!_timelineStreams.every(recorded.contains)) {
        _streamsToRestore = recorded;
        await _service.setVMTimelineFlags(
          {...recorded, ..._timelineStreams}.toList(),
        );
      }
      await _service.clearVMTimeline();
      await _service.clearCpuSamples(_isolateId);
    } on Exception {
      // The capture then reads whatever the buffers hold.
    }
  }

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
        final before = await _service.callServiceExtension(
          extension,
          isolateId: _isolateId,
        );
        if ('${before.json?['enabled']}' == 'true') continue;
        await _service.callServiceExtension(
          extension,
          isolateId: _isolateId,
          args: {'enabled': 'true'},
        );
        _tracingToRestore.add(extension);
      }
      return true;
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
      final flags = (await _service.getFlagList()).flags ?? const <Flag>[];
      final off = flags.any(
        (flag) => flag.name == 'profiler' && flag.valueAsString == 'false',
      );
      if (!off) return;
      startedCpuProfiler =
          await _service.setFlag('profiler', 'true') is Success;
    } on Exception {
      // The recording then has no CPU samples.
    }
  }

  @override
  Future<CpuProfile?> cpuProfile({
    required int startUs,
    required int endUs,
  }) async {
    try {
      final samples = await _service.getCpuSamples(
        _isolateId,
        startUs,
        endUs - startUs,
      );
      return CpuProfile.fromVmService(samples.json!);
    } on Exception {
      return null;
    }
  }

  @override
  Future<List<Map<String, Object?>>?> timelineEvents({
    required int startUs,
    required int endUs,
    bool keepRecording = false,
  }) async {
    try {
      final Timeline timeline;
      if (keepRecording) {
        timeline = await _service.getVMTimeline(
          timeOriginMicros: startUs,
          timeExtentMicros: endUs - startUs,
        );
      } else {
        // The timeline is a ring buffer that a rendering app refills
        // within seconds. Stop the recorder while reading, or the events
        // of the window are overwritten by the ones that follow it.
        final recorded =
            (await _service.getVMTimelineFlags()).recordedStreams ?? const [];
        await _service.setVMTimelineFlags(const []);
        try {
          timeline = await _service.getVMTimeline(
            timeOriginMicros: startUs,
            timeExtentMicros: endUs - startUs,
          );
        } finally {
          await _service.setVMTimelineFlags(recorded);
        }
      }
      return [
        for (final event in timeline.traceEvents ?? const <TimelineEvent>[])
          event.json!,
      ];
    } on Exception {
      return null;
    }
  }

  @override
  Future<void> close() async {
    final streams = _streamsToRestore;
    if (streams != null) {
      try {
        await _service.setVMTimelineFlags(streams);
      } on Exception {
        // The app is gone; there is nothing left to restore.
      }
    }
    for (final extension in _tracingToRestore) {
      try {
        await _service.callServiceExtension(
          extension,
          isolateId: _isolateId,
          args: {'enabled': 'false'},
        );
      } on Exception {
        // Gone as well.
      }
    }
    if (startedCpuProfiler) {
      try {
        await _service.setFlag('profiler', 'false');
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
