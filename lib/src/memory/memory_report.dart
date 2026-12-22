import '../output/envelope.dart';
import 'memory_snapshot.dart';

enum MemorySort { bytes, instances, growth }

/// Lists the classes of [snapshot] that hold the most memory.
///
/// With [baseline], an earlier snapshot of the same app, every row also
/// says how much the class grew since, and rows are ranked by that growth
/// unless [sort] says otherwise. With [package], only classes that package
/// declares are listed.
Evidence memoryReport({
  required MemorySnapshot snapshot,
  required int top,
  MemorySnapshot? baseline,
  MemorySort? sort,
  String? package,
  List<InputRef> inputs = const [],
  Map<String, Object?> provenance = const {},
}) {
  final order =
      sort ?? (baseline == null ? MemorySort.bytes : MemorySort.growth);
  final now = _byClass(snapshot, package);
  final before = baseline == null ? null : _byClass(baseline, package);

  final rows = [
    for (final key in {...now.keys, ...?before?.keys})
      _Row(
        key,
        instances: now[key]?.instances ?? 0,
        bytes: now[key]?.bytes ?? 0,
        instancesBefore: before?[key]?.instances ?? 0,
        bytesBefore: before?[key]?.bytes ?? 0,
      ),
  ]..sort((a, b) {
    final byOrder = switch (order) {
      MemorySort.bytes => b.bytes.compareTo(a.bytes),
      MemorySort.instances => b.instances.compareTo(a.instances),
      MemorySort.growth => b.bytesDelta.compareTo(a.bytesDelta),
    };
    if (byOrder != 0) return byOrder;
    final byBytes = b.bytes.compareTo(a.bytes);
    if (byBytes != 0) return byBytes;
    final byName = a.key.name.compareTo(b.key.name);
    return byName != 0
        ? byName
        : (a.key.library ?? '').compareTo(b.key.library ?? '');
  });

  return Evidence(
    inputs: inputs,
    provenance: provenance,
    metrics: {
      'heap_used_bytes': snapshot.heapUsedBytes,
      'heap_capacity_bytes': snapshot.heapCapacityBytes,
      'external_bytes': snapshot.externalBytes,
      if (package != null) 'package': package,
      'class_count': now.length,
      'class_instances': now.values.fold<int>(0, (sum, c) => sum + c.instances),
      'class_bytes': now.values.fold<int>(0, (sum, c) => sum + c.bytes),
      'process': snapshot.process,
      if (baseline != null) ...{
        'process_delta': switch ((snapshot.process, baseline.process)) {
          (final after?, final before?) => {
            for (final MapEntry(key: category, value: bytes) in after.entries)
              if (before[category] case final earlier?)
                category: bytes - earlier,
          },
          _ => null,
        },
        'heap_used_delta_bytes':
            snapshot.heapUsedBytes - baseline.heapUsedBytes,
        'external_delta_bytes': snapshot.externalBytes - baseline.externalBytes,
        'class_bytes_delta': rows.fold<int>(
          0,
          (sum, row) => sum + row.bytesDelta,
        ),
        'grown_class_count': rows.where((row) => row.bytesDelta > 0).length,
        'shrunk_class_count': rows.where((row) => row.bytesDelta < 0).length,
      },
    },
    rows: [
      for (final row in rows.take(top))
        {
          'class': row.key.name,
          'library': row.key.library,
          'package': row.key.package,
          'instances': row.instances,
          'bytes': row.bytes,
          if (baseline != null) ...{
            'instances_delta': row.instances - row.instancesBefore,
            'bytes_delta': row.bytesDelta,
          },
        },
    ],
    rowsObserved: rows.length,
    limitations: [
      'The rows and the heap metrics count only the Dart heap of the main '
          'isolate. Decoded images, GPU memory and other native allocations '
          'are not in them; external_bytes is the part of them that Dart '
          'objects keep alive.',
      if (snapshot.process?.containsKey('physical_footprint_bytes') ?? false)
        'process is the whole process as iOS counts it, from the Activity '
            'Monitor instrument. physical_footprint is the figure iOS '
            'holds against an app when memory runs short, and resident '
            'what is in memory now. It says how much grew, not which code '
            'allocated it or what kind of memory it is.'
      else if (snapshot.process != null)
        'process is the whole process as Android counts it (proportional '
            'set size, from dumpsys meminfo): native_heap is what the '
            'engine, plugins and native libraries allocated, graphics is '
            'GPU buffers and textures, and the Dart heap is part of '
            'private_other, as far as the VM has used the pages it '
            'reserved. It says which kind of memory grew, not which '
            'code allocated it, and it moves by a few megabytes between '
            'two readings of an app that did nothing.'
      else if (snapshot.provenance['process_unavailable'] case final String why)
        'The memory of the whole process was not read: $why.',
      if (baseline != null &&
          snapshot.process != null &&
          baseline.process == null)
        'The baseline has no process memory, so process_delta is not known.',
      'A class\'s bytes are its objects alone, not what they refer to: the '
          'strings in a list are counted under the string class.',
      'Classes of package vm are the VM\'s own structures, such as compiled '
          'code, and not objects the app made.',
      if (baseline != null)
        'Growth between two snapshots is not by itself a leak. Repeat the '
            'same action and compare again: memory that grows every time '
            'is being retained.',
      if (!snapshot.afterGc || baseline?.afterGc == false)
        'Garbage was not collected before '
            '${snapshot.afterGc ? 'the baseline' : 'this snapshot'} was '
            'taken, so objects no longer in use are counted too.',
      if (snapshot.provenance['build_mode'] == 'debug')
        'The app is a debug build, which holds more memory than a release.',
      if (rows.isEmpty) 'No class matches.',
    ],
  );
}

Map<_Key, ({int instances, int bytes})> _byClass(
  MemorySnapshot snapshot,
  String? package,
) {
  final totals = <_Key, ({int instances, int bytes})>{};
  for (final usage in snapshot.classes) {
    if (package != null && usage.package != package) continue;
    totals.update(
      (name: usage.name, library: usage.library, package: usage.package),
      (total) => (
        instances: total.instances + usage.instances,
        bytes: total.bytes + usage.bytes,
      ),
      ifAbsent: () => (instances: usage.instances, bytes: usage.bytes),
    );
  }
  return totals;
}

typedef _Key = ({String name, String? library, String package});

final class _Row {
  const _Row(
    this.key, {
    required this.instances,
    required this.bytes,
    required this.instancesBefore,
    required this.bytesBefore,
  });

  final _Key key;
  final int instances;
  final int bytes;
  final int instancesBefore;
  final int bytesBefore;

  int get bytesDelta => bytes - bytesBefore;
}
