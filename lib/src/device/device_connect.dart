import 'android_device.dart';
import 'device_channel.dart';
import 'ios_device.dart';

/// Opens the channel that fits the app's operating system.
Future<DeviceChannel> connectDevice({
  required String? os,
  required int? pid,
  String? serial,
}) => switch (os) {
  'android' => AndroidDevice.connect(os: os, pid: pid, serial: serial),
  'ios' => IosDevice.connect(pid: pid, serial: serial),
  _ =>
    throw const DeviceUnavailable(
      'they are read from Android devices through adb and from iOS '
      'devices through xctrace',
    ),
};
