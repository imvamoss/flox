import 'package:flox/src/frames/frame_timing.dart';
import 'package:flox/src/output/envelope.dart';
import 'package:flox/src/timeline/slice_report.dart';
import 'package:flox/src/window.dart';
import 'package:test/test.dart';

import '../support/fake_app.dart';

Map<String, Object?> _event(String phase, String name, int ts, {int tid = 1}) =>
    {'ph': phase, 'name': name, 'ts': ts, 'tid': tid};

Map<String, Object?> _threadName(int tid, String name) => {
  'ph': 'M',
  'name': 'thread_name',
  'tid': tid,
  'args': {'name': name},
};

/// Clock start is 1000. One frame on the UI thread, one draw on the raster.
final _events = [
  _threadName(1, '1.ui (1)'),
  _threadName(2, '1.raster (2)'),
  _event('B', 'Frame', 1100),
  _event('B', 'BUILD', 1200),
  _event('E', 'BUILD', 1700),
  _event('B', 'BUILD', 1750),
  _event('E', 'BUILD', 1800),
  _event('E', 'Frame', 2100),
  _event('B', 'Draw', 2200, tid: 2),
  _event('E', 'Draw', 2500, tid: 2),
];

void main() {
  group('parseSlices', () {
    test('pairs begins with ends per thread and names the threads', () {
      final slices = parseSlices(_events);

      expect(
        slices.map((s) => '${s.thread}/${s.name} ${s.startUs}-${s.endUs}'),
        unorderedEquals([
          '1.ui/BUILD 1200-1700',
          '1.ui/BUILD 1750-1800',
          '1.ui/Frame 1100-2100',
          '1.raster/Draw 2200-2500',
        ]),
      );
    });

    test('an end closes the begin of its name', () {
      // The end of "lost" never arrived.
      final slices = parseSlices([
        _event('B', 'outer', 100),
        _event('B', 'lost', 200),
        _event('E', 'outer', 500),
        _event('E', 'unbegun', 600),
      ]);

      expect(slices.map((s) => '${s.name} ${s.startUs}-${s.endUs}'), [
        'outer 100-500',
      ]);
    });

    test('drops the slices open across a gap', () {
      final slices = parseSlices(
        [
          _event('B', 'outer', 100),
          _event('B', 'inner', 200),
          _event('E', 'inner', 300),
          // Events were lost from 1000 on; what follows is another frame.
          _event('B', 'outer', 5000),
          _event('E', 'outer', 5400),
        ],
        gapsUs: [1000],
      );

      expect(slices.map((s) => '${s.name} ${s.startUs}-${s.endUs}'), [
        'inner 200-300',
        'outer 5000-5400',
      ]);
    });

    test('says which slice each one began inside', () {
      final slices = parseSlices(_events);
      final byId = {for (final slice in slices) slice.id: slice};

      expect(
        {
          for (final slice in slices)
            '${slice.name} ${slice.startUs}': byId[slice.parent]?.name,
        },
        {
          'BUILD 1200': 'Frame',
          'BUILD 1750': 'Frame',
          'Frame 1100': null,
          'Draw 2200': null,
        },
      );
    });

    test('keeps the order of events that share a timestamp', () {
      // Sorted by timestamp alone, the second pair could be read as an end
      // before its begin. Enough events to make an unstable sort reorder.
      final events = [
        for (var i = 0; i < 200; i++) ...[
          _event('B', 'outer', 5000),
          _event('B', 'inner', 5000),
          _event('E', 'inner', 5000),
          _event('E', 'outer', 5000),
        ],
      ];

      final slices = parseSlices(events);

      expect(slices, hasLength(400));
      expect(slices.where((s) => s.name == 'inner'), hasLength(200));
    });

    test('closes a slice left open at the last timestamp', () {
      final slices = parseSlices([
        _event('B', 'Draw', 100),
        _event('B', 'other', 150, tid: 2),
        _event('E', 'other', 400, tid: 2),
      ]);

      final draw = slices.singleWhere((s) => s.name == 'Draw');
      expect(draw.endUs, 400);
    });

    test('drops an end whose begin predates the trace', () {
      final slices = parseSlices([
        _event('E', 'Frame', 100),
        _event('B', 'BUILD', 200),
        _event('E', 'BUILD', 300),
      ]);

      expect(slices.single.name, 'BUILD');
    });

    test('falls back to the thread id when the thread has no name', () {
      final slices = parseSlices([
        _event('B', 'work', 1, tid: 9),
        _event('E', 'work', 2, tid: 9),
      ]);

      expect(slices.single.thread, 'thread 9');
    });
  });

  group('sliceReport', () {
    // With a short frame that began at [firstFrameStartUs] on the VM clock.
    Evidence report({Window? window, int? firstFrameStartUs, int top = 10}) =>
        sliceReport(
          events: _events,
          clockStartUs: 1000,
          top: top,
          window: window,
          frames: [
            if (firstFrameStartUs != null)
              FrameTiming(
                number: 1,
                startUs: firstFrameStartUs,
                elapsedUs: 20,
                buildUs: 10,
                rasterUs: 10,
                vsyncOverheadUs: 0,
              ),
          ],
        );

    test('totals slices by thread and name, largest first', () {
      final evidence = report();

      expect(evidence.metrics, {
        'slice_count': 4,
        'covered_from_us': 100,
        'covered_to_us': 1500,
        'frames_without_events': 0,
      });
      expect(evidence.rows, [
        {
          'thread': '1.ui',
          'name': 'Frame',
          'count': 1,
          'total_us': 1000,
          'max_us': 1000,
        },
        {
          'thread': '1.ui',
          'name': 'BUILD',
          'count': 2,
          'total_us': 550,
          'max_us': 500,
        },
        {
          'thread': '1.raster',
          'name': 'Draw',
          'count': 1,
          'total_us': 300,
          'max_us': 300,
        },
      ]);
      expect(evidence.complete, isTrue);
    });

    test('--window keeps overlapping slices and clips them', () {
      // 600..780 from the clock start: the tail of the first BUILD, the
      // start of the second, and the middle of Frame.
      final evidence = report(window: const Window(600, 780));

      expect(evidence.metrics['slice_count'], 3);
      expect(evidence.rows, [
        {
          'thread': '1.ui',
          'name': 'Frame',
          'count': 1,
          'total_us': 180,
          'max_us': 180,
        },
        {
          'thread': '1.ui',
          'name': 'BUILD',
          'count': 2,
          'total_us': 130,
          'max_us': 100,
        },
      ]);
    });

    test('a frame before the first event means the start was lost', () {
      final evidence = report(firstFrameStartUs: 20);

      expect(evidence.complete, isFalse);
      expect(evidence.limitations, contains(contains('lost its earliest')));
    });

    test('a window after the lost start is still complete', () {
      final evidence = report(
        firstFrameStartUs: 20,
        window: const Window(200, 900),
      );

      expect(evidence.complete, isTrue);
    });

    test('a frame within a millisecond of the first event loses nothing', () {
      expect(report(firstFrameStartUs: 1090).complete, isTrue);
    });

    test('a frame without events after the first one is a gap', () {
      Evidence gap({Window? window}) => sliceReport(
        events: _events,
        clockStartUs: 1000,
        top: 10,
        window: window,
        frames: [
          frame(1, startUs: 1100),
          frame(2, startUs: 500000, buildUs: 10, rasterUs: 10),
          frame(3, startUs: 600000, buildUs: 10, rasterUs: 10),
        ],
      );

      final evidence = gap();
      expect(evidence.complete, isFalse);
      expect(evidence.metrics['frames_without_events'], 2);
      expect(
        evidence.limitations,
        contains(contains('2 frames between 499000 and 599000')),
      );
      expect(evidence.limitations, isNot(contains(contains('earliest'))));

      expect(gap(window: const Window(0, 2000)).complete, isTrue);
      final inside = gap(window: const Window(0, 550000));
      expect(inside.complete, isFalse);
      expect(inside.metrics['frames_without_events'], 1);
    });

    test('no events gives an empty report and a limitation', () {
      final evidence = sliceReport(events: [], clockStartUs: 1000, top: 10);

      expect(evidence.rows, isEmpty);
      expect(evidence.metrics['covered_from_us'], isNull);
      expect(evidence.limitations, contains(contains('no timeline slices')));
    });
  });

  group('Window.parse', () {
    test('reads start and end', () {
      final window = Window.parse('100, 250');

      expect((window.startUs, window.endUs), (100, 250));
      expect(window.contains(100), isTrue);
      expect(window.contains(250), isFalse);
    });

    test('rejects anything else', () {
      for (final text in ['', '5', '5,2', '5,5', '-1,4', 'a,b', '1,2,3']) {
        expect(() => Window.parse(text), throwsA(isA<Failure>()), reason: text);
      }
    });
  });
}
