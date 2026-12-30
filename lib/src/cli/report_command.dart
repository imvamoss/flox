import 'dart:io';

import 'package:path/path.dart' as p;

import '../cpu/cpu_report.dart';
import '../device/device_report.dart';
import '../frames/frame_report.dart';
import '../output/envelope.dart';
import '../recording/recording.dart';
import '../timeline/slice_report.dart';
import '../timeline/widget_report.dart';
import '../window.dart';
import 'evidence_command.dart';
import 'options.dart';

/// Reports on a recording that `record` saved earlier.
final class ReportCommand extends EvidenceCommand {
  ReportCommand(super.out) {
    argParser
      ..addOption(
        'view',
        help: 'What to report.',
        allowed: _viewOptions.keys,
        allowedHelp: const {
          'frames': 'Frame timings and the janky frames.',
          'cpu-packages': 'Sampled CPU time, totalled by package.',
          'cpu-top': 'Sampled functions, ranked by CPU time.',
          'cpu-callers': 'Direct callers of --function.',
          'slices': 'Timeline slices, totalled by thread and name.',
          'widgets':
              'Widgets built and render objects laid out and painted, '
              'by their own time; needs `record --trace-widgets`.',
          'device':
              'What the device saw: frames shown late, thermal status, '
              'CPU time of each thread.',
        },
        defaultsTo: 'frames',
      )
      ..addOption(
        'window',
        help:
            'Limit a CPU, slice or widget view to <start>,<end>, in microseconds '
            'from the start of the recording (the origin of offset_us).',
      )
      ..addOption(
        'package',
        help: 'cpu-top: list only functions of this package.',
      )
      ..addOption(
        'sort',
        help: 'cpu-top, cpu-packages: rank by self or inclusive samples.',
        allowed: ['self', 'inclusive'],
        defaultsTo: 'self',
      )
      ..addOption(
        'function',
        help:
            'cpu-callers: the function, as cpu-top names it or just its '
            'last part.',
      );
    addTopOption(argParser);
  }

  /// The view-specific options each view accepts.
  static const _viewOptions = {
    'frames': <String>{},
    'cpu-packages': {'window', 'sort'},
    'cpu-top': {'window', 'package', 'sort'},
    'cpu-callers': {'window', 'function'},
    'slices': {'window'},
    'widgets': {'window'},
    'device': <String>{},
  };

  @override
  String get name => 'report';

  @override
  bool get takesArguments => true;

  @override
  String get description =>
      'Report on a saved recording, one view at a time: frame timings, CPU '
      'time by package or by function, the callers of a function, timeline '
      'slices, widgets, or what the device saw. Reads files only, so the app '
      'need not be running.';

  @override
  String get invocation => 'flox report [options] <recording directory>';

  @override
  Future<Evidence> collect() async {
    final results = argResults!;
    if (results.rest.length != 1) {
      throw const Failure(
        FailureCode.invalidInput,
        'report takes exactly one recording directory.',
        remediation: 'Pass the directory that `flox record` printed.',
      );
    }
    final view = results.option('view')!;
    for (final option in ['window', 'package', 'sort', 'function']) {
      if (results.wasParsed(option) && !_viewOptions[view]!.contains(option)) {
        throw Failure(
          FailureCode.invalidInput,
          '--$option does not apply to --view $view.',
          remediation: 'Remove --$option, or choose a view that uses it.',
        );
      }
    }
    final top = parseTop(results);
    final windowText = results.option('window');
    final window = windowText == null ? null : Window.parse(windowText);

    final directory = Directory(results.rest.single);
    final saved = Recording.open(directory);
    final recording = saved.metadata;
    final provenance = {
      ...recordingProvenance(recording, directory, view, [
        for (final role in ArtifactRole.values)
          if (saved.has(role)) role,
      ]),
      if (window != null) 'window': window.toJson(),
    };

    if (view == 'frames') {
      final (frames, framesFile) = saved.frames();
      final device = saved.has(ArtifactRole.device) ? saved.device() : null;
      final timeline =
          saved.has(ArtifactRole.timeline) ? saved.timeline() : null;
      return frameReport(
        frames: frames,
        refreshRateHz: recording.refreshRateHz,
        clockStartUs: recording.clockStartUs,
        recordedDurationUs: recording.recordedDurationUs,
        timelineReads: recording.timelineReads,
        scenarioCutShort: recording.scenarioCutShort,
        cpuProfilerStarted: recording.cpuProfilerStarted,
        cpuSamplesUnavailable: recording.cpuSamplesUnavailable,
        widgetTracing: recording.widgetTracing,
        device: device?.$1,
        deviceUnavailable: recording.deviceUnavailable,
        stillWarm: recording.stillWarm,
        leftScreen: recording.leftScreen,
        timeline: timeline?.$1,
        top: top,
        inputs: [
          framesFile,
          if (device != null) device.$2,
          if (timeline != null) timeline.$2,
        ],
        provenance: provenance,
      );
    }

    if (view == 'device') {
      final (capture, deviceFile) = saved.device();
      return deviceReport(
        capture: capture,
        refreshRateHz: recording.refreshRateHz ?? fallbackRefreshRateHz,
        top: top,
        inputs: [deviceFile],
        provenance: provenance,
      );
    }

    // CPU samples and timeline events exist only when the clock was read.
    final clockStartUs = recording.clockStartUs!;
    switch (view) {
      case 'cpu-packages':
        final (profile, cpuFile) = saved.cpu();
        return cpuPackagesReport(
          profile: profile,
          frames: saved.frames().$1,
          clockStartUs: clockStartUs,
          top: top,
          sort: CpuSort.values.byName(results.option('sort')!),
          window: window,
          inputs: [cpuFile],
          provenance: provenance,
        );
      case 'cpu-top':
        final (profile, cpuFile) = saved.cpu();
        return cpuTopReport(
          profile: profile,
          frames: saved.frames().$1,
          clockStartUs: clockStartUs,
          top: top,
          sort: CpuSort.values.byName(results.option('sort')!),
          package: results.option('package'),
          window: window,
          inputs: [cpuFile],
          provenance: provenance,
        );
      case 'cpu-callers':
        final function = results.option('function');
        if (function == null) {
          throw const Failure(
            FailureCode.invalidInput,
            '--view cpu-callers needs --function.',
            remediation: 'Pass a function name from the cpu-top view.',
          );
        }
        final (profile, cpuFile) = saved.cpu();
        return cpuCallersReport(
          profile: profile,
          frames: saved.frames().$1,
          clockStartUs: clockStartUs,
          function: function,
          top: top,
          window: window,
          inputs: [cpuFile],
          provenance: provenance,
        );
      case 'widgets':
        if (!recording.widgetTracing) {
          throw const Failure(
            FailureCode.missingOrChangedInput,
            'This recording was made without widget tracing, so its '
            'timeline names no widget.',
            remediation: 'Record again with --trace-widgets.',
          );
        }
        final (events, timelineFile) = saved.timeline();
        final (frames, _) = saved.frames();
        return widgetReport(
          events: events,
          clockStartUs: clockStartUs,
          top: top,
          window: window,
          frames: frames,
          timelineReadSpans: recording.timelineReadSpans,
          inputs: [timelineFile],
          provenance: provenance,
        );
      default:
        final (events, timelineFile) = saved.timeline();
        final (frames, _) = saved.frames();
        return sliceReport(
          events: events,
          clockStartUs: clockStartUs,
          top: top,
          window: window,
          frames: frames,
          inputs: [timelineFile],
          provenance: provenance,
        );
    }
  }
}

/// The provenance every report of a recording carries.
Map<String, Object?> recordingProvenance(
  Recording recording,
  Directory directory,
  String view,
  List<ArtifactRole> captured,
) => {
  ...recording.provenance,
  'recording': p.absolute(directory.path),
  'recorded_duration_us': recording.recordedDurationUs,
  'timeline_reads': recording.timelineReads,
  'captured': [for (final role in captured) role.name],
  'view': view,
};
