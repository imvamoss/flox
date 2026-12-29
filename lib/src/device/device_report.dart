import '../output/envelope.dart';
import '../stats.dart';
import 'device_capture.dart';

/// An interval between two presented frames this long or longer is not
/// counted as a late frame: the app either had nothing to draw or stood
/// still, and the compositor cannot tell which.
const _gapMs = 100;

/// What the screen showed of the app, with every interval between two
/// presented frames measured in refreshes of a [refreshRateHz] display.
Map<String, Object?> displaySummary(DisplayStats stats, double refreshRateHz) {
  final periodMs = 1000 / refreshRateHz;
  var onTime = 0;
  var late = 0;
  var missedRefreshes = 0;
  var gaps = 0;
  for (final interval in stats.presentIntervals) {
    final toMs = interval.toMs;
    final middleMs = toMs == null ? null : (interval.fromMs + toMs) / 2;
    if (middleMs == null || middleMs >= _gapMs) {
      gaps += interval.count;
      continue;
    }
    final refreshes = (middleMs / periodMs).round();
    if (refreshes <= 1) {
      onTime += interval.count;
    } else {
      late += interval.count;
      missedRefreshes += interval.count * (refreshes - 1);
    }
  }
  return {
    'presented_frames': stats.presentedFrames,
    'dropped_frames': stats.droppedFrames,
    'on_time_frames': onTime,
    'late_frames': late,
    'late_frame_percent':
        onTime + late == 0
            ? null
            : (late * 1000 / (onTime + late)).round() / 10,
    'missed_refreshes': missedRefreshes,
    'gaps_over_100ms': gaps,
    'refresh_rate_switches': stats.refreshRateSwitches,
  };
}

/// What the display showed a second, over all of [samples].
Map<String, Object?> displayRateSummary(List<DisplayRateSample> samples) {
  return {
    'seconds': samples.length,
    'presented_frames':
        samples
            .fold<double>(
              0,
              (sum, s) => sum + s.framesPerSecond * s.durationUs / 1000000,
            )
            .round(),
    'frames_per_second':
        samples.isEmpty
            ? null
            : spreadOf([for (final s in samples) s.framesPerSecond]),
  };
}

/// What to know before trusting what [capture] says of the display and of
/// the device's temperature.
List<String> deviceLimitations(DeviceCapture? capture) {
  final stats = capture?.display;
  final thermalStatus = capture?.thermalStatus;
  final cpuLimit = capture?.cpuLimitPercent;
  final switches = stats?.refreshRateSwitches ?? 0;
  return [
    if (stats != null)
      'display is what the device\'s compositor counted, from just before '
          'the recording to just after it. A late frame was shown two or '
          'more refreshes after the one before it, which can happen to a '
          'frame whose build and raster each fit the budget when the two '
          'together do not. A gap over 100 ms is '
          'either the app with nothing to draw or one very slow frame; the '
          'slowest frames in the frame report tell which.',
    if (capture?.displayRate != null)
      'display_rate is how many frames a second the device\'s display '
          'showed, whoever drew them: the app while it is in front, and '
          'the system\'s own drawing with it. Xcode\'s Core Animation FPS '
          'instrument samples it once a second, from just before the '
          'recording to a second or so after it, so presented_frames '
          'covers a little more time than frame_count does. It does not '
          'say which frames were '
          'late: a second with fewer frames than its neighbours while the '
          'app was animating is where to look among the slowest frames of '
          'the frame report, and a second in which nothing changed counts '
          'no frames.',
    if (switches > 0)
      'The display changed its refresh rate $switches '
          '${switches == 1 ? 'time' : 'times'} meanwhile. A frame it '
          'showed while running slower is counted as late.',
    // A device that has cooled frees its CPU minutes before its status is
    // back at 0, and is as fast then as a cool one.
    if (thermalStatus != null &&
        thermalStatus > (cpuLimit != null && cpuLimit >= 100 ? 1 : 0))
      switch (_worstName(capture!)) {
        null =>
          'The device reported thermal status $thermalStatus: it was '
              'limiting its own speed, so the same code renders slower '
              'than on a cool device.',
        final name =>
          'The device reported the thermal state "$name" (status '
              '$thermalStatus): warm enough for the system to start '
              'holding back, so the same code can render slower than on a '
              'cool device.',
      },
    if (cpuLimit != null && cpuLimit < 100) cpuLimitLimitation(cpuLimit),
  ];
}

/// What a CPU limit of [percent] means for the numbers beside it.
String cpuLimitLimitation(int percent) =>
    'The system allowed some of the CPU cores no more than $percent% of '
    'their top frequency (cpu_limit_percent). It holds cores back like '
    'this when the device is warm, '
    'and in battery saver, so the same code runs slower than on a device '
    'left free.';

String? _worstName(DeviceCapture capture) =>
    [
      capture.thermalStart,
      capture.thermalEnd,
    ].nonNulls.reduce((a, b) => b.status > a.status ? b : a).name;

/// Reports what the device said about a recording: what reached the
/// screen, how warm the device was, and which threads of the app ran.
Evidence deviceReport({
  required DeviceCapture capture,
  required double refreshRateHz,
  required int top,
  List<InputRef> inputs = const [],
  Map<String, Object?> provenance = const {},
}) {
  final display = capture.display;
  final intervalUs = capture.threadsIntervalUs;
  final rate = capture.displayRate ?? const <DisplayRateSample>[];
  final threads = [
    for (final thread in capture.threads ?? const <ThreadUsage>[])
      if (thread.cpuUs > 0 || thread.waitUs > 0) thread,
  ]..sort((a, b) {
    final byCpu = b.cpuUs.compareTo(a.cpuUs);
    return byCpu != 0 ? byCpu : a.tid.compareTo(b.tid);
  });

  return Evidence(
    inputs: inputs,
    provenance: provenance,
    metrics: {
      'display':
          display == null ? null : displaySummary(display, refreshRateHz),
      'display_layer': display?.layer,
      'display_rate':
          capture.displayRate == null
              ? null
              : displayRateSummary(capture.displayRate!),
      'thermal_start': capture.thermalStart?.toJson(),
      'thermal_end': capture.thermalEnd?.toJson(),
      'threads_interval_us': intervalUs,
      'thread_count': capture.threads?.length,
      'threads_cpu_us':
          capture.threads == null
              ? null
              : threads.fold<int>(0, (sum, t) => sum + t.cpuUs),
      if (capture.processCpuUs case final cpuUs?) ...{
        'process_cpu_us': cpuUs,
        'process_interval_us': capture.processIntervalUs,
        'process_cpu_percent': switch (capture.processIntervalUs) {
          final interval? when interval > 0 =>
            (cpuUs * 1000 / interval).round() / 10,
          _ => null,
        },
      },
    },
    rows: [
      if (capture.threads == null)
        for (final second in rate.take(top))
          {
            'start_us': second.startUs,
            'duration_us': second.durationUs,
            'frames_per_second': second.framesPerSecond,
          },
      for (final thread in threads.take(top))
        {
          'thread': thread.name,
          'tid': thread.tid,
          'cpu_us': thread.cpuUs,
          'cpu_percent':
              intervalUs == null || intervalUs == 0
                  ? null
                  : (thread.cpuUs * 1000 / intervalUs).round() / 10,
          'wait_us': thread.waitUs,
        },
    ],
    rowsObserved: capture.threads == null ? rate.length : threads.length,
    coverageComplete:
        capture.source == 'xctrace'
            ? capture.displayRate != null && capture.processCpuUs != null
            : display != null && capture.threads != null,
    limitations: [
      ...deviceLimitations(capture),
      if (capture.threads != null)
        'cpu_us is time a thread spent on a CPU and wait_us time it was '
            'ready to run without one, over threads_interval_us: the '
            'recording and the fraction of a second that reading takes '
            'on either side of it. Thread names are the kernel\'s, cut to '
            '15 characters: the one that ends like the app\'s package name '
            'is the main thread, which runs the app\'s Dart code since '
            'Flutter 3.29 (before, a thread named 1.ui did), and 1.raster '
            'draws.'
      else if (capture.processCpuUs != null)
        'process_cpu_us is the CPU time of the whole process over '
            'process_interval_us, the span between the first and the last '
            'of the samples taken once a second; 100 percent is one core '
            'busy throughout. Through xctrace it is not split by thread: '
            'each row is one second of display_rate, in order.'
      else
        'The app\'s threads could not be read.',
      if (capture.source == 'xctrace' && capture.displayRate == null)
        'The trace does not say what the display showed, so what reached '
            'the screen is not known.'
      else if (capture.source != 'xctrace' && display == null)
        'The compositor reported no surface for the app, so what reached '
            'the screen is not known.',
    ],
  );
}
