import 'package:flutter/material.dart';

import 'auto_scroll.dart';
import 'scenario.dart';

void main() => runApp(const FloxExampleApp());

class FloxExampleApp extends StatelessWidget {
  const FloxExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'flox example',
      theme: ThemeData(colorSchemeSeed: Colors.deepOrange),
      initialRoute: autoplayRoute.isEmpty ? '/' : autoplayRoute,
      routes: {
        '/': (_) => const ScenarioListPage(),
        for (final scenario in scenarios)
          scenario.route:
              scenario.route == autoplayRoute
                  ? (context) => AutoScroll(child: scenario.builder(context))
                  : scenario.builder,
      },
    );
  }
}

class ScenarioListPage extends StatelessWidget {
  const ScenarioListPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('flox example')),
      body: ListView(
        children: [
          for (final scenario in scenarios)
            ListTile(
              key: ValueKey(scenario.route),
              title: Text(scenario.title),
              subtitle: Text(scenario.summary),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).pushNamed(scenario.route),
            ),
        ],
      ),
    );
  }
}
