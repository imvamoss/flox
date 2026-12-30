import 'package:flox/src/cpu/cpu_profile.dart';
import 'package:flox/src/cpu/cpu_report.dart';
import 'package:flox/src/frames/frame_timing.dart';
import 'package:flox/src/output/envelope.dart';
import 'package:flox/src/window.dart';
import 'package:test/test.dart';

import '../support/fake_app.dart';

/// Functions: 0 hot, 1 Tile.build, 2 Element.build, 3 main, 4 memcpy.
const _functions = [
  CpuFunction(name: 'hot', kind: 'Dart', uri: 'package:app/hot.dart', line: 7),
  CpuFunction(name: 'Tile.build', kind: 'Dart', uri: 'package:app/tile.dart'),
  CpuFunction(
    name: 'Element.build',
    kind: 'Dart',
    uri: 'package:flutter/src/widgets/framework.dart',
  ),
  CpuFunction(name: 'main', kind: 'Dart', uri: 'package:app/main.dart'),
  CpuFunction(name: 'memcpy', kind: 'Native'),
];

/// Clock start is 1000; samples are 1 ms apart.
const _profile = CpuProfile(
  samplePeriodUs: 1000,
  functions: _functions,
  samples: [
    CpuSample(1000, [0, 1, 2, 3]),
    CpuSample(2000, [0, 1, 2, 3]),
    CpuSample(3000, [0, 2, 3]),
    CpuSample(4000, [4, 1, 2, 3]),
    CpuSample(5000, [3]),
    CpuSample(6000, []),
  ],
);

void main() {
  group('CpuProfile.fromVmService', () {
    final vmJson = {
      'samplePeriod': 250,
      'functions': [
        {
          'kind': 'Dart',
          'resolvedUrl': 'file:///home/someone/app/lib/unused.dart',
          'function': {'type': '@Function', 'name': 'unused'},
        },
        {
          'kind': 'Dart',
          'resolvedUrl': 'file:///home/someone/app/lib/tile.dart',
          'function': {
            'type': '@Function',
            'name': '<anonymous closure>',
            'owner': {
              'type': '@Function',
              'name': 'build',
              'owner': {
                'type': '@Class',
                'name': 'Tile',
                'library': {'type': '@Library', 'uri': 'package:app/tile.dart'},
              },
            },
            'location': {
              'script': {'uri': 'package:app/tile.dart'},
              'line': 12,
            },
          },
        },
        {
          'kind': 'Dart',
          'resolvedUrl': '',
          'function': {
            'type': '@Function',
            'name': 'helper',
            'owner': {'type': '@Library', 'uri': 'package:app/helper.dart'},
          },
        },
        {
          'kind': 'Native',
          'resolvedUrl': '',
          'function': {'type': 'NativeFunction', 'name': 'memcpy'},
        },
        {
          'kind': 'Dart',
          'resolvedUrl': '',
          'function': {
            'type': '@Function',
            'name': 'drawFrame',
            'owner': {
              'type': '@Class',
              'name': '_Binding&BindingBase&SchedulerBinding&RendererBinding',
              'library': {'type': '@Library', 'uri': 'package:app/b.dart'},
            },
          },
        },
      ],
      'samples': [
        {
          'timestamp': 10,
          'stack': [3, 1],
        },
        {
          'timestamp': 20,
          'stack': [2, 1],
        },
      ],
    };

    test('keeps only sampled functions and renumbers the stacks', () {
      final profile = CpuProfile.fromVmService(vmJson);

      expect(profile.samplePeriodUs, 250);
      expect(profile.functions.map((f) => f.name), [
        'memcpy',
        'Tile.build.<anonymous closure>',
        'helper',
      ]);
      expect(profile.samples.map((s) => s.stack), [
        [0, 1],
        [2, 1],
      ]);
      expect(profile.samples.map((s) => s.timestampUs), [10, 20]);
    });

    test('names a mixin member after its mixin', () {
      final profile = CpuProfile.fromVmService({
        ...vmJson,
        'samples': [
          {
            'timestamp': 10,
            'stack': [4],
          },
        ],
      });

      expect(profile.functions.single.name, 'RendererBinding.drawFrame');
    });

    test('names unsymbolized code by its library file alone', () {
      final profile = CpuProfile.fromVmService({
        'samplePeriod': 1000,
        'functions': [
          for (final name in [
            '[Native] /data/app/~~x==/pkg-y==/base.apk!/lib/arm64/libapp.so+0x1f',
            '[Native] 32877862203500',
            'memcpy',
          ])
            {
              'kind': 'Native',
              'resolvedUrl': '',
              'function': {'type': 'NativeFunction', 'name': name},
            },
        ],
        'samples': [
          {
            'timestamp': 10,
            'stack': [0, 1, 2],
          },
        ],
      });

      expect(profile.functions.map((f) => f.name), [
        '[Native] libapp.so+0x1f',
        '[Native] 32877862203500',
        'memcpy',
      ]);
    });

    test('names files by import URI, never by local path', () {
      final profile = CpuProfile.fromVmService(vmJson);

      expect(profile.functions.map((f) => f.uri), [
        null,
        'package:app/tile.dart',
        'package:app/helper.dart',
      ]);
      expect(profile.functions[1].line, 12);
      expect(profile.toJson().toString(), isNot(contains('/home/someone')));
    });

    test('survives a round trip through its own JSON', () {
      final profile = CpuProfile.fromVmService(vmJson);

      expect(CpuProfile.fromJson(profile.toJson()).toJson(), profile.toJson());
    });
  });

  group('cpuTopReport', () {
    Evidence report({
      CpuSort sort = CpuSort.self,
      String? package,
      Window? window,
      int top = 10,
    }) => cpuTopReport(
      profile: _profile,
      clockStartUs: 1000,
      top: top,
      sort: sort,
      package: package,
      window: window,
    );

    test('ranks by self samples and counts each function once per sample', () {
      final evidence = report();

      expect(evidence.metrics, {
        'sample_count': 5,
        'samples_without_stack': 1,
        'sample_period_us': 1000,
        'covered_from_us': 0,
        'covered_to_us': 5000,
      });
      expect(evidence.rows.map((row) => row['function']), [
        'hot',
        'main',
        'memcpy',
        'Element.build',
        'Tile.build',
      ]);
      expect(evidence.rows.first, {
        'function': 'hot',
        'kind': 'Dart',
        'uri': 'package:app/hot.dart',
        'line': 7,
        'self_samples': 3,
        'self_percent': 60.0,
        'inclusive_samples': 3,
        'inclusive_percent': 60.0,
      });
      expect(evidence.complete, isTrue);
    });

    test('counts samples without a stack or a time, where it can', () {
      final profile = CpuProfile.fromJson(
        CpuProfile(
          samplePeriodUs: _profile.samplePeriodUs,
          functions: _profile.functions,
          samples: _profile.samples,
          untimedStackless: 4,
        ).toJson(),
      );
      Object? stackless(Window? window) =>
          cpuTopReport(
            profile: profile,
            clockStartUs: 1000,
            top: 0,
            window: window,
          ).metrics['samples_without_stack'];

      expect(stackless(null), 5);
      // They may lie inside the window or outside.
      expect(stackless(const Window(0, 2000)), isNull);
    });

    test('can rank by inclusive samples', () {
      final evidence = report(sort: CpuSort.inclusive);

      expect(evidence.rows.map((row) => row['function']).take(2), [
        'main',
        'Element.build',
      ]);
      expect(evidence.rows.first['inclusive_samples'], 5);
    });

    test('--package limits the rows but not the percentages', () {
      final evidence = report(package: 'app');

      expect(evidence.rows.map((row) => row['function']), [
        'hot',
        'main',
        'Tile.build',
      ]);
      expect(evidence.metrics['package_self_samples'], 4);
      expect(evidence.metrics['package_self_percent'], 80.0);
      expect(evidence.rows.first['self_percent'], 60.0);
    });

    test('a package name is not matched as a prefix of another', () {
      expect(report(package: 'ap').rows, isEmpty);
    });

    test('--window keeps samples by offset from the clock start', () {
      final evidence = report(window: const Window(2000, 4000));

      expect(evidence.metrics['sample_count'], 2);
      // The one sample without a stack lies outside the window.
      expect(evidence.metrics['samples_without_stack'], 0);
      expect(
        evidence.rows.where((row) => row['self_samples'] == 1),
        hasLength(2),
      );
      expect(
        evidence.rows.map((row) => row['function']),
        containsAll(['hot', 'memcpy']),
      );
    });

    test('--top withholds rows and says so', () {
      final evidence = report(top: 2);

      expect(evidence.rows, hasLength(2));
      expect(evidence.rowsObserved, 5);
      expect(evidence.rowsTruncated, isTrue);
      expect(evidence.complete, isTrue);
    });

    test('no samples gives null percentages and a limitation', () {
      final evidence = report(window: const Window(900000, 900001));

      expect(evidence.rows, isEmpty);
      expect(evidence.limitations, contains(contains('no CPU samples')));
    });
  });

  group('cpuPackagesReport', () {
    test('totals samples by package, once per sample', () {
      final evidence = cpuPackagesReport(
        profile: _profile,
        clockStartUs: 1000,
        top: 10,
      );

      expect(evidence.metrics['sample_count'], 5);
      expect(evidence.rows, [
        {
          'package': 'app',
          'functions': 3,
          'self_samples': 4,
          'self_percent': 80.0,
          'inclusive_samples': 5,
          'inclusive_percent': 100.0,
        },
        {
          'package': 'native',
          'functions': 1,
          'self_samples': 1,
          'self_percent': 20.0,
          'inclusive_samples': 1,
          'inclusive_percent': 20.0,
        },
        {
          'package': 'flutter',
          'functions': 1,
          'self_samples': 0,
          'self_percent': 0.0,
          'inclusive_samples': 4,
          'inclusive_percent': 80.0,
        },
      ]);
    });

    test('can rank by inclusive samples, and honours the window', () {
      final evidence = cpuPackagesReport(
        profile: _profile,
        clockStartUs: 1000,
        top: 10,
        sort: CpuSort.inclusive,
        window: const Window(0, 3000),
      );

      expect(evidence.metrics['sample_count'], 3);
      expect(evidence.rows.map((row) => row['package']), ['app', 'flutter']);
    });

    test('groups SDK libraries and unsymbolized code by library', () {
      final evidence = cpuPackagesReport(
        profile: const CpuProfile(
          samplePeriodUs: 1000,
          functions: [
            CpuFunction(name: 'print', kind: 'Dart', uri: 'dart:core'),
            CpuFunction(
              name: '_drawFrame',
              kind: 'Dart',
              uri: 'dart:ui/hooks.dart',
            ),
            CpuFunction(
              name: '[Native] libflutter.so+0x4c428c',
              kind: 'Native',
            ),
            CpuFunction(name: '[Native] libflutter.so+0x1f', kind: 'Native'),
            CpuFunction(name: '[Native] 2821fbad33bcdc', kind: 'Native'),
            CpuFunction(name: 'memcpy', kind: 'Native'),
          ],
          samples: [
            CpuSample(1000, [0, 1]),
            CpuSample(2000, [2, 3, 1]),
            CpuSample(3000, [4, 5]),
          ],
        ),
        clockStartUs: 1000,
        top: 10,
      );

      expect(
        {
          for (final row in evidence.rows)
            row['package']: (row['functions'], row['inclusive_samples']),
        },
        {
          'dart:core': (1, 1),
          'dart:ui': (1, 2),
          'libflutter.so': (2, 1),
          'native': (2, 1),
        },
      );
    });
  });

  group('coverage', () {
    // The clock starts at 1000 and the first sample kept is 50 ms later.
    const late = CpuProfile(
      samplePeriodUs: 1000,
      functions: _functions,
      samples: [
        CpuSample(51000, [0, 3]),
        CpuSample(52000, [0, 3]),
        CpuSample(90000, [3]),
      ],
    );
    // Two builds, 21 ms in all, that ended before that first sample.
    final unsampled = [
      frame(1, startUs: 2000, buildUs: 12000),
      frame(2, startUs: 20000, buildUs: 9000),
    ];

    Evidence top(List<FrameTiming> frames, {Window? window}) => cpuTopReport(
      profile: late,
      clockStartUs: 1000,
      top: 10,
      frames: frames,
      window: window,
    );

    test('says where the samples begin and end', () {
      final evidence = top(const []);

      expect(evidence.metrics['covered_from_us'], 50000);
      expect(evidence.metrics['covered_to_us'], 89000);
      expect(evidence.complete, isTrue);
    });

    test('builds that no sample saw mean the earliest samples were lost', () {
      final evidence = top(unsampled);

      expect(evidence.complete, isFalse);
      expect(
        evidence.limitations,
        contains(contains('2 frames spent 21000 microseconds building')),
      );
    });

    test('a little unsampled build time can be chance', () {
      expect(top(unsampled.take(1).toList()).complete, isTrue);
    });

    test('a build still running at the first sample was not missed', () {
      final evidence = top([
        ...unsampled.take(1),
        frame(2, startUs: 20000, buildUs: 40000),
      ]);

      expect(evidence.complete, isTrue);
    });

    test('a window that starts after the loss is complete', () {
      final evidence = top(unsampled, window: const Window(50000, 60000));

      expect(evidence.complete, isTrue);
      expect(evidence.metrics['sample_count'], 2);
    });

    test('a window before the first sample says its samples were lost', () {
      final evidence = top(unsampled, window: const Window(0, 30000));

      expect(evidence.complete, isFalse);
      expect(evidence.metrics['sample_count'], 0);
      expect(
        evidence.limitations,
        contains(contains('window ends before covered_from_us')),
      );
      expect(
        evidence.limitations,
        isNot(contains(contains('may have been idle'))),
      );
    });

    test('the callers view carries the same check', () {
      final evidence = cpuCallersReport(
        profile: late,
        clockStartUs: 1000,
        function: 'hot',
        top: 10,
        frames: unsampled,
      );

      expect(evidence.complete, isFalse);
      expect(evidence.metrics['covered_from_us'], 50000);
      expect(evidence.limitations, contains(contains('lost its earliest')));
    });

    test('a profile without samples covers nothing and claims no loss', () {
      final evidence = cpuTopReport(
        profile: const CpuProfile(
          samplePeriodUs: 1000,
          functions: [],
          samples: [],
        ),
        clockStartUs: 1000,
        top: 10,
        frames: unsampled,
      );

      expect(evidence.metrics['covered_from_us'], isNull);
      expect(evidence.complete, isTrue);
      expect(evidence.limitations, contains(contains('may have been idle')));
    });
  });

  test('every view says when the app did not locate its functions', () {
    final profile = CpuProfile.fromJson(
      CpuProfile(
        samplePeriodUs: _profile.samplePeriodUs,
        functions: _profile.functions,
        samples: _profile.samples,
        locationsIncomplete: true,
      ).toJson(),
    );

    for (final (evidence, complete) in [
      (cpuTopReport(profile: _profile, clockStartUs: 1000, top: 1), true),
      (cpuTopReport(profile: profile, clockStartUs: 1000, top: 1), false),
      (cpuPackagesReport(profile: profile, clockStartUs: 1000, top: 1), false),
      (
        cpuCallersReport(
          profile: profile,
          clockStartUs: 1000,
          function: 'hot',
          top: 1,
        ),
        false,
      ),
    ]) {
      expect(evidence.complete, complete);
      expect(
        evidence.limitations.any(
          (text) => text.contains('did not say where all of its functions'),
        ),
        !complete,
      );
    }
  });

  group('cpuCallersReport', () {
    Evidence callers(String function, {Window? window}) => cpuCallersReport(
      profile: _profile,
      clockStartUs: 1000,
      function: function,
      top: 10,
      window: window,
    );

    test('lists direct callers with their share of the function', () {
      final evidence = callers('hot');

      expect(evidence.metrics['inclusive_samples'], 3);
      expect(evidence.metrics['self_samples'], 3);
      expect(evidence.rows, [
        {
          'function': 'Tile.build',
          'kind': 'Dart',
          'uri': 'package:app/tile.dart',
          'line': null,
          'samples': 2,
          'percent': 66.7,
        },
        {
          'function': 'Element.build',
          'kind': 'Dart',
          'uri': 'package:flutter/src/widgets/framework.dart',
          'line': null,
          'samples': 1,
          'percent': 33.3,
        },
      ]);
    });

    test('matches the last part of a qualified name and combines matches', () {
      final evidence = callers('build');

      expect(evidence.metrics['matched_functions'], [
        'Element.build',
        'Tile.build',
      ]);
      expect(evidence.metrics['inclusive_samples'], 4);
      expect(evidence.limitations, contains(contains('2 functions match')));
    });

    test('finds a constructor with or without its new', () {
      const profile = CpuProfile(
        samplePeriodUs: 1000,
        functions: [
          CpuFunction(name: 'new TextStyle', kind: 'Dart'),
          CpuFunction(name: 'new List.generate', kind: 'Dart'),
          CpuFunction(name: 'renew', kind: 'Dart'),
        ],
        samples: [
          CpuSample(1000, [0, 1, 2]),
        ],
      );
      Object? matched(String function) =>
          cpuCallersReport(
            profile: profile,
            clockStartUs: 1000,
            function: function,
            top: 10,
          ).metrics['matched_functions'];

      expect(matched('TextStyle'), ['new TextStyle']);
      expect(matched('new TextStyle'), ['new TextStyle']);
      expect(matched('List.generate'), ['new List.generate']);
      expect(matched('new List.generate'), ['new List.generate']);
      expect(matched('generate'), ['new List.generate']);
      expect(() => matched('Style'), throwsA(isA<Failure>()));
    });

    test('a function at the bottom of the stack is called from the root', () {
      final evidence = callers('main');

      expect(evidence.rows.single['function'], '<root>');
      expect(evidence.rows.single['samples'], 5);
    });

    test('an unknown function is invalid input', () {
      expect(
        () => callers('nope'),
        throwsA(
          isA<Failure>().having(
            (failure) => failure.code,
            'code',
            FailureCode.invalidInput,
          ),
        ),
      );
    });
  });
}
