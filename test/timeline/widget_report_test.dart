import 'package:flox/src/timeline/widget_report.dart';
import 'package:flox/src/window.dart';
import 'package:test/test.dart';

import '../support/fake_app.dart';

Map<String, Object?> _event(String phase, String name, int ts, {int tid = 1}) =>
    {'ph': phase, 'name': name, 'ts': ts, 'tid': tid};

/// One slice and what lies inside it.
List<Map<String, Object?>> _slice(
  String name,
  int from,
  int to, [
  List<List<Map<String, Object?>>> inside = const [],
]) => [
  _event('B', name, from),
  for (final events in inside) ...events,
  _event('E', name, to),
];

/// Clock start is 1000. Two frames on the UI thread: the first builds,
/// lays out a list that builds one more child, and paints; the second only
/// paints. One draw on the raster thread.
final _events = [
  {
    'ph': 'M',
    'name': 'thread_name',
    'tid': 1,
    'args': {'name': '1.ui (1)'},
  },
  ..._slice('Frame', 1100, 3100, [
    _slice('BUILD', 1200, 1700, [
      _slice('Outer', 1210, 1690, [_slice('Slow', 1220, 1620)]),
    ]),
    _slice('LAYOUT (root)', 1800, 2400, [
      _slice('LAYOUT', 1800, 2400, [
        _slice('RenderList', 1810, 2390, [
          _slice('BUILD', 1900, 2300, [_slice('Slow', 1910, 2290)]),
        ]),
      ]),
    ]),
    _slice('PAINT (root)', 2500, 3000, [
      _slice('PAINT', 2500, 3000, [_slice('RenderList', 2510, 2700)]),
    ]),
  ]),
  ..._slice('Frame', 4000, 5000, [
    _slice('PAINT', 4100, 4500, [_slice('RenderList', 4110, 4300)]),
  ]),
  _event('B', 'Draw', 3200, tid: 2),
  _event('E', 'Draw', 3500, tid: 2),
];

void main() {
  test('ranks widgets and render objects by their own time', () {
    final report = widgetReport(events: _events, clockStartUs: 1000, top: 10);

    expect(report.rows, [
      {
        'phase': 'build',
        'name': 'Slow',
        'count': 2,
        'frames': 1,
        'self_us': 780,
        'total_us': 780,
        'max_us': 400,
      },
      {
        'phase': 'paint',
        'name': 'RenderList',
        'count': 2,
        'frames': 2,
        'self_us': 380,
        'total_us': 380,
        'max_us': 190,
      },
      // What the list built while it was laid out is not its own time.
      {
        'phase': 'layout',
        'name': 'RenderList',
        'count': 1,
        'frames': 1,
        'self_us': 180,
        'total_us': 580,
        'max_us': 580,
      },
      {
        'phase': 'build',
        'name': 'Outer',
        'count': 1,
        'frames': 1,
        'self_us': 80,
        'total_us': 480,
        'max_us': 480,
      },
    ]);
    expect(report.metrics, {
      'slice_count': 6,
      'frames_traced': 2,
      'slices_during_timeline_reads': 0,
      'self_us': {'build': 860, 'layout': 180, 'paint': 380},
      'covered_from_us': 100,
      'covered_to_us': 4000,
      'frames_without_events': 0,
    });
    expect(report.toJson(operation: 'report')['complete'], isTrue);
  });

  test('keeps the rows over the limit out and says how many there are', () {
    final report = widgetReport(events: _events, clockStartUs: 1000, top: 1);

    expect(report.rows.single['name'], 'Slow');
    final json = report.toJson(operation: 'report');
    expect(json['rows_observed'], 4);
    expect(json['rows_truncated'], isTrue);
  });

  test('a window counts the slices that began inside it', () {
    final report = widgetReport(
      events: _events,
      clockStartUs: 1000,
      top: 10,
      window: const Window(900, 2000),
    );

    // The second build and the first paint; the layout began before it.
    expect(
      [for (final row in report.rows) '${row['phase']} ${row['name']}'],
      ['build Slow', 'paint RenderList'],
    );
    expect(report.rows.first['self_us'], 380);
    expect(report.limitations, contains(contains('began inside the window')));
  });

  test('leaves out the slices open while the timeline was read', () {
    // In the 200 microseconds the read took, the longest silence is the
    // second Slow: the app stopped there, inside the list that built it.
    final report = widgetReport(
      events: _events,
      clockStartUs: 1000,
      top: 10,
      timelineReadSpans: const [Window(800, 1000)],
    );

    expect(
      {
        for (final row in report.rows)
          '${row['phase']} ${row['name']}': row['self_us'],
      },
      {'build Slow': 400, 'paint RenderList': 380, 'build Outer': 80},
    );
    expect(report.metrics['slices_during_timeline_reads'], 2);
    expect(report.limitations, contains(contains('read 1 times')));
  });

  test('does not pair events across a frame that left none', () {
    // The second frame lost its last events and the third all of them:
    // the paint that the second began never ends.
    final events = [
      ..._slice('Frame', 1100, 1900, [
        _slice('BUILD', 1200, 1300, [_slice('Slow', 1210, 1290)]),
      ]),
      _event('B', 'Frame', 2000),
      _event('B', 'PAINT', 2100),
      _event('B', 'RenderList', 2110),
      ..._slice('Frame', 9000, 9900, [
        _slice('PAINT', 9100, 9500, [_slice('RenderList', 9110, 9300)]),
      ]),
    ];
    final report = widgetReport(
      events: events,
      clockStartUs: 1000,
      top: 10,
      frames: [
        frame(1, startUs: 1100),
        frame(2, startUs: 2000),
        frame(3, startUs: 5000, buildUs: 500, rasterUs: 500),
        frame(4, startUs: 9000),
      ],
    );

    expect(
      {
        for (final row in report.rows)
          '${row['phase']} ${row['name']}': row['max_us'],
      },
      {'paint RenderList': 190, 'build Slow': 80},
    );
    expect(report.metrics['frames_traced'], 2);
    expect(report.metrics['frames_without_events'], 1);
  });

  test('is incomplete when a frame left no events', () {
    final report = widgetReport(
      events: _events,
      clockStartUs: 1000,
      top: 10,
      frames: [frame(1, startUs: 1100), frame(2, startUs: 9000)],
    );

    expect(report.metrics['frames_without_events'], 1);
    expect(report.toJson(operation: 'report')['complete'], isFalse);
    expect(report.limitations, contains(contains('gap in its timeline')));
  });

  test('says so when nothing was traced', () {
    final report = widgetReport(
      events: _slice('Frame', 1100, 2000, [_slice('BUILD', 1200, 1300)]),
      clockStartUs: 1000,
      top: 10,
    );

    expect(report.rows, isEmpty);
    expect(report.metrics['slice_count'], 0);
    expect(report.limitations.last, startsWith('The app traced no widget'));
  });
}
