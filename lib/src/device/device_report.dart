import '../output/envelope.dart';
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

/// What to know before trusting [stats] and [thermalStatus].
List<String> deviceLimitations({
  required DisplayStats? stats,
  required int? thermalStatus,
}) => [
  if (stats != null)
    'display is what the device\'s compositor counted, from just before '
        'the recording to just after it. A late frame was shown two or '
        'more refreshes after the one before it, which can happen to a '
        'frame whose build and raster each fit the budget when the two '
        'together do not. A gap over 100 ms is '
        'either the app with nothing to draw or one very slow frame; the '
        'slowest frames in the frame report tell which.',
  if (stats != null && stats.refreshRateSwitches > 0)
    'The display changed its refresh rate ${stats.refreshRateSwitches} '
        '${stats.refreshRateSwitches == 1 ? 'time' : 'times'} meanwhile. '
        'A frame it showed while running slower is counted as late.',
  if (thermalStatus != null && thermalStatus > 0)
    'The device reported thermal status $thermalStatus: it was limiting '
        'its own speed, so the same code renders slower than on a cool '
        'device.',
];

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
      'thermal_start': capture.thermalStart?.toJson(),
      'thermal_end': capture.thermalEnd?.toJson(),
      'threads_interval_us': intervalUs,
      'thread_count': capture.threads?.length,
      'threads_cpu_us': threads.fold<int>(0, (sum, t) => sum + t.cpuUs),
    },
    rows: [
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
    rowsObserved: threads.length,
    coverageComplete: display != null && capture.threads != null,
    limitations: [
      ...deviceLimitations(
        stats: display,
        thermalStatus: capture.thermalStatus,
      ),
      if (capture.threads != null)
        'cpu_us is time a thread spent on a CPU and wait_us time it was '
            'ready to run without one, over threads_interval_us: the '
            'recording and the fraction of a second that reading takes '
            'on either side of it. Thread names are the kernel\'s, cut to '
            '15 characters: the one that ends like the app\'s package name '
            'is the main thread, which runs the app\'s Dart code since '
            'Flutter 3.29 (before, a thread named 1.ui did), and 1.raster '
            'draws.',
      if (display == null)
        'The compositor reported no surface for the app, so what reached '
            'the screen is not known.',
      if (capture.threads == null) 'The app\'s threads could not be read.',
    ],
  );
}
