import 'dart:async';

import 'package:flox/src/cpu/cpu_profile.dart';
import 'package:flox/src/frames/frame_timing.dart';
import 'package:flox/src/memory/memory_snapshot.dart';
import 'package:flox/src/output/envelope.dart';
import 'package:flox/src/vm/app_connection.dart';

/// An [AppConnection] that replays [frames] as soon as it is listened to.
final class FakeApp implements AppConnection {
  FakeApp({
    this.buildMode = BuildMode.profile,
    this.frames_ = const [],
    this.refreshRateHz = 60,
    this.clockUs = 1000,
    this.clockEndUs = 1000000000,
    this.clockStepUs,
    this.cpu,
    this.timeline,
    this.heap,
    this.pid,
    this.startedCpuProfiler = false,
  });

  @override
  final bool startedCpuProfiler;

  /// What [traceWidgets] answers.
  bool tracesWidgets = true;

  @override
  Future<bool> traceWidgets() async {
    calls.add('traceWidgets');
    return tracesWidgets;
  }

  /// Null unless a test wants the device asked about the app.
  @override
  final int? pid;

  final List<FrameTiming> frames_;
  final double? refreshRateHz;
  final int? clockUs;
  final int? clockEndUs;
  bool _clockRead = false;

  /// When set, every reading of the clock is this much after the last.
  final int? clockStepUs;
  int _clockReads = 0;
  final CpuProfile? cpu;

  /// What [cpuProfile] throws, for an app lost over its CPU samples.
  Failure? cpuFailure;

  /// The first reading of the CPU samples that [cpuFailure] meets.
  int cpuFailsFrom = 1;
  final List<Map<String, Object?>>? timeline;
  bool closed = false;

  @override
  final BuildMode buildMode;

  @override
  Map<String, Object?> get provenance => {'os': 'android', 'cpu': 'arm64'};

  @override
  Future<double?> displayRefreshRate() async => refreshRateHz;

  /// The first reading is [clockUs]; later ones are [clockEndUs].
  @override
  Future<int?> clockMicros() async {
    if (lost case final lost? when _clockAsked++ >= lostFromClockReading) {
      throw lost;
    }
    if (clockStepUs case final step?) return clockUs! + step * _clockReads++;
    final reading = _clockRead ? clockEndUs : clockUs;
    _clockRead = true;
    return reading;
  }

  @override
  Future<Stream<FrameTiming>> frames() async {
    framesRequested++;
    return Stream.fromIterable(frames_);
  }

  /// How many captures asked for the frame stream.
  int framesRequested = 0;

  /// Every capture reads [clockUs] first again.
  @override
  Future<void> beginCapture({bool cpuSamples = true}) async {
    calls.add(cpuSamples ? 'beginCapture' : 'beginCapture without CPU samples');
    _clockRead = false;
  }

  /// The capture calls made, in order.
  final calls = <String>[];

  @override
  Future<CpuProfile?> cpuProfile({
    required int startUs,
    required int endUs,
  }) async {
    calls.add('cpuProfile');
    final reads = calls.where((call) => call == 'cpuProfile').length;
    if (cpuFailure case final failure? when reads >= cpuFailsFrom) {
      throw failure;
    }
    return cpu;
  }

  @override
  Future<List<Map<String, Object?>>?> timelineEvents({
    required int startUs,
    required int endUs,
    bool keepRecording = false,
  }) async {
    calls.add(keepRecording ? 'timelineChunk' : 'timelineEvents');
    timelineRanges.add((startUs, endUs));
    return timeline;
  }

  /// The clock ranges the timeline was read for, in order.
  final timelineRanges = <(int, int)>[];

  /// What [memory] returns, whether or not garbage is collected.
  final MemorySnapshot? heap;

  /// The `gc` argument of every [memory] call.
  final memoryCalls = <bool>[];

  @override
  Future<MemorySnapshot?> memory({required bool gc}) async {
    memoryCalls.add(gc);
    return heap;
  }

  /// Completed by a test that takes the app away.
  final goneCompleter = Completer<void>();

  @override
  Future<void> get gone => goneCompleter.future;

  /// When set, reading the clock fails with it from this reading on, as
  /// every request to a lost app does.
  Object? lost;
  int lostFromClockReading = 0;
  int _clockAsked = 0;

  @override
  Future<void> close() async => closed = true;
}

FrameTiming frame(
  int number, {
  int startUs = 0,
  int buildUs = 2000,
  int rasterUs = 3000,
}) => FrameTiming(
  number: number,
  startUs: startUs,
  elapsedUs: buildUs + rasterUs + 500,
  buildUs: buildUs,
  rasterUs: rasterUs,
  vsyncOverheadUs: 500,
);
