import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flox/src/cli/attach_command.dart';
import 'package:flox/src/cli/compare_command.dart';
import 'package:flox/src/cli/doctor_command.dart';
import 'package:flox/src/cli/launch_command.dart';
import 'package:flox/src/cli/options.dart';
import 'package:flox/src/cli/record_command.dart';
import 'package:flox/src/cli/report_command.dart';
import 'package:flox/src/cli/runner.dart';
import 'package:flox/src/cli/startup_command.dart';
import 'package:flox/src/cpu/cpu_profile.dart';
import 'package:flox/src/device/device_capture.dart';
import 'package:flox/src/flutter_tool.dart';
import 'package:flox/src/output/envelope.dart';
import 'package:flox/src/recording/recording.dart';
import 'package:flox/src/scenario.dart';
import 'package:flox/src/vm/app_connection.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/fake_app.dart';
import '../support/fake_device.dart';

void main() {
  late StringBuffer out;
  late Directory temp;

  setUp(() {
    out = StringBuffer();
    temp = Directory.systemTemp.createTempSync('flox_');
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Map<String, Object?> envelope() =>
      jsonDecode(out.toString()) as Map<String, Object?>;
  Map<String, Object?> error() => envelope()['error'] as Map<String, Object?>;
  Map<String, Object?> metrics() =>
      envelope()['metrics'] as Map<String, Object?>;
  List<Map<String, Object?>> rows() =>
      (envelope()['rows'] as List<Object?>).cast<Map<String, Object?>>();

  group('record', () {
    Future<int> record(FakeApp app, [List<String> arguments = const []]) {
      return FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [RecordCommand(out, connect: (_) async => app)],
      ).execute([
        'record',
        '--uri=http://127.0.0.1:1234/token=/',
        '--duration=20ms',
        '--out=${p.join(temp.path, 'rec')}',
        ...arguments,
      ]);
    }

    group('when the app is lost', () {
      const lost = Failure(
        FailureCode.unavailableCapability,
        'The app stopped answering: `getVMTimelineMicros` got no answer '
        'within 10 seconds.',
        remediation: 'Keep the app on screen.',
      );

      test('says so instead of reporting a recording without frames', () async {
        final app =
            FakeApp(frames_: [frame(1, startUs: 2000)])
              ..lost = lost
              ..lostFromClockReading = 1;

        expect(await record(app), 69);

        expect(error()['code'], 'UNAVAILABLE_CAPABILITY');
        expect(error()['message'], startsWith('The app stopped answering'));
        expect(error()['remediation'], 'Keep the app on screen.');
        expect(app.closed, isTrue);
        expect(Directory(p.join(temp.path, 'rec')).existsSync(), isFalse);
      });

      test('ends as soon as the connection closes', () async {
        final app =
            FakeApp()
              ..lost = lost
              ..lostFromClockReading = 1;
        Timer(const Duration(milliseconds: 20), app.goneCompleter.complete);

        final watch = Stopwatch()..start();
        expect(await record(app, ['--duration=1m']), 69);

        expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
        expect(error()['message'], startsWith('The app stopped answering'));
      });

      test('stops the --run command and the watch on the device', () async {
        final app =
            FakeApp(pid: 42)
              ..lost = lost
              ..lostFromClockReading = 1;
        final device = FakeDevice();
        var stopped = false;
        Timer(const Duration(milliseconds: 20), app.goneCompleter.complete);

        final code = await FloxRunner(
          out: out,
          err: StringBuffer(),
          commands: [
            RecordCommand(
              out,
              connect: (_) async => app,
              device: ({required os, required pid, serial}) async => device,
              scenario: (command, stop) async {
                await stop;
                stopped = true;
                return const ScenarioResult(
                  exitCode: null,
                  elapsed: Duration(milliseconds: 20),
                );
              },
            ),
          ],
        ).execute([
          'record',
          '--uri=http://127.0.0.1:1234/token=/',
          '--duration=1m',
          '--run=./scroll.sh',
          '--out=${p.join(temp.path, 'rec')}',
        ]);

        expect(code, 69);
        expect(stopped, isTrue);
        expect(device.calls, ['begin', 'end']);
        expect(error()['message'], startsWith('The app stopped answering'));
      });
    });

    group('with --trace-widgets', () {
      final events = [
        for (final (phase, name, ts) in [
          ('B', 'Frame', 2000),
          ('B', 'BUILD', 2100),
          ('B', 'Slow', 2200),
          ('E', 'Slow', 2700),
          ('E', 'BUILD', 2800),
          ('E', 'Frame', 2900),
        ])
          {'ph': phase, 'name': name, 'ts': ts, 'tid': 1},
      ];

      Future<int> report(String view) {
        out.clear();
        return FloxRunner(
          out: out,
          err: StringBuffer(),
          commands: [ReportCommand(out)],
        ).execute(['report', '--view=$view', p.join(temp.path, 'rec')]);
      }

      test('has the app name its widgets, and reports them', () async {
        final app = FakeApp(
          frames_: [frame(1, startUs: 2000)],
          timeline: events,
        );
        expect(await record(app, ['--trace-widgets']), 0);

        // Asked before the window opens, and read in pieces so that the
        // many events are not overwritten.
        expect(app.calls.take(2), ['traceWidgets', 'beginCapture']);
        expect(envelope()['provenance'], containsPair('widget_tracing', true));
        expect(
          envelope()['limitations'],
          contains(startsWith('Widget tracing was on')),
        );

        expect(await report('widgets'), 0);
        expect(rows().single, {
          'phase': 'build',
          'name': 'Slow',
          'count': 1,
          'frames': 1,
          'self_us': 500,
          'total_us': 500,
          'max_us': 500,
        });

        // Every view of the recording says what it was made with.
        expect(await report('frames'), 0);
        expect(
          envelope()['limitations'],
          contains(startsWith('Widget tracing was on')),
        );
      });

      test('fails when the app cannot trace them', () async {
        final app = FakeApp(frames_: [frame(1, startUs: 2000)])
          ..tracesWidgets = false;

        expect(await record(app, ['--trace-widgets']), 69);
        expect(error()['code'], 'UNAVAILABLE_CAPABILITY');
        expect(error()['message'], contains('widget tracing'));
        expect(app.calls, isNot(contains('beginCapture')));
        expect(app.closed, isTrue);
      });

      test('the widgets view refuses a recording made without it', () async {
        final app = FakeApp(
          frames_: [frame(1, startUs: 2000)],
          timeline: events,
        );
        expect(await record(app), 0);
        expect(app.calls, isNot(contains('traceWidgets')));

        expect(await report('widgets'), 66);
        expect(error()['code'], 'MISSING_OR_CHANGED_INPUT');
        expect(error()['remediation'], 'Record again with --trace-widgets.');
      });
    });

    test('says when it had to switch the CPU profiler on', () async {
      List<Object?> limitations() => envelope()['limitations'] as List<Object?>;
      Map<String, Object?> saved() =>
          Recording.open(
            Directory(p.join(temp.path, 'rec')),
          ).metadata.provenance;

      expect(await record(FakeApp(frames_: [frame(1, startUs: 2000)])), 0);
      expect(saved(), isNot(contains('cpu_profiler_started')));
      expect(limitations().join(), isNot(contains('CPU profiler')));

      out.clear();
      Directory(p.join(temp.path, 'rec')).deleteSync(recursive: true);
      final app = FakeApp(
        frames_: [frame(1, startUs: 2000)],
        startedCpuProfiler: true,
      );
      expect(await record(app), 0);
      expect(saved()['cpu_profiler_started'], isTrue);
      expect(
        limitations(),
        contains(startsWith('The app\'s CPU profiler was off')),
      );

      // The saved recording says so again when it is read later.
      out.clear();
      await FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [ReportCommand(out)],
      ).execute(['report', p.join(temp.path, 'rec')]);
      expect(
        limitations(),
        contains(startsWith('The app\'s CPU profiler was off')),
      );
    });

    test('saves the frames and reports them', () async {
      final app = FakeApp(
        frames_: [
          frame(1, startUs: 2000),
          frame(2, startUs: 20000, buildUs: 30000),
        ],
      );

      expect(await record(app), 0);
      expect(metrics()['frame_count'], 2);
      expect(metrics()['janky_frame_count'], 1);
      expect(rows().single['number'], 2);
      expect(rows().single['offset_us'], 19000);

      final provenance = envelope()['provenance'] as Map<String, Object?>;
      expect(provenance['build_mode'], 'profile');
      expect(provenance['os'], 'android');
      expect(provenance['recording'], p.join(temp.path, 'rec'));

      final input =
          (envelope()['inputs'] as List<Object?>).single
              as Map<String, Object?>;
      expect(File(input['path'] as String).existsSync(), isTrue);
      expect(app.closed, isTrue);
    });

    test('a saved recording reports the same through report', () async {
      await record(
        FakeApp(frames_: [frame(1, startUs: 2000, rasterUs: 40000)]),
      );
      final recorded = envelope();
      out.clear();

      final exitCode = await FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [ReportCommand(out)],
      ).execute(['report', p.join(temp.path, 'rec')]);

      expect(exitCode, 0);
      expect(envelope(), {...recorded, 'operation': 'report'});
    });

    group('with a device to ask', () {
      late FakeDevice device;
      late List<(String?, int?, String?)> asked;
      late StringBuffer progress;

      Future<int> recordOn(FakeApp app, [List<String> arguments = const []]) {
        return FloxRunner(
          out: out,
          err: StringBuffer(),
          commands: [
            RecordCommand(
              out,
              connect: (_) async {
                device.calls.add('connect');
                return app;
              },
              progress: progress,
              coolDownPoll: const Duration(milliseconds: 1),
              resumeDelay: Duration.zero,
              device: ({required os, required pid, serial}) async {
                asked.add((os, pid, serial));
                return device;
              },
            ),
          ],
        ).execute([
          'record',
          '--uri=http://127.0.0.1:1234/token=/',
          '--duration=20ms',
          '--out=${p.join(temp.path, 'rec')}',
          ...arguments,
        ]);
      }

      setUp(() {
        asked = [];
        progress = StringBuffer();
        device = FakeDevice(
          capture: const DeviceCapture(
            source: 'adb',
            thermalStart: ThermalState(status: 0, batteryCelsius: 30),
            thermalEnd: ThermalState(status: 1, batteryCelsius: 30.5),
            display: DisplayStats(
              layer: 'SurfaceView[app]',
              presentedFrames: 12,
              droppedFrames: 1,
              refreshRateSwitches: 0,
              presentIntervals: [
                (fromMs: 16, toMs: 17, count: 9),
                (fromMs: 33, toMs: 34, count: 2),
              ],
            ),
            threads: [
              ThreadUsage(tid: 1, name: '1.ui', cpuUs: 6000, waitUs: 20),
            ],
            threadsIntervalUs: 25000,
          ),
        );
      });

      test('saves what the device saw beside the frames', () async {
        final app = FakeApp(frames_: [frame(1, startUs: 2000)], pid: 4242);

        expect(await recordOn(app, ['--device=ABC']), 0);

        expect(asked, [('android', 4242, 'ABC')]);
        expect(device.calls, ['connect', 'begin', 'end']);
        expect(metrics()['display'], {
          'presented_frames': 12,
          'dropped_frames': 1,
          'on_time_frames': 9,
          'late_frames': 2,
          'late_frame_percent': 18.2,
          'missed_refreshes': 2,
          'gaps_over_100ms': 0,
          'refresh_rate_switches': 0,
        });
        expect(
          [
            for (final input in envelope()['inputs'] as List<Object?>)
              p.basename((input as Map<String, Object?>)['path'] as String),
          ],
          ['frames.json', 'device.json'],
        );
        final provenance = envelope()['provenance'] as Map<String, Object?>;
        expect(provenance['captured'], contains('device'));
        expect(provenance['device_model'], 'Pixel 8');
        expect(provenance['thermal_status'], 1);
        expect(provenance, isNot(contains('device_unavailable')));
        expect(
          envelope()['limitations'],
          contains(contains('thermal status 1')),
        );

        final capture =
            Recording.open(Directory(p.join(temp.path, 'rec'))).device().$1;
        expect(capture.threads!.single.toJson(), {
          'tid': 1,
          'name': '1.ui',
          'cpu_us': 6000,
          'wait_us': 20,
        });
        expect(capture.threadsIntervalUs, 25000);
        expect(capture.source, 'adb');

        final recorded = envelope();
        out.clear();
        await FloxRunner(
          out: out,
          err: StringBuffer(),
          commands: [ReportCommand(out)],
        ).execute(['report', p.join(temp.path, 'rec')]);
        expect(envelope(), {...recorded, 'operation': 'report'});

        out.clear();
        await FloxRunner(
          out: out,
          err: StringBuffer(),
          commands: [ReportCommand(out)],
        ).execute(['report', '--view=device', p.join(temp.path, 'rec')]);
        expect(rows().single, containsPair('thread', '1.ui'));
        expect(metrics()['thermal_end'], {'status': 1, 'battery_c': 30.5});
        expect(
          (envelope()['inputs'] as List<Object?>).single,
          containsPair('path', endsWith('device.json')),
        );
      });

      group('--cool-down', () {
        test('waits before each recording and keeps how long', () async {
          device = FakeDevice(
            thermals: const [
              ThermalState(status: 1),
              ThermalState(status: 0),
              ThermalState(status: 0),
            ],
          );
          final app = FakeApp(frames_: [frame(1, startUs: 2000)], pid: 1);

          expect(
            await recordOn(app, ['--cool-down=1m', '--repeat=2', '--run=true']),
            0,
          );

          // The first run waited, the second did not have to.
          // The app was off the screen for it, and so not connected.
          expect(device.calls, [
            'connect',
            'thermal',
            'sendToBack',
            'thermal',
            'bringToFront',
            'connect',
            'begin',
            'end',
            'thermal',
            'begin',
            'end',
          ]);
          final waits = [for (final row in rows()) row['cool_down_us'] as int];
          expect(waits.first, greaterThan(0));
          expect(waits.last, 0);
          expect(
            progress.toString(),
            contains('for 1m at most: its thermal status is 1.'),
          );
          expect(
            envelope()['limitations'],
            contains(
              allOf(
                contains('in the background while the device cooled'),
                contains('came back just before run 1.'),
              ),
            ),
          );
          expect(
            envelope()['limitations'].toString(),
            isNot(contains('known to be cool')),
          );
        });

        test('traces widgets again on the connection after a wait', () async {
          device = FakeDevice(
            thermals: const [ThermalState(status: 1), ThermalState(status: 0)],
          );
          final app = FakeApp(frames_: [frame(1, startUs: 2000)], pid: 1);

          expect(await recordOn(app, ['--cool-down=1m', '--trace-widgets']), 0);

          expect(app.calls.where((call) => call == 'traceWidgets').length, 2);
        });

        test('fails when the app does not come back', () async {
          device = FakeDevice(
            thermals: const [ThermalState(status: 1), ThermalState(status: 0)],
          )..comesBack = false;
          final app = FakeApp(frames_: [frame(1, startUs: 2000)], pid: 1);

          expect(await recordOn(app, ['--cool-down=1m']), isNot(0));

          expect(error()['message'], contains('did not come back'));
          expect(app.closed, isTrue);
          expect(Directory(p.join(temp.path, 'rec')).existsSync(), isFalse);
        });

        test('says so when the device stays warm', () async {
          device = FakeDevice(thermals: const [ThermalState(status: 2)]);

          expect(
            await recordOn(
              FakeApp(frames_: [frame(1, startUs: 2000)], pid: 1),
              ['--cool-down=20ms'],
            ),
            0,
          );

          final provenance = envelope()['provenance'] as Map<String, Object?>;
          expect(provenance['cool_down'], containsPair('ready', false));
          final recorded = envelope();
          expect(
            recorded['limitations'],
            contains(
              'The recording began without the device known to be cool '
              '(--cool-down): its thermal status is 2.',
            ),
          );

          out.clear();
          await FloxRunner(
            out: out,
            err: StringBuffer(),
            commands: [ReportCommand(out)],
          ).execute(['report', p.join(temp.path, 'rec')]);
          expect(envelope(), {...recorded, 'operation': 'report'});
        });

        test('of repeated runs names the first that began warm', () async {
          device = FakeDevice(thermals: const [ThermalState(status: 2)]);

          await recordOn(FakeApp(frames_: [frame(1, startUs: 2000)], pid: 1), [
            '--cool-down=5ms',
            '--repeat=2',
            '--run=true',
          ]);

          expect(
            envelope()['limitations'],
            contains(
              '2 of the 2 runs began without the device known to be cool '
              '(--cool-down): in run 1, its thermal status is 2.',
            ),
          );
        });

        test('needs the device', () async {
          final app = FakeApp(frames_: [frame(1, startUs: 2000)], pid: 1);

          expect(
            await recordOn(app, ['--cool-down=1m', '--no-device-stats']),
            64,
          );
          expect(error()['message'], contains('--no-device-stats'));
        });
      });

      test('--no-device-stats leaves the device alone', () async {
        await recordOn(FakeApp(frames_: [frame(1, startUs: 2000)], pid: 1), [
          '--no-device-stats',
        ]);

        expect(asked, isEmpty);
        expect(device.calls, ['connect']);
        expect(metrics()['display'], isNull);
        expect(
          envelope()['limitations'],
          isNot(contains(contains('own statistics'))),
        );
      });
    });

    test('says why the device was not asked', () async {
      await record(FakeApp(frames_: [frame(1, startUs: 2000)]));

      expect(
        envelope()['provenance'],
        containsPair(
          'device_unavailable',
          'the app did not report its process id',
        ),
      );
      expect(
        envelope()['limitations'],
        contains(contains('were not read: the app did not report')),
      );

      out.clear();
      final exitCode = await FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [ReportCommand(out)],
      ).execute(['report', '--view=device', p.join(temp.path, 'rec')]);
      expect(exitCode, FailureCode.missingOrChangedInput.exitCode);
      expect(error()['message'], contains('device statistics'));
    });

    test('drops frames that began before recording started', () async {
      final app = FakeApp(
        clockUs: 5000,
        frames_: [frame(1, startUs: 4000), frame(2, startUs: 6000)],
      );

      await record(app);

      expect(metrics()['frame_count'], 1);
    });

    test('announces the recording window away from the envelope', () async {
      final progress = StringBuffer();

      await FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [
          RecordCommand(
            out,
            connect: (_) async => FakeApp(frames_: [frame(1, startUs: 2000)]),
            progress: progress,
          ),
        ],
      ).execute([
        'record',
        '--uri=ws://127.0.0.1:1/ws',
        '--duration=1ms',
        '--out=${p.join(temp.path, 'rec')}',
      ]);

      expect(progress.toString().split('\n'), [
        'Recording for 1ms. Use the app now; Ctrl-C stops early.',
        'Recording stopped. Reading what the app captured.',
        '',
      ]);
      expect(envelope()['ok'], isTrue);
    });

    test('drops frames that began after recording stopped', () async {
      final app = FakeApp(
        clockUs: 5000,
        clockEndUs: 9000,
        frames_: [frame(1, startUs: 6000), frame(2, startUs: 9500)],
      );

      await record(app);

      expect(metrics()['frame_count'], 1);
    });

    test('saves CPU samples and the timeline when the VM has them', () async {
      const cpu = CpuProfile(
        samplePeriodUs: 1000,
        functions: [CpuFunction(name: 'hot', kind: 'Dart')],
        samples: [
          CpuSample(2500, [0]),
        ],
      );
      final app = FakeApp(
        frames_: [frame(1, startUs: 2000)],
        cpu: cpu,
        timeline: [
          {'ph': 'B', 'name': 'Frame', 'ts': 2000, 'tid': 1},
          {'ph': 'E', 'name': 'Frame', 'ts': 2400, 'tid': 1},
        ],
      );

      await record(app);
      final provenance = envelope()['provenance'] as Map<String, Object?>;
      expect(provenance['captured'], ['frames', 'cpu', 'timeline']);

      Future<Map<String, Object?>> view(List<String> arguments) async {
        out.clear();
        await FloxRunner(
          out: out,
          err: StringBuffer(),
          commands: [ReportCommand(out)],
        ).execute(['report', ...arguments, p.join(temp.path, 'rec')]);
        return envelope();
      }

      final top = await view(['--view=cpu-top']);
      expect(
        (top['rows'] as List<Object?>).single,
        containsPair('function', 'hot'),
      );
      expect(top['provenance'], containsPair('view', 'cpu-top'));

      final slices = await view(['--view=slices', '--window=1000,1200']);
      expect(
        (slices['rows'] as List<Object?>).single,
        containsPair('total_us', 200),
      );
      expect(
        slices['provenance'],
        containsPair('window', {'start_us': 1000, 'end_us': 1200}),
      );
    });

    test('leaves the CPU samples out when asked', () async {
      final app = FakeApp(
        frames_: [frame(1, startUs: 2000)],
        cpu: const CpuProfile(samplePeriodUs: 1000, functions: [], samples: []),
      );

      expect(await record(app, ['--no-cpu-samples']), 0);

      // Neither read nor, in an app that has it off, switched on.
      expect(app.calls, ['beginCapture without CPU samples', 'timelineEvents']);
      final saved = Recording.open(Directory(p.join(temp.path, 'rec')));
      expect(saved.has(ArtifactRole.cpu), isFalse);
      expect(saved.metadata.provenance, containsPair('cpu_samples', false));
      expect(saved.metadata.provenance, isNot(contains('cpu_samples_read_us')));
      expect(
        (envelope()['provenance'] as Map<String, Object?>)['captured'],
        isNot(contains('cpu')),
      );

      out.clear();
      final code = await FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [ReportCommand(out)],
      ).execute(['report', '--view=cpu-top', p.join(temp.path, 'rec')]);
      expect(code, 66);
      expect(envelope()['error'], {
        'code': 'MISSING_OR_CHANGED_INPUT',
        'message': 'This recording has no CPU samples.',
        'remediation':
            'It was recorded with --no-cpu-samples. Record again without '
            'that option.',
        'details': <String, Object?>{},
      });
    });

    test('an app lost over its CPU samples leaves the rest', () async {
      final app = FakeApp(
          frames_: [frame(1, startUs: 2000)],
          timeline: const [],
        )
        ..cpuFailure = const Failure(
          FailureCode.unavailableCapability,
          'The connection to the app closed.',
          remediation: 'flox had switched widget tracing on: restart the app.',
        );

      expect(await record(app), 0);

      final saved = Recording.open(Directory(p.join(temp.path, 'rec')));
      expect(saved.has(ArtifactRole.cpu), isFalse);
      expect(saved.has(ArtifactRole.timeline), isTrue);
      expect(saved.frames().$1, hasLength(1));
      expect(app.closed, isTrue);
      // With what flox left switched on in the app, which would spoil the
      // next recording.
      const why =
          'The connection to the app closed. flox had switched widget tracing '
          'on: restart the app.';
      final note = contains(
        allOf(startsWith('This recording has no CPU samples.'), contains(why)),
      );
      expect(envelope()['limitations'], note);

      Future<int> report(String view) {
        out.clear();
        return FloxRunner(
          out: out,
          err: StringBuffer(),
          commands: [ReportCommand(out)],
        ).execute(['report', '--view=$view', p.join(temp.path, 'rec')]);
      }

      expect(await report('frames'), 0);
      expect(envelope()['limitations'], note);
      expect(await report('cpu-top'), 66);
      expect(
        (envelope()['error'] as Map<String, Object?>)['message'],
        'This recording has no CPU samples. When they were read: $why',
      );
    });

    test('keeps how long the CPU samples took to read', () async {
      final app = FakeApp(
        frames_: [frame(1, startUs: 2000)],
        cpu: const CpuProfile(samplePeriodUs: 1000, functions: [], samples: []),
      );

      expect(await record(app), 0);

      final provenance =
          Recording.open(
            Directory(p.join(temp.path, 'rec')),
          ).metadata.provenance;
      expect(provenance['cpu_samples_read_us'], isA<int>());
      expect(provenance, isNot(contains('cpu_samples')));
      // Quick, so nothing is said of it.
      expect(
        (envelope()['limitations'] as List<Object?>).join(),
        isNot(contains('Reading the CPU samples')),
      );
    });

    test('reads the timeline before the slower CPU samples', () async {
      // The app keeps a few seconds of timeline and goes on rendering, so
      // whatever is read second has lost that much of the window.
      final app = FakeApp(frames_: [frame(1, startUs: 2000)]);

      await record(app);

      expect(app.calls, ['beginCapture', 'timelineEvents', 'cpuProfile']);
    });

    group('with --run', () {
      final commands = <String>[];

      /// Records with [scenario] standing in for the shell.
      Future<int> recordRun(
        ScenarioRunner scenario, [
        List<String> arguments = const [],
        FakeApp? app,
        StringSink? progress,
      ]) {
        commands.clear();
        final fake = app ?? FakeApp(frames_: [frame(1, startUs: 2000)]);
        return FloxRunner(
          out: out,
          err: StringBuffer(),
          commands: [
            RecordCommand(
              out,
              connect: (_) async => fake,
              progress: progress,
              scenario: (command, stop) {
                commands.add(command);
                return scenario(command, stop);
              },
            ),
          ],
        ).execute([
          'record',
          '--uri=ws://127.0.0.1:1/ws',
          '--out=${p.join(temp.path, 'rec')}',
          '--run=swipe.sh',
          ...arguments,
        ]);
      }

      Future<ScenarioResult> succeeds(String _, Future<void> _) async =>
          const ScenarioResult(
            exitCode: 0,
            elapsed: Duration(milliseconds: 1200),
          );

      test('ends the recording when the command exits', () async {
        final progress = StringBuffer();
        final watch = Stopwatch()..start();

        // The default duration is 15 seconds; the command ends at once.
        expect(await recordRun(succeeds, const [], null, progress), 0);

        expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
        expect(commands, ['swipe.sh']);
        expect(metrics()['frame_count'], 1);
        expect(
          progress.toString(),
          startsWith(
            'Recording while the --run command runs, for 15s at most.',
          ),
        );
        expect(
          envelope()['provenance'],
          containsPair('scenario', {
            'command': 'swipe.sh',
            'exit_code': 0,
            'elapsed_us': 1200000,
            'stopped_at_duration': false,
          }),
        );
        final saved = Recording.open(Directory(p.join(temp.path, 'rec')));
        expect(saved.metadata.scenarioCutShort, isFalse);
      });

      test('a command that fails saves nothing', () async {
        final exitCode = await recordRun(
          (_, _) async => const ScenarioResult(
            exitCode: 3,
            elapsed: Duration.zero,
            output: 'adb: no devices',
          ),
        );

        expect(exitCode, 69);
        expect(error()['message'], contains('exited with code 3'));
        expect(error()['details'], {
          'command': 'swipe.sh',
          'exit_code': 3,
          'output_tail': 'adb: no devices',
        });
        expect(Directory(p.join(temp.path, 'rec')).existsSync(), isFalse);
      });

      test('a command that cannot be started is reported', () async {
        final exitCode = await recordRun(
          (_, _) => Future<ScenarioResult>.error(
            const ProcessException('sh', [], 'absent'),
          ),
        );

        expect(exitCode, 69);
        expect(error()['message'], contains('could not be started'));
      });

      test('stops a command that outlasts --duration, and says so', () async {
        final exitCode = await recordRun((_, stop) async {
          await stop;
          return const ScenarioResult(
            exitCode: null,
            elapsed: Duration(milliseconds: 20),
          );
        }, ['--duration=20ms']);

        expect(exitCode, 0);
        expect(
          envelope()['limitations'],
          contains(contains('was stopped there')),
        );
        final scenario =
            (envelope()['provenance'] as Map<String, Object?>)['scenario'];
        expect(scenario, containsPair('stopped_at_duration', true));
        expect(scenario, containsPair('exit_code', null));

        // A report on the saved recording says it too.
        out.clear();
        await FloxRunner(
          out: out,
          err: StringBuffer(),
          commands: [ReportCommand(out)],
        ).execute(['report', p.join(temp.path, 'rec')]);
        expect(
          envelope()['limitations'],
          contains(contains('was stopped there')),
        );
      });

      test('--repeat records the command several times over', () async {
        final app = FakeApp(
          frames_: [
            frame(1, startUs: 2000, buildUs: 30000),
            frame(2, startUs: 20000, buildUs: 30000),
          ],
        );

        expect(await recordRun(succeeds, ['--repeat=3'], app), 0);

        expect(commands, ['swipe.sh', 'swipe.sh', 'swipe.sh']);
        expect(app.calls.where((call) => call == 'beginCapture'), hasLength(3));
        final root = p.absolute(temp.path, 'rec');
        expect(metrics(), {
          'runs': 3,
          'refresh_rate_hz': 60,
          'frame_budget_us': 16667,
          'frame_count': {'min': 2, 'median': 2, 'max': 2},
          'build_us': {
            for (final name in ['p50', 'p90', 'p99'])
              name: {'min': 30000, 'median': 30000, 'max': 30000},
          },
          'raster_us': {
            for (final name in ['p50', 'p90', 'p99'])
              name: {'min': 3000, 'median': 3000, 'max': 3000},
          },
          'janky_frame_percent': {'min': 100, 'median': 100, 'max': 100},
          'drift': {
            for (final (metric, value) in [
              ('build_us.p50', 30000),
              ('raster_us.p50', 3000),
            ])
              metric: {
                'first': value,
                'last': value,
                'change_percent': 0,
                'direction': 'none',
                'by_chance_percent': 100,
              },
          },
        });
        expect(rows(), hasLength(3));
        expect(rows()[1], {
          'run': 2,
          'recording': p.join(root, 'run_2'),
          'scenario_elapsed_us': 1200000,
          'frame_count': 2,
          'build_us': {'p50': 30000, 'p90': 30000, 'p99': 30000},
          'raster_us': {'p50': 3000, 'p90': 3000, 'p99': 3000},
          'janky_frame_percent': 100,
        });
        expect(envelope()['inputs'], hasLength(3));
        expect(envelope()['provenance'], containsPair('recordings', root));
        for (final run in ['run_1', 'run_2', 'run_3']) {
          expect(
            Recording.open(
              Directory(p.join(root, run)),
            ).has(ArtifactRole.frames),
            isTrue,
          );
        }
      });

      test('--repeat names the run that has no CPU samples', () async {
        final app =
            FakeApp(
                frames_: [frame(1, startUs: 2000)],
                cpu: const CpuProfile(
                  samplePeriodUs: 1000,
                  functions: [],
                  samples: [],
                ),
              )
              ..cpuFailsFrom = 3
              ..cpuFailure = const Failure(
                FailureCode.unavailableCapability,
                'The connection to the app closed.',
              );

        expect(await recordRun(succeeds, ['--repeat=3'], app), 0);

        expect(rows(), hasLength(3));
        expect(
          (envelope()['limitations'] as List<Object?>).where(
            (text) => '$text'.contains('has no CPU samples'),
          ),
          [
            allOf(
              startsWith('Run 3 has no CPU samples.'),
              contains('The connection to the app closed.'),
            ),
          ],
        );
      });

      test('--repeat is checked before anything is recorded', () async {
        expect(await recordRun(succeeds, ['--repeat=0']), 64);
        expect(error()['message'], contains('--repeat must be'));
        expect(commands, isEmpty);

        out.clear();
        expect(await record(FakeApp(), ['--repeat=2']), 64);
        expect(error()['message'], contains('--repeat needs --run'));
      });
    });

    group('a recording longer than the timeline interval', () {
      final event = {'ph': 'B', 'name': 'BUILD', 'ts': 1, 'tid': 1};

      Future<FakeApp> recordLong([
        List<String> arguments = const ['--timeline-chunks'],
      ]) async {
        final app = FakeApp(clockStepUs: 1000, timeline: [event]);
        final code = await FloxRunner(
          out: out,
          err: StringBuffer(),
          commands: [
            RecordCommand(
              out,
              connect: (_) async => app,
              timelineInterval: const Duration(milliseconds: 20),
            ),
          ],
        ).execute([
          'record',
          '--uri=ws://127.0.0.1:1/ws',
          '--duration=100ms',
          '--out=${p.join(temp.path, 'rec')}',
          ...arguments,
        ]);
        expect(code, 0);
        return app;
      }

      test('reads the timeline in pieces that join up', () async {
        final app = await recordLong();

        final chunks = app.calls.where((call) => call == 'timelineChunk');
        expect(chunks.length, inInclusiveRange(1, 4));
        expect(app.calls, [
          'beginCapture',
          ...chunks,
          'timelineEvents',
          'cpuProfile',
        ]);
        // Each piece begins where the one before ended, from the start of
        // the window to its end.
        final ranges = app.timelineRanges;
        expect(ranges.first.$1, 1000);
        for (var i = 1; i < ranges.length; i++) {
          expect(ranges[i].$1, ranges[i - 1].$2);
        }
        expect(ranges.last.$2, 1000 + 1000 * ranges.length);

        final saved = Recording.open(Directory(p.join(temp.path, 'rec')));
        expect(saved.timeline().$1, hasLength(ranges.length));

        // The reads disturb the app, so the recording and its reports say
        // how many there were.
        expect(saved.metadata.timelineReads, chunks.length);
        expect(saved.metadata.timelineReadSpans, hasLength(chunks.length));
        expect(
          envelope()['provenance'],
          containsPair('timeline_reads', chunks.length),
        );
        expect(
          envelope()['limitations'],
          contains(contains('read ${chunks.length} times')),
        );
      });

      test('reads sooner from an app that writes many events', () async {
        // Each read finds twenty events in a microsecond of the app's
        // clock: far more than a buffer holds in one interval.
        final app = FakeApp(clockStepUs: 1, timeline: List.filled(20, event));
        final code = await FloxRunner(
          out: out,
          err: StringBuffer(),
          commands: [
            RecordCommand(
              out,
              connect: (_) async => app,
              timelineInterval: const Duration(milliseconds: 20),
            ),
          ],
        ).execute([
          'record',
          '--uri=ws://127.0.0.1:1/ws',
          '--duration=100ms',
          '--out=${p.join(temp.path, 'rec')}',
          '--timeline-chunks',
        ]);
        expect(code, 0);

        // At the full interval there is time for four reads.
        final chunks = app.calls.where((call) => call == 'timelineChunk');
        expect(chunks.length, greaterThan(5));
      });

      test('leaves the app alone unless asked', () async {
        final app = await recordLong([]);

        expect(app.calls, ['beginCapture', 'timelineEvents', 'cpuProfile']);
        expect(app.timelineRanges, [(1000, 2000)]);
        expect(envelope()['provenance'], containsPair('timeline_reads', 0));
        expect(
          envelope()['limitations'],
          isNot(contains(contains('--timeline-chunks'))),
        );
      });
    });

    test(
      'records frames alone when the VM has no samples or timeline',
      () async {
        await record(FakeApp(frames_: [frame(1, startUs: 2000)]));

        final provenance = envelope()['provenance'] as Map<String, Object?>;
        expect(provenance['captured'], ['frames']);
      },
    );

    test('refuses a debug build and records nothing', () async {
      final app = FakeApp(buildMode: BuildMode.debug);

      expect(await record(app), 69);
      expect(error()['code'], 'UNAVAILABLE_CAPABILITY');
      expect(error()['message'], contains('debug build'));
      expect(Directory(p.join(temp.path, 'rec')).existsSync(), isFalse);
      expect(app.closed, isTrue);
    });

    test('rejects a bad --top before connecting', () async {
      final app = FakeApp();

      expect(await record(app, ['--top=-1']), 64);
      expect(error()['code'], 'INVALID_INPUT');
    });
  });

  group('report', () {
    Future<int> report(List<String> arguments) {
      return FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [ReportCommand(out)],
      ).execute(['report', ...arguments, 'test/fixtures/build_jank']);
    }

    test('rejects an option that the view does not use', () async {
      expect(await report(['--window=1,2']), 64);
      expect(error()['message'], '--window does not apply to --view frames.');

      out.clear();
      expect(await report(['--view=cpu-packages', '--package=app']), 64);
      expect(
        error()['message'],
        '--package does not apply to --view cpu-packages.',
      );

      out.clear();
      expect(await report(['--view=slices', '--package=app']), 64);
      expect(error()['message'], '--package does not apply to --view slices.');
    });

    test('cpu-callers needs a function', () async {
      expect(await report(['--view=cpu-callers']), 64);
      expect(error()['message'], contains('--function'));
    });

    test('a view whose data was not captured is a missing input', () async {
      expect(await report(['--view=cpu-top']), 66);
      expect(error()['code'], 'MISSING_OR_CHANGED_INPUT');
    });

    test('needs exactly one directory', () async {
      final exitCode = await FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [ReportCommand(out)],
      ).execute(['report']);

      expect(exitCode, 64);
      expect(error()['code'], 'INVALID_INPUT');
    });
  });

  group('attach', () {
    final asked = <(String, String?, bool)>[];
    setUp(asked.clear);

    Future<int> attach(
      List<String> arguments, {
      bool started = false,
      BuildMode buildMode = BuildMode.profile,
      Failure? failure,
      FakeApp? app,
    }) {
      return FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [
          AttachCommand(
            out,
            connect: (uri) async {
              expect(uri, Uri.parse('http://127.0.0.1:55076/token=/'));
              return app ?? FakeApp(buildMode: buildMode);
            },
            attach: ({required package, serial, restart = false}) async {
              asked.add((package, serial, restart));
              if (failure != null) throw failure;
              return (
                serial: 'PHONE',
                pid: 3428,
                uri: Uri.parse('http://127.0.0.1:55076/token=/'),
                devicePort: 42367,
                hostPort: 55076,
                started: started,
              );
            },
          ),
        ],
      ).execute([
        'attach',
        '--uri-file=${p.join(temp.path, 'flox', 'uri')}',
        ...arguments,
      ]);
    }

    File uriFile() => File(p.join(temp.path, 'flox', 'uri'));

    test('leaves the URI where the other commands look for it', () async {
      final app = FakeApp();
      expect(await attach(['--package=com.example.app'], app: app), 0);

      expect(asked, [('com.example.app', null, false)]);
      expect(app.closed, isTrue);
      expect(
        resolveServiceUri(uriFile: uriFile().path),
        Uri.parse('http://127.0.0.1:55076/token=/'),
      );
      expect(envelope()['operation'], 'attach');
      expect(metrics(), {
        'package': 'com.example.app',
        'pid': 3428,
        'started': false,
        'build_mode': 'profile',
        'device_port': 42367,
        'host_port': 55076,
        'uri_file': uriFile().absolute.path,
      });
      expect(envelope()['limitations'], [
        contains('adb forward --remove tcp:55076'),
      ]);
    });

    test('passes the device and the restart on', () async {
      await attach([
        '--package=com.example.app',
        '--device=PHONE',
        '--restart',
      ], started: true);

      expect(asked, [('com.example.app', 'PHONE', true)]);
      expect(metrics()['started'], isTrue);
      expect(
        envelope()['limitations'],
        contains(startsWith('flox started the app')),
      );
    });

    test('says when the app is a debug build', () async {
      await attach(['--package=com.example.app'], buildMode: BuildMode.debug);

      expect(metrics()['build_mode'], 'debug');
      expect(
        envelope()['limitations'],
        contains(startsWith('This is a debug build')),
      );
    });

    test('a failure leaves no URI of an earlier app behind', () async {
      uriFile()
        ..createSync(recursive: true)
        ..writeAsStringSync('http://127.0.0.1:1/old=/');

      const failure = Failure(
        FailureCode.unavailableCapability,
        'The app is running, but its line is gone.',
        remediation: 'Run this again with --restart.',
      );
      expect(await attach(['--package=com.example.app'], failure: failure), 69);

      expect(error()['remediation'], 'Run this again with --restart.');
      expect(uriFile().existsSync(), isFalse);
    });

    test('needs the package', () async {
      expect(await attach([]), 64);
      expect(error()['message'], 'attach needs --package.');
      expect(asked, isEmpty);
    });
  });

  group('doctor', () {
    ProcessRunner flutter({
      String devices = '[]',
      int exitCode = 0,
      String? adb,
      String? xcode,
    }) => (executable, arguments) async {
      if (executable == 'adb') {
        if (adb == null) throw const ProcessException('adb', ['devices']);
        return ProcessResult(0, 0, adb, '');
      }
      if (executable == 'xcrun') {
        if (xcode == null) throw const ProcessException('xcrun', []);
        // devicectl answers in the file it is given.
        if (arguments.first == 'devicectl') {
          File(arguments.last).writeAsStringSync(xcode);
        }
        return ProcessResult(0, 0, '', '');
      }
      final stdout =
          arguments.contains('devices')
              ? devices
              : '{"frameworkVersion": "3.38.6", "dartSdkVersion": "3.10.7"}';
      return ProcessResult(0, exitCode, stdout, '');
    };

    Future<int> doctor({
      required ProcessRunner run,
      AppConnection? app,
      List<String> arguments = const [],
    }) {
      return FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [
          DoctorCommand(
            out,
            run: run,
            connect: (_) async => app!,
            environment: const {},
          ),
        ],
      ).execute([
        'doctor',
        '--uri-file=${p.join(temp.path, 'absent')}',
        ...arguments,
      ]);
    }

    Map<String, Object?> check(String name) =>
        rows().singleWhere((row) => row['check'] == name);

    const phone =
        '{"name": "Pixel 8", "targetPlatform": "android-arm64", "emulator": false}';
    const emulator =
        '{"name": "sdk gphone64", "targetPlatform": "android-arm64", "emulator": true}';
    const desktop =
        '{"name": "macOS", "targetPlatform": "darwin", "emulator": false}';

    test('passes with a physical device and a profile build', () async {
      final exitCode = await doctor(
        run: flutter(devices: '[$desktop, $phone]'),
        app: FakeApp(),
        arguments: ['--uri=http://127.0.0.1:1234/'],
      );

      expect(exitCode, 0);
      expect(metrics(), {'ok': 3, 'warn': 0, 'fail': 0, 'skipped': 2});
      expect(check('flutter')['detail'], 'Flutter 3.38.6, Dart 3.10.7.');
      expect(check('device')['detail'], 'Connected: Pixel 8.');
      expect(check('adb')['detail'], startsWith('adb was not found'));
      expect(
        check('xctrace')['detail'],
        startsWith('Xcode\'s xctrace was not'),
      );
    });

    test('says whether xctrace can add what an iOS device reports', () async {
      String devices(String developerMode) => jsonEncode({
        'result': {
          'devices': [
            {
              'hardwareProperties': {
                'platform': 'iOS',
                'udid': '00000000-0000000000000000',
                'reality': 'physical',
              },
              'deviceProperties': {
                'bootState': 'booted',
                'developerModeStatus': developerMode,
              },
              'connectionProperties': {'pairingState': 'paired'},
            },
          ],
        },
      });

      await doctor(run: flutter(xcode: devices('enabled')));

      expect(check('xctrace')['status'], 'ok');
      expect(
        check('xctrace')['detail'],
        startsWith('Xcode lists 1 connected iOS device;'),
      );

      out.clear();
      await doctor(run: flutter(xcode: devices('disabled')));

      expect(check('xctrace')['status'], 'warn');
      expect(check('xctrace')['detail'], startsWith('Developer Mode is off'));

      out.clear();
      await doctor(run: flutter(xcode: '{"result": {"devices": []}}'));

      expect(check('xctrace')['status'], 'skipped');
      expect(check('xctrace')['detail'], startsWith('Xcode lists no'));
    });

    test('says whether adb can add what the device reports', () async {
      await doctor(
        run: flutter(
          devices: '[$phone]',
          adb: 'List of devices attached\nABC\tdevice\n',
        ),
      );

      expect(check('adb')['status'], 'ok');
      expect(
        check('adb')['detail'],
        startsWith('adb lists 1 connected device;'),
      );

      out.clear();
      await doctor(
        run: flutter(devices: '[$phone]', adb: 'List of devices attached\n'),
      );

      expect(check('adb')['status'], 'skipped');
      expect(check('adb')['detail'], startsWith('adb lists no connected'));
    });

    test('warns when only emulators are connected', () async {
      await doctor(run: flutter(devices: '[$emulator]'));

      expect(check('device')['status'], 'warn');
    });

    test('fails without a mobile device', () async {
      await doctor(run: flutter(devices: '[$desktop]'));

      expect(check('device')['status'], 'fail');
    });

    test('skips the app check when nothing is running', () async {
      await doctor(run: flutter(devices: '[$phone]'));

      expect(check('app')['status'], 'skipped');
    });

    test('fails the app check for a debug build', () async {
      await doctor(
        run: flutter(devices: '[$phone]'),
        app: FakeApp(buildMode: BuildMode.debug),
        arguments: ['--uri=http://127.0.0.1:1234/'],
      );

      expect(check('app')['status'], 'fail');
    });

    test('fails the flutter check when the tool is missing', () async {
      await doctor(
        run:
            (executable, arguments) =>
                throw ProcessException(executable, arguments, 'No such file'),
      );

      expect(check('flutter')['status'], 'fail');
      expect(check('device')['status'], 'fail');
    });

    test('uses the --flutter command', () async {
      final invoked = <String>[];
      await doctor(
        run: (executable, arguments) {
          invoked.add([executable, ...arguments].join(' '));
          return flutter()(executable, arguments);
        },
        arguments: ['--flutter=fvm flutter'],
      );

      expect(invoked, [
        'fvm flutter --version --machine',
        'fvm flutter devices --machine',
        'adb devices',
        'xcrun xctrace version',
      ]);
    });
  });

  group('launch', () {
    Future<int> launch(
      List<String> arguments, {
      required ProcessLauncher launcher,
    }) {
      return FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [LaunchCommand(out, launch: launcher, environment: const {})],
      ).execute(['launch', ...arguments]);
    }

    test(
      'runs a profile build with the URI file and passes arguments on',
      () async {
        final uriFile = p.join(temp.path, 'nested', 'uri');
        late List<String> invoked;

        final exitCode = await launch(
          ['--uri-file=$uriFile', '--', '-d', 'pixel', '--flavor=dev'],
          launcher: (executable, arguments) async {
            invoked = [executable, ...arguments];
            File(uriFile).writeAsStringSync('http://127.0.0.1:1234/');
            return 3;
          },
        );

        expect(exitCode, 3);
        expect(invoked, [
          'flutter',
          'run',
          '--profile',
          '--vmservice-out-file=$uriFile',
          '-d',
          'pixel',
          '--flavor=dev',
        ]);
        expect(File(uriFile).existsSync(), isFalse, reason: 'app has stopped');
      },
    );

    test('removes a stale URI file before starting', () async {
      final uriFile = File(p.join(temp.path, 'uri'))
        ..writeAsStringSync('http://127.0.0.1:1/');
      late bool staleAtStart;

      await launch(
        ['--uri-file=${uriFile.path}'],
        launcher: (executable, arguments) async {
          staleAtStart = uriFile.existsSync();
          return 0;
        },
      );

      expect(staleAtStart, isFalse);
    });

    test('rejects a build mode flag', () async {
      final exitCode = await launch([
        '--',
        '--release',
      ], launcher: (executable, arguments) async => 0);

      expect(exitCode, 64);
      expect(error()['message'], contains('--release'));
    });
  });

  group('compare', () {
    /// Saves a recording of 120 frames that all build in [buildUs].
    String saved(
      String name,
      int buildUs, {
      double? refreshRateHz = 60,
      String dartVersion = '3.10.7',
      int frameCount = 120,
      int timelineReads = 0,
      int? thermalStatus,
      String? deviceModel,
      bool widgetTracing = false,
      int? cpuLimitPercent,
    }) {
      final directory = Directory(p.join(temp.path, name));
      Recording(
        provenance: {
          'build_mode': 'profile',
          'dart_version': dartVersion,
          if (thermalStatus != null) 'thermal_status': thermalStatus,
          if (deviceModel != null) 'device_model': deviceModel,
          if (widgetTracing) 'widget_tracing': true,
          if (cpuLimitPercent != null) 'cpu_limit_percent': cpuLimitPercent,
        },
        createdAt: DateTime.utc(2026, 12, 21),
        recordedDurationUs: 5000000,
        refreshRateHz: refreshRateHz,
        clockStartUs: 0,
        timelineReads: timelineReads,
      ).write(
        directory,
        frames: [
          for (var i = 0; i < frameCount; i++)
            frame(i, startUs: i * 20000, buildUs: buildUs),
        ],
      );
      return directory.path;
    }

    Future<int> compare(List<String> arguments) {
      return FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [CompareCommand(out)],
      ).execute(['compare', ...arguments]);
    }

    test('compares the runs of each side and names its inputs', () async {
      final exitCode = await compare([
        '--baseline=${saved('b1', 9000)}',
        '--baseline=${saved('b2', 9500)}',
        '--candidate=${saved('c1', 4000)}',
        '--candidate=${saved('c2', 4200)}',
      ]);

      expect(exitCode, 0);
      expect(metrics()['improved'], [
        'build_us.p50',
        'build_us.p90',
        'build_us.p99',
      ]);
      expect(rows().first['delta'], -5150);
      expect(envelope()['provenance'], {
        'baseline': [p.join(temp.path, 'b1'), p.join(temp.path, 'b2')],
        'candidate': [p.join(temp.path, 'c1'), p.join(temp.path, 'c2')],
        'refresh_rate_hz': 60.0,
      });
      expect(
        (envelope()['inputs'] as List<Object?>).map(
          (input) => (input as Map<String, Object?>)['path'],
        ),
        [
          for (final name in ['b1', 'b2', 'c1', 'c2'])
            p.join(temp.path, name, 'frames.json'),
        ],
      );
    });

    test('needs a recording on each side', () async {
      expect(await compare(['--baseline=${saved('b1', 9000)}']), 64);
      expect(error()['message'], contains('--candidate'));
    });

    test('takes recordings only through its options', () async {
      final exitCode = await compare([
        '--baseline=${saved('b1', 9000)}',
        saved('c1', 4000),
      ]);

      expect(exitCode, 64);
    });

    test('a recording cannot count as two runs', () async {
      final recording = saved('b1', 9000);

      final exitCode = await compare([
        '--baseline=$recording',
        '--candidate=${p.join(recording, '.')}',
      ]);

      expect(exitCode, 64);
      expect(error()['message'], contains('more than once'));
    });

    test('refuses recordings made at different refresh rates', () async {
      final exitCode = await compare([
        '--baseline=${saved('b1', 9000)}',
        '--candidate=${saved('c1', 4000, refreshRateHz: 120)}',
      ]);

      expect(exitCode, 64);
      expect(error()['message'], contains('60.0, 120.0 Hz'));
    });

    test('a recording without frames is invalid input', () async {
      final exitCode = await compare([
        '--baseline=${saved('b1', 9000)}',
        '--candidate=${saved('c1', 4000, frameCount: 0)}',
      ]);

      expect(exitCode, 64);
      expect(error()['message'], contains('has no frames'));
    });

    test('a missing recording is a missing input', () async {
      final exitCode = await compare([
        '--baseline=${saved('b1', 9000)}',
        '--candidate=${p.join(temp.path, 'absent')}',
      ]);

      expect(exitCode, 66);
    });

    test(
      'says when only some recordings read the timeline as they went',
      () async {
        await compare([
          '--baseline=${saved('b1', 9000)}',
          '--candidate=${saved('c1', 4000, timelineReads: 4)}',
        ]);
        expect(
          envelope()['limitations'],
          contains(contains('with --timeline-chunks and some without')),
        );

        out.clear();
        await compare([
          '--baseline=${saved('b2', 9000, timelineReads: 3)}',
          '--candidate=${saved('c2', 4000, timelineReads: 4)}',
        ]);
        expect(
          envelope()['limitations'],
          isNot(contains(contains('--timeline-chunks'))),
        );
      },
    );

    test('says when a recording was made with widget tracing', () async {
      await compare([
        '--baseline=${saved('b1', 9000)}',
        '--candidate=${saved('c1', 4000, timelineReads: 4, widgetTracing: true)}',
      ]);
      final limitations = envelope()['limitations'] as List<Object?>;
      expect(limitations, contains(contains('made with --trace-widgets')));
      // One reason not to trust the difference is enough.
      expect(limitations, isNot(contains(contains('--timeline-chunks'))));
    });

    test('takes a directory of runs as the runs inside it', () async {
      for (final side in ['base', 'cand']) {
        for (final run in ['run_1', 'run_2', 'run_10']) {
          saved(p.join(side, run), side == 'base' ? 9000 : 4000);
        }
      }

      final exitCode = await compare([
        '--baseline=${p.join(temp.path, 'base')}',
        '--candidate=${p.join(temp.path, 'cand')}',
      ]);

      expect(exitCode, 0);
      expect(metrics()['baseline_runs'], 3);
      expect(metrics()['candidate_runs'], 3);
      final baseline =
          (envelope()['provenance'] as Map<String, Object?>)['baseline']
              as List<Object?>;
      expect(baseline.map((path) => p.basename(path as String)), [
        'run_1',
        'run_2',
        'run_10',
      ]);
    });

    test('says when the system held the CPU back for a recording', () async {
      await compare([
        '--baseline=${saved('b1', 9000, cpuLimitPercent: 100)}',
        '--baseline=${saved('b2', 9000)}',
        '--candidate=${saved('c1', 4000, cpuLimitPercent: 84)}',
        '--candidate=${saved('c2', 4000, cpuLimitPercent: 53)}',
      ]);
      expect(
        envelope()['limitations'],
        contains(contains('as little as 53% of their top frequency')),
      );

      out.clear();
      await compare([
        '--baseline=${saved('b3', 9000, cpuLimitPercent: 100)}',
        '--candidate=${saved('c3', 4000, cpuLimitPercent: 100)}',
      ]);
      expect(envelope()['limitations'].toString(), isNot(contains('top freq')));
    });

    test(
      'says when the runs of a side drifted as they were recorded',
      () async {
        await compare([
          for (final (index, buildUs) in [5000, 6000, 7000, 8000].indexed)
            '--baseline=${saved('b$index', buildUs)}',
          for (final (index, buildUs) in [3000, 1000, 4000, 2000].indexed)
            '--candidate=${saved('c$index', buildUs)}',
        ]);

        final limitations = envelope()['limitations'] as List<Object?>;
        expect(
          limitations,
          contains(
            startsWith(
              'The baseline runs drifted in the order given: build_us.p50 '
              'rose from 5000 to 8000 (as steadily as chance orders runs '
              '8.33% of the time).',
            ),
          ),
        );
        expect(limitations.join(), isNot(contains('The candidate runs dr')));
      },
    );

    test('says when one side was recorded on a hotter device', () async {
      await compare([
        '--baseline=${saved('b1', 9000, thermalStatus: 0)}',
        '--baseline=${saved('b2', 9000)}',
        '--candidate=${saved('c1', 4000, thermalStatus: 2)}',
      ]);

      expect(
        envelope()['limitations'],
        contains(contains('different thermal statuses (0, 2)')),
      );

      out.clear();
      await compare([
        '--baseline=${saved('b3', 9000, thermalStatus: 0)}',
        '--candidate=${saved('c3', 4000, thermalStatus: 0)}',
        '--candidate=${saved('c4', 4000)}',
      ]);

      expect(envelope()['limitations'], isNot(contains(contains('thermal'))));
    });

    test(
      'a recording that does not know its device differs in nothing',
      () async {
        await compare([
          '--baseline=${saved('b1', 9000, deviceModel: 'Pixel 8')}',
          '--candidate=${saved('c1', 4000)}',
        ]);

        expect(
          envelope()['limitations'],
          isNot(contains(contains('differ in'))),
        );

        out.clear();
        await compare([
          '--baseline=${saved('b2', 9000, deviceModel: 'Pixel 8')}',
          '--candidate=${saved('c2', 4000, deviceModel: 'Pixel 6')}',
        ]);

        expect(
          envelope()['limitations'],
          contains(contains('differ in device_model (Pixel 8, Pixel 6)')),
        );
      },
    );

    test('says when the recordings differ in more than the change', () async {
      await compare([
        '--baseline=${saved('b1', 9000)}',
        '--candidate=${saved('c1', 4000, dartVersion: '3.7.2')}',
      ]);

      expect(
        envelope()['limitations'],
        contains(contains('differ in dart_version (3.10.7, 3.7.2)')),
      );
    });
  });

  group('startup', () {
    late File infoFile;
    setUp(() => infoFile = File(p.join(temp.path, 'start_up_info.json')));

    Future<int> startup(
      List<String> arguments, {
      required BoundedProcessRunner run,
    }) {
      return FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [
          StartupCommand(
            out,
            run: run,
            environment: const {},
            infoFile: infoFile.path,
          ),
        ],
      ).execute(['startup', ...arguments]);
    }

    /// Writes the timings Flutter would, one set per launch.
    BoundedProcessRunner flutter(
      List<int> firstFrames, {
      List<String>? invoked,
    }) {
      var launch = 0;
      return (executable, arguments, limit) async {
        invoked?.add([executable, ...arguments].join(' '));
        final firstFrame = firstFrames[launch++];
        infoFile.writeAsStringSync(
          jsonEncode({
            'engineEnterTimestampMicros': 1,
            'timeToFrameworkInitMicros': firstFrame - 10,
            'timeToFirstFrameMicros': firstFrame,
            'timeToFirstFrameRasterizedMicros': firstFrame + 50,
            'timeAfterFrameworkInitMicros': 10,
          }),
        );
        return ProcessResult(0, 0, '', '');
      };
    }

    test(
      'launches once per run and reports each start and the spread',
      () async {
        final invoked = <String>[];

        final exitCode = await startup([
          '--runs=3',
          '--',
          '-d',
          'pixel',
        ], run: flutter([90, 70, 80], invoked: invoked));

        expect(exitCode, 0);
        expect(
          invoked,
          List.filled(3, 'flutter run --profile --trace-startup -d pixel'),
        );
        expect(metrics(), {
          'runs': 3,
          'framework_init_us': {'min': 60, 'median': 70, 'max': 80},
          'first_frame_us': {'min': 70, 'median': 80, 'max': 90},
          'first_frame_rasterized_us': {'min': 120, 'median': 130, 'max': 140},
        });
        expect(rows().map((row) => row['first_frame_us']), [90, 70, 80]);
        expect(rows().first, {
          'run': 1,
          'framework_init_us': 80,
          'first_frame_us': 90,
          'first_frame_rasterized_us': 140,
        });
      },
    );

    test(
      'the median of an even number of runs is the middle average',
      () async {
        await startup(['--runs=2'], run: flutter([70, 81]));

        expect(
          (metrics()['first_frame_us'] as Map<String, Object?>)['median'],
          76,
        );
      },
    );

    test('a failed launch stops with the tail of its output', () async {
      final exitCode = await startup(
        ['--runs=2'],
        run:
            (executable, arguments, limit) async =>
                ProcessResult(0, 1, 'No devices found', ''),
      );

      expect(exitCode, 69);
      expect(error()['message'], contains('Run 1'));
      expect((error()['details'] as Map<String, Object?>)['output_tail'], [
        'No devices found',
      ]);
    });

    test('timings left by an earlier run do not count', () async {
      infoFile.writeAsStringSync('{"timeToFirstFrameMicros": 1}');

      final exitCode = await startup(
        ['--runs=1'],
        run:
            (executable, arguments, limit) async => ProcessResult(0, 0, '', ''),
      );

      expect(exitCode, 69);
    });

    test('timings in an unexpected shape are a decode failure', () async {
      final exitCode = await startup(
        ['--runs=1'],
        run: (executable, arguments, limit) async {
          infoFile.writeAsStringSync('{"timeToFirstFrameMicros": "soon"}');
          return ProcessResult(0, 0, '', '');
        },
      );

      expect(exitCode, 65);
    });

    test(
      'gives each launch the time limit, twenty minutes unless told',
      () async {
        final limits = <Duration>[];
        BoundedProcessRunner run() {
          final launch = flutter([90]);
          return (executable, arguments, limit) {
            limits.add(limit);
            return launch(executable, arguments, limit);
          };
        }

        expect(await startup(['--runs=1'], run: run()), 0);
        out.clear();
        expect(await startup(['--runs=1', '--timeout=25m'], run: run()), 0);

        expect(limits, const [Duration(minutes: 20), Duration(minutes: 25)]);
      },
    );

    test('a launch that runs past its limit is a failure', () async {
      final exitCode = await startup(
        ['--runs=2', '--timeout=90s'],
        run: (executable, arguments, limit) async {
          throw const ProcessTimedOut('Installing app...\nWaiting');
        },
      );

      expect(exitCode, 69);
      expect(
        error()['message'],
        'Run 1 had not finished after 90 seconds, so it was stopped.',
      );
      expect(error()['remediation'], contains('an install prompt'));
      expect((error()['details'] as Map<String, Object?>)['output_tail'], [
        'Installing app...',
        'Waiting',
      ]);
    });

    test('rejects a time limit of more than an hour', () async {
      expect(await startup(['--timeout=2h'], run: flutter([])), 64);
      out.clear();
      expect(await startup(['--timeout=61m'], run: flutter([])), 64);
      expect(error()['message'], startsWith('--timeout must be between'));
    });

    test('rejects a bad run count and a build mode flag', () async {
      expect(await startup(['--runs=0'], run: flutter([])), 64);
      out.clear();
      expect(await startup(['--', '--debug'], run: flutter([])), 64);
    });
  });

  group('parseDuration', () {
    test('reads seconds, milliseconds and minutes', () {
      expect(parseDuration('15s'), const Duration(seconds: 15));
      expect(parseDuration('15'), const Duration(seconds: 15));
      expect(parseDuration('500ms'), const Duration(milliseconds: 500));
      expect(parseDuration('2m'), const Duration(minutes: 2));
    });

    test('rejects nonsense, zero and more than ten minutes', () {
      for (final text in ['', 'soon', '0', '-5s', '1.5s', '11m']) {
        expect(
          () => parseDuration(text),
          throwsA(isA<Failure>()),
          reason: text,
        );
      }
    });
  });

  test('parseDuration names the option and takes its own longest value', () {
    expect(
      parseDuration('25m', option: '--timeout', max: maxLaunchTimeout),
      const Duration(minutes: 25),
    );
    expect(
      () => parseDuration('61m', option: '--timeout', max: maxLaunchTimeout),
      throwsA(
        isA<Failure>().having(
          (f) => f.message,
          'message',
          '--timeout must be between 1ms and 60m, not "61m".',
        ),
      ),
    );
  });

  group('resolveServiceUri', () {
    test('prefers the URI over the file', () {
      expect(
        resolveServiceUri(
          uri: 'http://127.0.0.1:1234/abc=/',
          uriFile: 'absent',
        ),
        Uri.parse('http://127.0.0.1:1234/abc=/'),
      );
    });

    test('reads the file, ignoring surrounding whitespace', () {
      final file = File(p.join(temp.path, 'uri'))
        ..writeAsStringSync('http://127.0.0.1:1234/abc=/\n');

      expect(
        resolveServiceUri(uriFile: file.path),
        Uri.parse('http://127.0.0.1:1234/abc=/'),
      );
    });

    test('a missing file means no app is running', () {
      expect(
        () => resolveServiceUri(uriFile: p.join(temp.path, 'absent')),
        throwsA(
          isA<Failure>().having(
            (f) => f.code,
            'code',
            FailureCode.unavailableCapability,
          ),
        ),
      );
    });

    test('text that is not a URI is invalid input', () {
      expect(
        () => resolveServiceUri(uri: 'not a uri', uriFile: 'absent'),
        throwsA(
          isA<Failure>().having(
            (f) => f.code,
            'code',
            FailureCode.invalidInput,
          ),
        ),
      );
    });
  });
}
