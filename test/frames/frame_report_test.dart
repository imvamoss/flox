import 'package:flox/src/frames/frame_report.dart';
import 'package:flox/src/output/envelope.dart';
import 'package:test/test.dart';

import '../support/fake_app.dart';

void main() {
  test('says what a slow read of the CPU samples cost', () {
    Evidence report(int? readUs) => frameReport(
      frames: [frame(1, startUs: 2000)],
      refreshRateHz: 60,
      cpuSamplesReadUs: readUs,
      top: 0,
    );

    expect(
      report(8240000).limitations,
      contains(
        allOf(
          startsWith(
            'Reading the CPU samples took 8.2 s after the recording ended, '
            'and the app stood still for part of that',
          ),
          contains('`record --no-cpu-samples`'),
        ),
      ),
    );
    for (final quick in [null, 2999999]) {
      expect(
        report(quick).limitations.join(),
        isNot(contains('Reading the CPU samples')),
      );
    }
    expect(
      slowCpuSamplesRead(3000000, eachRun: true),
      startsWith(
        'Reading the CPU samples took up to 3.0 s after each run ended',
      ),
    );
  });

  test('summarizes every frame and lists the janky ones worst first', () {
    final report = frameReport(
      frames: [
        frame(1, startUs: 1000, buildUs: 4000, rasterUs: 5000),
        frame(2, startUs: 2000, buildUs: 20000, rasterUs: 5000),
        frame(3, startUs: 3000, buildUs: 4000, rasterUs: 30000),
        frame(4, startUs: 4000, buildUs: 40000, rasterUs: 17000),
      ],
      refreshRateHz: 60,
      clockStartUs: 500,
      top: 10,
    );

    expect(report.metrics, {
      'frame_count': 4,
      'refresh_rate_hz': 60.0,
      'frame_budget_us': 16667,
      'build_us': {'p50': 4000, 'p90': 40000, 'p99': 40000, 'max': 40000},
      'raster_us': {'p50': 5000, 'p90': 30000, 'p99': 30000, 'max': 30000},
      'slow_build_count': 2,
      'slow_raster_count': 2,
      'janky_frame_count': 3,
      'janky_frame_percent': 75.0,
      'display': null,
      'display_rate': null,
      'ui_thread_stalls': null,
    });
    expect(report.rows.map((row) => row['number']), [4, 3, 2]);
    expect(report.rows.first, {
      'number': 4,
      'offset_us': 3500,
      'build_us': 40000,
      'raster_us': 17000,
      'vsync_overhead_us': 500,
      'elapsed_us': 57500,
      'over_budget': ['build', 'raster'],
    });
    expect(report.complete, isTrue);
  });

  test('a frame exactly on budget is not janky', () {
    final report = frameReport(
      frames: [frame(1, buildUs: 16667, rasterUs: 16667)],
      refreshRateHz: 60,
      top: 10,
    );

    expect(report.metrics['janky_frame_count'], 0);
    expect(report.rows, isEmpty);
  });

  test('the budget follows the refresh rate', () {
    final report = frameReport(
      frames: [frame(1, buildUs: 9000)],
      refreshRateHz: 120,
      top: 10,
    );

    expect(report.metrics['frame_budget_us'], 8333);
    expect(report.metrics['janky_frame_count'], 1);
  });

  test('--top withholds rows and says so', () {
    final report = frameReport(
      frames: [for (var i = 0; i < 5; i++) frame(i, buildUs: 20000 + i)],
      refreshRateHz: 60,
      top: 2,
    );

    expect(report.rows.map((row) => row['number']), [4, 3]);
    expect(report.rowsObserved, 5);
    expect(report.rowsTruncated, isTrue);
    expect(report.complete, isTrue);
  });

  test('offsets fall back to the first frame without a clock start', () {
    final report = frameReport(
      frames: [
        frame(1, startUs: 9000),
        frame(2, startUs: 9700, buildUs: 20000),
      ],
      refreshRateHz: 60,
      top: 10,
    );

    expect(report.rows.single['offset_us'], 700);
  });

  test('an unknown refresh rate assumes 60 Hz and says so', () {
    final report = frameReport(
      frames: [frame(1)],
      refreshRateHz: null,
      top: 10,
    );

    expect(report.metrics['refresh_rate_hz'], 60.0);
    expect(report.limitations, contains(contains('60 Hz was assumed')));
  });

  test('no frames gives null distributions and a limitation', () {
    final report = frameReport(frames: [], refreshRateHz: 60, top: 10);

    expect(report.metrics['frame_count'], 0);
    expect(report.metrics['build_us'], isNull);
    expect(report.metrics['janky_frame_percent'], isNull);
    expect(report.limitations, contains(contains('No frame was rendered')));
  });

  group('with the timeline', () {
    Map<String, Object?> event(String phase, String name, int ts) => {
      'ph': phase,
      'name': name,
      'ts': ts,
      'tid': 1,
    };
    final uiThread = {
      'ph': 'M',
      'name': 'thread_name',
      'tid': 1,
      'args': {'name': '1.ui (1)'},
    };

    test('names what held the UI thread up between frames', () {
      final report = frameReport(
        frames: [frame(1, startUs: 1000), frame(2, startUs: 20500000)],
        refreshRateHz: 60,
        clockStartUs: 500,
        top: 10,
        timeline: [
          uiThread,
          event('B', 'Frame', 1000),
          event('E', 'Frame', 3000),
          event('B', 'Engine::DispatchPointerDataPacket', 5000500),
          event('E', 'Engine::DispatchPointerDataPacket', 20000500),
          event('B', 'Frame', 20500000),
          event('E', 'Frame', 20502000),
        ],
      );

      expect(report.metrics['ui_thread_stalls'], {
        'threshold_us': 250000,
        'count': 1,
        'total_us': 15000000,
        'longest': [
          {
            'name': 'Engine::DispatchPointerDataPacket',
            'offset_us': 5000000,
            'duration_us': 15000000,
          },
        ],
      });
      expect(
        report.limitations,
        contains(
          startsWith(
            'The UI thread was held up: it spent 15000 ms in '
            '`Engine::DispatchPointerDataPacket`, 5000 ms into the '
            'recording, without beginning a frame (ui_thread_stalls).',
          ),
        ),
      );
    });

    test('a timeline without a stall says so and adds no limitation', () {
      final report = frameReport(
        frames: [frame(1, startUs: 1000)],
        refreshRateHz: 60,
        clockStartUs: 500,
        top: 10,
        timeline: [
          uiThread,
          event('B', 'Frame', 1000),
          event('E', 'Frame', 3000),
        ],
      );

      expect(report.metrics['ui_thread_stalls'], {
        'threshold_us': 250000,
        'count': 0,
        'total_us': 0,
        'longest': <Object?>[],
      });
      expect(
        report.limitations,
        isNot(contains(startsWith('The UI thread was held up'))),
      );
    });
  });
}
