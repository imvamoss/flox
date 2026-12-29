/// How hot the device was, as it reports itself.
final class ThermalState {
  const ThermalState({
    required this.status,
    this.batteryCelsius,
    this.skinCelsius,
    this.skinThrottlingCelsius,
    this.cpuCelsius,
    this.gpuCelsius,
    this.cpuLimitPercent,
    this.name,
  });

  factory ThermalState.fromJson(Map<String, Object?> json) => ThermalState(
    status: json['status'] as int,
    batteryCelsius: (json['battery_c'] as num?)?.toDouble(),
    skinCelsius: (json['skin_c'] as num?)?.toDouble(),
    skinThrottlingCelsius: (json['skin_throttling_c'] as num?)?.toDouble(),
    cpuCelsius: (json['cpu_c'] as num?)?.toDouble(),
    gpuCelsius: (json['gpu_c'] as num?)?.toDouble(),
    cpuLimitPercent: (json['cpu_limit_percent'] as List<Object?>?)?.cast<int>(),
    name: json['name'] as String?,
  );

  /// 0 when the device runs freely, higher the more it holds back. On
  /// Android its thermal status: 1 light throttling, 2 moderate, 3 severe,
  /// and upwards. On iOS 1 is fair, 2 serious, 3 critical.
  final int status;

  final double? batteryCelsius;

  /// The temperature of the device's surface as the system estimates it:
  /// the one its thermal status follows. Android only.
  final double? skinCelsius;

  /// The surface temperature from which on the system slows the device down.
  /// Android only.
  final double? skinThrottlingCelsius;

  /// The hottest of the CPU's sensors, and of the GPU's. They follow the
  /// load within seconds, where the battery takes minutes. Android only.
  final double? cpuCelsius;
  final double? gpuCelsius;

  /// The highest frequency the system allowed each group of CPU cores at
  /// that moment, as a percentage of the most the group can do, slowest
  /// group first. Under 100 the system was holding the cores back, which
  /// is how a warm device slows down. Android only.
  final List<int>? cpuLimitPercent;

  /// The system's own word for [status], where it has one.
  final String? name;

  Map<String, Object?> toJson() => {
    'status': status,
    'battery_c': batteryCelsius,
    if (skinCelsius != null) 'skin_c': skinCelsius,
    if (skinThrottlingCelsius != null)
      'skin_throttling_c': skinThrottlingCelsius,
    if (cpuCelsius != null) 'cpu_c': cpuCelsius,
    if (gpuCelsius != null) 'gpu_c': gpuCelsius,
    if (cpuLimitPercent != null) 'cpu_limit_percent': cpuLimitPercent,
    if (name != null) 'name': name,
  };
}

/// How many frames were shown some time after the one before.
typedef PresentInterval = ({int fromMs, int? toMs, int count});

/// What the device's compositor saw of the app's surface.
final class DisplayStats {
  const DisplayStats({
    required this.layer,
    required this.presentedFrames,
    required this.droppedFrames,
    required this.refreshRateSwitches,
    required this.presentIntervals,
  });

  factory DisplayStats.fromJson(Map<String, Object?> json) => DisplayStats(
    layer: json['layer'] as String,
    presentedFrames: json['presented_frames'] as int,
    droppedFrames: json['dropped_frames'] as int,
    refreshRateSwitches: json['refresh_rate_switches'] as int,
    presentIntervals: [
      for (final interval in json['present_intervals'] as List<Object?>)
        (
          fromMs: (interval as List<Object?>)[0] as int,
          toMs: interval[1] as int?,
          count: interval[2] as int,
        ),
    ],
  );

  /// The compositor's name for the surface the app draws into.
  final String layer;

  /// Frames of the app that reached the screen.
  final int presentedFrames;

  /// Frames the app produced that the compositor never showed, because a
  /// newer one replaced them first.
  final int droppedFrames;

  /// How often the display changed its refresh rate meanwhile.
  final int refreshRateSwitches;

  /// The time from one presented frame to the next, as a histogram. The
  /// last bucket has no upper bound.
  final List<PresentInterval> presentIntervals;

  Map<String, Object?> toJson() => {
    'layer': layer,
    'presented_frames': presentedFrames,
    'dropped_frames': droppedFrames,
    'refresh_rate_switches': refreshRateSwitches,
    'present_intervals': [
      for (final interval in presentIntervals)
        [interval.fromMs, interval.toMs, interval.count],
    ],
  };
}

/// What one thread of the app did between two readings.
final class ThreadUsage {
  const ThreadUsage({
    required this.tid,
    required this.name,
    required this.cpuUs,
    required this.waitUs,
  });

  factory ThreadUsage.fromJson(Map<String, Object?> json) => ThreadUsage(
    tid: json['tid'] as int,
    name: json['name'] as String,
    cpuUs: json['cpu_us'] as int,
    waitUs: json['wait_us'] as int,
  );

  final int tid;

  /// The kernel's name for the thread, at most 15 characters.
  final String name;

  /// Time spent running on a CPU.
  final int cpuUs;

  /// Time spent ready to run, waiting for a CPU.
  final int waitUs;

  Map<String, Object?> toJson() => {
    'tid': tid,
    'name': name,
    'cpu_us': cpuUs,
    'wait_us': waitUs,
  };
}

/// A thread's running totals since it started, in microseconds.
typedef ThreadTimes = ({String name, int cpuUs, int waitUs});

/// What the display showed over about a second, starting [startUs] into
/// the trace.
typedef DisplayRateSample =
    ({int startUs, int durationUs, double framesPerSecond});

/// What the device said about a recording, beside what the app's VM said.
final class DeviceCapture {
  const DeviceCapture({
    this.source,
    this.thermalStart,
    this.thermalEnd,
    this.display,
    this.displayRate,
    this.threads,
    this.threadsIntervalUs,
    this.processCpuUs,
    this.processIntervalUs,
  });

  factory DeviceCapture.fromJson(Map<String, Object?> json) {
    ThermalState? thermal(String key) => switch (json[key]) {
      final Map<String, Object?> state => ThermalState.fromJson(state),
      _ => null,
    };
    final display = json['display'] as Map<String, Object?>?;
    final threads = json['threads'] as List<Object?>?;
    return DeviceCapture(
      source: json['source'] as String?,
      displayRate: switch (json['display_rate']) {
        final List<Object?> samples => [
          for (final sample in samples.cast<Map<String, Object?>>())
            (
              startUs: sample['start_us'] as int,
              durationUs: sample['duration_us'] as int,
              framesPerSecond: (sample['fps'] as num).toDouble(),
            ),
        ],
        _ => null,
      },
      processCpuUs: json['process_cpu_us'] as int?,
      processIntervalUs: json['process_interval_us'] as int?,
      thermalStart: thermal('thermal_start'),
      thermalEnd: thermal('thermal_end'),
      display: display == null ? null : DisplayStats.fromJson(display),
      threads:
          threads == null
              ? null
              : [
                for (final thread in threads)
                  ThreadUsage.fromJson(thread as Map<String, Object?>),
              ],
      threadsIntervalUs: json['threads_interval_us'] as int?,
    );
  }

  /// The tool the device was asked through: `adb` or `xctrace`.
  final String? source;

  final ThermalState? thermalStart;

  /// The state at the end; through xctrace the worst after the start.
  final ThermalState? thermalEnd;
  final DisplayStats? display;

  /// How many frames a second the display showed, where the device gives
  /// that in place of [display].
  final List<DisplayRateSample>? displayRate;

  /// The CPU time of the whole process over [processIntervalUs], where the
  /// device does not give it by thread.
  final int? processCpuUs;
  final int? processIntervalUs;

  /// The threads that ran, and for how long, over [threadsIntervalUs].
  final List<ThreadUsage>? threads;

  /// The time between the two readings behind [threads]. It contains the
  /// recording and a little on either side.
  final int? threadsIntervalUs;

  /// The smallest share of its top frequency that any group of CPU cores
  /// was allowed at either end; null when the device did not say.
  int? get cpuLimitPercent {
    final limits = [
      ...?thermalStart?.cpuLimitPercent,
      ...?thermalEnd?.cpuLimitPercent,
    ];
    return limits.isEmpty ? null : limits.reduce((a, b) => a < b ? a : b);
  }

  /// The higher of the thermal statuses at the two ends; null when neither
  /// was read.
  int? get thermalStatus {
    final statuses = [
      if (thermalStart != null) thermalStart!.status,
      if (thermalEnd != null) thermalEnd!.status,
    ];
    return statuses.isEmpty ? null : statuses.reduce((a, b) => a > b ? a : b);
  }

  Map<String, Object?> toJson() => {
    'source': source,
    'thermal_start': thermalStart?.toJson(),
    'thermal_end': thermalEnd?.toJson(),
    'display': display?.toJson(),
    'threads': threads == null ? null : [for (final t in threads!) t.toJson()],
    'threads_interval_us': threadsIntervalUs,
    if (displayRate case final samples?)
      'display_rate': [
        for (final sample in samples)
          {
            'start_us': sample.startUs,
            'duration_us': sample.durationUs,
            'fps': sample.framesPerSecond,
          },
      ],
    if (processCpuUs != null) ...{
      'process_cpu_us': processCpuUs,
      'process_interval_us': processIntervalUs,
    },
  };

  /// The usage of each thread between two readings of its running totals.
  static List<ThreadUsage> threadsBetween(
    Map<int, ThreadTimes> start,
    Map<int, ThreadTimes> end,
  ) => [
    for (final MapEntry(key: tid, value: after) in end.entries)
      ThreadUsage(
        tid: tid,
        name: after.name,
        // A thread that started in between has no earlier reading.
        cpuUs: after.cpuUs - (start[tid]?.cpuUs ?? 0),
        waitUs: after.waitUs - (start[tid]?.waitUs ?? 0),
      ),
  ];
}
