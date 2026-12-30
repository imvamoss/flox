/// A function that appeared in at least one CPU sample.
final class CpuFunction {
  const CpuFunction({
    required this.name,
    required this.kind,
    this.uri,
    this.line,
  });

  factory CpuFunction.fromJson(Map<String, Object?> json) => CpuFunction(
    name: json['name'] as String,
    kind: json['kind'] as String,
    uri: json['uri'] as String?,
    line: json['line'] as int?,
  );

  /// Qualified by class and enclosing function, e.g. `Foo.build.<closure>`.
  final String name;

  /// As the VM reports it: `Dart`, `Native`, `Stub`, `Tag` or `Collected`.
  final String kind;

  /// The `package:` or `dart:` URI of the defining file; null for native code.
  final String? uri;

  final int? line;

  /// Code without symbols is named after the library file and an offset,
  /// with the file's whole path on the device.
  static final _unsymbolized = RegExp(r'^\[Native\] .*/([^/]+)$');

  /// [name] as the VM gives it, without the directory: that is where this
  /// install happens to live on the device.
  static String displayName(String name) => switch (_unsymbolized.firstMatch(
    name,
  )) {
    final match? => '[Native] ${match[1]}',
    null => name,
  };

  Map<String, Object?> toJson() => {
    'name': name,
    'kind': kind,
    'uri': uri,
    'line': line,
  };
}

/// One stack captured by the VM's sampling profiler.
final class CpuSample {
  const CpuSample(this.timestampUs, this.stack);

  /// On the device's monotonic clock.
  final int timestampUs;

  /// Indexes into [CpuProfile.functions], innermost frame first.
  final List<int> stack;
}

/// The CPU samples of one recording, reduced to the functions they mention.
final class CpuProfile {
  const CpuProfile({
    required this.samplePeriodUs,
    required this.functions,
    required this.samples,
    this.untimedStackless = 0,
    this.locationsIncomplete = false,
  });

  /// Reads the JSON of a VM Service `CpuSamples` response.
  ///
  /// The response lists every function in the program and their local file
  /// paths. Only sampled functions are kept, identified by their import URI.
  factory CpuProfile.fromVmService(Map<String, Object?> json) {
    final all =
        (json['functions'] as List<Object?>).cast<Map<String, Object?>>();
    final indexes = <int, int>{};
    final functions = <CpuFunction>[];
    final samples = [
      for (final sample
          in (json['samples'] as List<Object?>).cast<Map<String, Object?>>())
        CpuSample(sample['timestamp'] as int, [
          for (final index in (sample['stack'] as List<Object?>).cast<int>())
            indexes.putIfAbsent(index, () {
              functions.add(_function(all[index]));
              return functions.length - 1;
            }),
        ]),
    ];
    return CpuProfile(
      samplePeriodUs: json['samplePeriod'] as int,
      functions: functions,
      samples: samples,
    );
  }

  factory CpuProfile.fromJson(Map<String, Object?> json) => CpuProfile(
    samplePeriodUs: json['sample_period_us'] as int,
    functions: [
      for (final function in json['functions'] as List<Object?>)
        CpuFunction.fromJson(function as Map<String, Object?>),
    ],
    samples: [
      for (final sample
          in (json['samples'] as List<Object?>).cast<Map<String, Object?>>())
        CpuSample(
          sample['t'] as int,
          (sample['s'] as List<Object?>).cast<int>(),
        ),
    ],
    untimedStackless: json['untimed_stackless'] as int? ?? 0,
    locationsIncomplete: json['locations_incomplete'] as bool? ?? false,
  );

  final int samplePeriodUs;
  final List<CpuFunction> functions;
  final List<CpuSample> samples;

  /// Samples without a stack that the VM counted and did not list, so that
  /// their time is not known. They are not in [samples].
  final int untimedStackless;

  /// Whether the app failed to say where some of [functions] are defined.
  final bool locationsIncomplete;

  Map<String, Object?> toJson() => {
    'sample_period_us': samplePeriodUs,
    'functions': [for (final function in functions) function.toJson()],
    'samples': [
      for (final sample in samples)
        {'t': sample.timestampUs, 's': sample.stack},
    ],
    if (untimedStackless > 0) 'untimed_stackless': untimedStackless,
    if (locationsIncomplete) 'locations_incomplete': true,
  };

  static CpuFunction _function(Map<String, Object?> profileFunction) {
    final function = profileFunction['function'] as Map<String, Object?>;
    final location = function['location'] as Map<String, Object?>?;
    final script = location?['script'] as Map<String, Object?>?;
    return CpuFunction(
      name: _qualifiedName(function),
      kind: profileFunction['kind'] as String,
      uri: script?['uri'] as String? ?? _libraryUri(function),
      line: location?['line'] as int?,
    );
  }

  static String _qualifiedName(Map<String, Object?> function) {
    final name = CpuFunction.displayName(
      function['name'] as String? ?? '<unknown>',
    );
    final owner = function['owner'] as Map<String, Object?>?;
    return switch (owner?['type']) {
      // A mixin application is named after everything it combines, as in
      // `_Binding&BindingBase&SchedulerBinding`. Its members come from the
      // last mixin, which is the name a reader can look up.
      '@Class' => '${(owner!['name'] as String).split('&').last}.$name',
      '@Function' => '${_qualifiedName(owner!)}.$name',
      _ => name,
    };
  }

  static String? _libraryUri(Map<String, Object?> function) {
    final owner = function['owner'] as Map<String, Object?>?;
    return switch (owner?['type']) {
      '@Library' => owner!['uri'] as String?,
      '@Class' =>
        (owner!['library'] as Map<String, Object?>?)?['uri'] as String?,
      '@Function' => _libraryUri(owner!),
      _ => null,
    };
  }
}
