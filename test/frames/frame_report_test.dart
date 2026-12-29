import 'package:flox/src/frames/frame_report.dart';
import 'package:flox/src/frames/frame_timing.dart';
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
      recordedDurationUs: 2000000,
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
      'per_second': {'frames': 2.0, 'build_us': 34000, 'raster_us': 28500},
      'continuous': {
        'frame_count': 4,
        'build_us': {'p50': 4000, 'p90': 40000, 'p99': 40000, 'max': 40000},
        'raster_us': {'p50': 5000, 'p90': 30000, 'p99': 30000, 'max': 30000},
        'janky_frame_percent': 75.0,
      },
      'after_pauses': {
        'pause_count': 0,
        'pause_interval_us': null,
        'frame_count': 0,
        'build_us': null,
        'raster_us': null,
        'janky_frame_percent': null,
      },
      'unpainted_frames': null,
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

  group('frames after a pause', () {
    // Ten rests of 100 ms, each followed by five frames 16.7 ms apart; the
    // first two of the five take [rasterUs].
    List<FrameTiming> bursts(int rasterUs) => [
      for (var burst = 0; burst < 10; burst++)
        for (var i = 0; i < 5; i++)
          frame(
            burst * 5 + i,
            startUs: burst * 170000 + i * 16667,
            rasterUs: i < 2 ? rasterUs : 3000,
          ),
    ];

    test('are summarized apart from the others', () {
      final report = frameReport(
        frames: bursts(9000),
        refreshRateHz: 60,
        top: 0,
      );

      // The first burst follows nothing known, so all of it is continuous.
      final after = report.metrics['after_pauses'] as Map<String, Object?>;
      final others = report.metrics['continuous'] as Map<String, Object?>;
      expect(after['pause_count'], 9);
      expect(after['frame_count'], 27);
      expect(others['frame_count'], 23);
      expect((after['raster_us'] as Map<String, Object?>)['p50'], 9000);
      expect((others['raster_us'] as Map<String, Object?>)['p90'], 3000);
      expect(report.metrics['per_second'], isNull);
      expect(
        report.limitations,
        contains(
          allOf(
            startsWith('27 of the 50 frames came within 50 ms of a pause'),
            contains('raster_us.p90 9000 against 3000.'),
          ),
        ),
      );
    });

    test('are not mentioned when they take no longer', () {
      final report = frameReport(
        frames: bursts(3500),
        refreshRateHz: 60,
        top: 0,
      );

      expect(report.limitations.join(), isNot(contains('of a pause')));
    });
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

    group('of frames that painted nothing', () {
      /// A recording with a frame for each vsync in [painting], which says
      /// whether it painted.
      Evidence report(Map<int, bool> painting) => frameReport(
        frames: [
          for (final startUs in painting.keys)
            frame(startUs, startUs: startUs, buildUs: 1000, rasterUs: 2000),
        ],
        refreshRateHz: 100,
        top: 0,
        timeline: [
          uiThread,
          for (final MapEntry(key: startUs, value: paints)
              in painting.entries) ...[
            event('B', 'PAINT', startUs + 100),
            event('E', 'PAINT', startUs + 100 + (paints ? 500 : 5)),
          ],
        ],
      );
      List<String> notes(Evidence report) => [
        for (final limitation in report.limitations)
          if (limitation.contains('unpainted_frames')) limitation,
      ];

      test('one at a time and in a rhythm, names an animated image', () {
        // Every 50 ms a frame that paints and one that does not.
        final result = report({
          for (var i = 0; i < 25; i++) ...{
            i * 50000: true,
            i * 50000 + 10000: false,
          },
        });

        expect(result.metrics['unpainted_frames'], {
          'observed_frames': 50,
          'frame_count': 25,
          'frame_percent': 50.0,
          'raster_us': 50000,
          'raster_percent': 50.0,
          'longest_run': 1,
          'repaint_interval_us': {'median': 50000, 'steady_percent': 100},
        });
        expect(
          (result.metrics['after_pauses']
              as Map<String, Object?>)['pause_interval_us'],
          {'median': 50000, 'steady_percent': 100},
        );
        expect(
          notes(result).single,
          allOf(
            startsWith('25 of the 50 frames whose work the timeline shows'),
            contains('took 50.0% of the raster time'),
            contains('No more than 1 came in a row'),
            contains('animated image'),
            contains('50 ms apart (100% of them)'),
            contains('about 20 times a second'),
          ),
        );
      });

      test('finds the rhythm of an image that is slow to decode', () {
        // The frame that paints nothing comes after a pause of its own, so
        // the pauses are 20 and 30 ms apart in turn.
        final result = report({
          for (var i = 0; i < 25; i++) ...{
            i * 50000: true,
            i * 50000 + 20000: false,
          },
        });

        expect(
          (result.metrics['after_pauses']
              as Map<String, Object?>)['pause_interval_us'],
          {'median': 20000, 'steady_percent': 50},
        );
        expect(
          (result.metrics['unpainted_frames']
              as Map<String, Object?>)['repaint_interval_us'],
          {'median': 50000, 'steady_percent': 100},
        );
        expect(notes(result).single, contains('about 20 times a second'));
      });

      test('many in a row, leaves the cause open', () {
        final note =
            notes(
              report({for (var i = 0; i < 40; i++) i * 10000: i < 10}),
            ).single;

        expect(note, contains('Up to 30 came in a row'));
        expect(note, contains('moves or fades a layer'));
        expect(note, isNot(contains('animated image')));
        // It never paused.
        expect(note, isNot(contains('bursts')));
      });

      test('few of them are in the metrics and not in the text', () {
        final result = report({
          for (var i = 0; i < 300; i++) i * 10000: i % 12 != 0,
        });

        expect(
          result.metrics['unpainted_frames'],
          containsPair('frame_count', 25),
        );
        expect(notes(result), isEmpty);
      });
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
