import 'package:flutter/widgets.dart';

import 'scenarios/animated_images.dart';
import 'scenarios/blocked_ui.dart';
import 'scenarios/build_jank.dart';
import 'scenarios/raster_jank.dart';
import 'scenarios/retained_memory.dart';
import 'scenarios/smooth_list.dart';

/// One screen with a known performance profile, reachable by [route].
class Scenario {
  const Scenario({
    required this.route,
    required this.title,
    required this.summary,
    required this.builder,
  });

  final String route;
  final String title;
  final String summary;
  final WidgetBuilder builder;
}

final scenarios = <Scenario>[
  Scenario(
    route: '/smooth-list',
    title: 'Smooth list',
    summary: 'Baseline: cheap items, nothing to find.',
    builder: (_) => const SmoothListPage(),
  ),
  Scenario(
    route: '/build-jank',
    title: 'Build jank',
    summary: 'Every item burns CPU on the UI thread while it builds.',
    builder: (_) => const BuildJankPage(),
  ),
  Scenario(
    route: '/raster-jank',
    title: 'Raster jank',
    summary: 'Every item stacks blurs that are expensive to rasterize.',
    builder: (_) => const RasterJankPage(),
  ),
  Scenario(
    route: '/animated-images',
    title: 'Animated images',
    summary: 'Two GIFs that have the screen drawn when nothing changed.',
    builder: (_) => const AnimatedImagesPage(),
  ),
  Scenario(
    route: '/retained-memory',
    title: 'Retained memory',
    summary: 'A cache that only grows: every tap keeps more objects alive.',
    builder: (_) => const RetainedMemoryPage(),
  ),
  Scenario(
    route: '/blocked-ui',
    title: 'Blocked UI thread',
    summary: 'A tap holds the UI thread in a call that takes its time.',
    builder: (_) => const BlockedUiPage(),
  ),
];
