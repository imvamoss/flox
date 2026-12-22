import 'package:flox/src/device/device_capture.dart';
import 'package:flox/src/device/device_channel.dart';

/// A [DeviceChannel] that answers from what a test gave it and remembers
/// what it was asked.
final class FakeDevice implements DeviceChannel {
  FakeDevice({
    this.capture = const DeviceCapture(),
    this.memory,
    this.provenance = const {'device_model': 'Pixel 8', 'os_version': '16'},
  });

  /// What [end] answers.
  final DeviceCapture capture;

  final Map<String, int>? memory;

  @override
  final Map<String, Object?> provenance;

  /// Every call, in order.
  final calls = <String>[];

  @override
  Future<void> begin() async => calls.add('begin');

  @override
  Future<DeviceCapture> end() async {
    calls.add('end');
    return capture;
  }

  @override
  Future<Map<String, int>?> processMemory() async {
    calls.add('processMemory');
    return memory;
  }
}
