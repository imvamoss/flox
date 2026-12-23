/// The smallest, middle and largest of [values], which must not be empty.
///
/// The median of an even number of values is the mean of the middle two,
/// rounded to a whole number when [whole] and to one decimal otherwise.
Map<String, num> spreadOf(List<num> values, {bool whole = false}) {
  final sorted = [...values]..sort();
  final middle = sorted.length ~/ 2;
  final num median =
      sorted.length.isOdd
          ? sorted[middle]
          : (sorted[middle - 1] + sorted[middle]) / 2;
  return {
    'min': sorted.first,
    'median':
        median is int
            ? median
            : whole
            ? median.round()
            : (median * 10).round() / 10,
    'max': sorted.last,
  };
}

/// How [values] moved from the first to the last, and how often values in
/// no real order would look as ordered as these.
///
/// [rising] is null when they lean neither way.
typedef Drift = ({num first, num last, bool? rising, double byChancePercent});

/// A metric is reported as drifting when its runs are ordered so steadily
/// that chance alone orders them so at most this percentage of the time,
/// and the last differs from the first by at least [driftChangePercent]:
/// a steady order of runs that hardly differ misleads nobody.
const driftByChancePercent = 10;
const driftChangePercent = 10;

/// Whether [drift] is steady and large enough to say so.
bool isDrift(Drift drift) =>
    drift.rising != null &&
    drift.byChancePercent <= driftByChancePercent &&
    drift.first != 0 &&
    (drift.last - drift.first).abs() * 100 >=
        driftChangePercent * drift.first.abs();

/// Whether [values], in the order they were measured, rise or fall
/// steadily; null with fewer than three, which say nothing about order.
///
/// Counts the pairs that are out of order against a steady rise, and
/// against a steady fall, and takes the direction with fewer. The chance
/// is exact: the share of all orderings with as few pairs out of order,
/// doubled because either direction would have counted. It assumes
/// nothing about how the values are distributed.
Drift? driftOf(List<num> values) {
  final n = values.length;
  if (n < 3) return null;
  var againstRise = 0;
  var againstFall = 0;
  for (var i = 0; i < n; i++) {
    for (var j = i + 1; j < n; j++) {
      if (values[i] >= values[j]) againstRise++;
      if (values[i] <= values[j]) againstFall++;
    }
  }
  // orderings[k] is how many orderings of m values have k pairs out of
  // order; adding a value puts it out of order with 0 to m - 1 others.
  var orderings = <double>[1];
  for (var m = 2; m <= n; m++) {
    orderings = [
      for (var k = 0; k <= orderings.length - 1 + m - 1; k++)
        [
          for (var moved = 0; moved < m; moved++)
            if (k - moved >= 0 && k - moved < orderings.length)
              orderings[k - moved],
        ].fold(0, (sum, count) => sum + count),
    ];
  }
  final outOfOrder = againstRise < againstFall ? againstRise : againstFall;
  final total = orderings.fold<double>(0, (sum, count) => sum + count);
  final asOrdered = orderings
      .take(outOfOrder + 1)
      .fold<double>(0, (sum, count) => sum + count);
  final percent = 200 * asOrdered / total;
  return (
    first: values.first,
    last: values.last,
    rising: againstRise == againstFall ? null : againstRise < againstFall,
    byChancePercent: percent >= 100 ? 100 : (percent * 100).round() / 100,
  );
}
