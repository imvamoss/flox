import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../output/envelope.dart';
import '../version.dart';

/// The live objects of one class.
final class ClassUsage {
  const ClassUsage({
    required this.name,
    required this.library,
    required this.instances,
    required this.bytes,
  });

  factory ClassUsage.fromJson(Map<String, Object?> json) => ClassUsage(
    name: json['class'] as String,
    library: json['library'] as String?,
    instances: json['instances'] as int,
    bytes: json['bytes'] as int,
  );

  final String name;

  /// The URI of the library that declares the class; null for the VM's own
  /// structures, such as compiled code.
  final String? library;

  final int instances;

  /// The size of the objects themselves, not of what they refer to.
  final int bytes;

  /// The package, or the SDK library, that declares the class; `vm` for
  /// the VM's own structures.
  String get package {
    final uri = library;
    if (uri == null || uri.isEmpty) return 'vm';
    return uri.startsWith('package:')
        ? uri.substring('package:'.length).split('/').first
        : uri.split('/').first;
  }

  Map<String, Object?> toJson() => {
    'class': name,
    'library': library,
    'instances': instances,
    'bytes': bytes,
  };
}

/// The Dart heap of an app's main isolate at one moment, by class.
final class MemorySnapshot {
  const MemorySnapshot({
    required this.heapUsedBytes,
    required this.heapCapacityBytes,
    required this.externalBytes,
    required this.afterGc,
    required this.classes,
    this.process,
    this.provenance = const {},
    this.createdAt,
  });

  static const _format = 'flox.memory';
  static const _formatVersion = 1;

  final int heapUsedBytes;
  final int heapCapacityBytes;

  /// Memory outside the heap that Dart objects keep alive, such as the
  /// bytes behind a typed-data view.
  final int externalBytes;

  /// Whether garbage was collected first, so that only objects still in
  /// use were counted.
  final bool afterGc;

  /// The classes with live objects.
  final List<ClassUsage> classes;

  /// The memory of the app's whole process by category, in bytes, as its
  /// operating system counts it; null when the device was not asked or did
  /// not say.
  final Map<String, int>? process;

  /// Where the snapshot was taken: build mode, operating system, CPU.
  final Map<String, Object?> provenance;

  final DateTime? createdAt;

  MemorySnapshot taken({
    required Map<String, Object?> provenance,
    required DateTime createdAt,
    Map<String, int>? process,
  }) => MemorySnapshot(
    heapUsedBytes: heapUsedBytes,
    heapCapacityBytes: heapCapacityBytes,
    externalBytes: externalBytes,
    afterGc: afterGc,
    classes: classes,
    process: process,
    provenance: provenance,
    createdAt: createdAt,
  );

  /// Writes the snapshot to [file], replacing what is there.
  InputRef write(File file) {
    final bytes = utf8.encode(
      jsonEncode({
        'format': _format,
        'version': _formatVersion,
        'flox_version': packageVersion,
        'created_at': createdAt?.toUtc().toIso8601String(),
        'provenance': provenance,
        'after_gc': afterGc,
        'heap_used_bytes': heapUsedBytes,
        'heap_capacity_bytes': heapCapacityBytes,
        'external_bytes': externalBytes,
        if (process != null) 'process': process,
        'classes': [for (final usage in classes) usage.toJson()],
      }),
    );
    try {
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(bytes);
    } on FileSystemException catch (error) {
      throw Failure(
        FailureCode.ioFailure,
        'Could not write the snapshot to ${file.path}: ${error.message}',
      );
    }
    return InputRef(
      path: p.absolute(file.path),
      sha256: sha256.convert(bytes).toString(),
    );
  }

  /// Reads a snapshot that [write] saved.
  static (MemorySnapshot, InputRef) read(File file) {
    final List<int> bytes;
    try {
      bytes = file.readAsBytesSync();
    } on PathNotFoundException {
      throw Failure(
        FailureCode.missingOrChangedInput,
        '${file.path} does not exist.',
        remediation: 'Pass a file that `flox memory --out` wrote.',
      );
    } on FileSystemException catch (error) {
      throw Failure(
        FailureCode.ioFailure,
        'Could not read ${file.path}: ${error.message}',
      );
    }
    try {
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      if (json['format'] != _format || json['version'] != _formatVersion) {
        throw FormatException(
          'expected format $_format version $_formatVersion',
        );
      }
      final createdAt = json['created_at'] as String?;
      return (
        MemorySnapshot(
          heapUsedBytes: json['heap_used_bytes'] as int,
          heapCapacityBytes: json['heap_capacity_bytes'] as int,
          externalBytes: json['external_bytes'] as int,
          afterGc: json['after_gc'] as bool,
          classes: [
            for (final usage in json['classes'] as List<Object?>)
              ClassUsage.fromJson(usage as Map<String, Object?>),
          ],
          process: (json['process'] as Map<String, Object?>?)?.cast(),
          provenance: json['provenance'] as Map<String, Object?>,
          createdAt: createdAt == null ? null : DateTime.parse(createdAt),
        ),
        InputRef(
          path: p.absolute(file.path),
          sha256: sha256.convert(bytes).toString(),
        ),
      );
    } catch (error) {
      throw Failure(
        FailureCode.decodeFailure,
        '${file.path} is not a flox memory snapshot: $error',
        remediation: 'Pass a file that `flox memory --out` wrote.',
      );
    }
  }
}
