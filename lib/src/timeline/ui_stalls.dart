import '../frames/frame_timing.dart';
import 'slice_report.dart';

/// A stretch in which the UI thread stayed inside one piece of work that
/// the engine traces, an input event or a platform message for instance,
/// without beginning a frame.
typedef UiStall = ({String name, int startUs, int durationUs});

/// The shortest stretch that counts. Well above the tens of milliseconds
/// for which a read of the timeline stops the UI thread.
const uiStallThresholdUs = 250000;

/// The slices in which the framework builds a frame: where they are, the
/// UI thread is.
const _frameSlices = {'Animator::BeginFrame', 'Frame', 'BUILD'};

/// The stalls of the UI thread in [events], longest first.
///
/// Null when the events do not show which thread is the UI thread, so
/// that nothing can be said. A slice in which one of [frames] began is the
/// work of that frame, which the frame's own timings cover.
List<UiStall>? uiStalls(
  List<Map<String, Object?>> events,
  List<FrameTiming> frames,
) {
  final slices = parseSlices(
    events,
    gapsUs: [
      for (final frame in framesWithoutEvents(events, frames)) frame.startUs,
    ],
  );
  final uiThread =
      slices
          .where((slice) => _frameSlices.contains(slice.name))
          .map((slice) => slice.thread)
          .firstOrNull ??
      slices
          .map((slice) => slice.thread)
          .where((thread) => thread.endsWith('.ui'))
          .firstOrNull;
  if (uiThread == null) return null;

  final frameStarts = [for (final frame in frames) frame.startUs]..sort();
  bool beginsFrame(Slice slice) {
    final next = lowerBound(frameStarts, slice.startUs);
    return next < frameStarts.length && frameStarts[next] <= slice.endUs;
  }

  return [
    for (final slice in slices)
      if (slice.thread == uiThread &&
          slice.parent == null &&
          slice.endUs - slice.startUs >= uiStallThresholdUs &&
          !beginsFrame(slice))
        (
          name: slice.name,
          startUs: slice.startUs,
          durationUs: slice.endUs - slice.startUs,
        ),
  ]..sort((a, b) {
    final byDuration = b.durationUs.compareTo(a.durationUs);
    return byDuration != 0 ? byDuration : a.startUs.compareTo(b.startUs);
  });
}
