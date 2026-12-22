import 'dart:io';

import '../device/device_channel.dart';
import '../device/device_connect.dart';
import '../memory/memory_report.dart';
import '../memory/memory_snapshot.dart';
import '../output/envelope.dart';
import '../vm/app_connection.dart';
import 'evidence_command.dart';
import 'options.dart';

/// Reports which classes hold the Dart heap of a running app, and how that
/// changed since an earlier snapshot.
final class MemoryCommand extends EvidenceCommand {
  MemoryCommand(
    super.out, {
    AppConnector connect = VmServiceAppConnection.connect,
    DeviceConnector device = connectDevice,
    DateTime Function() now = DateTime.now,
  }) : _connect = connect,
       _device = device,
       _now = now {
    argParser
      ..addOption('uri', help: 'VM Service URI of the running app.')
      ..addOption(
        'uri-file',
        help: 'File holding the VM Service URI.',
        defaultsTo: defaultServiceUriFile,
      )
      ..addOption(
        'out',
        valueHelp: 'file',
        help: 'Save the snapshot here, to pass as --baseline later.',
      )
      ..addOption(
        'baseline',
        valueHelp: 'file',
        help:
            'An earlier snapshot. Rows then say how much each class grew '
            'since it was taken.',
      )
      ..addOption(
        'snapshot',
        valueHelp: 'file',
        help: 'Report on this saved snapshot instead of the running app.',
      )
      ..addOption(
        'package',
        help:
            'List only classes this package declares, e.g. the app\'s own. '
            'An SDK library is named like dart:core.',
      )
      ..addOption(
        'sort',
        help: 'Rank by bytes, by instances, or by growth since --baseline.',
        allowed: [for (final sort in MemorySort.values) sort.name],
        defaultsTo: null,
      )
      ..addOption(
        'device',
        valueHelp: 'serial',
        help:
            'The device that runs the app, when several are connected: '
            'the serial `adb devices` lists, or the UDID of an iOS device.',
      )
      ..addFlag(
        'device-stats',
        defaultsTo: true,
        help:
            'Also read the memory of the whole process: by category '
            'through adb on Android, its footprint through Xcode\'s '
            'xctrace on iOS, which takes about ten seconds.',
      )
      ..addFlag(
        'gc',
        defaultsTo: true,
        help:
            'Collect garbage first, so that only objects still in use are '
            'counted.',
      );
    addTopOption(argParser);
  }

  final AppConnector _connect;
  final DeviceConnector _device;
  final DateTime Function() _now;

  @override
  String get name => 'memory';

  @override
  String get description =>
      'Report which classes hold the Dart heap of a running app, and what '
      'grew since an earlier snapshot.';

  @override
  Future<Evidence> collect() async {
    final results = argResults!;
    final top = parseTop(results);
    final sortName = results.option('sort');
    final sort = sortName == null ? null : MemorySort.values.byName(sortName);
    final baselinePath = results.option('baseline');
    final snapshotPath = results.option('snapshot');
    final outPath = results.option('out');
    if (sort == MemorySort.growth && baselinePath == null) {
      throw const Failure(
        FailureCode.invalidInput,
        '--sort growth needs --baseline, the snapshot to measure growth '
        'from.',
      );
    }
    if (snapshotPath != null && outPath != null) {
      throw const Failure(
        FailureCode.invalidInput,
        '--out saves a snapshot of the running app, and --snapshot reads a '
        'saved one instead. Pass one of them.',
      );
    }

    // Read before anything is written: --out may name the same file.
    final baseline =
        baselinePath == null ? null : MemorySnapshot.read(File(baselinePath));

    final MemorySnapshot snapshot;
    InputRef? snapshotFile;
    if (snapshotPath != null) {
      (snapshot, snapshotFile) = MemorySnapshot.read(File(snapshotPath));
    } else {
      snapshot = await _take(gc: results.flag('gc'));
      if (outPath != null) snapshotFile = snapshot.write(File(outPath));
    }

    return memoryReport(
      snapshot: snapshot,
      baseline: baseline?.$1,
      top: top,
      sort: sort,
      package: results.option('package'),
      inputs: [
        if (baseline != null) baseline.$2,
        if (snapshotFile != null) snapshotFile,
      ],
      provenance: {
        ...snapshot.provenance,
        'created_at': snapshot.createdAt?.toUtc().toIso8601String(),
        'after_gc': snapshot.afterGc,
        'snapshot': snapshotFile?.path,
        if (baseline != null) ...{
          'baseline': baseline.$2.path,
          'baseline_created_at':
              baseline.$1.createdAt?.toUtc().toIso8601String(),
        },
      },
    );
  }

  Future<MemorySnapshot> _take({required bool gc}) async {
    final serviceUri = resolveServiceUri(
      uri: argResults!.option('uri'),
      uriFile: argResults!.option('uri-file')!,
    );
    final app = await _connect(serviceUri);
    try {
      final heap = await app.memory(gc: gc);
      if (heap == null) {
        throw const Failure(
          FailureCode.unavailableCapability,
          'The app\'s VM did not report its heap.',
        );
      }
      DeviceChannel? device;
      Map<String, int>? process;
      String? unavailable;
      if (argResults!.flag('device-stats')) {
        try {
          device = await _device(
            os: app.provenance['os'] as String?,
            pid: app.pid,
            serial: argResults!.option('device'),
          );
          // After the heap, so that both are read after the collection.
          process = await device.processMemory();
          if (process == null) unavailable = 'the device did not report it';
        } on DeviceUnavailable catch (reason) {
          unavailable = reason.reason;
        }
      }
      return heap.taken(
        provenance: {
          'build_mode': app.buildMode.name,
          ...app.provenance,
          ...?device?.provenance,
          if (unavailable != null) 'process_unavailable': unavailable,
        },
        createdAt: _now(),
        process: process,
      );
    } finally {
      await app.close();
    }
  }
}
