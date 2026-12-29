import 'package:flox/src/device/device_capture.dart';
import 'package:flox/src/frames/frame_report.dart';
import 'package:flox/src/frames/runs_report.dart';
import 'package:test/test.dart';

import '../support/fake_app.dart';

void main() {
  RecordedRun run(String name, List<int> buildsUs, {DeviceCapture? device}) => (
    recording: name,
    scenarioElapsedUs: 1000,
    device: device,
    coolDown: null,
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

  test('has the share of frames that painted nothing when it is known', () {
    final known = run('a', [1000]);
    known.metrics['unpainted_frames'] = {'frame_percent': 45.3};

    final rows =
        runsReport(
          runs: [
            known,
            run('b', [1000]),
          ],
          top: 10,
        ).rows;

    expect(rows.first['unpainted_frame_percent'], 45.3);
    expect(rows.last, isNot(contains('unpainted_frame_percent')));
  });

  group('runs that got slower one after another', () {
    DeviceCapture device(
      int status,
      double skin, {
      List<int> cpuLimit = const [100, 100],
    }) => DeviceCapture(
      thermalStart: ThermalState(
        status: status,
        skinCelsius: skin,
        batteryCelsius: 30,
        cpuLimitPercent: cpuLimit,
      ),
      thermalEnd: ThermalState(
        status: status,
        skinCelsius: skin + 0.5,
        batteryCelsius: 30.1,
        cpuLimitPercent: cpuLimit,
      ),
    );

    test('are reported as drift, with how the device changed', () {
      final evidence = runsReport(
        runs: [
          run('a', [1000], device: device(0, 30)),
          run('b', [2000], device: device(0, 31)),
          run('c', [3000], device: device(1, 32, cpuLimit: [100, 60])),
          run('d', [4000], device: device(1, 33, cpuLimit: [85, 55])),
        ],
        top: 10,
      );

      expect(evidence.metrics['drift'], {
        'build_us.p50': {
          'first': 1000,
          'last': 4000,
          'change_percent': 300,
          'direction': 'slower',
          'by_chance_percent': 8.33,
        },
        // Every run rastered alike.
        'raster_us.p50': {
          'first': 3000,
          'last': 3000,
          'change_percent': 0,
          'direction': 'none',
          'by_chance_percent': 100,
        },
      });
      expect(evidence.metrics['thermal'], {
        'status': {'first': 0, 'last': 1},
        'skin_c': {'first': 30, 'last': 33.5},
        'battery_c': {'first': 30, 'last': 30.1},
        'cpu_limit_percent': 55,
      });
      expect(
        [
          for (final row in evidence.rows)
            (row['thermal_status'], row['skin_c'], row['cpu_limit_percent']),
        ],
        [(0, 30.5, 100), (0, 31.5, 100), (1, 32.5, 60), (1, 33.5, 55)],
      );

      expect(
        evidence.limitations,
        containsAll([
          allOf(
            startsWith(
              'From run to run, build_us.p50 rose from 1000 to 4000 (as '
              'steadily as chance orders runs 8.33% of the time).',
            ),
            contains('the thermal status went from 0 to 1'),
            contains('the skin temperature went from 30.0 to 33.5 °C'),
            contains('as little as 55% of their top frequency'),
          ),
          contains('no more than 55% of their top frequency'),
        ]),
      );
      expect(evidence.limitations.join(), isNot(contains('raster_us.p50 r')));
    });

    test('are named without the device when it was not read', () {
      final evidence = runsReport(
        runs: [
          for (final (index, buildUs) in [4000, 3000, 2000, 1000].indexed)
            run('$index', [buildUs]),
        ],
        top: 10,
      );

      expect(evidence.metrics, isNot(contains('thermal')));
      expect(evidence.rows.first, isNot(contains('skin_c')));
      expect(
        evidence.limitations,
        contains(
          startsWith('From run to run, build_us.p50 fell from 4000 to 1000'),
        ),
      );
      expect(evidence.limitations.join(), isNot(contains('thermal status')));
    });

    test('a steady order of runs that hardly differ is not drift', () {
      final evidence = runsReport(
        runs: [
          for (final (index, buildUs) in [5000, 5100, 5200, 5300].indexed)
            run('$index', [buildUs], device: device(0, 30)),
        ],
        top: 10,
      );

      expect(
        (evidence.metrics['drift'] as Map<String, Object?>)['build_us.p50'],
        allOf(
          containsPair('by_chance_percent', 8.33),
          containsPair('change_percent', 6),
          // In order, but too close together to call slower.
          containsPair('direction', 'none'),
        ),
      );
      expect(evidence.limitations.join(), isNot(contains('From run to run')));
    });

    test('runs in no order, or too few to have one, are not drift', () {
      final mixed = runsReport(
        runs: [
          for (final (index, buildUs) in [1000, 4000, 2000, 3000].indexed)
            run('$index', [buildUs]),
        ],
        top: 10,
      );
      expect(mixed.limitations.join(), isNot(contains('From run to run')));

      final two = runsReport(
        runs: [
          run('a', [1000]),
          run('b', [2000]),
        ],
        top: 10,
      );
      expect(two.metrics['drift'], isNull);
      expect(two.limitations.join(), isNot(contains('From run to run')));
    });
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
