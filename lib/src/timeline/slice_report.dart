import 'dart:math' as math;

import '../frames/frame_timing.dart';
import '../output/envelope.dart';
import '../window.dart';

/// A synchronous timeline event with a begin and an end, on one thread.
final class Slice {
  const Slice(
    this.name,
    this.thread,
    this.startUs,
    this.endUs, {
    this.id = 0,
    this.parent,
  });

  final String name;
  final String thread;
  final int startUs;
  final int endUs;

  /// Its number among the slices of one trace, in the order they began.
  final int id;

  /// The [id] of the slice it began inside, on the same thread; null for
  /// one that began inside none.
  final int? parent;
}

/// Pairs the begin and end events of a Chrome-format trace into slices.
///
/// A slice still open when the trace ends is closed at the last timestamp.
/// An end without a begin started before the trace and is dropped.
///
/// [gapsUs] are times at which events are known to be missing. A slice
/// open across one is dropped: its end may be among the missing events, and
/// pairing it with a later end would invent a slice as long as the gap.
List<Slice> parseSlices(
  List<Map<String, Object?>> events, {
  List<int> gapsUs = const [],
}) {
  final threadNames = <Object?, String>{};
  for (final event in events) {
    if (event['ph'] == 'M' && event['name'] == 'thread_name') {
      final name = (event['args'] as Map<String, Object?>?)?['name'];
      // The VM appends the thread id: "1.ui (542010716256)".
      if (name is String) {
        threadNames[event['tid']] = name.replaceFirst(RegExp(r' \(\d+\)$'), '');
      }
    }
  }
  String thread(Object? tid) => threadNames[tid] ?? 'thread $tid';

  // Events sharing a timestamp must keep their order, or a begin and its
  // end swap. List.sort is not stable, so the original index breaks ties.
  final indexed = [
    for (final (index, event) in events.indexed)
      if (event['ts'] is int && (event['ph'] == 'B' || event['ph'] == 'E'))
        (index, event),
  ]..sort((a, b) {
    final order = (a.$2['ts'] as int).compareTo(b.$2['ts'] as int);
    return order != 0 ? order : a.$1.compareTo(b.$1);
  });
  final timed = [for (final (_, event) in indexed) event];
  final open = <Object?, List<(int, Map<String, Object?>)>>{};
  final slices = <Slice>[];
  var begun = 0;
  Slice close(List<(int, Map<String, Object?>)> stack, int endUs) {
    final (id, begin) = stack.removeLast();
    return Slice(
      begin['name'] as String,
      thread(begin['tid']),
      begin['ts'] as int,
      endUs,
      id: id,
      parent: stack.lastOrNull?.$1,
    );
  }

  final gaps = [...gapsUs]..sort();
  var gap = 0;
  for (final event in timed) {
    if (gap < gaps.length && event['ts'] as int >= gaps[gap]) {
      open.clear();
      while (gap < gaps.length && event['ts'] as int >= gaps[gap]) {
        gap++;
      }
    }
    final stack = open.putIfAbsent(event['tid'], () => []);
    if (event['ph'] == 'B') {
      stack.add((begun++, event));
      continue;
    }
    // An end closes the nearest begin of its name. Begins above that one
    // lost their own ends; an end with no such begin lost its begin.
    final name = event['name'];
    final match =
        name is String
            ? stack.lastIndexWhere((open) => open.$2['name'] == name)
            : stack.length - 1;
    if (match < 0) continue;
    stack.length = match + 1;
    slices.add(close(stack, event['ts'] as int));
  }
  if (timed.isNotEmpty) {
    final lastUs = timed.last['ts'] as int;
    for (final stack in open.values) {
      // Innermost first, as slices that did end are listed.
      while (stack.isNotEmpty) {
        slices.add(close(stack, lastUs));
      }
    }
  }
  return slices;
}

/// The slices of a recording of [frames], with none that spans a stretch
/// whose events were lost.
List<Slice> recordedSlices(
  List<Map<String, Object?>> events,
  List<FrameTiming> frames,
) => parseSlices(
  events,
  gapsUs: [
    for (final frame in framesWithoutEvents(events, frames)) frame.startUs,
  ],
);

/// The [frames] that left no event in the trace. Every frame leaves some,
/// within a millisecond of its start, so these are the ones whose events
/// the app overwrote in its ring buffer before they were read.
List<FrameTiming> framesWithoutEvents(
  List<Map<String, Object?>> events,
  List<FrameTiming> frames,
) {
  final eventTimes = [
    for (final event in events)
      if (event['ph'] != 'M' && event['ts'] is int) event['ts'] as int,
  ]..sort();
  bool hasEvents(FrameTiming frame) {
    final index = lowerBound(eventTimes, frame.startUs - 1000);
    return index < eventTimes.length &&
        eventTimes[index] <= frame.startUs + frame.elapsedUs + 1000;
  }

  return [
    for (final frame in frames)
      if (!hasEvents(frame)) frame,
  ];
}

/// How much of a recording its timeline events cover.
typedef TimelineCoverage =
    ({
      int? coveredFromUs,
      int? coveredToUs,
      int framesWithoutEvents,
      List<String> limitations,
    });

/// Where the events of [slices] begin and end, counted from [clockStartUs],
/// and what [framesWithoutEvents] say was lost. With [window], only frames
/// inside it count.
TimelineCoverage timelineCoverage({
  required List<Slice> slices,
  required List<FrameTiming> framesWithoutEvents,
  required int clockStartUs,
  Window? window,
}) {
  final firstUs =
      slices.isEmpty ? null : slices.map((s) => s.startUs).reduce(math.min);
  final lastUs =
      slices.isEmpty ? null : slices.map((s) => s.endUs).reduce(math.max);
  bool inWindow(FrameTiming frame) =>
      window == null ||
      (frame.startUs - clockStartUs >= window.startUs &&
          frame.startUs - clockStartUs < window.endUs);
  // Before the first event, the start of the recording was lost; after
  // it, the buffer overflowed between two reads.
  final lost = firstUs == null ? const <FrameTiming>[] : framesWithoutEvents;
  final lostStart = lost.any((frame) => frame.startUs < firstUs! - 1000);
  final lostLater = [
    for (final frame in lost)
      if (frame.startUs >= firstUs! - 1000) frame,
  ];
  return (
    coveredFromUs: firstUs == null ? null : firstUs - clockStartUs,
    coveredToUs: lastUs == null ? null : lastUs - clockStartUs,
    framesWithoutEvents: lost.where(inWindow).length,
    limitations: [
      'The VM keeps timeline events in a fixed-size buffer and overwrites '
          'the oldest. covered_from_us is where this recording\'s events '
          'begin.',
      if (lostStart)
        'This recording lost its earliest timeline events: frames were '
            'rendered before covered_from_us. Record a shorter span to '
            'cover them.',
      if (lostLater.isNotEmpty)
        'This recording has a gap in its timeline events: '
            '${lostLater.length} frames between '
            '${lostLater.first.startUs - clockStartUs} and '
            '${lostLater.last.startUs - clockStartUs} microseconds have '
            'none. The app overwrote them before they were read.',
    ],
  );
}

/// Totals the slices of a trace by thread and name, largest total first.
///
/// With [window], only slices overlapping it count, and their durations are
/// clipped to it. [frames] are the frames the recording saw: every frame
/// leaves events in the trace, so one without any shows where the app
/// overwrote its events before they were read.
Evidence sliceReport({
  required List<Map<String, Object?>> events,
  required int clockStartUs,
  required int top,
  Window? window,
  List<FrameTiming> frames = const [],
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

  final totals = <(String, String), ({int count, int totalUs, int maxUs})>{};
  var sliceCount = 0;
  for (final slice in slices) {
    var startUs = slice.startUs - clockStartUs;
    var endUs = slice.endUs - clockStartUs;
    if (window != null) {
      if (endUs <= window.startUs || startUs >= window.endUs) continue;
      startUs = math.max(startUs, window.startUs);
      endUs = math.min(endUs, window.endUs);
    }
    sliceCount++;
    final durationUs = endUs - startUs;
    totals.update(
      (slice.thread, slice.name),
      (total) => (
        count: total.count + 1,
        totalUs: total.totalUs + durationUs,
        maxUs: math.max(total.maxUs, durationUs),
      ),
      ifAbsent: () => (count: 1, totalUs: durationUs, maxUs: durationUs),
    );
  }

  final ranked =
      totals.entries.toList()..sort((a, b) {
        final order = b.value.totalUs.compareTo(a.value.totalUs);
        if (order != 0) return order;
        final byThread = a.key.$1.compareTo(b.key.$1);
        return byThread != 0 ? byThread : a.key.$2.compareTo(b.key.$2);
      });

  return Evidence(
    inputs: inputs,
    provenance: provenance,
    metrics: {
      'slice_count': sliceCount,
      'covered_from_us': coverage.coveredFromUs,
      'covered_to_us': coverage.coveredToUs,
      'frames_without_events': coverage.framesWithoutEvents,
    },
    rows: [
      for (final MapEntry(:key, :value) in ranked.take(top))
        {
          'thread': key.$1,
          'name': key.$2,
          'count': value.count,
          'total_us': value.totalUs,
          'max_us': value.maxUs,
        },
    ],
    rowsObserved: ranked.length,
    coverageComplete: coverage.framesWithoutEvents == 0,
    limitations: [
      'Slices nest, so a row includes the time of the slices inside it and '
          'rows do not add up.',
      if (window != null)
        'Durations are clipped to the window; a slice that crosses its edge '
            'counts only the part inside.',
      ...coverage.limitations,
      if (slices.isEmpty) 'There are no timeline slices in this recording.',
    ],
  );
}

/// The index of the first element of sorted [values] that is at least
/// [target].
int lowerBound(List<int> values, int target) {
  var low = 0;
  var high = values.length;
  while (low < high) {
    final middle = (low + high) >> 1;
    if (values[middle] < target) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  return low;
}
