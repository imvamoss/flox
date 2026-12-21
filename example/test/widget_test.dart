import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flox_example/main.dart';
import 'package:flox_example/scenario.dart';
import 'package:flox_example/scenarios/build_jank.dart';
import 'package:flox_example/scenarios/retained_memory.dart';

void main() {
  testWidgets('every scenario opens from the list', (tester) async {
    await tester.pumpWidget(const FloxExampleApp());

    for (final scenario in scenarios) {
      await tester.tap(find.byKey(ValueKey(scenario.route)));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text(scenario.title),
        ),
        findsOneWidget,
      );

      await tester.pageBack();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('loading records keeps them after the screen is left', (
    tester,
  ) async {
    retainedRecords.clear();
    await tester.pumpWidget(const FloxExampleApp());
    await tester.tap(find.byKey(const ValueKey('/retained-memory')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('load-records')));
    await tester.tap(find.byKey(const ValueKey('load-records')));
    await tester.pump();
    expect(find.text('${2 * recordsPerLoad} records kept'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(retainedRecords, hasLength(2 * recordsPerLoad));
    expect(retainedRecords.last.label, 'record ${2 * recordsPerLoad - 1}');
  });

  test('expensiveChecksum is deterministic', () {
    expect(expensiveChecksum(7), expensiveChecksum(7));
    expect(expensiveChecksum(7), isNot(expensiveChecksum(8)));
  });
}
