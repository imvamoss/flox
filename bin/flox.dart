import 'dart:io';

import 'package:flox/src/cli/commands.dart';
import 'package:flox/src/cli/launch_command.dart';
import 'package:flox/src/cli/mcp_command.dart';
import 'package:flox/src/cli/runner.dart';
import 'package:flox/src/cli/setup_command.dart';

Future<void> main(List<String> arguments) async {
  final code = await FloxRunner(
    out: stdout,
    err: stderr,
    commands: [
      ...evidenceCommands(stdout, progress: stderr),
      LaunchCommand(stdout),
      McpCommand(
        stdout,
        commands: (out) => evidenceCommands(out, progress: stderr),
        err: stderr,
      ),
      SetupCommand(stdout),
    ],
  ).execute(arguments);
  // Something still open, a connection attempt that was given up for
  // instance, must not keep a finished command from exiting.
  try {
    await stdout.flush();
    await stderr.flush();
  } on Object {
    // Whoever read the output has gone.
  }
  exit(code);
}
