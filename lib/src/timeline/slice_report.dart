import 'dart:math' as math;

import '../frames/frame_timing.dart';
import '../output/envelope.dart';
import '../window.dart';

/// A synchronous timeline event with a begin and an end, on one thread.
final class Slice {
  const Slice(this.name, this.thread, this.startUs, this.endUs);

  final String name;
  final String thread;
  final int startUs;
  final int endUs;
}

/// Pairs the begin and end events of a Chrome-format trace into slices.
///
/// A slice still open when the trace ends is closed at the last timestamp.
/// An end without a begin started before the trace and is dropped.
List<Slice> parseSlices(List<Map<String, Object?>> events) {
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
  final open = <Object?, List<Map<String, Object?>>>{};
  final slices = <Slice>[];
  for (final event in timed) {
    final stack = open.putIfAbsent(event['tid'], () => []);
    if (event['ph'] == 'B') {
      stack.add(event);
    } else if (stack.isNotEmpty) {
      final begin = stack.removeLast();
      slices.add(
        Slice(
          begin['name'] as String,
          thread(begin['tid']),
          begin['ts'] as int,
          event['ts'] as int,
        ),
      );
    }
  }
  if (timed.isNotEmpty) {
    final lastUs = timed.last['ts'] as int;
    for (final stack in open.values) {
      for (final begin in stack) {
        slices.add(
          Slice(
            begin['name'] as String,
            thread(begin['tid']),
            begin['ts'] as int,
            lastUs,
          ),
        );
      }
    }
  }
  return slices;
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
  final slices = parseSlices(events);
  final firstUs =
      slices.isEmpty ? null : slices.map((s) => s.startUs).reduce(math.min);
  final lastUs =
      slices.isEmpty ? null : slices.map((s) => s.endUs).reduce(math.max);
  final coveredFromUs = firstUs == null ? null : firstUs - clockStartUs;
  // A frame's own events begin within a millisecond of its start. One with
  // no event from there to its end was overwritten in the ring buffer:
  // before the first event, the start of the recording was lost; after it,
  // the buffer overflowed between two reads.
  final eventTimes = [
    for (final event in events)
      if (event['ph'] != 'M' && event['ts'] is int) event['ts'] as int,
  ]..sort();
  bool hasEvents(FrameTiming frame) {
    final index = lowerBound(eventTimes, frame.startUs - 1000);
    return index < eventTimes.length &&
        eventTimes[index] <= frame.startUs + frame.elapsedUs + 1000;
  }

  bool inWindow(FrameTiming frame) =>
      window == null ||
      (frame.startUs - clockStartUs >= window.startUs &&
          frame.startUs - clockStartUs < window.endUs);
  final lost =
      firstUs == null
          ? const <FrameTiming>[]
          : [
            for (final frame in frames)
              if (!hasEvents(frame)) frame,
          ];
  final lostStart = lost.any((frame) => frame.startUs < firstUs! - 1000);
  final lostLater = [
    for (final frame in lost)
      if (frame.startUs >= firstUs! - 1000) frame,
  ];
  final lostInWindow = lost.where(inWindow).length;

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
      'covered_from_us': coveredFromUs,
      'covered_to_us': lastUs == null ? null : lastUs - clockStartUs,
      'frames_without_events': lostInWindow,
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
    coverageComplete: lostInWindow == 0,
    limitations: [
      'Slices nest, so a row includes the time of the slices inside it and '
          'rows do not add up.',
      if (window != null)
        'Durations are clipped to the window; a slice that crosses its edge '
            'counts only the part inside.',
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
