import 'dart:math' as math;

import '../device/device_capture.dart';
import '../device/device_report.dart';
import '../output/envelope.dart';
import '../timeline/ui_stalls.dart';
import 'frame_timing.dart';

/// Refresh rate assumed when the device does not report one.
const fallbackRefreshRateHz = 60.0;

/// From how long a read of the CPU samples on, the report says what it
/// cost.
const slowCpuSamplesReadUs = 3000000;

/// What to say of a read of the CPU samples that took [readUs], or null
/// when it was quick or never made. [eachRun] is for repeated runs, of
/// which [readUs] is the slowest.
String? slowCpuSamplesRead(int? readUs, {bool eachRun = false}) =>
    readUs == null || readUs < slowCpuSamplesReadUs
        ? null
        : 'Reading the CPU samples took '
            '${eachRun ? 'up to ' : ''}${(readUs / 1e6).toStringAsFixed(1)} s '
            'after ${eachRun ? 'each run' : 'the recording'} ended, and the '
            'app stood still for part of that: an app lists every function '
            'it holds with them, so a large app takes long. The frame '
            'metrics are not affected. Recordings that only `compare` will '
            'read can go without the samples (`record --no-cpu-samples`).';

/// Summarizes [frames] against the frame budget of the display.
///
/// Metrics cover every frame. Rows are the janky frames, worst first, capped
/// at [top]. [clockStartUs] is the device clock when recording began; frame
/// offsets are relative to it, or to the first frame when it is unknown.
///
/// [timeline] is the recording's timeline events when it kept them. They
/// show what the frames cannot: the UI thread held up with no frame drawn.
Evidence frameReport({
  required List<FrameTiming> frames,
  required double? refreshRateHz,
  required int top,
  int? clockStartUs,
  int timelineReads = 0,
  bool scenarioCutShort = false,
  bool cpuProfilerStarted = false,
  int? cpuSamplesReadUs,
  String? cpuSamplesUnavailable,
  bool widgetTracing = false,
  DeviceCapture? device,
  String? deviceUnavailable,
  List<Map<String, Object?>>? timeline,
  List<InputRef> inputs = const [],
  Map<String, Object?> provenance = const {},
}) {
  final hz = refreshRateHz ?? fallbackRefreshRateHz;
  final budgetUs = (1e6 / hz).round();
  final originUs =
      clockStartUs ??
      (frames.isEmpty ? 0 : frames.map((f) => f.startUs).reduce(math.min));

  bool slowBuild(FrameTiming frame) => frame.buildUs > budgetUs;
  bool slowRaster(FrameTiming frame) => frame.rasterUs > budgetUs;

  final janky = [
    for (final frame in frames)
      if (slowBuild(frame) || slowRaster(frame)) frame,
  ]..sort((a, b) {
    final byCost = _worstPhaseUs(b).compareTo(_worstPhaseUs(a));
    return byCost != 0 ? byCost : a.number.compareTo(b.number);
  });

  final stalls = timeline == null ? null : uiStalls(timeline, frames);

  return Evidence(
    inputs: inputs,
    provenance: provenance,
    metrics: {
      'frame_count': frames.length,
      'refresh_rate_hz': hz,
      'frame_budget_us': budgetUs,
      'build_us': _distribution([for (final frame in frames) frame.buildUs]),
      'raster_us': _distribution([for (final frame in frames) frame.rasterUs]),
      'slow_build_count': frames.where(slowBuild).length,
      'slow_raster_count': frames.where(slowRaster).length,
      'janky_frame_count': janky.length,
      'janky_frame_percent':
          frames.isEmpty
              ? null
              : (janky.length * 1000 / frames.length).round() / 10,
      'display':
          device?.display == null ? null : displaySummary(device!.display!, hz),
      'display_rate':
          device?.displayRate == null
              ? null
              : displayRateSummary(device!.displayRate!),
      'ui_thread_stalls':
          stalls == null
              ? null
              : {
                'threshold_us': uiStallThresholdUs,
                'count': stalls.length,
                'total_us': stalls.fold(0, (sum, s) => sum + s.durationUs),
                'longest': [
                  for (final stall in stalls.take(_stallsListed))
                    {
                      'name': stall.name,
                      'offset_us': stall.startUs - originUs,
                      'duration_us': stall.durationUs,
                    },
                ],
              },
    },
    rows: [
      for (final frame in janky.take(top))
        {
          'number': frame.number,
          'offset_us': frame.startUs - originUs,
          'build_us': frame.buildUs,
          'raster_us': frame.rasterUs,
          'vsync_overhead_us': frame.vsyncOverheadUs,
          'elapsed_us': frame.elapsedUs,
          'over_budget': [
            if (slowBuild(frame)) 'build',
            if (slowRaster(frame)) 'raster',
          ],
        },
    ],
    rowsObserved: janky.length,
    limitations: [
      'A frame is janky here when its build or its raster time alone exceeds '
          'the frame budget. That does not prove the frame was dropped on '
          'screen; display or display_rate, when the device gave one, '
          'says what was shown.',
      ...deviceLimitations(device),
      if (deviceUnavailable != null)
        'The device\'s own statistics (what reached the screen, thermal '
            'status, thread times) were not read: $deviceUnavailable.',
      'Flutter renders a frame only when something changes, so time the app '
          'spent idle is not represented.',
      if (stalls != null && stalls.isNotEmpty)
        'The UI thread was held up: it spent '
            '${(stalls.first.durationUs / 1000).round()} ms in '
            '`${stalls.first.name}`, '
            '${((stalls.first.startUs - originUs) / 1000).round()} ms into '
            'the recording, without beginning a frame'
            '${stalls.length == 1 ? '' : ', and ${stalls.length - 1} more '
                    'times for ${uiStallThresholdUs ~/ 1000} ms or longer'} '
            '(ui_thread_stalls). The app draws nothing and answers no touch '
            'meanwhile. The frame metrics leave this out, since no frame '
            'exists for it, and a thread that waits instead of computing '
            'gets no CPU samples.',
      if (timelineReads > 0 && !widgetTracing)
        'The timeline was read $timelineReads times during this recording '
            '(--timeline-chunks). Each read holds the app up for about a '
            'frame, so these timings are slightly worse than the app left '
            'alone.',
      if (widgetTracing)
        'Widget tracing was on (--trace-widgets): the app wrote every '
            'build, layout and paint to its timeline, which takes it time '
            'on the UI thread, and the timeline was read $timelineReads '
            'times, each read stopping the app for tens of milliseconds. '
            'These timings are for finding the widget, not for judging the '
            'app; measure without it.',
      if (cpuProfilerStarted)
        'The app\'s CPU profiler was off, as it is in an app that '
            '`flutter run` did not start. It was switched on for this '
            'recording and off again after it.',
      if (slowCpuSamplesRead(cpuSamplesReadUs) case final note?) note,
      if (cpuSamplesUnavailable != null)
        'This recording has no CPU samples. When they were read: '
            '$cpuSamplesUnavailable The frames and the timeline had been '
            'read by then. A device short of memory can stop a large app '
            'while it gathers its samples; `record --no-cpu-samples` leaves '
            'them out.',
      if (scenarioCutShort)
        'The --run command was still running when the recording reached '
            '--duration, and was stopped there.',
      if (refreshRateHz == null)
        'The display refresh rate could not be read; '
            '${fallbackRefreshRateHz.round()} Hz was assumed.',
      if (frames.isEmpty)
        'No frame was rendered during the recording. Interact with the app '
            'while it records.',
    ],
  );
}

/// How many stalls the metrics name.
const _stallsListed = 3;

int _worstPhaseUs(FrameTiming frame) => math.max(frame.buildUs, frame.rasterUs);

/// Nearest-rank percentiles; null when there are no values.
Map<String, Object?>? _distribution(List<int> values) {
  if (values.isEmpty) return null;
  final sorted = [...values]..sort();
  int percentile(double fraction) =>
      sorted[math.max(0, (fraction * sorted.length).ceil() - 1)];
  return {
    'p50': percentile(0.50),
    'p90': percentile(0.90),
    'p99': percentile(0.99),
    'max': sorted.last,
  };
}
