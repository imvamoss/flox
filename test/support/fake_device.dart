import 'package:flox/src/device/device_capture.dart';
import 'package:flox/src/device/device_channel.dart';

/// A [DeviceChannel] that answers from what a test gave it and remembers
/// what it was asked.
final class FakeDevice implements DeviceChannel {
  FakeDevice({
    this.thermalStates = const [],
    this.display,
    this.threadReadings = const [],
    this.memory,
  });

  /// What each [thermal] call answers, in turn; null once they run out.
  final List<ThermalState> thermalStates;

  final DisplayStats? display;

  /// What each [threadTimes] call answers, in turn.
  final List<Map<int, ThreadTimes>> threadReadings;

  final Map<String, int>? memory;

  /// Every call, in order.
  final calls = <String>[];

  var _thermalReads = 0;
  var _threadReads = 0;

  @override
  Map<String, Object?> get provenance => {
    'device_model': 'Pixel 8',
    'os_version': '16',
  };

  @override
  Future<ThermalState?> thermal() async {
    calls.add('thermal');
    return _thermalReads < thermalStates.length
        ? thermalStates[_thermalReads++]
        : null;
  }

  @override
  Future<void> beginDisplayStats() async => calls.add('beginDisplayStats');

  @override
  Future<DisplayStats?> endDisplayStats() async {
    calls.add('endDisplayStats');
    return display;
  }

  @override
  Future<Map<int, ThreadTimes>?> threadTimes() async {
    calls.add('threadTimes');
    return _threadReads < threadReadings.length
        ? threadReadings[_threadReads++]
        : null;
  }

  @override
  Future<Map<String, int>?> processMemory() async {
    calls.add('processMemory');
    return memory;
  }
}
