import 'dart:convert';

import 'package:flox/src/output/envelope.dart';
import 'package:test/test.dart';

void main() {
  group('Evidence', () {
    test('serializes every field of the envelope', () {
      const evidence = Evidence(
        inputs: [InputRef(path: '/tmp/trace.json', sha256: 'abc')],
        provenance: {'build_mode': 'profile'},
        metrics: {'frame_count': 2},
        rows: [
          {'frame': 1},
          {'frame': 2},
        ],
        limitations: ['Sampled at 1 kHz.'],
      );

      expect(evidence.toJson(operation: 'report'), {
        'schema_version': 1,
        'ok': true,
        'operation': 'report',
        'inputs': [
          {'path': '/tmp/trace.json', 'sha256': 'abc'},
        ],
        'provenance': {'build_mode': 'profile'},
        'metrics': {'frame_count': 2},
        'rows': [
          {'frame': 1},
          {'frame': 2},
        ],
        'rows_observed': 2,
        'rows_truncated': false,
        'complete': true,
        'limitations': ['Sampled at 1 kHz.'],
      });
    });

    test('a row limit truncates the rows but not the data', () {
      const evidence = Evidence(
        rows: [
          {'frame': 1},
        ],
        rowsObserved: 40,
      );

      final json = evidence.toJson(operation: 'report');

      expect(json['rows_observed'], 40);
      expect(json['rows_truncated'], isTrue);
      expect(json['complete'], isTrue);
    });

    test('is incomplete when the source lost data', () {
      const evidence = Evidence(
        rows: [
          {'frame': 1},
        ],
        coverageComplete: false,
      );

      expect(evidence.complete, isFalse);
    });
  });

  group('Failure', () {
    test('serializes code, remediation and details', () {
      const failure = Failure(
        FailureCode.unavailableCapability,
        'No device is connected.',
        remediation: 'Connect a device and enable USB debugging.',
        details: {'missing': 'device'},
      );

      expect(failure.toJson(operation: 'doctor'), {
        'schema_version': 1,
        'ok': false,
        'operation': 'doctor',
        'error': {
          'code': 'UNAVAILABLE_CAPABILITY',
          'message': 'No device is connected.',
          'remediation': 'Connect a device and enable USB debugging.',
          'details': {'missing': 'device'},
        },
      });
    });

    test('gives every code a distinct non-zero exit code', () {
      final exitCodes = FailureCode.values.map((code) => code.exitCode);

      expect(exitCodes.toSet(), hasLength(FailureCode.values.length));
      expect(exitCodes, everyElement(isNonZero));
    });
  });

  test('encodeEnvelope writes parseable JSON', () {
    final envelope = const Evidence().toJson(operation: 'report');

    expect(jsonDecode(encodeEnvelope(envelope)), envelope);
  });
}
