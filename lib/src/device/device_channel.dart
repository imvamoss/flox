import 'device_capture.dart';

/// What the device itself, not the app's VM, can tell about the app.
///
/// Every reading is null when the device did not give it.
abstract interface class DeviceChannel {
  /// The device's model and operating system version.
  Map<String, Object?> get provenance;

  Future<ThermalState?> thermal();

  /// Starts the compositor's count of the app's frames from zero.
  Future<void> beginDisplayStats();

  /// What the compositor counted since [beginDisplayStats].
  Future<DisplayStats?> endDisplayStats();

  /// The running totals of every thread of the app, by thread id.
  Future<Map<int, ThreadTimes>?> threadTimes();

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
