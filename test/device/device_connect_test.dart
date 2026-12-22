import 'package:flox/src/device/device_channel.dart';
import 'package:flox/src/device/device_connect.dart';
import 'package:test/test.dart';

void main() {
  test('only Android and iOS devices have something to ask', () {
    for (final os in ['macos', 'linux', null]) {
      expect(
        () => connectDevice(os: os, pid: 1),
        throwsA(
          isA<DeviceUnavailable>().having(
            (unavailable) => unavailable.reason,
            'reason',
            contains('Android devices through adb and from iOS devices'),
          ),
        ),
      );
    }
  });
}
