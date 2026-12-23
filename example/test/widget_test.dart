import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flox_example/auto_scroll.dart';
import 'package:flox_example/main.dart';
import 'package:flox_example/scenario.dart';
import 'package:flox_example/scenarios/blocked_ui.dart';
import 'package:flox_example/scenarios/build_jank.dart';
import 'package:flox_example/scenarios/retained_memory.dart';
import 'package:flox_example/scenarios/smooth_list.dart';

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

  testWidgets('each button blocks for its own time', (tester) async {
    final blocked = <Duration>[];
    await tester.pumpWidget(
      MaterialApp(home: BlockedUiPage(block: blocked.add)),
    );

    await tester.tap(find.text('Block for 15 seconds'));
    await tester.tap(find.text('Block for 3 minutes'));

    expect(blocked, BlockedUiPage.durations);
  });

  test('expensiveChecksum is deterministic', () {
    expect(expensiveChecksum(7), expensiveChecksum(7));
    expect(expensiveChecksum(7), isNot(expensiveChecksum(8)));
  });

  testWidgets('AutoScroll swipes the list down, then back up', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: AutoScroll(child: SmoothListPage())),
    );
    double offset() =>
        tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels;
    Future<void> swipe() async {
      await tester.pump(AutoScroll.rest);
      await tester.pumpAndSettle();
    }

    await swipe();
    expect(offset(), AutoScroll.swipeDistance);

    for (var i = 1; i < AutoScroll.swipesPerDirection; i++) {
      await swipe();
    }
    expect(offset(), AutoScroll.swipesPerDirection * AutoScroll.swipeDistance);

    await swipe();
    expect(
      offset(),
      (AutoScroll.swipesPerDirection - 1) * AutoScroll.swipeDistance,
    );

    // Leaving the screen ends the loop after the rest it is in.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(AutoScroll.rest);
  });
}
