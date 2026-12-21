import 'package:flox/src/frames/frame_report.dart';
import 'package:flox/src/frames/runs_report.dart';
import 'package:test/test.dart';

import '../support/fake_app.dart';

void main() {
  RecordedRun run(String name, List<int> buildsUs) => (
    recording: name,
    scenarioElapsedUs: 1000,
    metrics:
        frameReport(
          frames: [
            for (final (index, buildUs) in buildsUs.indexed)
              frame(index, startUs: index * 20000, buildUs: buildUs),
          ],
          refreshRateHz: 60,
          top: 0,
        ).metrics,
  );

  test('gives the spread of every metric across the runs', () {
    final evidence = runsReport(
      runs: [
        run('a', [1000, 1000, 20000, 20000]),
        run('b', [3000, 3000, 3000]),
        run('c', [2000, 2000]),
        run('d', [4000]),
      ],
      top: 10,
    );

    expect(evidence.metrics['runs'], 4);
    expect(evidence.metrics['frame_count'], {'min': 1, 'median': 3, 'max': 4});
    expect((evidence.metrics['build_us'] as Map<String, Object?>)['p50'], {
      'min': 1000,
      'median': 2500,
      'max': 4000,
    });
    expect(evidence.metrics['janky_frame_percent'], {
      'min': 0,
      'median': 0,
      'max': 50,
    });
    expect(evidence.rows.map((row) => row['run']), [1, 2, 3, 4]);
    expect(evidence.complete, isTrue);
  });

  test('counts the runs that drew nothing and leaves them out', () {
    final evidence = runsReport(
      runs: [
        run('a', [1000]),
        run('b', []),
      ],
      top: 1,
    );

    expect(evidence.metrics['frame_count'], {'min': 0, 'median': 1, 'max': 1});
    expect(evidence.metrics['janky_frame_percent'], {
      'min': 0,
      'median': 0,
      'max': 0,
    });
    expect(evidence.rows, hasLength(1));
    expect(evidence.rowsTruncated, isTrue);
    expect(
      evidence.limitations,
      contains(contains('1 of the 2 runs rendered no frame')),
    );
  });
}
