import 'device_capture.dart';

/// What the device itself, not the app's VM, can tell about the app.
///
/// Every reading is null when the device did not give it.
abstract interface class DeviceChannel {
  /// The device's model and operating system version.
  Map<String, Object?> get provenance;

  /// Starts watching the app; returns once the device is counting.
  Future<void> begin();

  /// What the device saw since [begin]. Parts it could not give are null.
  Future<DeviceCapture> end();

  /// How warm the device is now, for one that can be asked at any time.
  Future<ThermalState?> thermal();

  /// Whether the device's screen is on.
  Future<bool?> screenOn();

  /// Takes the app off the screen without ending it, so that it stops
  /// drawing.
  Future<void> sendToBack();

  /// Brings the app back as it was. False when it did not come.
  Future<bool> bringToFront();

  /// The memory of the app's process by category, in bytes.
  Future<Map<String, int>?> processMemory();
}

/// Why no [DeviceChannel] could be opened. Not an error: the commands go on
/// without one and say so.
final class DeviceUnavailable implements Exception {
  const DeviceUnavailable(this.reason);

  final String reason;
}

/// Opens a channel to the device that runs the app with process id [pid],
/// or throws [DeviceUnavailable].
typedef DeviceConnector =
    Future<DeviceChannel> Function({
      required String? os,
      required int? pid,
      String? serial,
    });
