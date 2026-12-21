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
