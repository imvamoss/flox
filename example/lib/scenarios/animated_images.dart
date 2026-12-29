import 'package:flutter/material.dart';

/// Two GIFs of 20 pictures a second above a list, and nothing else that
/// moves.
///
/// Flutter asks for a frame when it has decoded a picture, to see whether
/// the picture is due, and for another when it is. So the raster thread
/// draws the whole screen at least twice for each picture, and one of these
/// times nothing has changed.
class AnimatedImagesPage extends StatelessWidget {
  const AnimatedImagesPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Animated images')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                Image.asset('assets/spinner.gif'),
                // Decoded to another size, so it is an image of its own.
                Image.asset('assets/spinner.gif', cacheWidth: 64),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: 200,
              itemBuilder:
                  (context, index) => Card(
                    child: ListTile(
                      leading: const Icon(Icons.image_outlined),
                      title: Text('Item $index'),
                    ),
                  ),
            ),
          ),
        ],
      ),
    );
  }
}
