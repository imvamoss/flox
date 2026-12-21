import 'package:flutter/material.dart';

/// The control: scrolling this list should stay inside the frame budget.
class SmoothListPage extends StatelessWidget {
  const SmoothListPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Smooth list')),
      body: ListView.builder(
        itemCount: 500,
        itemBuilder:
            (context, index) => ListTile(
              leading: CircleAvatar(child: Text('${index % 100}')),
              title: Text('Item $index'),
            ),
      ),
    );
  }
}
