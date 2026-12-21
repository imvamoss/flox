import 'dart:convert';
import 'dart:io';

import 'package:flox/src/cli/memory_command.dart';
import 'package:flox/src/cli/runner.dart';
import 'package:flox/src/memory/memory_snapshot.dart';
import 'package:flox/src/vm/app_connection.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/fake_app.dart';
import '../support/fake_device.dart';

MemorySnapshot _heap(int orders) => MemorySnapshot(
  heapUsedBytes: 1000 + orders * 32,
  heapCapacityBytes: 8000,
  externalBytes: 0,
  afterGc: true,
  classes: [
    ClassUsage(
      name: 'Order',
      library: 'package:app/order.dart',
      instances: orders,
      bytes: orders * 32,
    ),
    const ClassUsage(
      name: '_List',
      library: 'dart:core',
      instances: 3,
      bytes: 96,
    ),
  ],
);

void main() {
  late Directory temp;
  late StringBuffer out;
  var connections = 0;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('flox_');
    out = StringBuffer();
    connections = 0;
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Map<String, Object?> envelope() =>
      jsonDecode(out.toString()) as Map<String, Object?>;
  Map<String, Object?> error() => envelope()['error'] as Map<String, Object?>;
  List<Map<String, Object?>> rows() =>
      (envelope()['rows'] as List<Object?>).cast<Map<String, Object?>>();
  String file(String name) => p.join(temp.path, name);

  Future<int> memory(FakeApp app, [List<String> arguments = const []]) {
    out.clear();
    return FloxRunner(
      out: out,
      err: StringBuffer(),
      commands: [
        MemoryCommand(
          out,
          connect: (_) async {
            connections++;
            return app;
          },
          now: () => DateTime.utc(2026, 12, 21, 10),
        ),
      ],
    ).execute(['memory', '--uri=ws://127.0.0.1:1/ws', ...arguments]);
  }

  test(
    'reports the heap of the running app after collecting garbage',
    () async {
      final app = FakeApp(heap: _heap(10));

      expect(await memory(app), 0);

      expect(app.memoryCalls, [true]);
      expect(app.closed, isTrue);
      expect(envelope()['operation'], 'memory');
      expect(envelope()['metrics'], containsPair('heap_used_bytes', 1320));
      expect(rows().first, containsPair('class', 'Order'));
      expect(envelope()['inputs'], isEmpty);
      expect(envelope()['provenance'], {
        'build_mode': 'profile',
        'os': 'android',
        'cpu': 'arm64',
        'process_unavailable': 'the app did not report its process id',
        'created_at': '2026-12-21T10:00:00.000Z',
        'after_gc': true,
        'snapshot': null,
      });
      expect(envelope()['metrics'], containsPair('process', null));
    },
  );

  group('with a device to ask', () {
    late FakeDevice device;
    late List<(String?, int?, String?)> asked;

    Future<int> onDevice(List<String> arguments) {
      out.clear();
      return FloxRunner(
        out: out,
        err: StringBuffer(),
        commands: [
          MemoryCommand(
            out,
            connect: (_) async => FakeApp(heap: _heap(10), pid: 4242),
            device: ({required os, required pid, serial}) async {
              asked.add((os, pid, serial));
              return device;
            },
            now: () => DateTime.utc(2026, 12, 21, 10),
          ),
        ],
      ).execute(['memory', '--uri=ws://127.0.0.1:1/ws', ...arguments]);
    }

    setUp(() {
      asked = [];
      device = FakeDevice(
        memory: {'native_heap_bytes': 4096, 'total_pss_bytes': 8192},
      );
    });

    test('adds the memory of the whole process and saves it', () async {
      expect(await onDevice(['--out=${file('a.json')}']), 0);

      expect(asked, [('android', 4242, null)]);
      expect(envelope()['metrics'], containsPair('process', device.memory));
      expect(
        envelope()['provenance'],
        allOf(
          containsPair('device_model', 'Pixel 8'),
          isNot(contains('process_unavailable')),
        ),
      );

      device = FakeDevice(
        memory: {'native_heap_bytes': 5096, 'total_pss_bytes': 8000},
      );
      await onDevice(['--baseline=${file('a.json')}', '--device=ABC']);

      expect(asked.last, ('android', 4242, 'ABC'));
      expect(
        envelope()['metrics'],
        containsPair('process_delta', {
          'native_heap_bytes': 1000,
          'total_pss_bytes': -192,
        }),
      );
    });

    test('--no-device-stats leaves the device alone', () async {
      await onDevice(['--no-device-stats']);

      expect(asked, isEmpty);
      expect(envelope()['metrics'], containsPair('process', null));
      expect(
        envelope()['limitations'],
        isNot(contains(contains('whole process'))),
      );
    });

    test('says when the device does not answer', () async {
      device = FakeDevice();

      await onDevice([]);

      expect(
        envelope()['limitations'],
        contains(contains('was not read: the device did not report it')),
      );
    });
  });

  test('--no-gc leaves the heap as it is', () async {
    final app = FakeApp(heap: _heap(10));

    await memory(app, ['--no-gc']);

    expect(app.memoryCalls, [false]);
  });

  test('--out saves a snapshot that --baseline measures growth from', () async {
    expect(
      await memory(FakeApp(heap: _heap(10)), ['--out=${file('a.json')}']),
      0,
    );
    expect(
      (envelope()['provenance'] as Map<String, Object?>)['snapshot'],
      p.absolute(file('a.json')),
    );
    expect(envelope()['inputs'], hasLength(1));

    expect(
      await memory(FakeApp(heap: _heap(110)), ['--baseline=${file('a.json')}']),
      0,
    );

    expect(envelope()['metrics'], containsPair('heap_used_delta_bytes', 3200));
    expect(rows().first, {
      'class': 'Order',
      'library': 'package:app/order.dart',
      'package': 'app',
      'instances': 110,
      'bytes': 3520,
      'instances_delta': 100,
      'bytes_delta': 3200,
    });
    expect(
      envelope()['provenance'],
      containsPair('baseline_created_at', '2026-12-21T10:00:00.000Z'),
    );
  });

  test('--baseline and --out may name the same file', () async {
    final path = file('rolling.json');
    await memory(FakeApp(heap: _heap(10)), ['--out=$path']);

    expect(
      await memory(FakeApp(heap: _heap(30)), [
        '--baseline=$path',
        '--out=$path',
      ]),
      0,
    );

    expect(rows().first, containsPair('instances_delta', 20));
    expect(MemorySnapshot.read(File(path)).$1.heapUsedBytes, 1000 + 30 * 32);
  });

  test('--snapshot reports on saved snapshots without an app', () async {
    await memory(FakeApp(heap: _heap(10)), ['--out=${file('a.json')}']);
    await memory(FakeApp(heap: _heap(40)), ['--out=${file('b.json')}']);
    connections = 0;

    final exitCode = await memory(FakeApp(), [
      '--snapshot=${file('b.json')}',
      '--baseline=${file('a.json')}',
      '--package=app',
      '--sort=instances',
    ]);

    expect(exitCode, 0);
    expect(connections, 0);
    expect(rows().single, containsPair('instances_delta', 30));
    expect(envelope()['inputs'], hasLength(2));
  });

  test('rejects options that contradict each other', () async {
    expect(await memory(FakeApp(heap: _heap(1)), ['--sort=growth']), 64);
    expect(error()['message'], contains('needs --baseline'));

    expect(
      await memory(FakeApp(heap: _heap(1)), [
        '--snapshot=${file('a.json')}',
        '--out=${file('b.json')}',
      ]),
      64,
    );

    expect(await memory(FakeApp(heap: _heap(1)), ['--sort growth']), 64);
    expect(error()['message'], contains('does not take any arguments'));
    expect(connections, 0);
  });

  test(
    'a missing baseline is a missing input, before the app is asked',
    () async {
      expect(
        await memory(FakeApp(heap: _heap(1)), [
          '--baseline=${file('none.json')}',
        ]),
        66,
      );
      expect(connections, 0);
    },
  );

  test(
    'a VM that does not report its heap is an unavailable capability',
    () async {
      expect(await memory(FakeApp()), 69);
      expect(error()['code'], 'UNAVAILABLE_CAPABILITY');
    },
  );

  test('a debug build is measured, with a warning', () async {
    final app = FakeApp(buildMode: BuildMode.debug, heap: _heap(1));

    expect(await memory(app), 0);

    expect(envelope()['limitations'], contains(contains('debug build')));
  });
}
