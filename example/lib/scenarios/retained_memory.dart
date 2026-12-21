import 'package:flutter/material.dart';

/// How many records one tap of the button adds.
const recordsPerLoad = 10000;

/// One entry of the cache that only grows.
class RetainedRecord {
  RetainedRecord(this.id) : label = 'record $id';

  final int id;
  final String label;
}

/// The leak a memory snapshot of this screen should show: nothing ever
/// removes what [loadRecords] adds, not even leaving the screen.
final retainedRecords = <RetainedRecord>[];

void loadRecords() {
  final first = retainedRecords.length;
  retainedRecords.addAll([
    for (var i = 0; i < recordsPerLoad; i++) RetainedRecord(first + i),
  ]);
}

/// Every tap of the button keeps another [recordsPerLoad] records alive.
class RetainedMemoryPage extends StatefulWidget {
  const RetainedMemoryPage({super.key});

  @override
  State<RetainedMemoryPage> createState() => _RetainedMemoryPageState();
}

class _RetainedMemoryPageState extends State<RetainedMemoryPage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Retained memory')),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('${retainedRecords.length} records kept'),
            const SizedBox(height: 16),
            FilledButton(
              key: const ValueKey('load-records'),
              onPressed: () => setState(loadRecords),
              child: const Text('Load $recordsPerLoad records'),
            ),
          ],
        ),
      ),
    );
  }
}
