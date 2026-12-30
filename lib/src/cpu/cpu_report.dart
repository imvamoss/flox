import 'dart:math' as math;

import '../frames/frame_timing.dart';
import '../output/envelope.dart';
import '../window.dart';
import 'cpu_profile.dart';

enum CpuSort { self, inclusive }

const _root = -1;

/// Ranks the sampled functions of [profile].
///
/// With [package], rows are limited to that package's functions; percentages
/// stay relative to every sample in the [window]. [frames] are the frames of
/// the same recording; they reveal whether its earliest samples were lost.
Evidence cpuTopReport({
  required CpuProfile profile,
  required int clockStartUs,
  required int top,
  CpuSort sort = CpuSort.self,
  String? package,
  Window? window,
  List<FrameTiming> frames = const [],
  List<InputRef> inputs = const [],
  Map<String, Object?> provenance = const {},
}) {
  final samples = _samplesIn(profile, clockStartUs, window);
  final coverage = _Coverage(profile, clockStartUs, frames);
  final self = <int, int>{};
  final inclusive = <int, int>{};
  for (final sample in samples) {
    _increment(self, sample.stack.first);
    for (final index in sample.stack.toSet()) {
      _increment(inclusive, index);
    }
  }

  final prefix = package == null ? null : 'package:$package/';
  final ranked = [
    for (final index in inclusive.keys)
      if (prefix == null ||
          (profile.functions[index].uri?.startsWith(prefix) ?? false))
        index,
  ]..sort((a, b) {
    final primary = sort == CpuSort.self ? self : inclusive;
    final secondary = sort == CpuSort.self ? inclusive : self;
    for (final counts in [primary, secondary]) {
      final order = (counts[b] ?? 0).compareTo(counts[a] ?? 0);
      if (order != 0) return order;
    }
    return profile.functions[a].name.compareTo(profile.functions[b].name);
  });

  final packageSelf = ranked.fold(0, (sum, index) => sum + (self[index] ?? 0));
  return Evidence(
    inputs: inputs,
    provenance: provenance,
    metrics: {
      'sample_count': samples.length,
      'samples_without_stack': _stacklessIn(profile, clockStartUs, window),
      'sample_period_us': profile.samplePeriodUs,
      ...coverage.metrics,
      if (package != null) ...{
        'package': package,
        'package_self_samples': packageSelf,
        'package_self_percent': _percent(packageSelf, samples.length),
      },
    },
    rows: [
      for (final index in ranked.take(top))
        {
          ..._describe(profile.functions[index]),
          'self_samples': self[index] ?? 0,
          'self_percent': _percent(self[index] ?? 0, samples.length),
          'inclusive_samples': inclusive[index],
          'inclusive_percent': _percent(inclusive[index]!, samples.length),
        },
    ],
    rowsObserved: ranked.length,
    coverageComplete:
        coverage.completeFor(window) && !profile.locationsIncomplete,
    limitations: [
      ..._samplingLimitations(profile, samples, coverage, window),
      'Inclusive counts include callees, so rows overlap and do not add up.',
    ],
  );
}

/// Totals the samples of [profile] by the package their code belongs to.
///
/// Dart SDK libraries are listed one by one (`dart:ui`), and code without
/// symbols by its library file (`libflutter.so`). The place to start on a
/// large app, where the functions are too many to read through.
Evidence cpuPackagesReport({
  required CpuProfile profile,
  required int clockStartUs,
  required int top,
  CpuSort sort = CpuSort.self,
  Window? window,
  List<FrameTiming> frames = const [],
  List<InputRef> inputs = const [],
  Map<String, Object?> provenance = const {},
}) {
  final samples = _samplesIn(profile, clockStartUs, window);
  final coverage = _Coverage(profile, clockStartUs, frames);
  final groups = [for (final function in profile.functions) _groupOf(function)];
  final self = <String, int>{};
  final inclusive = <String, int>{};
  final functions = <String, Set<int>>{};
  for (final sample in samples) {
    _increment(self, groups[sample.stack.first]);
    for (final group in {for (final index in sample.stack) groups[index]}) {
      _increment(inclusive, group);
    }
    for (final index in sample.stack) {
      functions.putIfAbsent(groups[index], () => {}).add(index);
    }
  }

  final ranked =
      inclusive.keys.toList()..sort((a, b) {
        final primary = sort == CpuSort.self ? self : inclusive;
        final secondary = sort == CpuSort.self ? inclusive : self;
        for (final counts in [primary, secondary]) {
          final order = (counts[b] ?? 0).compareTo(counts[a] ?? 0);
          if (order != 0) return order;
        }
        return a.compareTo(b);
      });

  return Evidence(
    inputs: inputs,
    provenance: provenance,
    metrics: {
      'sample_count': samples.length,
      'samples_without_stack': _stacklessIn(profile, clockStartUs, window),
      'sample_period_us': profile.samplePeriodUs,
      ...coverage.metrics,
    },
    rows: [
      for (final group in ranked.take(top))
        {
          'package': group,
          'functions': functions[group]!.length,
          'self_samples': self[group] ?? 0,
          'self_percent': _percent(self[group] ?? 0, samples.length),
          'inclusive_samples': inclusive[group],
          'inclusive_percent': _percent(inclusive[group]!, samples.length),
        },
    ],
    rowsObserved: ranked.length,
    coverageComplete:
        coverage.completeFor(window) && !profile.locationsIncomplete,
    limitations: [
      ..._samplingLimitations(profile, samples, coverage, window),
      'A sample counts as inclusive for every package on its stack, so '
          'inclusive rows overlap and do not add up. Self samples do add up.',
    ],
  );
}

final _nativeLibrary = RegExp(r'^\[Native\] (.+)\+0x[0-9a-f]+$');

/// The package, SDK library or native library that [function] belongs to.
String _groupOf(CpuFunction function) {
  final uri = function.uri;
  if (uri != null) {
    if (uri.startsWith('package:')) {
      return uri.substring('package:'.length).split('/').first;
    }
    if (uri.startsWith('dart:')) return uri.split('/').first;
  }
  return _nativeLibrary.firstMatch(function.name)?[1] ??
      function.kind.toLowerCase();
}

/// Lists the direct callers of every sampled function named [function],
/// either exactly or as the last part of a qualified name. The `new` before
/// a constructor does not have to be given.
Evidence cpuCallersReport({
  required CpuProfile profile,
  required int clockStartUs,
  required String function,
  required int top,
  Window? window,
  List<FrameTiming> frames = const [],
  List<InputRef> inputs = const [],
  Map<String, Object?> provenance = const {},
}) {
  final matches = {
    for (final (index, candidate) in profile.functions.indexed)
      if (_isNamed(candidate.name, function)) index,
  };
  if (matches.isEmpty) {
    throw Failure(
      FailureCode.invalidInput,
      'No sampled function is named "$function".',
      remediation:
          'Run `flox report --view cpu-top` on the recording to see the '
          'function names it contains.',
    );
  }

  final samples = _samplesIn(profile, clockStartUs, window);
  final coverage = _Coverage(profile, clockStartUs, frames);
  final callers = <int, int>{};
  var inclusive = 0;
  var self = 0;
  for (final sample in samples) {
    final stack = sample.stack;
    final callersInSample = <int>{
      for (final (depth, index) in stack.indexed)
        if (matches.contains(index))
          depth + 1 < stack.length ? stack[depth + 1] : _root,
    };
    if (callersInSample.isEmpty) continue;
    inclusive++;
    if (matches.contains(stack.first)) self++;
    for (final index in callersInSample) {
      _increment(callers, index);
    }
  }

  final ranked =
      callers.keys.toList()..sort((a, b) {
        final order = callers[b]!.compareTo(callers[a]!);
        return order != 0
            ? order
            : _name(profile, a).compareTo(_name(profile, b));
      });
  final matched = [for (final index in matches) profile.functions[index].name]
    ..sort();
  return Evidence(
    inputs: inputs,
    provenance: provenance,
    metrics: {
      'function': function,
      'matched_function_count': matched.length,
      'matched_functions': matched.take(10).toList(),
      'sample_count': samples.length,
      'inclusive_samples': inclusive,
      'self_samples': self,
      ...coverage.metrics,
    },
    rows: [
      for (final index in ranked.take(top))
        {
          if (index == _root) ...{
            'function': '<root>',
            'kind': null,
            'uri': null,
            'line': null,
          } else
            ..._describe(profile.functions[index]),
          'samples': callers[index],
          'percent': _percent(callers[index]!, inclusive),
        },
    ],
    rowsObserved: ranked.length,
    coverageComplete:
        coverage.completeFor(window) && !profile.locationsIncomplete,
    limitations: [
      ..._samplingLimitations(profile, samples, coverage, window),
      'A caller is counted once per sample in which it calls the function, so '
          'percentages are of the function\'s inclusive samples.',
      'The compiler inlines small functions, and an inlined function has no '
          'frame of its own. A caller listed here can therefore sit one or '
          'more levels above the code that makes the call.',
      if (matched.length > 1)
        '${matched.length} functions match "$function"; their callers are '
            'combined. Pass a qualified name to separate them.',
    ],
  );
}

bool _isNamed(String name, String wanted) {
  String bare(String name) =>
      name.startsWith('new ') ? name.substring('new '.length) : name;
  return bare(name) == bare(wanted) || name.endsWith('.${bare(wanted)}');
}

/// How many samples in [window] have no stack; null when some have no known
/// time either, and may lie inside the window or outside.
int? _stacklessIn(CpuProfile profile, int clockStartUs, Window? window) {
  if (window != null && profile.untimedStackless > 0) return null;
  return profile.untimedStackless +
      profile.samples
          .where(
            (sample) =>
                sample.stack.isEmpty &&
                (window == null ||
                    window.contains(sample.timestampUs - clockStartUs)),
          )
          .length;
}

/// The samples in [window] that have a stack. The VM occasionally records a
/// sample without one; it cannot be attributed to any function.
List<CpuSample> _samplesIn(
  CpuProfile profile,
  int clockStartUs,
  Window? window,
) => [
  for (final sample in profile.samples)
    if (sample.stack.isNotEmpty &&
        (window == null || window.contains(sample.timestampUs - clockStartUs)))
      sample,
];

/// The span of a recording that its CPU samples cover.
///
/// The VM keeps samples in a ring buffer, so a long recording holds only its
/// most recent ones. Frames that spent time building before the first sample
/// prove that earlier samples were overwritten.
final class _Coverage {
  _Coverage(CpuProfile profile, int clockStartUs, List<FrameTiming> frames) {
    if (profile.samples.isEmpty) return;
    final times = profile.samples.map((sample) => sample.timestampUs);
    final firstUs = times.reduce(math.min);
    fromUs = firstUs - clockStartUs;
    toUs = times.reduce(math.max) - clockStartUs;
    for (final frame in frames) {
      if (frame.startUs + frame.buildUs <= firstUs) {
        unsampledFrames++;
        unsampledBuildUs += frame.buildUs;
      }
    }
    // A build is sampled about once per period. Twenty periods of building
    // without a single sample is not chance.
    lostStart = unsampledBuildUs >= 20 * profile.samplePeriodUs;
  }

  /// Offsets from the start of the recording; null without samples.
  int? fromUs;
  int? toUs;

  /// Frames whose build ended before the first sample, and their build time.
  int unsampledFrames = 0;
  int unsampledBuildUs = 0;
  bool lostStart = false;

  Map<String, Object?> get metrics => {
    'covered_from_us': fromUs,
    'covered_to_us': toUs,
  };

  /// Whether the samples cover all of [window], or of the recording.
  bool completeFor(Window? window) =>
      !lostStart || (window != null && window.startUs >= fromUs!);

  /// Whether [window] ends before the samples begin.
  bool precedes(Window? window) =>
      lostStart && window != null && window.endUs <= fromUs!;
}

List<String> _samplingLimitations(
  CpuProfile profile,
  List<CpuSample> samples,
  _Coverage coverage,
  Window? window,
) => [
  'The VM samples threads that run Dart code. Work on the raster and '
      'platform threads does not appear.',
  'Stacks are sampled about every ${profile.samplePeriodUs} microseconds, '
      'and some ticks are missed. Use sample counts to rank functions, not '
      'to measure time: take durations from frame timings or timeline '
      'slices.',
  'The VM keeps samples in a fixed-size buffer and overwrites the oldest. '
      'covered_from_us is where this recording\'s samples begin.',
  if (coverage.lostStart)
    'This recording lost its earliest CPU samples: '
        '${coverage.unsampledFrames} frames spent '
        '${coverage.unsampledBuildUs} microseconds building before '
        'covered_from_us. The samples describe only the recording from '
        'there on. Record a shorter span to cover all of it.',
  if (profile.locationsIncomplete)
    'The app did not say where all of its functions are defined, so some '
        'have no file or no line. A function without a file counts under '
        '`dart` in the cpu-packages view, and --package leaves it out. The '
        'sample counts are not affected. Record again for the rest.',
  if (coverage.precedes(window))
    'The window ends before covered_from_us, so its samples were lost.'
  else if (samples.isEmpty)
    'There are no CPU samples here. The app may have been idle.',
];

Map<String, Object?> _describe(CpuFunction function) => {
  'function': function.name,
  'kind': function.kind,
  'uri': function.uri,
  'line': function.line,
};

String _name(CpuProfile profile, int index) =>
    index == _root ? '' : profile.functions[index].name;

void _increment<K>(Map<K, int> counts, K key) =>
    counts.update(key, (count) => count + 1, ifAbsent: () => 1);

double? _percent(int part, int whole) =>
    whole == 0 ? null : (part * 1000 / whole).round() / 10;
