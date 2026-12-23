import 'dart:io';

import 'package:flox/src/device/android_device.dart';
import 'package:flox/src/device/device_capture.dart';
import 'package:flox/src/device/device_report.dart';
import 'package:test/test.dart';

DisplayStats _display(List<PresentInterval> intervals, {int switches = 0}) =>
    DisplayStats(
      layer: 'SurfaceView[app]',
      presentedFrames: intervals.fold(0, (sum, i) => sum + i.count),
      droppedFrames: 2,
      refreshRateSwitches: switches,
      presentIntervals: intervals,
    );

void main() {
  group('displaySummary', () {
    test('counts the refreshes each frame waited, at 120 Hz', () {
      // Expected values come from a separate count of the fixture.
      final stats =
          parseTimeStats(
            File('test/fixtures/android/timestats.txt').readAsStringSync(),
            'dev.flox.flox_example',
          )!;

      expect(displaySummary(stats, 120), {
        'presented_frames': 343,
        'dropped_frames': 0,
        'on_time_frames': 191,
        'late_frames': 152,
        'late_frame_percent': 44.3,
        'missed_refreshes': 292,
        'gaps_over_100ms': 0,
        'refresh_rate_switches': 1,
      });
    });

    test('measures against the display it was shown on', () {
      final stats = _display([
        (fromMs: 16, toMs: 17, count: 50),
        (fromMs: 33, toMs: 34, count: 4),
        (fromMs: 50, toMs: 54, count: 1),
        (fromMs: 150, toMs: 200, count: 2),
        (fromMs: 1000, toMs: null, count: 1),
      ]);

      final summary = displaySummary(stats, 60);

      expect(summary['on_time_frames'], 50);
      expect(summary['late_frames'], 5);
      expect(summary['late_frame_percent'], 9.1);
      expect(summary['missed_refreshes'], 4 * 1 + 1 * 2);
      expect(summary['gaps_over_100ms'], 3);
    });

    test('has no percentage without an interval to judge', () {
      expect(displaySummary(_display([]), 60)['late_frame_percent'], isNull);
    });
  });

  group('deviceReport', () {
    const capture = DeviceCapture(
      thermalStart: ThermalState(status: 0, batteryCelsius: 30.5),
      thermalEnd: ThermalState(status: 2, batteryCelsius: 31),
      threads: [
        ThreadUsage(tid: 3, name: 'io', cpuUs: 0, waitUs: 0),
        ThreadUsage(tid: 2, name: '1.raster', cpuUs: 250000, waitUs: 4000),
        ThreadUsage(tid: 1, name: '1.ui', cpuUs: 500000, waitUs: 9000),
        ThreadUsage(tid: 4, name: 'worker', cpuUs: 1000, waitUs: 0),
      ],
      threadsIntervalUs: 2000000,
    );

    test('ranks the threads that ran by CPU time', () {
      final report = deviceReport(capture: capture, refreshRateHz: 60, top: 2);

      expect(report.rows, [
        {
          'thread': '1.ui',
          'tid': 1,
          'cpu_us': 500000,
          'cpu_percent': 25.0,
          'wait_us': 9000,
        },
        {
          'thread': '1.raster',
          'tid': 2,
          'cpu_us': 250000,
          'cpu_percent': 12.5,
          'wait_us': 4000,
        },
      ]);
      expect(report.rowsObserved, 3);
      expect(report.metrics['thread_count'], 4);
      expect(report.metrics['threads_cpu_us'], 751000);
      expect(report.metrics['thermal_end'], {'status': 2, 'battery_c': 31.0});
    });

    test('says what the device did not give, and when it ran hot', () {
      final report = deviceReport(capture: capture, refreshRateHz: 60, top: 2);

      expect(report.metrics['display'], isNull);
      expect(report.complete, isFalse);
      expect(report.limitations, contains(contains('thermal status 2')));
      expect(report.limitations, contains(contains('no surface for the app')));
    });

    test('is complete with a surface and threads', () {
      final report = deviceReport(
        capture: DeviceCapture(
          display: _display([(fromMs: 16, toMs: 17, count: 9)], switches: 3),
          threads: const [],
          threadsIntervalUs: 1,
        ),
        refreshRateHz: 60,
        top: 5,
      );

      expect(report.complete, isTrue);
      expect(report.limitations, contains(contains('refresh rate 3 times')));
      expect(report.limitations, isNot(contains(contains('thermal status'))));
    });
  });

  test('threadsBetween subtracts the earlier reading', () {
    final usage = DeviceCapture.threadsBetween(
      {
        1: (name: 'ui', cpuUs: 100, waitUs: 10),
        2: (name: 'ended', cpuUs: 5, waitUs: 5),
      },
      {
        1: (name: 'ui', cpuUs: 700, waitUs: 25),
        3: (name: 'new', cpuUs: 40, waitUs: 1),
      },
    );

    expect(
      [for (final thread in usage) thread.toJson()],
      [
        {'tid': 1, 'name': 'ui', 'cpu_us': 600, 'wait_us': 15},
        {'tid': 3, 'name': 'new', 'cpu_us': 40, 'wait_us': 1},
      ],
    );
  });

  test('a capture survives being saved', () {
    final capture = DeviceCapture(
      thermalStart: const ThermalState(status: 1),
      display: _display([(fromMs: 1000, toMs: null, count: 1)]),
      threads: const [ThreadUsage(tid: 1, name: 'ui', cpuUs: 2, waitUs: 3)],
      threadsIntervalUs: 9,
    );

    final read = DeviceCapture.fromJson(capture.toJson());

    expect(read.toJson(), capture.toJson());
    expect(read.thermalStatus, 1);
    expect(const DeviceCapture().thermalStatus, isNull);
  });

  test('says when the system held the CPU back', () {
    const capture = DeviceCapture(
      thermalStart: ThermalState(
        status: 0,
        skinCelsius: 36.5,
        cpuCelsius: 61,
        gpuCelsius: 55,
        cpuLimitPercent: [100, 100, 90],
      ),
      thermalEnd: ThermalState(status: 0, cpuLimitPercent: [84, 56, 53]),
    );

    final read = DeviceCapture.fromJson(capture.toJson());
    expect(read.toJson(), capture.toJson());
    expect(read.thermalStart!.toJson(), {
      'status': 0,
      'battery_c': null,
      'skin_c': 36.5,
      'cpu_c': 61,
      'gpu_c': 55,
      'cpu_limit_percent': [100, 100, 90],
    });
    expect(read.cpuLimitPercent, 53);
    expect(
      deviceLimitations(read),
      contains(contains('no more than 53% of their top frequency')),
    );

    expect(const DeviceCapture().cpuLimitPercent, isNull);
    expect(
      deviceLimitations(
        const DeviceCapture(
          thermalEnd: ThermalState(status: 0, cpuLimitPercent: [100, 100]),
        ),
      ).join(),
      isNot(contains('top frequency')),
    );
  });

  group('what an iOS device gives through xctrace', () {
    const capture = DeviceCapture(
      source: 'xctrace',
      thermalStart: ThermalState(status: 0, name: 'nominal'),
      thermalEnd: ThermalState(status: 1, name: 'fair'),
      displayRate: [
        (startUs: 1000, durationUs: 1000000, framesPerSecond: 60),
        (startUs: 1001000, durationUs: 1500000, framesPerSecond: 40),
        (startUs: 2501000, durationUs: 1000000, framesPerSecond: 120),
        (startUs: 3501000, durationUs: 1000000, framesPerSecond: 0),
      ],
      processCpuUs: 1500000,
      processIntervalUs: 4000000,
    );

    test('displayRateSummary counts the frames of every sample', () {
      expect(displayRateSummary(capture.displayRate!), {
        'seconds': 4,
        // 60 + 40 * 1.5 + 120 + 0.
        'presented_frames': 240,
        'frames_per_second': {'min': 0.0, 'median': 50.0, 'max': 120.0},
      });
      expect(displayRateSummary(const []), {
        'seconds': 0,
        'presented_frames': 0,
        'frames_per_second': null,
      });
    });

    test('the report lists the seconds in order', () {
      final report = deviceReport(capture: capture, refreshRateHz: 120, top: 3);

      expect(report.metrics, {
        'display': null,
        'display_layer': null,
        'display_rate': displayRateSummary(capture.displayRate!),
        'thermal_start': {'status': 0, 'battery_c': null, 'name': 'nominal'},
        'thermal_end': {'status': 1, 'battery_c': null, 'name': 'fair'},
        'threads_interval_us': null,
        'thread_count': null,
        'threads_cpu_us': null,
        'process_cpu_us': 1500000,
        'process_interval_us': 4000000,
        'process_cpu_percent': 37.5,
      });
      expect(report.rows, [
        {'start_us': 1000, 'duration_us': 1000000, 'frames_per_second': 60.0},
        {
          'start_us': 1001000,
          'duration_us': 1500000,
          'frames_per_second': 40.0,
        },
        {
          'start_us': 2501000,
          'duration_us': 1000000,
          'frames_per_second': 120.0,
        },
      ]);
      expect(report.rowsObserved, 4);
      expect(report.complete, isTrue);
      expect(
        report.limitations,
        allOf(
          contains(startsWith('display_rate is how many frames a second')),
          contains(startsWith('process_cpu_us is the CPU time')),
          contains(contains('the thermal state "fair" (status 1)')),
          isNot(contains(contains('compositor'))),
          isNot(contains(contains('threads could not be read'))),
        ),
      );
    });

    test('says what the trace did not hold', () {
      final report = deviceReport(
        capture: const DeviceCapture(source: 'xctrace'),
        refreshRateHz: 120,
        top: 3,
      );

      expect(report.complete, isFalse);
      expect(report.rows, isEmpty);
      expect(report.metrics, isNot(contains('process_cpu_us')));
      expect(
        report.limitations,
        allOf(
          contains(startsWith('The trace does not say what the display')),
          contains('The app\'s threads could not be read.'),
        ),
      );
    });

    test('survives being saved', () {
      final read = DeviceCapture.fromJson(capture.toJson());

      expect(read.toJson(), capture.toJson());
      expect(read.source, 'xctrace');
      expect(read.displayRate, capture.displayRate);
      expect(read.thermalStatus, 1);
      expect(read.thermalEnd!.name, 'fair');
      expect(read.processCpuUs, 1500000);
    });
  });
}
