import 'package:flox/src/stats.dart';
import 'package:test/test.dart';

void main() {
  group('driftOf', () {
    test('says nothing about fewer than three values', () {
      expect(driftOf([]), isNull);
      expect(driftOf([1, 2]), isNull);
    });

    test('a steady rise is as rare as its two orderings among all', () {
      // Of the 24 orderings of four values, one rises and one falls.
      final up = driftOf([10, 20, 30, 40])!;
      expect(up.rising, isTrue);
      expect((up.first, up.last), (10, 40));
      expect(up.byChancePercent, 8.33);

      final down = driftOf([40, 30, 20, 10])!;
      expect(down.rising, isFalse);
      expect(down.byChancePercent, 8.33);

      expect(driftOf([1, 2, 3, 4, 5])!.byChancePercent, 1.67);
      expect(driftOf([1, 2, 3, 4, 5, 6])!.byChancePercent, 0.28);
    });

    test('counts the orderings with as few pairs out of order', () {
      // One pair out of order: that ordering's five like it, and the
      // rise itself, of 720, either way up.
      final drift = driftOf([1, 2, 4, 3, 5, 6])!;
      expect(drift.rising, isTrue);
      expect(drift.byChancePercent, 1.67);
    });

    test('values in no order are what chance gives', () {
      expect(driftOf([1, 3, 2])!.byChancePercent, 100);
      expect(driftOf([5, 1, 4, 2, 3])!.byChancePercent, greaterThan(50));
    });

    test('equal values lean neither way', () {
      final drift = driftOf([7, 7, 7, 7])!;
      expect(drift.rising, isNull);
      expect(drift.byChancePercent, 100);

      // A tie is no step up.
      expect(driftOf([1, 2, 2, 3])!.byChancePercent, greaterThan(8.33));
    });
  });
}
