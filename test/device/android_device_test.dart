import 'dart:io';

import 'package:flox/src/device/android_device.dart';
import 'package:flox/src/device/device_channel.dart';
import 'package:test/test.dart';

String _fixture(String name) =>
    File('test/fixtures/android/$name').readAsStringSync();

const _package = 'dev.flox.flox_example';

void main() {
  group('parsers, on what a Pixel 8 with Android 16 printed', () {
    test('parseTimeStats reads the app\'s surface', () {
      final stats = parseTimeStats(_fixture('timestats.txt'), _package)!;

      expect(stats.layer, contains('SurfaceView[$_package/'));
      expect(stats.presentedFrames, 343);
      expect(stats.droppedFrames, 0);
      expect(stats.refreshRateSwitches, 1);
      expect(stats.presentIntervals, [
        (fromMs: 8, toMs: 9, count: 191),
        (fromMs: 13, toMs: 14, count: 1),
        (fromMs: 16, toMs: 17, count: 23),
        (fromMs: 24, toMs: 25, count: 74),
        (fromMs: 25, toMs: 26, count: 42),
        (fromMs: 28, toMs: 29, count: 1),
        (fromMs: 33, toMs: 34, count: 10),
        (fromMs: 42, toMs: 44, count: 1),
      ]);
    });

    test('parseTimeStats has nothing for an app without a surface', () {
      expect(parseTimeStats(_fixture('timestats.txt'), 'com.other'), isNull);
      expect(parseTimeStats('', _package), isNull);
    });

    test('parseTimeStats takes the busiest of several surfaces', () {
      const dump = '''
refreshRateSwitches = 0
layerName = 1 com.app/com.app.MainActivity#1
totalFrames = 3
droppedFrames = 0
present2present histogram is as below:
0ms=0 16ms=2 17ms=0
layerName = 2 SurfaceView[com.app/com.app.MainActivity](BLAST)#2
totalFrames = 90
droppedFrames = 4
present2present histogram is as below:
0ms=0 16ms=80 17ms=0 1000ms=9
layerName = 3 com.application/Main#3
totalFrames = 500
''';

      final stats = parseTimeStats(dump, 'com.app/')!;

      expect(
        stats.layer,
        '2 SurfaceView[com.app/com.app.MainActivity](BLAST)#2',
      );
      expect(stats.presentedFrames, 90);
      expect(stats.droppedFrames, 4);
      expect(stats.presentIntervals, [
        (fromMs: 16, toMs: 17, count: 80),
        (fromMs: 1000, toMs: null, count: 9),
      ]);
    });

    test('parseProcessMemory reads the summary in bytes', () {
      expect(parseProcessMemory(_fixture('meminfo_summary.txt')), {
        'java_heap_bytes': 8972 * 1024,
        'native_heap_bytes': 29936 * 1024,
        'code_bytes': 29448 * 1024,
        'stack_bytes': 1632 * 1024,
        'graphics_bytes': 99972 * 1024,
        'private_other_bytes': 27836 * 1024,
        'system_bytes': 15381 * 1024,
        'total_pss_bytes': 213177 * 1024,
      });
      expect(parseProcessMemory('No process found for: 42'), isNull);
    });

    test('parseThreadTimes reads every thread in microseconds', () {
      final threads = parseThreadTimes(_fixture('threads.txt'));

      expect(threads, hasLength(40));
      expect(threads[22484], (
        name: 'ox.flox_example',
        cpuUs: 3691015,
        waitUs: 41635,
      ));
      expect(threads[22530], (name: '1.raster', cpuUs: 952745, waitUs: 28409));
    });

    test('parseThreadTimes skips a thread that ended while being read', () {
      expect(parseThreadTimes('7|gone|\n8|a|b|1000 2000 3\n\n'), {
        8: (name: 'a|b', cpuUs: 1, waitUs: 2),
      });
    });

    test('parseThermalStatus and parseBatteryCelsius', () {
      expect(parseThermalStatus(_fixture('thermalservice.txt')), 0);
      expect(parseThermalStatus('Thermal Status: 3\n'), 3);
      expect(parseThermalStatus(''), isNull);
      expect(parseBatteryCelsius('  level: 80\n  temperature: 328\n'), 32.8);
      expect(parseBatteryCelsius(''), isNull);
    });

    test('parseTemperatures takes the hottest of each kind, read now', () {
      const output = '''
Thermal Status: 1
Cached temperatures:
	Temperature{mValue=99.0, mType=0, mName=BIG, mStatus=0}
	Temperature{mValue=99.0, mType=3, mName=VIRTUAL-SKIN, mStatus=0}
HAL Ready: true
Current temperatures from HAL:
	Temperature{mValue=53.000004, mType=1, mName=G3D, mStatus=0}
	Temperature{mValue=56.000004, mType=0, mName=BIG, mStatus=0}
	Temperature{mValue=55.0, mType=0, mName=MID, mStatus=0}
	Temperature{mValue=-2.471, mType=-1, mName=USB-MINUS-NEUTRAL, mStatus=0}
	Temperature{mValue=39.195744, mType=3, mName=VIRTUAL-SKIN, mStatus=1}
	Temperature{mValue=38.4, mType=2, mName=battery, mStatus=0}
Current cooling devices from HAL:
	CoolingDevice{mValue=7, mType=2, mName=thermal-cpufreq-1}
''';

      expect(parseTemperatures(output), (skin: 39.2, cpu: 56.0, gpu: 53.0));
      // An older Android lists none; the fixture was saved without them.
      expect(parseTemperatures(_fixture('thermalservice.txt')), (
        skin: null,
        cpu: null,
        gpu: null,
      ));
    });

    test('parseSkinThrottling reads where light throttling begins', () {
      const thresholds = '''
	TemperatureThreshold{mType=0, mName=BIG, mHotThrottlingThresholds=[NaN, NaN, NaN, NaN, NaN, NaN, NaN], mColdThrottlingThresholds=[NaN, NaN, NaN, NaN, NaN, NaN, NaN]}
	TemperatureThreshold{mType=3, mName=VIRTUAL-SKIN, mHotThrottlingThresholds=[NaN, 39.0, 43.0, 45.0, 46.5, 52.0, 55.0], mColdThrottlingThresholds=[NaN, NaN, NaN, NaN, NaN, NaN, NaN]}
''';
      expect(parseSkinThrottling(thresholds), 39.0);
      expect(parseSkinThrottling(thresholds.replaceAll('39.0', 'NaN')), isNull);
      expect(parseSkinThrottling(''), isNull);
    });

    test('parseFocusedPackages', () {
      expect(
        parseFocusedPackages(
          '  mCurrentFocus=Window{9a9b73e u0 com.example.app/'
          'com.example.app.MainActivity}\n'
          '  mCurrentFocus=null\n',
        ),
        {'com.example.app'},
      );
      expect(
        parseFocusedPackages(
          '  mCurrentFocus=Window{77aa u0 NotificationShade}\n',
        ),
        isEmpty,
      );
      expect(parseFocusedPackages(''), isEmpty);
    });

    test('parseScreenOn', () {
      expect(parseScreenOn('Power\n  mWakefulness=Awake\n'), isTrue);
      expect(parseScreenOn('  mWakefulness=Dozing\n'), isFalse);
      expect(parseScreenOn('  mWakefulness=Asleep\n'), isFalse);
      expect(parseScreenOn(''), isNull);
    });

    test('parseCpuLimits gives each group of cores its allowed share', () {
      expect(
        parseCpuLimits(
          '/sys/devices/system/cpu/cpufreq/policy8 1557000 2914000\n'
          '/sys/devices/system/cpu/cpufreq/policy0 1425000 1704000\n'
          '/sys/devices/system/cpu/cpufreq/policy4 2367000 2367000\n',
        ),
        [84, 100, 53],
      );
      // A device that does not let the shell read them.
      expect(
        parseCpuLimits(
          '/sys/devices/system/cpu/cpufreq/policy0  \n'
          'cat: policy0/scaling_max_freq: Permission denied\n',
        ),
        isNull,
      );
      expect(parseCpuLimits(''), isNull);
    });

    test('parseDevices lists the devices that are ready', () {
      expect(
        parseDevices(
          'List of devices attached\n'
          'ABC123\tdevice\n'
          'DEF456\tunauthorized\n'
          'emulator-5554\tdevice\n\n',
        ),
        ['ABC123', 'emulator-5554'],
      );
    });
  });

  group('AndroidDevice.connect', () {
    /// Answers adb as devices [running] (serial to package of the process)
    /// would, and records every call.
    (Future<ProcessResult> Function(String, List<String>), List<String>) adb(
      Map<String, String?> running,
    ) {
      final calls = <String>[];
      Future<ProcessResult> run(String executable, List<String> args) async {
        calls.add(args.join(' '));
        ProcessResult result(String out, [int code = 0]) =>
            ProcessResult(1, code, out, '');
        if (args case ['devices']) {
          return result(
            'List of devices attached\n'
            '${running.keys.map((serial) => '$serial\tdevice\n').join()}',
          );
        }
        final package = running[args[1]];
        return switch (args.skip(3).toList()) {
          ['cat', _] when package == null => result('', 1),
          ['cat', _] => result('$package\u0000\u0000'),
          ['getprop', 'ro.product.model'] => result('Pixel 8\n'),
          ['getprop', _] => result('16\n'),
          ['dumpsys', 'meminfo', '42'] => result(
            _fixture('meminfo_summary.txt'),
          ),
          ['dumpsys', 'thermalservice'] => result(
            _fixture('thermalservice.txt'),
          ),
          ['dumpsys', 'battery'] => result('  temperature: 331\n'),
          ['dumpsys', 'SurfaceFlinger', '--timestats', '-dump'] => result(
            _fixture('timestats.txt'),
          ),
          ['dumpsys', 'SurfaceFlinger', ...] => result(''),
          _ => result(_fixture('threads.txt')),
        };
      }

      return (run, calls);
    }

    Future<AndroidDevice> connect(
      Future<ProcessResult> Function(String, List<String>) run, {
      String? os = 'android',
      int? pid = 42,
      String? serial,
      Map<String, String> environment = const {},
    }) => AndroidDevice.connect(
      os: os,
      pid: pid,
      serial: serial,
      run: run,
      environment: environment,
    );

    test('finds the one device that runs the process', () async {
      final (run, calls) = adb({'AAA': null, 'BBB': _package});

      final device = await connect(run);

      expect(device.provenance, {
        'device_model': 'Pixel 8',
        'os_version': '16',
      });
      expect((await device.thermal())!.toJson(), {
        'status': 0,
        'battery_c': 33.1,
      });
      expect((await device.processMemory())!['total_pss_bytes'], 213177 * 1024);
      expect(await device.threadTimes(), hasLength(40));
      await device.beginDisplayStats();
      expect((await device.endDisplayStats())!.presentedFrames, 343);
      expect(calls.first, 'devices');
      expect(calls, contains('-s BBB shell dumpsys meminfo 42'));
      expect(calls.sublist(calls.length - 3), [
        '-s BBB shell dumpsys SurfaceFlinger --timestats -clear -enable',
        '-s BBB shell dumpsys SurfaceFlinger --timestats -dump',
        '-s BBB shell dumpsys SurfaceFlinger --timestats -disable',
      ]);
    });

    test('counts from begin to end', () async {
      final (run, calls) = adb({'BBB': _package});
      final device = await connect(run);
      calls.clear();

      await device.begin();
      final begun = calls.length;
      final capture = await device.end();

      // The compositor starts from zero last, so that it counts nothing of
      // the other readings.
      expect(
        calls[begun - 1],
        '-s BBB shell dumpsys SurfaceFlinger --timestats -clear -enable',
      );
      expect(
        calls[begun],
        '-s BBB shell dumpsys SurfaceFlinger --timestats -dump',
      );
      expect(capture.source, 'adb');
      expect(capture.thermalStart!.status, 0);
      expect(capture.thermalEnd!.batteryCelsius, 33.1);
      expect(capture.display!.presentedFrames, 343);
      // The same reading at both ends: every thread, none of them busy.
      expect(capture.threads, hasLength(40));
      expect(capture.threads!.every((thread) => thread.cpuUs == 0), isTrue);
      expect(capture.threadsIntervalUs, isNotNull);
    });

    test('asks only the named device', () async {
      final (run, calls) = adb({'AAA': _package, 'BBB': _package});

      await connect(run, serial: 'BBB');
      await connect(run, environment: {'ANDROID_SERIAL': 'AAA'});

      expect(calls, isNot(contains('devices')));
      expect(calls.where((call) => call.contains('cat')), [
        '-s BBB shell cat /proc/42/cmdline',
        '-s AAA shell cat /proc/42/cmdline',
      ]);
    });

    Future<String> unavailable(Future<DeviceChannel> Function() open) async {
      try {
        await open();
      } on DeviceUnavailable catch (error) {
        return error.reason;
      }
      fail('connected');
    }

    test('says why there is no device to ask', () async {
      final (two, _) = adb({'AAA': _package, 'BBB': _package});
      final (none, _) = adb({});
      final (elsewhere, _) = adb({'AAA': null});
      final (untouched, calls) = adb({'AAA': _package});

      expect(await unavailable(() => connect(two)), contains('--device'));
      expect(
        await unavailable(() => connect(none)),
        'adb lists no connected device',
      );
      expect(
        await unavailable(() => connect(elsewhere)),
        contains('no connected Android device runs'),
      );
      expect(
        await unavailable(() => connect(untouched, os: 'ios')),
        contains('Android devices only'),
      );
      expect(
        await unavailable(() => connect(untouched, pid: null)),
        contains('process id'),
      );
      expect(calls, isEmpty);
      expect(
        await unavailable(
          () => connect((_, _) => throw const ProcessException('adb', [])),
        ),
        contains('adb was not found'),
      );
    });
  });
}
