import 'dart:math' as math;

import '../frames/frame_timing.dart';
import '../output/envelope.dart';
import '../window.dart';
import 'slice_report.dart';

/// The part of a frame in which the framework named a widget or a render
/// object in the timeline.
enum WidgetPhase {
  build,
  layout,
  paint;

  /// The phase the framework's own slice [name] opens; null for any other
  /// slice.
  static WidgetPhase? of(String name) =>
      name == 'BUILD'
          ? build
          : name.startsWith('LAYOUT')
          ? layout
          : name.startsWith('PAINT')
          ? paint
          : null;
}

/// Totals what the framework traced of each widget it built and each
/// render object it laid out or painted, largest own time first.
///
/// The app writes those slices only while widget tracing is on
/// (`record --trace-widgets`). A slice belongs to the nearest phase it lies
/// inside: a list builds its children while it is laid out, and those are
/// builds. With [window], only slices that began inside it count.
///
/// The app stops for tens of milliseconds while it answers a read of its
/// timeline, in the middle of whatever it was doing. In each of
/// [timelineReadSpans], the longest time a thread wrote no event is taken
/// for that stop, and the slices open across it are left out, so that the
/// stop is not counted as a widget's time.
Evidence widgetReport({
  required List<Map<String, Object?>> events,
  required int clockStartUs,
  required int top,
  Window? window,
  List<FrameTiming> frames = const [],
  List<Window> timelineReadSpans = const [],
  List<InputRef> inputs = const [],
  Map<String, Object?> provenance = const {},
}) {
  final lost = framesWithoutEvents(events, frames);
  final slices = parseSlices(
    events,
    gapsUs: [for (final frame in lost) frame.startUs],
  );
  final coverage = timelineCoverage(
    slices: slices,
    framesWithoutEvents: lost,
    clockStartUs: clockStartUs,
    window: window,
  );

  final byId = {for (final slice in slices) slice.id: slice};
  final childrenUs = <int, int>{};
  for (final slice in slices) {
    if (slice.parent case final parent?) {
      childrenUs[parent] =
          (childrenUs[parent] ?? 0) + slice.endUs - slice.startUs;
    }
  }

  // The phase a slice lies in, and the outermost slice around it: the
  // frame. Slices are listed innermost first, so both are found by walking
  // outwards.
  final phases = <int, WidgetPhase?>{};
  WidgetPhase? phaseAround(Slice slice) {
    final parent = byId[slice.parent];
    if (parent == null) return null;
    if (phases.containsKey(parent.id)) return phases[parent.id];
    return phases[parent.id] =
        WidgetPhase.of(parent.name) ?? phaseAround(parent);
  }

  final roots = <int, int>{};
  int root(Slice slice) {
    final parent = byId[slice.parent];
    return roots[slice.id] ??= parent == null ? slice.id : root(parent);
  }

  final totals = <(WidgetPhase, String), _Total>{};
  final phaseSelfUs = {for (final phase in WidgetPhase.values) phase: 0};
  final framesTraced = <int>{};
  final stops = _stops(slices, timelineReadSpans, clockStartUs);
  var sliceCount = 0;
  var duringReads = 0;
  for (final slice in slices) {
    if (WidgetPhase.of(slice.name) != null) continue;
    final phase = phaseAround(slice);
    if (phase == null) continue;
    final startUs = slice.startUs - clockStartUs;
    if (stops.any(
      (stop) =>
          slice.thread == stop.thread &&
          slice.startUs <= stop.fromUs &&
          slice.endUs >= stop.toUs,
    )) {
      duringReads++;
      continue;
    }
    if (window != null &&
        (startUs < window.startUs || startUs >= window.endUs)) {
      continue;
    }
    sliceCount++;
    final durationUs = slice.endUs - slice.startUs;
    final selfUs = durationUs - (childrenUs[slice.id] ?? 0);
    final frame = root(slice);
    framesTraced.add(frame);
    phaseSelfUs[phase] = phaseSelfUs[phase]! + selfUs;
    final total = totals.putIfAbsent((phase, slice.name), _Total.new);
    total.count++;
    total.selfUs += selfUs;
    total.totalUs += durationUs;
    total.maxUs = math.max(total.maxUs, durationUs);
    total.frames.add(frame);
  }

  final ranked =
      totals.entries.toList()..sort((a, b) {
        final order = b.value.selfUs.compareTo(a.value.selfUs);
        if (order != 0) return order;
        final byPhase = a.key.$1.index.compareTo(b.key.$1.index);
        return byPhase != 0 ? byPhase : a.key.$2.compareTo(b.key.$2);
      });

  return Evidence(
    inputs: inputs,
    provenance: provenance,
    metrics: {
      'slice_count': sliceCount,
      'frames_traced': framesTraced.length,
      'slices_during_timeline_reads': duringReads,
      'self_us': {
        for (final phase in WidgetPhase.values) phase.name: phaseSelfUs[phase],
      },
      'covered_from_us': coverage.coveredFromUs,
      'covered_to_us': coverage.coveredToUs,
      'frames_without_events': coverage.framesWithoutEvents,
    },
    rows: [
      for (final MapEntry(:key, :value) in ranked.take(top))
        {
          'phase': key.$1.name,
          'name': key.$2,
          'count': value.count,
          'frames': value.frames.length,
          'self_us': value.selfUs,
          'total_us': value.totalUs,
          'max_us': value.maxUs,
        },
    ],
    rowsObserved: ranked.length,
    coverageComplete: coverage.framesWithoutEvents == 0,
    limitations: [
      'A name is the class of a widget (build) or of a render object '
          '(layout, paint), not one place in the code: every widget of '
          'that class is counted together.',
      'self_us leaves out the time of what was traced inside; total_us '
          'and max_us include it, so those nest and do not add up.',
      'Tracing every build, layout and paint takes the app time of its '
          'own, most of all in the smallest slices. Rank with these '
          'numbers; measure with a recording made without '
          '--trace-widgets.',
      'Only the UI thread is traced this way: a widget that is cheap here '
          'can still be costly to draw on the raster thread.',
      if (timelineReadSpans.isNotEmpty)
        'The timeline was read ${timelineReadSpans.length} times while '
            'recording, and the app stops for tens of milliseconds to '
            'answer each read. The slices open while it was stopped '
            '(slices_during_timeline_reads) are left out.',
      if (window != null)
        'Only slices that began inside the window are counted, whole.',
      ...coverage.limitations,
      if (sliceCount == 0)
        'The app traced no widget in this span. It may have been idle.',
    ],
  );
}

/// For each of [reads] and each thread, the longest time from one event to
/// the next that began while the read was being answered.
List<({String thread, int fromUs, int toUs})> _stops(
  List<Slice> slices,
  List<Window> reads,
  int clockStartUs,
) {
  if (reads.isEmpty) return const [];
  final times = <String, List<int>>{};
  for (final slice in slices) {
    times.putIfAbsent(slice.thread, () => [])
      ..add(slice.startUs)
      ..add(slice.endUs);
  }
  final stops = <({String thread, int fromUs, int toUs})>[];
  for (final MapEntry(key: thread, value: at) in times.entries) {
    at.sort();
    for (final read in reads) {
      final endUs = clockStartUs + read.endUs;
      ({String thread, int fromUs, int toUs})? longest;
      for (
        var i = lowerBound(at, clockStartUs + read.startUs);
        i + 1 < at.length && at[i] <= endUs;
        i++
      ) {
        if (longest == null ||
            at[i + 1] - at[i] > longest.toUs - longest.fromUs) {
          longest = (thread: thread, fromUs: at[i], toUs: at[i + 1]);
        }
      }
      if (longest != null) stops.add(longest);
    }
  }
  return stops;
}

final class _Total {
  var count = 0;
  var selfUs = 0;
  var totalUs = 0;
  var maxUs = 0;
  final frames = <int>{};
}
