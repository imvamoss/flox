import 'package:flutter/material.dart';

/// Loop iterations spent per list item. Raise it to make the jank worse.
const workPerItem = 4000000;

/// Scrolling builds new items, and each build runs [expensiveChecksum] on the
/// UI thread, so the build phase overruns the frame budget.
class BuildJankPage extends StatelessWidget {
  const BuildJankPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Build jank')),
      body: ListView.builder(
        itemCount: 500,
        itemBuilder: (context, index) => _ExpensiveTile(index: index),
      ),
    );
  }
}

class _ExpensiveTile extends StatelessWidget {
  const _ExpensiveTile({required this.index});

  final int index;

  @override
  Widget build(BuildContext context) {
    final checksum = expensiveChecksum(index);
    return ListTile(
      title: Text('Item $index'),
      subtitle: Text('checksum $checksum'),
    );
  }
}

/// The hotspot a CPU profile of this screen should rank first.
// Kept out of line so it stays a separate frame in AOT profiles.
@pragma('vm:never-inline')
int expensiveChecksum(int seed) {
  var value = seed;
  for (var i = 0; i < workPerItem; i++) {
    value = (value * 1103515245 + 12345) & 0x7fffffff;
  }
  return value;
}
