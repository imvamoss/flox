import 'package:flutter/widgets.dart';

/// The route to open at start and keep scrolling without a finger, from
/// `--dart-define=AUTOPLAY=/build-jank`. Empty in normal use.
///
/// It is for devices nothing can drive from outside, such as an iPhone,
/// and for recordings that have to repeat the same motion.
const autoplayRoute = String.fromEnvironment('AUTOPLAY');

/// Scrolls the list of the screen below it: a few swipes down, the same
/// number back up, for as long as it is on screen.
class AutoScroll extends StatefulWidget {
  const AutoScroll({super.key, required this.child});

  /// How far one swipe moves the list.
  static const swipeDistance = 1400.0;

  /// How long one swipe takes, and the rest after it.
  static const swipe = Duration(milliseconds: 600);
  static const rest = Duration(milliseconds: 400);

  /// Swipes one way before turning round.
  static const swipesPerDirection = 5;

  final Widget child;

  @override
  State<AutoScroll> createState() => _AutoScrollState();
}

class _AutoScrollState extends State<AutoScroll> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  Future<void> _run() async {
    // The route's own controller, which a list without one attaches to.
    final controller = PrimaryScrollController.of(context);
    var direction = 1;
    var swipes = 0;
    while (mounted) {
      await Future<void>.delayed(AutoScroll.rest);
      if (!mounted || !controller.hasClients) continue;
      final position = controller.position;
      final target = (position.pixels + direction * AutoScroll.swipeDistance)
          .clamp(position.minScrollExtent, position.maxScrollExtent);
      await controller.animateTo(
        target,
        duration: AutoScroll.swipe,
        curve: Curves.easeOutCubic,
      );
      if (++swipes == AutoScroll.swipesPerDirection) {
        direction = -direction;
        swipes = 0;
      }
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
