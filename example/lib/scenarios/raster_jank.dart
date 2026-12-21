import 'dart:ui';

import 'package:flutter/material.dart';

/// Blur layers stacked on each card. Raise it to make the jank worse.
const blurLayersPerCard = 3;

/// Builds cheaply but paints stacked backdrop blurs over a gradient, so the
/// cost lands on the raster thread instead of the UI thread.
class RasterJankPage extends StatelessWidget {
  const RasterJankPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Raster jank')),
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Colors.deepOrange, Colors.indigo, Colors.teal],
          ),
        ),
        child: ListView.builder(
          itemCount: 200,
          itemBuilder: (context, index) => _FrostedCard(index: index),
        ),
      ),
    );
  }
}

class _FrostedCard extends StatelessWidget {
  const _FrostedCard({required this.index});

  final int index;

  @override
  Widget build(BuildContext context) {
    Widget card = Container(
      height: 96,
      alignment: Alignment.center,
      color: Colors.white.withValues(alpha: 0.15),
      child: Text('Card $index'),
    );
    for (var layer = 0; layer < blurLayersPerCard; layer++) {
      card = BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: card,
      );
    }
    return Padding(
      padding: const EdgeInsets.all(8),
      child: ClipRRect(borderRadius: BorderRadius.circular(16), child: card),
    );
  }
}
