import 'dart:convert';
import 'dart:typed_data';

import 'cpu_profile.dart';

/// A function as a Perfetto trace of CPU samples describes it.
final class PerfettoFunction {
  const PerfettoFunction(this.name, this.path);

  /// Qualified by class and enclosing function, as in [CpuFunction.name].
  final String name;

  /// The defining file, resolved: `file:///...` on the machine that built
  /// the app. Null for code that is not Dart.
  final String? path;
}

/// The CPU samples in an answer to `getPerfettoCpuSamples`.
///
/// The VM answers `getCpuSamples` with a JSON object of more than a
/// kilobyte for every function in the program, sampled or not. Here the
/// same functions are a name and a number each, which makes the answer of a
/// large app up to forty times smaller. Only the functions on a stack are
/// decoded.
final class PerfettoSamples {
  const PerfettoSamples({required this.functions, required this.samples});

  /// Reads a serialized Perfetto `Trace`. Throws a [FormatException] when
  /// [trace] is not one, or refers to something it does not contain.
  factory PerfettoSamples.decode(Uint8List trace) {
    // Interned data: a packet names a string, a frame or a stack once, by a
    // number that later packets refer to.
    final names = <int, _Message>{};
    final paths = <int, _Message>{};
    final mappings = <int, int>{};
    final frames = <int, ({int name, int mapping})>{};
    final stacks = <int, List<int>>{};
    final sampled = <({int timestampUs, int stack})>[];

    for (final packet in _Message(trace).messages(_tracePacket)) {
      var timestampNs = 0;
      int? stack;
      for (final (field, value) in packet.fields()) {
        switch ((field, value)) {
          case (_packetTimestamp, final int ns):
            timestampNs = ns;
          case (_packetPerfSample, final _Message sample):
            stack = sample.integer(_sampleCallstack);
          case (_packetInternedData, final _Message interned):
            for (final (kind, entry) in interned.fields()) {
              if (entry is! _Message) continue;
              switch (kind) {
                case _internedFunctionNames:
                  names[entry.integer(_iid) ?? 0] = entry;
                case _internedMappingPaths:
                  paths[entry.integer(_iid) ?? 0] = entry;
                case _internedMappings:
                  mappings[entry.integer(_iid) ?? 0] =
                      entry.integer(_mappingPath) ?? 0;
                case _internedFrames:
                  frames[entry.integer(_iid) ?? 0] = (
                    name: entry.integer(_frameFunctionName) ?? 0,
                    mapping: entry.integer(_frameMapping) ?? 0,
                  );
                case _internedCallstacks:
                  stacks[entry.integer(_iid) ?? 0] = entry.integers(
                    _callstackFrames,
                  );
              }
            }
        }
      }
      if (stack != null) {
        sampled.add((timestampUs: timestampNs ~/ 1000, stack: stack));
      }
    }

    final indexes = <int, int>{};
    final functions = <PerfettoFunction>[];
    int indexOf(int frameId) => indexes.putIfAbsent(frameId, () {
      final frame = frames[frameId] ?? _missing('frame', frameId);
      final name = names[frame.name] ?? _missing('name', frame.name);
      functions.add(
        PerfettoFunction(
          name.text(_internedString),
          paths[mappings[frame.mapping]]?.text(_internedString),
        ),
      );
      return functions.length - 1;
    });
    return PerfettoSamples(
      samples: [
        for (final (:timestampUs, :stack) in sampled)
          CpuSample(timestampUs, [
            // Perfetto lists a stack from its root.
            for (final frame
                in (stacks[stack] ?? _missing('stack', stack)).reversed)
              indexOf(frame),
          ]),
      ],
      functions: functions,
    );
  }

  final List<PerfettoFunction> functions;

  /// Their stacks are indexes into [functions], innermost frame first.
  final List<CpuSample> samples;

  static Never _missing(String what, int id) =>
      throw FormatException('The trace refers to $what $id and has none.');

  // Field numbers of the Perfetto messages the Dart VM writes, from
  // https://github.com/google/perfetto/tree/main/protos/perfetto/trace.
  static const _tracePacket = 1;
  static const _packetTimestamp = 8;
  static const _packetInternedData = 12;
  static const _packetPerfSample = 66;
  static const _sampleCallstack = 4;
  static const _internedFunctionNames = 5;
  static const _internedFrames = 6;
  static const _internedCallstacks = 7;
  static const _internedMappingPaths = 17;
  static const _internedMappings = 19;
  static const _iid = 1;
  static const _internedString = 2;
  static const _frameFunctionName = 2;
  static const _frameMapping = 3;
  static const _callstackFrames = 2;
  static const _mappingPath = 7;
}

/// One message in protocol buffer encoding, read field by field.
final class _Message {
  _Message(this._bytes, [this._start = 0, int? end])
    : _end = end ?? _bytes.length;

  final Uint8List _bytes;
  final int _start;
  final int _end;

  /// Every field with its number: an [int] or, for whatever has a length, a
  /// [_Message]. Fixed-size fields, which none of the ones read here is, are
  /// passed over.
  Iterable<(int, Object)> fields() sync* {
    final reader = _Reader(_bytes, _start, _end);
    while (reader.hasMore) {
      final tag = reader.varint();
      switch (tag & 7) {
        case 0:
          yield (tag >> 3, reader.varint());
        case 1:
          reader.skip(8);
        case 2:
          final length = reader.varint();
          final start = reader.skip(length);
          yield (tag >> 3, _Message(_bytes, start, start + length));
        case 5:
          reader.skip(4);
        case final type:
          throw FormatException('Unknown protocol buffer wire type $type.');
      }
    }
  }

  Iterable<_Message> messages(int number) sync* {
    for (final (field, value) in fields()) {
      if (field == number && value is _Message) yield value;
    }
  }

  int? integer(int number) {
    for (final (field, value) in fields()) {
      if (field == number && value is int) return value;
    }
    return null;
  }

  /// A repeated integer, whether each has a field or all are packed in one.
  List<int> integers(int number) {
    final values = <int>[];
    for (final (field, value) in fields()) {
      if (field != number) continue;
      if (value is int) {
        values.add(value);
      } else if (value is _Message) {
        final reader = _Reader(_bytes, value._start, value._end);
        while (reader.hasMore) {
          values.add(reader.varint());
        }
      }
    }
    return values;
  }

  String text(int number) {
    for (final value in messages(number)) {
      return utf8.decode(
        Uint8List.sublistView(_bytes, value._start, value._end),
        allowMalformed: true,
      );
    }
    return '';
  }
}

final class _Reader {
  _Reader(this._bytes, this._at, this._end);

  final Uint8List _bytes;
  final int _end;
  int _at;

  bool get hasMore => _at < _end;

  int varint() {
    var value = 0;
    for (var shift = 0; shift < 64; shift += 7) {
      if (_at >= _end) break;
      final byte = _bytes[_at++];
      value |= (byte & 0x7f) << shift;
      if (byte < 0x80) return value;
    }
    throw const FormatException('A protocol buffer number does not end.');
  }

  /// Moves on by [length] bytes and returns where it was.
  int skip(int length) {
    final from = _at;
    if (length < 0 || length > _end - _at) {
      throw const FormatException('A protocol buffer field is cut short.');
    }
    _at += length;
    return from;
  }
}
