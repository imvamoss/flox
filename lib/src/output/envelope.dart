import 'dart:convert';

/// Version of the JSON document shape every command writes to stdout.
const schemaVersion = 1;

const _encoder = JsonEncoder.withIndent('  ');

/// Encodes one envelope as the single JSON document a command prints.
String encodeEnvelope(Map<String, Object?> envelope) =>
    _encoder.convert(envelope);

/// A file the evidence was derived from, pinned by content digest.
final class InputRef {
  const InputRef({required this.path, required this.sha256});

  final String path;
  final String sha256;

  Map<String, Object?> toJson() => {'path': path, 'sha256': sha256};
}

/// The bounded result of one successful operation.
///
/// Evidence states what was observed, how much of it is shown, and what it
/// cannot establish. Interpretation is left to the caller.
final class Evidence {
  const Evidence({
    this.inputs = const [],
    this.provenance = const {},
    this.metrics = const {},
    this.rows = const [],
    int? rowsObserved,
    this.coverageComplete = true,
    this.limitations = const [],
  }) : _rowsObserved = rowsObserved;

  final List<InputRef> inputs;

  /// Where the measurement came from: device, build mode, SDK, revision.
  final Map<String, Object?> provenance;

  /// Aggregates computed over every observed row, not only the returned ones.
  final Map<String, Object?> metrics;

  final List<Map<String, Object?>> rows;

  final int? _rowsObserved;

  /// Rows that matched before the row limit was applied.
  int get rowsObserved => _rowsObserved ?? rows.length;

  /// False when the source itself is partial, e.g. a trace buffer overflowed.
  final bool coverageComplete;

  final List<String> limitations;

  /// Whether the data behind this evidence covers everything that was asked.
  /// False when part of it was lost or never captured; [limitations] then
  /// say what. Rows withheld by a row limit do not make evidence incomplete:
  /// see [rowsTruncated].
  bool get complete => coverageComplete;

  /// Whether [rows] lists fewer items than were observed.
  bool get rowsTruncated => rows.length < rowsObserved;

  Map<String, Object?> toJson({required String operation}) => {
    'schema_version': schemaVersion,
    'ok': true,
    'operation': operation,
    'inputs': [for (final input in inputs) input.toJson()],
    'provenance': provenance,
    'metrics': metrics,
    'rows': rows,
    'rows_observed': rowsObserved,
    'rows_truncated': rowsTruncated,
    'complete': complete,
    'limitations': limitations,
  };
}

/// Why an operation produced no evidence. Each code maps to one exit code.
enum FailureCode {
  /// The request itself is wrong: unknown command, bad flag, bad value.
  invalidInput('INVALID_INPUT', 64),

  /// An artifact could not be decoded as the format it claims to be.
  decodeFailure('DECODE_FAILURE', 65),

  /// An input is absent, or no longer the bytes that were recorded.
  missingOrChangedInput('MISSING_OR_CHANGED_INPUT', 66),

  /// A required tool, device or app capability is missing.
  unavailableCapability('UNAVAILABLE_CAPABILITY', 69),

  /// A bug in flox.
  internal('INTERNAL', 70),

  /// Reading or writing a file failed.
  ioFailure('IO_FAILURE', 74);

  const FailureCode(this.wireName, this.exitCode);

  final String wireName;
  final int exitCode;
}

/// A typed failure. Throw it from a command to end with a failure envelope.
final class Failure implements Exception {
  const Failure(
    this.code,
    this.message, {
    this.remediation,
    this.details = const {},
  });

  final FailureCode code;
  final String message;

  /// The next action that would let the same request succeed.
  final String? remediation;

  final Map<String, Object?> details;

  Map<String, Object?> toJson({String? operation}) => {
    'schema_version': schemaVersion,
    'ok': false,
    'operation': operation,
    'error': {
      'code': code.wireName,
      'message': message,
      'remediation': remediation,
      'details': details,
    },
  };

  @override
  String toString() => '${code.wireName}: $message';
}
