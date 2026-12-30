import 'dart:math' as math;

import '../device/device_capture.dart';
import '../device/device_report.dart';
import '../output/envelope.dart';
import '../timeline/slice_report.dart';
import '../timeline/ui_stalls.dart';
import '../timeline/unpainted_frames.dart';
import 'frame_pauses.dart';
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

/// What to say of recordings that the app came back to the screen for.
/// [runs] names the ones among repeated runs.
String appLeftScreen([String? runs]) =>
    'The app was in the background while the device cooled (--cool-down), '
    'and came back just before ${runs ?? 'the recording'}. An app that '
    'reloads or locks itself when it comes back does not show the screen it '
    'left, so check what it shows.';

/// What to say of a [recording] whose CPU samples the app did not hand over,
/// and [why].
String missingCpuSamples(String why, {String recording = 'This recording'}) =>
    '$recording has no CPU samples. Its frames and its timeline had been read '
    'before them and are kept. When the samples were read: $why A device '
    'short of memory can stop a large app while it gathers its samples; '
    '`record --no-cpu-samples` leaves them out.';

/// Summarizes [frames] against the frame budget of the display.
///
/// Metrics cover every frame. Rows are the janky frames, worst first, capped
/// at [top]. [clockStartUs] is the device clock when recording began; frame
/// offsets are relative to it, or to the first frame when it is unknown.
///
/// [recordedDurationUs] is how long the recording lasted; without it the
/// report gives no totals per second.
///
/// [timeline] is the recording's timeline events when it kept them. They
/// show what the frames cannot: the UI thread held up with no frame drawn,
/// and frames drawn with nothing painted.
Evidence frameReport({
  required List<FrameTiming> frames,
  required double? refreshRateHz,
  required int top,
  int? clockStartUs,
  int? recordedDurationUs,
  int timelineReads = 0,
  bool scenarioCutShort = false,
  bool cpuProfilerStarted = false,
  int? cpuSamplesReadUs,
  String? cpuSamplesUnavailable,
  bool widgetTracing = false,
  DeviceCapture? device,
  String? deviceUnavailable,
  String? stillWarm,
  bool leftScreen = false,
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

  final slices = timeline == null ? null : recordedSlices(timeline, frames);
  final stalls = slices == null ? null : uiStalls(slices, frames);
  final unpainted = slices == null ? null : unpaintedFrames(slices, frames);
  final byPause = splitByPauses(frames, refreshIntervalUs: budgetUs);
  Map<String, Object?>? interval(Rhythm? rhythm) =>
      rhythm == null
          ? null
          : {'median': rhythm.medianUs, 'steady_percent': rhythm.steadyPercent};
  final pauses = rhythmOf(byPause.pauseEndsUs, refreshIntervalUs: budgetUs);
  final repaints =
      unpainted == null
          ? null
          : rhythmOf(unpainted.repaintsUs, refreshIntervalUs: budgetUs);
  Map<String, Object?> summary(List<FrameTiming> part) => {
    'frame_count': part.length,
    'build_us': _distribution([for (final frame in part) frame.buildUs]),
    'raster_us': _distribution([for (final frame in part) frame.rasterUs]),
    'janky_frame_percent': _percent(
      part.where((frame) => slowBuild(frame) || slowRaster(frame)).length,
      part.length,
    ),
  };
  final continuous = summary(byPause.continuous);
  final afterPauses = summary(byPause.afterPauses);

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
      'janky_frame_percent': _percent(janky.length, frames.length),
      'per_second':
          recordedDurationUs == null || recordedDurationUs <= 0
              ? null
              : {
                'frames':
                    (frames.length * 1e7 / recordedDurationUs).round() / 10,
                'build_us': _perSecond(
                  frames.map((frame) => frame.buildUs),
                  recordedDurationUs,
                ),
                'raster_us': _perSecond(
                  frames.map((frame) => frame.rasterUs),
                  recordedDurationUs,
                ),
              },
      'continuous': continuous,
      'after_pauses': {
        'pause_count': byPause.pauseEndsUs.length,
        'pause_interval_us': interval(pauses),
        ...afterPauses,
      },
      'unpainted_frames':
          unpainted == null
              ? null
              : {
                'observed_frames': unpainted.observedCount,
                'frame_count': unpainted.frames.length,
                'frame_percent': _percent(
                  unpainted.frames.length,
                  unpainted.observedCount,
                ),
                'raster_us': _totalRasterUs(unpainted.frames),
                'raster_percent': _percent(
                  _totalRasterUs(unpainted.frames),
                  unpainted.observedRasterUs,
                ),
                'longest_run': unpainted.longestRun,
                'repaint_interval_us': interval(repaints),
              },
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
      if (stillWarm != null)
        'The recording began without the device known to be cool '
            '(--cool-down): $stillWarm.',
      if (leftScreen) appLeftScreen(),
      if (deviceUnavailable != null)
        'The device\'s own statistics (what reached the screen, thermal '
            'status, thread times) were not read: $deviceUnavailable.',
      'Flutter renders a frame only when something changes, so time the app '
          'spent idle is not represented.',
      if (_slowerAfterPauses(continuous, afterPauses) case final slower?)
        '${byPause.afterPauses.length} of the ${frames.length} frames came '
            'within ${pauseSettlingUs ~/ 1000} ms of a pause (after_pauses), '
            'and took longer than those drawn without one (continuous): '
            '$slower. Either heavier work begins there, such as a screen '
            'opening, or the device is slower at the same work right after '
            'a rest. In the second case a screen that pauses more often '
            'looks slower though no frame costs more.',
      if (unpainted != null && _manyUnpainted(unpainted))
        _unpaintedNote(unpainted, [
          if (pauses != null) pauses,
          if (repaints != null) repaints,
        ]),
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
        missingCpuSamples(cpuSamplesUnavailable),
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

/// How much longer the slower frames after a pause took than the slower ones
/// of the others, in words; null when neither half of the pipeline took
/// [_slowerAfterPausePercent] longer, or when there are too few frames on
/// either side to say.
String? _slowerAfterPauses(
  Map<String, Object?> continuous,
  Map<String, Object?> afterPauses,
) {
  if ((continuous['frame_count'] as int) < _minFramesToContrast ||
      (afterPauses['frame_count'] as int) < _minFramesToContrast) {
    return null;
  }
  final parts = <String>[];
  for (final phase in ['build_us', 'raster_us']) {
    final without = (continuous[phase] as Map<String, Object?>)['p90'] as int;
    final after = (afterPauses[phase] as Map<String, Object?>)['p90'] as int;
    if (after * 100 >= without * (100 + _slowerAfterPausePercent)) {
      parts.add('$phase.p90 $after against $without');
    }
  }
  return parts.isEmpty ? null : parts.join(', ');
}

const _slowerAfterPausePercent = 20;
const _minFramesToContrast = 20;

/// Whether so many frames painted nothing that it is worth saying.
bool _manyUnpainted(UnpaintedFrames unpainted) =>
    unpainted.frames.length >= _minFramesToContrast &&
    unpainted.frames.length * 10 >= unpainted.observedCount;

/// What the [unpainted] frames cost, and what their order says of their
/// cause. The steadiest of [rhythms] is the pace of it, when one is steady:
/// an image that takes longer than a refresh to decode adds a pause of its
/// own between its two frames, and two images repaint at two times.
String _unpaintedNote(UnpaintedFrames unpainted, List<Rhythm> rhythms) {
  final rhythm = [
    for (final rhythm in rhythms)
      if (rhythm.count >= _minFramesToContrast &&
          rhythm.steadyPercent >= _steadyPercent)
        rhythm,
  ].fold<Rhythm?>(
    null,
    (best, rhythm) =>
        best == null || rhythm.steadyPercent > best.steadyPercent
            ? rhythm
            : best,
  );
  final share = _percent(
    _totalRasterUs(unpainted.frames),
    unpainted.observedRasterUs,
  );
  final run = unpainted.longestRun;
  return [
    '${unpainted.frames.length} of the ${unpainted.observedCount} frames '
        'whose work the timeline shows built no widget and painted nothing, '
        'and still took $share% of the raster time (unpainted_frames).',
    if (run <= _shortRun)
      'No more than $run came in a row, between frames that did paint. An '
          'animated image (GIF, WebP) does this: after each picture Flutter '
          'asks for another frame only to see whether the next is due.'
    else
      'Up to $run came in a row. Either an animation moves or fades a layer, '
          'which takes no paint and does show, or one runs with nothing to '
          'show. The timeline does not tell the two apart; the screen does.',
    if (rhythm != null)
      'The app drew in bursts ${(rhythm.medianUs / 1000).round()} ms apart '
          '(${rhythm.steadyPercent}% of them), so look for what runs about '
          '${(1e6 / rhythm.medianUs).round()} times a second. An image can be '
          'set to a few more pictures than that, since each waits for a '
          'refresh of the display.',
  ].join(' ');
}

/// The longest run of unpainted frames that animated images explain, each
/// of which adds one behind the frame that shows its picture.
const _shortRun = 4;

/// From which share of like intervals on the pauses have a rhythm.
const _steadyPercent = 75;

int _totalRasterUs(List<FrameTiming> frames) =>
    frames.fold(0, (sum, frame) => sum + frame.rasterUs);

/// [count] as a percentage of [total], to one decimal; null of nothing.
num? _percent(int count, int total) =>
    total == 0 ? null : (count * 1000 / total).round() / 10;

/// The sum of [valuesUs] for each second of [durationUs].
int _perSecond(Iterable<int> valuesUs, int durationUs) =>
    (valuesUs.fold(0, (sum, us) => sum + us) * 1e6 / durationUs).round();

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
