import 'dart:convert';
import 'dart:typed_data';

/// Writes the parts of a Perfetto trace that the Dart VM fills in when it is
/// asked for CPU samples. [functions] are a name and a file each; a stack of
/// [samples] is a list of indexes into them, innermost frame first.
///
/// As the VM does, the functions go first and each stack with the first
/// sample that has it.
Uint8List perfettoTrace({
  required List<(String, String?)> functions,
  required List<({int timestampUs, List<int> stack})> samples,
}) {
  final paths =
      {
        for (final (_, path) in functions)
          if (path != null) path,
      }.toList();
  int pathId(String? path) => path == null ? 0 : paths.indexOf(path) + 1;
  final stacks = <String, int>{};
  return Uint8List.fromList([
    // A clock snapshot, which a reader has to pass over.
    ..._message(1, [
      ..._message(6, [
        ..._message(1, [..._number(1, 6), ..._number(2, 99)]),
      ]),
      ..._number(10, 1),
    ]),
    ..._message(1, [
      ..._message(12, [
        for (final (index, (name, _)) in functions.indexed)
          ..._message(5, [..._number(1, index + 1), ..._text(2, name)]),
        for (final (index, path) in paths.indexed) ...[
          ..._message(17, [..._number(1, index + 1), ..._text(2, path)]),
          ..._message(19, [..._number(1, index + 1), ..._number(7, index + 1)]),
        ],
        for (final (index, (_, path)) in functions.indexed)
          ..._message(6, [
            ..._number(1, index + 1),
            ..._number(2, index + 1),
            ..._number(3, pathId(path)),
          ]),
      ]),
    ]),
    for (final (:timestampUs, :stack) in samples)
      ..._message(1, [
        ..._number(8, timestampUs * 1000),
        ..._number(58, 3),
        if (!stacks.containsKey('$stack'))
          ..._message(12, [
            ..._message(7, [
              ..._number(1, stacks['$stack'] = stacks.length + 1),
              for (final index in stack.reversed) ..._number(2, index + 1),
            ]),
          ]),
        ..._message(66, [
          ..._number(2, 42),
          ..._number(3, 7),
          ..._number(4, stacks['$stack']!),
        ]),
      ]),
  ]);
}

List<int> _varint(int value) => [
  for (; value >= 0x80; value >>= 7) (value & 0x7f) | 0x80,
  value,
];

List<int> _number(int field, int value) => [
  ..._varint(field << 3),
  ..._varint(value),
];

List<int> _message(int field, List<int> body) => [
  ..._varint(field << 3 | 2),
  ..._varint(body.length),
  ...body,
];

List<int> _text(int field, String text) => _message(field, utf8.encode(text));
