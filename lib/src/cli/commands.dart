import 'package:args/command_runner.dart';

import 'attach_command.dart';
import 'compare_command.dart';
import 'doctor_command.dart';
import 'memory_command.dart';
import 'record_command.dart';
import 'report_command.dart';
import 'startup_command.dart';

/// Makes the commands that print one envelope on [out] and return.
typedef CommandFactory = List<Command<int>> Function(StringSink out);

/// The commands that the command line and the MCP server share. [progress]
/// is told when a recording window opens and closes.
List<Command<int>> evidenceCommands(StringSink out, {StringSink? progress}) => [
  AttachCommand(out),
  CompareCommand(out),
  DoctorCommand(out),
  MemoryCommand(out),
  RecordCommand(out, progress: progress),
  ReportCommand(out),
  StartupCommand(out),
];
