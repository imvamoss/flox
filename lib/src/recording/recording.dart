import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../cpu/cpu_profile.dart';
import '../device/device_capture.dart';
import '../frames/frame_timing.dart';
import '../output/envelope.dart';
import '../version.dart';
import '../window.dart';

const _manifestFile = 'manifest.json';
const _manifestFormat = 'flox.recording';
const _formatVersion = 1;

const _encoder = JsonEncoder.withIndent('  ');

/// What a recording can hold. Frames are always present.
enum ArtifactRole {
  frames('frames.json', 'flox.frames', 'frame timings'),
  cpu('cpu.json', 'flox.cpu', 'CPU samples'),
  timeline('timeline.json', 'flox.timeline', 'timeline events'),
  device('device.json', 'flox.device', 'device statistics');

  const ArtifactRole(this.file, this.format, this.label);

  final String file;
  final String format;
  final String label;
}

/// One capture of a running app: where and when it was taken.
///
/// On disk it is a directory with a `manifest.json` and one JSON file per
/// [ArtifactRole], each pinned in the manifest by its SHA-256.
final class Recording {
  const Recording({
    required this.provenance,
    required this.createdAt,
    required this.recordedDurationUs,
    this.refreshRateHz,
    this.clockStartUs,
    this.timelineReads = 0,
    this.timelineReadSpans = const [],
  });

  final Map<String, Object?> provenance;
  final DateTime createdAt;
  final int recordedDurationUs;

  /// Null when the device did not report it.
  final double? refreshRateHz;

  /// Device monotonic clock when recording began; null when unavailable.
  final int? clockStartUs;

  /// How many times the timeline was read while recording. Each read
  /// holds the app up for about a frame.
  final int timelineReads;

  /// When each of those reads was asked for and answered, counted from the
  /// start of the recording. Empty in a recording saved before they were
  /// kept.
  final List<Window> timelineReadSpans;

  /// Whether the command that drove the app was stopped when the recording
  /// reached its duration.
  bool get scenarioCutShort =>
      (provenance['scenario']
          as Map<String, Object?>?)?['stopped_at_duration'] ==
      true;

  /// Whether the app's CPU profiler was off and was switched on for this
  /// recording.
  bool get cpuProfilerStarted => provenance['cpu_profiler_started'] == true;

  /// Whether the CPU samples were left out on request
  /// (`record --no-cpu-samples`).
  bool get cpuSamplesLeftOut => provenance['cpu_samples'] == false;

  /// How long the app took to hand over its CPU samples, when they were
  /// read. Its UI thread stands still for part of that.
  int? get cpuSamplesReadUs => provenance['cpu_samples_read_us'] as int?;

  /// Why the CPU samples are missing, when the app was asked for them and
  /// was lost over the answer.
  String? get cpuSamplesUnavailable =>
      provenance['cpu_samples_unavailable'] as String?;

  /// Whether the app traced every widget it built and every render object
  /// it laid out or painted (`record --trace-widgets`).
  bool get widgetTracing => provenance['widget_tracing'] == true;

  /// Why the device's own statistics were not read, when they were asked
  /// for and could not be.
  String? get deviceUnavailable => provenance['device_unavailable'] as String?;

  /// Why the device was not known to be cool when the recording began, when
  /// it was asked to wait for that (`record --cool-down`) and did in vain.
  String? get stillWarm =>
      (provenance['cool_down'] as Map<String, Object?>?)?['reason'] as String?;

  /// Whether the app was off the screen just before the recording, while the
  /// device cooled.
  bool get leftScreen =>
      (provenance['cool_down'] as Map<String, Object?>?)?['app_left_screen'] ==
      true;

  /// Writes this recording into [directory] and returns the frames file.
  ///
  /// [timeline] is a list of Chrome-format trace events.
  InputRef write(
    Directory directory, {
    required List<FrameTiming> frames,
    CpuProfile? cpu,
    List<Map<String, Object?>>? timeline,
    DeviceCapture? device,
  }) {
    final documents = <ArtifactRole, Map<String, Object?>>{
      ArtifactRole.frames: {
        'frames': [for (final frame in frames) frame.toJson()],
      },
      if (cpu != null) ArtifactRole.cpu: cpu.toJson(),
      if (timeline != null) ArtifactRole.timeline: {'traceEvents': timeline},
      if (device != null) ArtifactRole.device: device.toJson(),
    };
    try {
      directory.createSync(recursive: true);
      final refs = <ArtifactRole, InputRef>{};
      for (final MapEntry(key: role, value: body) in documents.entries) {
        // Only the small, human-readable frames file is indented.
        final document = {
          'format': role.format,
          'version': _formatVersion,
          ...body,
        };
        final bytes = utf8.encode(
          role == ArtifactRole.frames
              ? _encoder.convert(document)
              : jsonEncode(document),
        );
        final file = File(p.join(directory.path, role.file))
          ..writeAsBytesSync(bytes);
        refs[role] = InputRef(
          path: p.absolute(file.path),
          sha256: sha256.convert(bytes).toString(),
        );
      }
      File(p.join(directory.path, _manifestFile)).writeAsStringSync(
        _encoder.convert({
          'format': _manifestFormat,
          'version': _formatVersion,
          'flox_version': packageVersion,
          'created_at': createdAt.toUtc().toIso8601String(),
          'recorded_duration_us': recordedDurationUs,
          'refresh_rate_hz': refreshRateHz,
          'clock_start_us': clockStartUs,
          'timeline_reads': timelineReads,
          if (timelineReadSpans.isNotEmpty)
            'timeline_read_spans': [
              for (final span in timelineReadSpans) span.toJson(),
            ],
          'provenance': provenance,
          'artifacts': [
            for (final MapEntry(key: role, value: ref) in refs.entries)
              {'role': role.name, 'file': role.file, 'sha256': ref.sha256},
          ],
        }),
      );
      return refs[ArtifactRole.frames]!;
    } on FileSystemException catch (error) {
      throw Failure(
        FailureCode.ioFailure,
        'Could not write the recording to ${directory.path}: ${error.message}',
      );
    }
  }

  /// Reads the manifest in [directory]. Artifacts are read on request.
  static SavedRecording open(Directory directory) {
    final manifest = _decode(
      File(p.join(directory.path, _manifestFile)),
      _manifestFormat,
    );
    return _guard(directory, () {
      final digests = {
        for (final artifact
            in (manifest['artifacts'] as List<Object?>)
                .cast<Map<String, Object?>>())
          artifact['role'] as String: artifact['sha256'] as String,
      };
      return SavedRecording._(
        directory,
        digests,
        Recording(
          provenance: manifest['provenance'] as Map<String, Object?>,
          createdAt: DateTime.parse(manifest['created_at'] as String),
          recordedDurationUs: manifest['recorded_duration_us'] as int,
          refreshRateHz: (manifest['refresh_rate_hz'] as num?)?.toDouble(),
          clockStartUs: manifest['clock_start_us'] as int?,
          timelineReads: manifest['timeline_reads'] as int? ?? 0,
          timelineReadSpans: [
            for (final span
                in (manifest['timeline_read_spans'] as List<Object?>? ??
                        const [])
                    .cast<Map<String, Object?>>())
              Window(span['start_us'] as int, span['end_us'] as int),
          ],
        ),
      );
    });
  }
}

/// A recording on disk. Each artifact is checked against the digest taken
/// when it was recorded before it is decoded.
final class SavedRecording {
  SavedRecording._(this.directory, this._digests, this.metadata);

  final Directory directory;
  final Map<String, String> _digests;
  final Recording metadata;

  bool has(ArtifactRole role) => _digests.containsKey(role.name);

  (List<FrameTiming>, InputRef) frames() {
    final (document, ref) = _load(ArtifactRole.frames);
    return _guard(directory, () {
      final frames = [
        for (final frame in document['frames'] as List<Object?>)
          FrameTiming.fromJson(frame as Map<String, Object?>),
      ];
      return (frames, ref);
    });
  }

  (CpuProfile, InputRef) cpu() {
    final (document, ref) = _load(ArtifactRole.cpu);
    return _guard(directory, () => (CpuProfile.fromJson(document), ref));
  }

  (List<Map<String, Object?>>, InputRef) timeline() {
    final (document, ref) = _load(ArtifactRole.timeline);
    return _guard(directory, () {
      final events =
          (document['traceEvents'] as List<Object?>)
              .cast<Map<String, Object?>>();
      return (events, ref);
    });
  }

  (DeviceCapture, InputRef) device() {
    final (document, ref) = _load(ArtifactRole.device);
    return _guard(directory, () => (DeviceCapture.fromJson(document), ref));
  }

  (Map<String, Object?>, InputRef) _load(ArtifactRole role) {
    final recorded = _digests[role.name];
    if (recorded == null) {
      throw Failure(
        FailureCode.missingOrChangedInput,
        switch (metadata.cpuSamplesUnavailable) {
          final why? when role == ArtifactRole.cpu =>
            'This recording has no ${role.label}. When they were read: $why',
          _ => 'This recording has no ${role.label}.',
        },
        remediation:
            role == ArtifactRole.cpu && metadata.cpuSamplesLeftOut
                ? 'It was recorded with --no-cpu-samples. Record again '
                    'without that option.'
                : 'Record again. `flox record` saves ${role.label} when '
                    'the app and its device provide them.',
      );
    }
    final file = File(p.join(directory.path, role.file));
    final bytes = _readBytes(file);
    final digest = sha256.convert(bytes).toString();
    if (digest != recorded) {
      throw Failure(
        FailureCode.missingOrChangedInput,
        '${file.path} changed after it was recorded.',
        remediation: 'Record again; a recording is not meant to be edited.',
        details: {'recorded_sha256': recorded, 'current_sha256': digest},
      );
    }
    return (
      _decodeBytes(file, bytes, role.format),
      InputRef(path: p.absolute(file.path), sha256: digest),
    );
  }
}

/// Turns a wrong field type or a missing key into a decode failure.
T _guard<T>(Directory directory, T Function() read) {
  try {
    return read();
  } on Failure {
    rethrow;
  } catch (error) {
    throw Failure(
      FailureCode.decodeFailure,
      'The recording in ${directory.path} is malformed: $error',
    );
  }
}

List<int> _readBytes(File file) {
  try {
    return file.readAsBytesSync();
  } on PathNotFoundException {
    throw Failure(
      FailureCode.missingOrChangedInput,
      '${file.path} does not exist.',
      remediation: 'Pass the directory that `flox record` printed.',
    );
  } on FileSystemException catch (error) {
    throw Failure(
      FailureCode.ioFailure,
      'Could not read ${file.path}: ${error.message}',
    );
  }
}

Map<String, Object?> _decode(File file, String expectedFormat) =>
    _decodeBytes(file, _readBytes(file), expectedFormat);

Map<String, Object?> _decodeBytes(
  File file,
  List<int> bytes,
  String expectedFormat,
) {
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(bytes));
  } on FormatException catch (error) {
    throw Failure(
      FailureCode.decodeFailure,
      '${file.path} is not valid JSON: ${error.message}',
    );
  }
  if (decoded is! Map<String, Object?> ||
      decoded['format'] != expectedFormat ||
      decoded['version'] != _formatVersion) {
    throw Failure(
      FailureCode.decodeFailure,
      '${file.path} is not a $expectedFormat version $_formatVersion document.',
    );
  }
  return decoded;
}
