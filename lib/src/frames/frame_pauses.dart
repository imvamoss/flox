import 'frame_timing.dart';

/// How long after a pause a frame still counts as drawn after it.
///
/// Measured on a Pixel 8 with a large app at 120 Hz: the first frame after
/// a pause took 1.5 to 1.8 times as long to raster as the same scene drawn
/// without one, and the frames behind it came back down within about five
/// frames.
const pauseSettlingUs = 50000;

/// Frames told apart by whether the app had just rested.
///
/// Every frame is in exactly one of the two lists. `pauseEndsUs` has the
/// vsync that ended each pause.
typedef FramesByPause =
    ({
      List<FrameTiming> continuous,
      List<FrameTiming> afterPauses,
      List<int> pauseEndsUs,
    });

/// Splits [frames] into those that follow a pause closely and the others.
///
/// A pause is [refreshIntervalUs] or longer with no frame in progress: the
/// last one had left the raster thread and the next had not had its vsync.
/// The wait for a frame that is late is no pause, because that frame, or the
/// one before it, is in progress meanwhile.
///
/// A frame counts as after a pause when its vsync came within
/// [pauseSettlingUs] of the one that ended the pause, that one included.
/// What came before the first frame is not known, so it ends no pause.
FramesByPause splitByPauses(
  List<FrameTiming> frames, {
  required int refreshIntervalUs,
}) {
  int vsyncUs(FrameTiming frame) => frame.startUs - frame.vsyncOverheadUs;

  final continuous = <FrameTiming>[];
  final afterPauses = <FrameTiming>[];
  final pauseEndsUs = <int>[];
  int? busyUntilUs;
  for (final frame in [...frames]
    ..sort((a, b) => vsyncUs(a).compareTo(vsyncUs(b)))) {
    final startUs = vsyncUs(frame);
    if (busyUntilUs != null && startUs - busyUntilUs >= refreshIntervalUs) {
      pauseEndsUs.add(startUs);
    }
    final settling =
        pauseEndsUs.isNotEmpty && startUs - pauseEndsUs.last <= pauseSettlingUs;
    (settling ? afterPauses : continuous).add(frame);
    final endUs = startUs + frame.elapsedUs;
    if (busyUntilUs == null || endUs > busyUntilUs) busyUntilUs = endUs;
  }
  return (
    continuous: continuous,
    afterPauses: afterPauses,
    pauseEndsUs: pauseEndsUs,
  );
}

/// How regularly something happens: the middle time from one occurrence to
/// the next, and how many of these times, in percent, are within half a
/// refresh interval of it.
typedef Rhythm = ({int count, int medianUs, int steadyPercent});

/// The rhythm of what happened at [timesUs], which must be in order; null
/// for fewer than two. A timer or an animated image gives a steady one.
Rhythm? rhythmOf(List<int> timesUs, {required int refreshIntervalUs}) {
  if (timesUs.length < 2) return null;
  final intervals = [
    for (var i = 1; i < timesUs.length; i++) timesUs[i] - timesUs[i - 1],
  ]..sort();
  final medianUs = intervals[(intervals.length - 1) ~/ 2];
  final near = intervals.where(
    (interval) => (interval - medianUs).abs() * 2 <= refreshIntervalUs,
  );
  return (
    count: timesUs.length,
    medianUs: medianUs,
    steadyPercent: near.length * 100 ~/ intervals.length,
  );
}
