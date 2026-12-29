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
      // The app never paused, so leaving out what follows a pause changes
      // nothing.
      'continuous': {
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
      },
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

  test('a smaller difference in frames counts when the sides separate', () {
    Evidence compare(List<int> baseline, List<int> candidate) =>
        frameComparison(
          baseline: [for (final count in baseline) _run(5000, count: count)],
          candidate: [for (final count in candidate) _run(5000, count: count)],
        );
    final fewer = contains(contains('fewer frames than the baseline runs'));

    expect(compare([340, 380], [300, 310]).limitations, fewer);
    // The same medians, but one candidate run reaches into the baseline.
    expect(compare([340, 380], [260, 350]).limitations, isNot(fewer));
    // Separate, but hardly different.
    expect(compare([340, 350], [320, 330]).limitations, isNot(fewer));
    // One run a side always separates.
    expect(compare([360], [305]).limitations, isNot(fewer));
  });

  group('when the device held one side back', () {
    Run held(int buildUs, int? limit, {int? status}) => Run.of(
      'run',
      [for (var i = 0; i < 100; i++) frame(i, buildUs: buildUs)],
      60,
      cpuLimitPercent: limit,
      thermalStatus: status,
    );
    String verdict(List<Run> baseline, List<Run> candidate) {
      final evidence = frameComparison(
        baseline: baseline,
        candidate: candidate,
      );
      final row = _row(evidence, 'build_us.p50');
      expect((row['continuous'] as Map)['verdict'], row['verdict']);
      expect(
        evidence.limitations.any(
          (text) => text.contains('The verdict is device_limited'),
        ),
        row['verdict'] == 'device_limited',
      );
      return row['verdict'] as String;
    }

    test('being slower there proves nothing', () {
      expect(
        verdict(
          [held(2000, 100), held(2100, 100)],
          [held(9000, 52), held(9500, 45)],
        ),
        'device_limited',
      );
      expect(
        verdict(
          [held(9000, 52), held(9500, 45)],
          [held(2000, 100), held(2100, 100)],
        ),
        'device_limited',
      );
    });

    test('being faster there does', () {
      expect(
        verdict(
          [held(9000, 100), held(9500, 100)],
          [held(2000, 45), held(2100, 45)],
        ),
        'improved',
      );
    });

    test('limits within a tenth of each other are the same', () {
      expect(
        verdict(
          [held(9000, 91), held(9500, 91)],
          [held(2000, 100), held(2100, 100)],
        ),
        'improved',
      );
    });

    test('two runs a side at the same limit are enough', () {
      // The baseline has two cool runs, and two more in which it was held
      // back.
      expect(
        verdict(
          [held(3000, 100), held(3200, 100), held(4700, 40), held(5100, 40)],
          [held(1200, 100), held(1300, 100), held(1200, 90), held(1250, 78)],
        ),
        'improved',
      );
      expect(
        verdict(
          [held(3000, 100), held(4600, 40), held(4700, 40), held(5100, 40)],
          [held(1200, 100), held(1300, 100), held(1200, 100), held(1250, 100)],
        ),
        'device_limited',
      );
    });

    test('goes by the thermal status when a limit is not known', () {
      expect(
        verdict(
          [held(2000, null, status: 0), held(2100, null, status: 0)],
          [held(9000, null, status: 1), held(9500, null, status: 1)],
        ),
        'device_limited',
      );
      expect(
        verdict(
          [held(2000, null, status: 1), held(2100, null, status: 1)],
          [held(9000, null, status: 1), held(9500, null, status: 1)],
        ),
        'regressed',
      );
      // Nothing known, nothing withheld.
      expect(
        verdict(
          [held(2000, null), held(2100, null)],
          [held(9000, null), held(9500, null)],
        ),
        'regressed',
      );
    });
  });

  group('when one side pauses more often', () {
    // 60 frames a run at 60 Hz. A frame takes [rasterUs], and twice that
    // when it ends a pause; [pauses] of them do, 100 ms after the last.
    Run paused(int rasterUs, {required int pauses, int count = 60}) {
      var startUs = 0;
      return Run.of(
        'run',
        [
          for (var i = 0; i < count; i++)
            frame(
              i,
              startUs:
                  startUs +=
                      i > 0 && i % (count ~/ (pauses + 1)) == 0
                          ? 100000
                          : 16667,
              rasterUs:
                  i > 0 && i % (count ~/ (pauses + 1)) == 0
                      ? rasterUs * 2
                      : rasterUs,
            ),
        ],
        60,
        recordedDurationUs: 2000000,
      );
    }

    test('says that a verdict comes from the pauses', () {
      final evidence = frameComparison(
        baseline: [paused(4000, pauses: 0), paused(4100, pauses: 0)],
        candidate: [paused(4000, pauses: 9), paused(4100, pauses: 9)],
      );

      final row = _row(evidence, 'raster_us.p90');
      expect(row['verdict'], 'regressed');
      expect(row['continuous'], containsPair('verdict', 'no_clear_change'));
      expect(evidence.metrics['regressed'], contains('raster_us.p90'));
      expect(evidence.metrics['baseline_after_pause_counts'], [0, 0]);
      // Each pause marks the frame that ends it and two within 50 ms.
      expect(evidence.metrics['candidate_after_pause_counts'], [27, 27]);
      expect(
        evidence.limitations,
        contains(
          allOf(
            contains(
              'raster_us.p90, raster_us.p99 from regressed to no_clear_change',
            ),
            contains('0% of the baseline frames and 45% of the candidate'),
          ),
        ),
      );
    });

    test('says nothing when the verdicts agree', () {
      final evidence = frameComparison(
        baseline: [paused(4000, pauses: 9), paused(4100, pauses: 9)],
        candidate: [paused(6000, pauses: 9), paused(6100, pauses: 9)],
      );

      final row = _row(evidence, 'raster_us.p90');
      expect(row['verdict'], 'regressed');
      expect(row['continuous'], containsPair('verdict', 'regressed'));
      expect(evidence.limitations.join(), isNot(contains('verdicts change')));
    });

    test('too few frames without a pause are not compared', () {
      final evidence = frameComparison(
        baseline: [paused(4000, pauses: 0), paused(4100, pauses: 0)],
        candidate: [paused(4000, pauses: 19), paused(4100, pauses: 0)],
      );

      expect(
        evidence.rows.map((row) => row['continuous']),
        everyElement(isNull),
      );
      expect(
        evidence.limitations,
        contains(startsWith('A run has 3 frames drawn without a pause')),
      );
    });

    test('gives the frames and the work of a second', () {
      final evidence = frameComparison(
        baseline: [paused(4000, pauses: 0), paused(5000, pauses: 0)],
        candidate: [paused(4000, pauses: 0, count: 50)],
      );

      final perSecond = evidence.metrics['per_second'] as Map<String, Object?>;
      expect(perSecond['frames'], {
        'baseline': {'min': 30.0, 'median': 30.0, 'max': 30.0},
        'candidate': {'min': 25.0, 'median': 25.0, 'max': 25.0},
      });
      expect(perSecond['raster_us'], {
        'baseline': {'min': 120000, 'median': 135000, 'max': 150000},
        'candidate': {'min': 100000, 'median': 100000, 'max': 100000},
      });
    });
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
