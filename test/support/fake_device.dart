import 'package:flox/src/device/device_capture.dart';
import 'package:flox/src/device/device_channel.dart';

/// A [DeviceChannel] that answers from what a test gave it and remembers
/// what it was asked.
final class FakeDevice implements DeviceChannel {
  FakeDevice({
    this.capture = const DeviceCapture(),
    this.thermals = const [],
    this.screenIsOn = true,
    this.memory,
    this.provenance = const {'device_model': 'Pixel 8', 'os_version': '16'},
  });

  /// What [end] answers.
  final DeviceCapture capture;

  final Map<String, int>? memory;

  @override
  final Map<String, Object?> provenance;

  /// What [thermal] answers, one after another; the last one stays. Null
  /// answers when empty.
  final List<ThermalState> thermals;
  var _asked = 0;

  bool? screenIsOn;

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
  Future<ThermalState?> thermal() async {
    calls.add('thermal');
    if (thermals.isEmpty) return null;
    return thermals[_asked < thermals.length ? _asked++ : _asked - 1];
  }

  @override
  Future<bool?> screenOn() async {
    calls.add('screenOn');
    return screenIsOn;
  }

  /// Whether the app comes back when it is told to.
  bool comesBack = true;

  @override
  Future<void> sendToBack() async => calls.add('sendToBack');

  @override
  Future<bool> bringToFront() async {
    calls.add('bringToFront');
    return comesBack;
  }

  @override
  Future<Map<String, int>?> processMemory() async {
    calls.add('processMemory');
    return memory;
  }
}
