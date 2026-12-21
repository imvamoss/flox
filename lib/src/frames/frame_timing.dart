/// One rendered frame as measured by the Flutter engine. Times are in
/// microseconds; [startUs] is on the device's monotonic clock.
final class FrameTiming {
  const FrameTiming({
    required this.number,
    required this.startUs,
    required this.elapsedUs,
    required this.buildUs,
    required this.rasterUs,
    required this.vsyncOverheadUs,
  });

  /// Reads the payload of a `Flutter.Frame` VM Service extension event.
  factory FrameTiming.fromFrameEvent(Map<String, Object?> data) => FrameTiming(
    number: _int(data, 'number'),
    startUs: _int(data, 'startTime'),
    elapsedUs: _int(data, 'elapsed'),
    buildUs: _int(data, 'build'),
    rasterUs: _int(data, 'raster'),
    vsyncOverheadUs: _int(data, 'vsyncOverhead'),
  );

  factory FrameTiming.fromJson(Map<String, Object?> json) => FrameTiming(
    number: _int(json, 'number'),
    startUs: _int(json, 'start_us'),
    elapsedUs: _int(json, 'elapsed_us'),
    buildUs: _int(json, 'build_us'),
    rasterUs: _int(json, 'raster_us'),
    vsyncOverheadUs: _int(json, 'vsync_overhead_us'),
  );

  final int number;

  /// When the build phase started.
  final int startUs;

  /// From vsync to the end of rasterization.
  final int elapsedUs;

  /// Time on the UI thread.
  final int buildUs;

  /// Time on the raster thread.
  final int rasterUs;

  /// Delay between vsync and the start of the build phase.
  final int vsyncOverheadUs;

  Map<String, Object?> toJson() => {
    'number': number,
    'start_us': startUs,
    'elapsed_us': elapsedUs,
    'build_us': buildUs,
    'raster_us': rasterUs,
    'vsync_overhead_us': vsyncOverheadUs,
  };

  static int _int(Map<String, Object?> source, String key) {
    final value = source[key];
    if (value is int) return value;
    throw FormatException('Frame field "$key" is not an integer: $value');
  }
}
