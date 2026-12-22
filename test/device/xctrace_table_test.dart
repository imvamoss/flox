import 'dart:io';

import 'package:flox/src/device/xctrace_table.dart';
import 'package:test/test.dart';

const _table = '''
<?xml version="1.0"?>
<trace-query-result>
<node xpath='//trace-toc[1]/run[1]/data[1]/table[3]'><schema name="demo"><col><mnemonic>time</mnemonic><name>Time</name><engineering-type>start-time</engineering-type></col><col><mnemonic>state</mnemonic><name>State</name><engineering-type>string</engineering-type></col><col><mnemonic>process</mnemonic><name>Process</name><engineering-type>process</engineering-type></col><col><mnemonic>pid</mnemonic><name>PID</name><engineering-type>pid</engineering-type></col></schema>
<row><start-time id="1" fmt="00:00.000">0</start-time><string id="2" fmt="A &amp; B">A &amp; B</string><process id="3" fmt="Runner (7)"><pid id="4" fmt="7">7</pid></process><sentinel/></row>
<row><start-time id="5" fmt="00:01.000">1000</start-time><string ref="2"/><process ref="3"/><pid ref="4"/></row>
</node></trace-query-result>
''';

void main() {
  group('parseXml', () {
    test('reads elements, attributes, text and entities', () {
      final root = parseXml(
        '<a x="1" y=\'two\'>before<b>in &lt;b&gt; &#65;&#x42;</b>'
        '<c z="&quot;q&quot;"/>after</a>',
      );

      expect(root.name, 'a');
      expect(root.attributes, {'x': '1', 'y': 'two'});
      expect(root.text, 'beforeafter');
      expect(root.child('b')!.text, 'in <b> AB');
      expect(root.child('c')!.attributes, {'z': '"q"'});
      expect(root.child('d'), isNull);
      expect(root.descendants.map((element) => element.name), ['b', 'c']);
    });

    test('rejects tags that do not nest and text that is not XML', () {
      expect(() => parseXml('<a><b></a></b>'), throwsFormatException);
      expect(() => parseXml('<a><b></b>'), throwsFormatException);
      expect(() => parseXml('</a>'), throwsFormatException);
      expect(() => parseXml('Export failed'), throwsFormatException);
    });
  });

  group('XctraceTable', () {
    test('resolves a cell that refers to an earlier one', () {
      final table = XctraceTable.parse(_table);

      expect(table.columns, ['time', 'state', 'process', 'pid']);
      expect(table.rows, hasLength(2));
      expect(table.rows[0].number('time'), 0);
      expect(table.rows[0].string('state'), 'A & B');
      expect(table.rows[0]['pid'], isNull, reason: 'a sentinel is no value');
      expect(table.rows[0].number('pid'), isNull);
      expect(table.rows[1].number('time'), 1000);
      expect(table.rows[1].string('state'), 'A & B');
      expect(table.rows[1]['process']!.attributes['fmt'], 'Runner (7)');
      // The value was first written inside another cell.
      expect(table.rows[1].number('pid'), 7);
      expect(table.rows[1].number('state'), isNull);
      expect(table.rows[1].string('absent'), isNull);
    });

    test('reads a table xctrace exported', () {
      final table = XctraceTable.parse(
        File('test/fixtures/ios/sysmon-process.xml').readAsStringSync(),
      );

      expect(table.columns, hasLength(39));
      expect(table.columns, containsAll(['time', 'pid', 'cpu-total-user']));
      expect(table.rows, hasLength(8));
      expect(table.rows.map((row) => row.number('pid')).toSet(), {919});
    });

    test('a document without a table is a format error', () {
      expect(
        () => XctraceTable.parse('<trace-query-result/>'),
        throwsFormatException,
      );
      expect(
        () => XctraceTable.parse('<node><row/></node>'),
        throwsFormatException,
      );
    });
  });
}
