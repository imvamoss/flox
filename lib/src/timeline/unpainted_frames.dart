import '../frames/frame_timing.dart';
import 'slice_report.dart';

/// The frames that built no widget and painted nothing, among those whose
/// work the timeline shows.
typedef UnpaintedFrames =
    ({
      List<FrameTiming> frames,

      /// How many frames the timeline shows the work of, and what they took
      /// on the raster thread.
      int observedCount,
      int observedRasterUs,

      /// The most of them that came one right after another.
      int longestRun,

      /// When each frame began that did paint, right after one that did not.
      List<int> repaintsUs,
    });

/// The time layout and paint may take together in a frame that lays out and
/// paints nothing: walking two empty lists of what is dirty.
///
/// Measured on a Pixel 8, one kind of animation at a time: 9 in 10 frames
/// that changed nothing stayed below this, and of 312 frames of a scrolling
/// list, which builds little and paints in 30 to 45 µs, none did. Nor did
/// any of 330 frames of a small custom painter.
const unpaintedLimitUs = 30;

/// The unpainted ones among [frames], from the [slices] of their recording.
///
/// The raster thread draws such a frame like any other, though it can show
/// nothing new but a layer that moved or faded: that takes no paint, and
/// the timeline does not tell it from a frame in which nothing changed.
///
/// Null when the slices show the paint phase of no frame.
UnpaintedFrames? unpaintedFrames(List<Slice> slices, List<FrameTiming> frames) {
  List<Slice> named(String name) => [
    for (final slice in slices)
      if (slice.name == name) slice,
  ]..sort((a, b) => a.startUs.compareTo(b.startUs));
  Iterable<Slice> during(FrameTiming frame, _Phase phase) => phase.slices
      .skip(lowerBound(phase.starts, frame.startUs))
      .takeWhile((slice) => slice.startUs <= frame.startUs + frame.buildUs);
  int timeIn(Iterable<Slice> slices) =>
      slices.fold(0, (sum, slice) => sum + slice.endUs - slice.startUs);

  final build = _Phase(named('BUILD'));
  final layout = _Phase(named('LAYOUT'));
  final paint = _Phase(named('PAINT'));

  final unpainted = <FrameTiming>[];
  final repaintsUs = <int>[];
  var observedCount = 0;
  var observedRasterUs = 0;
  var run = 0;
  var longestRun = 0;
  for (final frame in [...frames]
    ..sort((a, b) => a.startUs.compareTo(b.startUs))) {
    final painted = during(frame, paint);
    // Every frame has a paint phase, so this one's events were lost.
    if (painted.isEmpty) {
      run = 0;
      continue;
    }
    observedCount++;
    observedRasterUs += frame.rasterUs;
    if (during(frame, build).isEmpty &&
        timeIn(during(frame, layout)) + timeIn(painted) < unpaintedLimitUs) {
      unpainted.add(frame);
      run++;
      if (run > longestRun) longestRun = run;
    } else {
      if (run > 0) repaintsUs.add(frame.startUs);
      run = 0;
    }
  }
  if (observedCount == 0) return null;
  return (
    frames: unpainted,
    observedCount: observedCount,
    observedRasterUs: observedRasterUs,
    longestRun: longestRun,
    repaintsUs: repaintsUs,
  );
}

/// The slices of one phase in the order they began.
final class _Phase {
  _Phase(this.slices) : starts = [for (final slice in slices) slice.startUs];

  final List<Slice> slices;
  final List<int> starts;
}
