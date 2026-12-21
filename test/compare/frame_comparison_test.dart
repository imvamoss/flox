import 'package:flox/src/compare/frame_comparison.dart';
import 'package:flox/src/frames/frame_report.dart';
import 'package:flox/src/output/envelope.dart';
import 'package:test/test.dart';

import '../support/fake_app.dart';

/// A run of [count] frames at 60 Hz that all build in [buildUs], except
/// [slow] of them, which take 20 ms and so miss the 16.7 ms budget.
Run _run(int buildUs, {int count = 100, int slow = 0, String name = 'run'}) =>
    Run.of(name, [
      for (var i = 0; i < count; i++)
        frame(i, buildUs: i < slow ? 20000 : buildUs),
    ], 60);

Map<String, Object?> _row(Evidence evidence, String metric) =>
    evidence.rows.singleWhere((row) => row['metric'] == metric);

void main() {
  test('a run carries the numbers of the frame report', () {
    final frames = [
      for (var i = 0; i < 50; i++) frame(i, buildUs: 1000 + i * 400),
    ];
    final report =
        frameReport(frames: frames, refreshRateHz: 60, top: 0).metrics;

    final run = Run.of('run', frames, 60);

    expect(run.frameCount, 50);
    expect(run['build_us.p90'], (report['build_us'] as Map)['p90']);
    expect(run['raster_us.p50'], (report['raster_us'] as Map)['p50']);
    expect(run['janky_frame_percent'], report['janky_frame_percent']);
  });

  test('a recording without frames cannot be compared', () {
    expect(
      () => Run.of('empty', const [], 60),
      throwsA(
        isA<Failure>().having(
          (failure) => failure.code,
          'code',
          FailureCode.invalidInput,
        ),
      ),
    );
  });

  test('improved when every candidate run beats every baseline run', () {
    final evidence = frameComparison(
      baseline: [_run(10000), _run(12000)],
      candidate: [_run(5000), _run(6000)],
    );

    expect(_row(evidence, 'build_us.p90'), {
      'metric': 'build_us.p90',
      'unit': 'us',
      'baseline': {
        'runs': [10000, 12000],
        'min': 10000,
        'median': 11000,
        'max': 12000,
      },
      'candidate': {
        'runs': [5000, 6000],
        'min': 5000,
        'median': 5500,
        'max': 6000,
      },
      'delta': -5500,
      'delta_percent': -50.0,
      'verdict': 'improved',
    });
    expect(evidence.metrics['improved'], [
      'build_us.p50',
      'build_us.p90',
      'build_us.p99',
    ]);
    expect(evidence.metrics['regressed'], isEmpty);
    // Raster time is identical on both sides.
    expect(_row(evidence, 'raster_us.p50')['verdict'], 'no_clear_change');
    expect(evidence.rows.map((row) => row['metric']), comparedMetrics);
  });

  test('regressed when every candidate run is worse', () {
    final evidence = frameComparison(
      baseline: [_run(5000), _run(6000)],
      candidate: [_run(6001), _run(9000)],
    );

    expect(_row(evidence, 'build_us.p50')['verdict'], 'regressed');
    expect(evidence.metrics['regressed'], contains('build_us.p50'));
  });

  test('overlapping runs are no clear change, whatever the medians say', () {
    final evidence = frameComparison(
      baseline: [_run(10000), _run(12000), _run(12500)],
      candidate: [_run(4000), _run(5000), _run(10000)],
    );

    final row = _row(evidence, 'build_us.p50');
    expect(row['delta'], -7000);
    expect(row['verdict'], 'no_clear_change');
  });

  test('one run on a side gives no verdict', () {
    final evidence = frameComparison(
      baseline: [_run(10000), _run(12000)],
      candidate: [_run(5000)],
    );

    expect(evidence.rows.map((row) => row['verdict']), everyElement('unknown'));
    expect(evidence.metrics['separation_by_chance_percent'], isNull);
    expect(
      evidence.limitations,
      contains(contains('every verdict is unknown')),
    );
  });

  test('says how often runs of one build separate by chance', () {
    final two = frameComparison(
      baseline: [_run(10000), _run(12000)],
      candidate: [_run(5000), _run(6000)],
    );
    final four = frameComparison(
      baseline: [
        for (final us in [9000, 10000, 11000, 12000]) _run(us),
      ],
      candidate: [
        for (final us in [4000, 5000, 6000, 7000]) _run(us),
      ],
    );

    // 2 of the 6 ways to split four runs in two pairs; 2 of 70 for eight.
    expect(two.metrics['separation_by_chance_percent'], 33.33);
    expect(two.limitations, contains(contains('about 33.33% of the time')));
    expect(four.metrics['separation_by_chance_percent'], 2.86);
    expect(four.limitations, isNot(contains(contains('by chance'))));
  });

  test('the janky share is compared in percentage points', () {
    final evidence = frameComparison(
      baseline: [_run(5000, slow: 50), _run(5000, slow: 40)],
      candidate: [_run(5000, slow: 20), _run(5000, slow: 15)],
    );

    final row = _row(evidence, 'janky_frame_percent');
    expect(row['unit'], 'percent');
    expect(row['baseline'], containsPair('median', 45.0));
    expect(row['candidate'], containsPair('median', 17.5));
    expect(row['delta'], -27.5);
    expect(row['delta_percent'], -61.1);
    expect(row['verdict'], 'improved');
  });

  test('a zero baseline has no relative change', () {
    final evidence = frameComparison(
      baseline: [_run(5000), _run(5000)],
      candidate: [_run(5000, slow: 10), _run(5000, slow: 20)],
    );

    final row = _row(evidence, 'janky_frame_percent');
    expect(row['delta'], 15.0);
    expect(row['delta_percent'], isNull);
    expect(row['verdict'], 'regressed');
  });

  test('warns when a run is too short for its p99 to mean much', () {
    final short = frameComparison(
      baseline: [_run(5000, count: 99), _run(5000)],
      candidate: [_run(5000), _run(5000)],
    );
    final long = frameComparison(
      baseline: [_run(5000), _run(5000)],
      candidate: [_run(5000), _run(5000)],
    );

    expect(short.limitations, contains(contains('shortest run has 99 frames')));
    expect(long.limitations, isNot(contains(contains('shortest run'))));
  });

  test('warns when one side rendered many more frames', () {
    final evidence = frameComparison(
      baseline: [_run(5000, count: 200), _run(5000, count: 220)],
      candidate: [_run(5000, count: 300), _run(5000, count: 330)],
    );

    expect(evidence.metrics['baseline_frame_counts'], [200, 220]);
    expect(evidence.metrics['candidate_frame_counts'], [300, 330]);
    expect(
      evidence.limitations,
      contains(contains('50% more frames than the baseline runs')),
    );
  });

  test('passes on what else differs between the recordings', () {
    final evidence = frameComparison(
      baseline: [_run(5000)],
      candidate: [_run(5000)],
      differences: ['The recordings differ in dart_version.'],
    );

    expect(evidence.limitations.last, 'The recordings differ in dart_version.');
  });
}
