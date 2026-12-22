/// One element of an XML document: enough of XML for what `xctrace export`
/// writes, which has no comments, CDATA or namespaces.
final class XmlElement {
  XmlElement(this.name, this.attributes);

  final String name;
  final Map<String, String> attributes;
  final children = <XmlElement>[];
  final _text = StringBuffer();

  /// The text directly inside this element, without its children's.
  String get text => _text.toString();

  XmlElement? child(String name) {
    for (final child in children) {
      if (child.name == name) return child;
    }
    return null;
  }

  Iterable<XmlElement> get descendants sync* {
    for (final child in children) {
      yield child;
      yield* child.descendants;
    }
  }
}

final _tag = RegExp(
  r'''<(/?)([\w:.-]+)((?:\s+[\w:.-]+\s*=\s*(?:"[^"]*"|'[^']*'))*)\s*(/?)>''',
);
final _attribute = RegExp(r'''([\w:.-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')''');
final _entity = RegExp(r'&(#x[0-9a-fA-F]+|#\d+|\w+);');
const _entities = {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'"};

String _unescape(String text) =>
    !text.contains('&')
        ? text
        : text.replaceAllMapped(_entity, (match) {
          final name = match[1]!;
          if (name.startsWith('#x')) {
            return String.fromCharCode(int.parse(name.substring(2), radix: 16));
          }
          if (name.startsWith('#')) {
            return String.fromCharCode(int.parse(name.substring(1)));
          }
          return _entities[name] ?? match[0]!;
        });

/// The root element of [source]. Throws a [FormatException] when its tags
/// do not nest.
XmlElement parseXml(String source) {
  final root = XmlElement('', const {});
  final open = [root];
  var position = 0;
  for (final match in _tag.allMatches(source)) {
    open.last._text.write(_unescape(source.substring(position, match.start)));
    position = match.end;
    final name = match[2]!;
    if (match[1] == '/') {
      if (open.length == 1 || open.last.name != name) {
        throw FormatException('</$name> closes nothing');
      }
      open.removeLast();
      continue;
    }
    final element = XmlElement(name, {
      for (final attribute in _attribute.allMatches(match[3]!))
        attribute[1]!: _unescape(attribute[2] ?? attribute[3]!),
    });
    open.last.children.add(element);
    if (match[4] != '/') open.add(element);
  }
  if (open.length != 1 || root.children.isEmpty) {
    throw const FormatException('not a complete XML document');
  }
  return root.children.last;
}

/// One table of a trace, as `xctrace export --xpath` writes it.
///
/// A cell that repeats an earlier value only refers to it (`ref`), so every
/// row is resolved against the whole document here.
final class XctraceTable {
  XctraceTable._(this.columns, this.rows);

  factory XctraceTable.parse(String xml) {
    final root = parseXml(xml);
    final node =
        root.name == 'node'
            ? root
            : root.descendants.firstWhere(
              (element) => element.name == 'node',
              orElse: () => throw const FormatException('no table'),
            );
    // Asked for several tables at once, xctrace gives the columns of the
    // first only; this reads one table of one export.
    final schema = node.child('schema');
    if (schema == null) throw const FormatException('no schema');
    final columns = [
      for (final column in schema.children)
        if (column.name == 'col') column.child('mnemonic')?.text ?? '',
    ];
    final byId = {
      for (final element in root.descendants)
        if (element.attributes['id'] case final id?) id: element,
    };
    return XctraceTable._(columns, [
      for (final row in node.children)
        if (row.name == 'row')
          {
            for (final (index, cell) in row.children.indexed)
              if (index < columns.length)
                columns[index]:
                    cell.name == 'sentinel'
                        ? null
                        : byId[cell.attributes['ref']] ?? cell,
          },
    ]);
  }

  final List<String> columns;

  /// Each row's cells by column; null where the trace has no value.
  final List<Map<String, XmlElement?>> rows;
}

extension XctraceRow on Map<String, XmlElement?> {
  /// The whole number in column [name]; times and durations are
  /// nanoseconds, sizes bytes.
  int? number(String name) => int.tryParse(this[name]?.text.trim() ?? '');

  String? string(String name) => this[name]?.text.trim();
}
