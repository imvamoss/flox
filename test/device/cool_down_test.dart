import 'dart:async';

import 'package:flox/src/device/cool_down.dart';
import 'package:flox/src/device/device_capture.dart';
import 'package:flox/src/output/envelope.dart';
import 'package:test/test.dart';

import '../support/fake_device.dart';

ThermalState _state({
  int status = 0,
  double? skin = 33,
  double? throttling = 39,
  List<int>? limits = const [100, 100, 100],
}) => ThermalState(
  status: status,
  skinCelsius: skin,
  skinThrottlingCelsius: throttling,
  cpuLimitPercent: limits,
);

void main() {
  test('heldBack names the limit, or else the status', () {
    expect(heldBack(_state()), isNull);
    expect(
      heldBack(_state(status: 1, limits: [100, 89, 97])),
      'its CPU cores are limited to 89% of their top frequency',
    );
    expect(heldBack(_state(status: 2)), 'its thermal status is 2');
    // Once the CPU is free, before the status is back at 0.
    expect(heldBack(_state(status: 1)), isNull);
    // Without the limits there is only the status to go by.
    expect(
      heldBack(_state(status: 1, limits: null)),
      'its thermal status is 1',
    );
  });

  test('nearThrottling wants a degree of room', () {
    expect(nearThrottling(_state(skin: 38)), isNull);
    expect(
      nearThrottling(_state(skin: 38.1)),
      'its surface is at 38.1 °C and has to be at 38.0 °C or less',
    );
    expect(nearThrottling(_state(skin: 50, throttling: null)), isNull);
    expect(nearThrottling(_state(skin: null)), isNull);
  });

  group('coolDown', () {
    final never = Completer<void>().future;
    const poll = Duration(milliseconds: 1);

    /// As `record` calls it, with the app moved by the device alone.
    Future<CoolDown> cool(
      FakeDevice device, {
      required Future<void> giveUp,
      Duration poll = poll,
      Duration settled = const Duration(seconds: 30),
      void Function(String reason)? onWait,
    }) => coolDown(
      device,
      giveUp: giveUp,
      leave: device.sendToBack,
      comeBack: () async {
        if (!await device.bringToFront()) throw StateError('did not come back');
      },
      poll: poll,
      settled: settled,
      onWait: onWait,
    );

    test('does not wait for a cool device', () async {
      final device = FakeDevice(thermals: [_state()]);

      final result = await cool(
        device,
        giveUp: never,
        poll: poll,
        onWait: (reason) => fail('waited: $reason'),
      );

      expect(result.toJson(), {'waited_us': 0, 'ready': true});
      expect(device.calls, ['thermal']);
    });

    test('waits until every sign is gone, and says so once', () async {
      final device = FakeDevice(
        thermals: [
          _state(status: 1, skin: 39.5, limits: [83, 59, 70]),
          _state(status: 1, skin: 37.4, limits: [100, 89, 100]),
          _state(status: 1, skin: 38.2),
          _state(status: 1, skin: 37.3),
        ],
      );
      final said = <String>[];

      final result = await cool(
        device,
        giveUp: never,
        poll: poll,
        onWait: said.add,
      );

      expect(result.stillWarm, isNull);
      expect(result.waited, greaterThan(Duration.zero));
      expect(said, ['its CPU cores are limited to 59% of their top frequency']);
      expect(result.toJson(), containsPair('app_left_screen', true));
      // Off the screen for all of the wait, and back after it.
      expect(device.calls.take(2), ['thermal', 'sendToBack']);
      expect(device.calls.last, 'bringToFront');
      expect(device.calls.where((call) => call.contains('To')), hasLength(2));
    });

    test('takes a device that has stopped cooling for ready', () async {
      final device = FakeDevice(
        thermals: [
          _state(skin: 38.9, limits: [100, 89, 100]),
          _state(skin: 38.4),
          _state(skin: 38.1),
        ],
      );

      final result = await cool(
        device,
        giveUp: never,
        poll: poll,
        settled: const Duration(milliseconds: 50),
      );

      expect(result.stillWarm, isNull);
      expect(
        result.waited,
        greaterThanOrEqualTo(const Duration(milliseconds: 50)),
      );
    });

    test('a device that is held back is never ready, cooling or not', () async {
      final result = await cool(
        FakeDevice(
          thermals: [
            _state(limits: [100, 89, 100]),
          ],
        ),
        giveUp: Future.delayed(const Duration(milliseconds: 60)),
        poll: poll,
        settled: Duration.zero,
      );

      expect(result.stillWarm, contains('limited to 89%'));
    });

    test('goes ahead with the reason when the time is up', () async {
      final result = await cool(
        FakeDevice(thermals: [_state(skin: 38.5)]),
        giveUp: Future.delayed(const Duration(milliseconds: 20)),
        poll: poll,
      );

      expect(result.toJson(), {
        'waited_us': greaterThan(0),
        'ready': false,
        'reason': 'its surface is at 38.5 °C and has to be at 38.0 °C or less',
        'app_left_screen': true,
      });
    });

    test('does not sleep through the end of the wait', () async {
      final watch = Stopwatch()..start();

      await cool(
        FakeDevice(thermals: [_state(skin: 38.5)]),
        giveUp: Future.delayed(const Duration(milliseconds: 20)),
        poll: const Duration(seconds: 30),
      );

      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('goes ahead on a device that does not say', () async {
      final result = await cool(FakeDevice(), giveUp: never, poll: poll);

      expect(result.waited, Duration.zero);
      expect(result.stillWarm, contains('does not tell its temperature'));
    });

    test('stops when the screen goes off', () async {
      // The app cannot come back to a dark screen, which is not the failure
      // to report.
      final device = FakeDevice(
        thermals: [_state(skin: 38.5)],
        screenIsOn: false,
      )..comesBack = false;

      await expectLater(
        cool(device, giveUp: never),
        throwsA(
          isA<Failure>()
              .having((f) => f.message, 'message', contains('screen went off'))
              .having((f) => f.remediation, 'remediation', contains('awake')),
        ),
      );
      expect(device.calls.last, 'bringToFront');
    });

    test('says when the app does not come back', () {
      expect(
        cool(
          FakeDevice(thermals: [_state(skin: 38.5), _state()])
            ..comesBack = false,
          giveUp: never,
        ),
        throwsStateError,
      );
    });

    test('a device that does not say whether its screen is on', () async {
      final result = await cool(
        FakeDevice(thermals: [_state(skin: 38.5), _state()], screenIsOn: null),
        giveUp: never,
        poll: poll,
      );

      expect(result.stillWarm, isNull);
    });
  });
}
