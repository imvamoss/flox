import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';

import '../mcp/app_launcher.dart';
import '../mcp/command_tools.dart';
import '../mcp/mcp_server.dart';
import '../mcp/server_tools.dart';
import 'commands.dart';

/// Serves the commands as tools over the Model Context Protocol.
final class McpCommand extends Command<int> {
  McpCommand(
    this._out, {
    required CommandFactory commands,
    Stream<List<int>>? input,
    StringSink? err,
    AppLauncher? launcher,
  }) : _commands = commands,
       _input = input,
       _err = err,
       _launcher = launcher {
    argParser.addFlag(
      'allow-run',
      negatable: false,
      help:
          'Offer the record options that run a shell command (--run, '
          '--repeat). Without it, a client can measure the app but cannot '
          'run commands on this machine through the server.',
    );
  }

  final StringSink _out;
  final CommandFactory _commands;
  final Stream<List<int>>? _input;
  final StringSink? _err;
  final AppLauncher? _launcher;

  @override
  String get name => 'mcp';

  @override
  String get description =>
      'Serve the commands as tools over the Model Context Protocol, on '
      'standard input and output.';

  @override
  bool get takesArguments => false;

  @override
  Future<int> run() async {
    final launcher = _launcher ?? AppLauncher();
    final server = McpServer(
      instructions: mcpInstructions,
      tools: [
        ...commandTools(
          _commands,
          allowRun: argResults!.flag('allow-run'),
          err: _err,
        ),
        ...serverTools(launcher),
      ],
    );
    // A client that ends the server with a signal still gets its app
    // stopped.
    final signals = [
      for (final signal in [if (!Platform.isWindows) ProcessSignal.sigterm])
        signal.watch().listen((_) async {
          await launcher.stop();
          exit(0);
        }),
    ];
    try {
      await server.serve(
        (_input ?? stdin)
            .transform(utf8.decoder)
            .transform(const LineSplitter()),
        _out.writeln,
      );
    } finally {
      await launcher.stop();
      for (final subscription in signals) {
        await subscription.cancel();
      }
    }
    return 0;
  }

  @override
  void printUsage() => _out.writeln(usage);
}
