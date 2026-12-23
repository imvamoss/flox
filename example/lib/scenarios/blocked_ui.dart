import 'dart:io';

import 'package:flutter/material.dart';

/// Holds the calling thread in a call that does not return for [duration],
/// as a long synchronous platform or file call does.
void blockUiThread(Duration duration) => sleep(duration);

/// A tap holds the UI thread: the app draws nothing and answers nothing
/// until the call returns.
class BlockedUiPage extends StatelessWidget {
  const BlockedUiPage({super.key, this.block = blockUiThread});

  final void Function(Duration duration) block;

  /// How long each button holds the thread.
  static const durations = [Duration(seconds: 15), Duration(minutes: 3)];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Blocked UI thread')),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final duration in durations) ...[
              FilledButton(
                key: ValueKey('block-${duration.inSeconds}'),
                onPressed: () => block(duration),
                child: Text(
                  duration < const Duration(minutes: 1)
                      ? 'Block for ${duration.inSeconds} seconds'
                      : 'Block for ${duration.inMinutes} minutes',
                ),
              ),
              const SizedBox(height: 16),
            ],
          ],
        ),
      ),
    );
  }
}
