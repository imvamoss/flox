import 'dart:io';

import 'package:flox/src/memory/memory_report.dart';
import 'package:flox/src/memory/memory_snapshot.dart';
import 'package:flox/src/output/envelope.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _app = 'package:app/models.dart';

MemorySnapshot _snapshot(
  List<ClassUsage> classes, {
  int heapUsedBytes = 1000,
  bool afterGc = true,
  String buildMode = 'profile',
}) => MemorySnapshot(
  heapUsedBytes: heapUsedBytes,
  heapCapacityBytes: 4000,
  externalBytes: 50,
  afterGc: afterGc,
  classes: classes,
  provenance: {'build_mode': buildMode},
  createdAt: DateTime.utc(2026, 12, 21),
);

ClassUsage _usage(String name, int instances, int bytes, [String? library]) =>
    ClassUsage(
      name: name,
      library: library,
      instances: instances,
      bytes: bytes,
    );

final _before = _snapshot([
  _usage('Order', 10, 320, _app),
  _usage('_List', 40, 900, 'dart:core'),
  _usage('Code', 5, 2000),
  _usage('Banner', 2, 64, _app),
]);

final _after = _snapshot([
  _usage('Order', 110, 3520, _app),
  _usage('_List', 45, 1000, 'dart:core'),
  _usage('Code', 5, 2000),
  _usage('Cart', 1, 48, _app),
], heapUsedBytes: 4500);

void main() {
  group('ClassUsage.package', () {
    test('is the package, the SDK library, or vm', () {
      expect(_usage('A', 1, 1, 'package:app/src/a.dart').package, 'app');
      expect(_usage('A', 1, 1, 'dart:core').package, 'dart:core');
      expect(_usage('A', 1, 1, 'dart:ui/painting.dart').package, 'dart:ui');
      expect(_usage('Code', 1, 1).package, 'vm');
    });
  });

  group('memoryReport', () {
    test('lists the classes holding the most bytes', () {
      final evidence = memoryReport(snapshot: _after, top: 2);

      expect(evidence.metrics, {
        'heap_used_bytes': 4500,
        'heap_capacity_bytes': 4000,
        'external_bytes': 50,
        'class_count': 4,
        'class_instances': 161,
        'class_bytes': 6568,
        'process': null,
      });
      expect(evidence.rows, [
        {
          'class': 'Order',
          'library': _app,
          'package': 'app',
          'instances': 110,
          'bytes': 3520,
        },
        {
          'class': 'Code',
          'library': null,
          'package': 'vm',
          'instances': 5,
          'bytes': 2000,
        },
      ]);
      expect(evidence.rowsObserved, 4);
      expect(evidence.complete, isTrue);
    });

    test('can rank by instances and keep to one package', () {
      final byInstances = memoryReport(
        snapshot: _after,
        top: 10,
        sort: MemorySort.instances,
      );
      expect(byInstances.rows.map((row) => row['class']), [
        'Order',
        '_List',
        'Code',
        'Cart',
      ]);

      final app = memoryReport(snapshot: _after, top: 10, package: 'app');
      expect(app.rows.map((row) => row['class']), ['Order', 'Cart']);
      expect(app.metrics['package'], 'app');
      expect(app.metrics['class_bytes'], 3568);
      // The heap figures still describe the whole heap.
      expect(app.metrics['heap_used_bytes'], 4500);
    });

    test('with a baseline, ranks by growth and counts what changed', () {
      final evidence = memoryReport(
        snapshot: _after,
        baseline: _before,
        top: 10,
      );

      expect(evidence.metrics, containsPair('heap_used_delta_bytes', 3500));
      expect(evidence.metrics, containsPair('external_delta_bytes', 0));
      expect(evidence.metrics, containsPair('class_bytes_delta', 3284));
      expect(evidence.metrics, containsPair('grown_class_count', 3));
      expect(evidence.metrics, containsPair('shrunk_class_count', 1));
      expect(
        [
          for (final row in evidence.rows)
            (row['class'], row['instances_delta'], row['bytes_delta']),
        ],
        [
          ('Order', 100, 3200),
          ('_List', 5, 100),
          ('Cart', 1, 48),
          ('Code', 0, 0),
          // Gone since the baseline: listed with what it gave back.
          ('Banner', -2, -64),
        ],
      );
      expect(evidence.rows.last, containsPair('instances', 0));
      expect(evidence.limitations, contains(contains('not by itself a leak')));
    });

    test('with a baseline, can still rank by bytes', () {
      final evidence = memoryReport(
        snapshot: _after,
        baseline: _before,
        top: 1,
        sort: MemorySort.bytes,
      );

      expect(evidence.rows.single, containsPair('class', 'Order'));
      expect(evidence.rowsTruncated, isTrue);
    });

    test('adds up classes a snapshot lists twice', () {
      final evidence = memoryReport(
        snapshot: _snapshot([
          _usage('Order', 1, 32, _app),
          _usage('Order', 2, 64, _app),
          _usage('Order', 5, 10, 'package:other/order.dart'),
        ]),
        top: 10,
      );

      expect(
        [for (final row in evidence.rows) (row['package'], row['instances'])],
        [('app', 3), ('other', 5)],
      );
    });

    test('says when garbage was counted or the build is a debug one', () {
      final plain = memoryReport(snapshot: _after, top: 1).limitations;
      expect(plain, isNot(contains(contains('Garbage'))));
      expect(plain, isNot(contains(contains('debug'))));

      expect(
        memoryReport(
          snapshot: _snapshot(const [], afterGc: false, buildMode: 'debug'),
          top: 1,
        ).limitations,
        containsAll([
          contains('Garbage was not collected before this snapshot'),
          contains('debug build'),
          'No class matches.',
        ]),
      );
      expect(
        memoryReport(
          snapshot: _after,
          baseline: _snapshot(const [], afterGc: false),
          top: 1,
        ).limitations,
        contains(contains('Garbage was not collected before the baseline')),
      );
    });
  });

  group('MemorySnapshot', () {
    late Directory temp;
    setUp(() => temp = Directory.systemTemp.createTempSync('flox_'));
    tearDown(() => temp.deleteSync(recursive: true));

    test('reads back what it wrote', () {
      final file = File(p.join(temp.path, 'nested', 'snapshot.json'));

      final written = _after.write(file);
      final (read, ref) = MemorySnapshot.read(file);

      expect(ref.sha256, written.sha256);
      expect(ref.path, p.absolute(file.path));
      expect(read.heapUsedBytes, 4500);
      expect(read.afterGc, isTrue);
      expect(read.createdAt, DateTime.utc(2026, 12, 21));
      expect(read.provenance, {'build_mode': 'profile'});
      expect(
        memoryReport(snapshot: read, top: 10).rows,
        memoryReport(snapshot: _after, top: 10).rows,
      );
    });

    test('a missing file is a missing input', () {
      expect(
        () => MemorySnapshot.read(File(p.join(temp.path, 'absent.json'))),
        throwsA(
          isA<Failure>().having(
            (failure) => failure.code,
            'code',
            FailureCode.missingOrChangedInput,
          ),
        ),
      );
    });

    test('anything else is a decode failure', () {
      Matcher decodeFailure() => throwsA(
        isA<Failure>().having(
          (failure) => failure.code,
          'code',
          FailureCode.decodeFailure,
        ),
      );
      final file = File(p.join(temp.path, 'other.json'));

      for (final content in [
        'not json',
        '[]',
        '{"format": "flox.frames", "version": 1}',
        '{"format": "flox.memory", "version": 2}',
        '{"format": "flox.memory", "version": 1, "classes": 3}',
      ]) {
        file.writeAsStringSync(content);
        expect(() => MemorySnapshot.read(file), decodeFailure());
      }
    });
  });

  group('process memory', () {
    MemorySnapshot withProcess(Map<String, int>? process) => MemorySnapshot(
      heapUsedBytes: 10,
      heapCapacityBytes: 20,
      externalBytes: 0,
      afterGc: true,
      classes: const [],
      process: process,
    );

    test('is reported with what each category grew by', () {
      final evidence = memoryReport(
        snapshot: withProcess({
          'native_heap_bytes': 9000,
          'graphics_bytes': 500,
          'total_pss_bytes': 9500,
        }),
        baseline: withProcess({
          'native_heap_bytes': 4000,
          'total_pss_bytes': 4800,
          'stack_bytes': 1,
        }),
        top: 5,
      );

      expect(evidence.metrics['process'], {
        'native_heap_bytes': 9000,
        'graphics_bytes': 500,
        'total_pss_bytes': 9500,
      });
      expect(evidence.metrics['process_delta'], {
        'native_heap_bytes': 5000,
        'total_pss_bytes': 4700,
      });
      expect(evidence.limitations, contains(contains('dumpsys meminfo')));
    });

    test('has no growth when a side lacks it, and says so', () {
      final evidence = memoryReport(
        snapshot: withProcess({'total_pss_bytes': 9500}),
        baseline: withProcess(null),
        top: 5,
      );

      expect(evidence.metrics['process_delta'], isNull);
      expect(
        evidence.limitations,
        contains(contains('baseline has no process memory')),
      );
    });

    test('survives being saved', () {
      final temp = Directory.systemTemp.createTempSync('flox_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final file = File('${temp.path}/snapshot.json');

      withProcess({'total_pss_bytes': 9500}).write(file);

      expect(MemorySnapshot.read(file).$1.process, {'total_pss_bytes': 9500});
    });
  });
}
