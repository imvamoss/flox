import 'dart:async';

import '../output/envelope.dart';
import 'device_capture.dart';
import 'device_channel.dart';

/// How far below the temperature at which the device begins to slow itself
/// down its surface has to be before a recording, which will warm it. A
/// Pixel 8 that throttles from 39.0 °C held its CPU back from 38.6 °C on.
const coolDownMarginCelsius = 1.0;

/// How a wait for the device to cool ended.
final class CoolDown {
  const CoolDown({
    required this.waited,
    this.stillWarm,
    this.leftScreen = false,
  });

  final Duration waited;

  /// Whether the app was taken off the screen for the wait.
  final bool leftScreen;

  /// Why the recording went ahead on a device that was not known to be
  /// cool; null when it was.
  final String? stillWarm;

  Map<String, Object?> toJson() => {
    'waited_us': waited.inMicroseconds,
    'ready': stillWarm == null,
    if (stillWarm != null) 'reason': stillWarm,
    if (leftScreen) 'app_left_screen': true,
  };
}

/// What shows that a device in [state] is slowing itself down, in words;
/// null when it runs freely.
///
/// The limits on the CPU decide where the device tells them. A device that
/// has cooled keeps its thermal status at 1 for minutes after it lifted them:
/// a Pixel 8 scrolled a list as fast then as before it was warm.
String? heldBack(ThermalState state) {
  final limits = state.cpuLimitPercent ?? const [];
  if (limits.any((limit) => limit < 100)) {
    return 'its CPU cores are limited to '
        '${limits.reduce((a, b) => a < b ? a : b)}% of their top frequency';
  }
  return state.status > (limits.isEmpty ? 0 : 1)
      ? 'its thermal status is ${state.status}'
      : null;
}

/// What shows that a device in [state] will soon slow itself down, in words;
/// null when it has room to warm up or does not say.
String? nearThrottling(ThermalState state) {
  final (skin, throttling) = (state.skinCelsius, state.skinThrottlingCelsius);
  if (skin == null || throttling == null) return null;
  final wanted = throttling - coolDownMarginCelsius;
  return skin <= wanted
      ? null
      : 'its surface is at $skin °C and has to be at $wanted °C or less';
}

/// Waits until [device] runs freely and has room to warm up, or until
/// [giveUp] completes.
///
/// A device that is warm all through stops cooling before it has that room.
/// One that runs freely and has not become cooler for [settled] is as cool as
/// it will get, and that is taken for ready.
///
/// The app is off the screen while the device cools: [leave] is called before
/// that and [comeBack] after it, however the wait ends, and neither when there
/// is nothing to wait for. An app with an animation draws all the time, and
/// kept a Pixel 8 at 91% of its CPU's top frequency from cooling so well that
/// it was at 38% five minutes later.
Future<CoolDown> coolDown(
  DeviceChannel device, {
  required Future<void> giveUp,
  required Future<void> Function() leave,
  required Future<void> Function() comeBack,
  Duration poll = const Duration(seconds: 3),
  Duration settled = const Duration(seconds: 30),
  void Function(String reason)? onWait,
}) async {
  final state = await device.thermal();
  if (state == null) {
    return const CoolDown(waited: Duration.zero, stillWarm: _silent);
  }
  final reason = heldBack(state) ?? nearThrottling(state);
  if (reason == null) return const CoolDown(waited: Duration.zero);
  onWait?.call(reason);
  await leave();
  final CoolDown result;
  try {
    result = await _wait(device, giveUp: giveUp, poll: poll, settled: settled);
  } on Object {
    try {
      await comeBack();
    } on Object {
      // What ended the wait is the failure to report.
    }
    rethrow;
  }
  await comeBack();
  return result;
}

const _silent = 'it does not tell its temperature between recordings';

Future<CoolDown> _wait(
  DeviceChannel device, {
  required Future<void> giveUp,
  required Duration poll,
  required Duration settled,
}) async {
  final watch = Stopwatch()..start();
  var over = false;
  unawaited(giveUp.then((_) => over = true));
  // The coolest it was since it runs freely, and since when.
  double? coolest;
  var coolestAt = Duration.zero;
  CoolDown ended(String? stillWarm) =>
      CoolDown(waited: watch.elapsed, stillWarm: stillWarm, leftScreen: true);
  while (true) {
    final state = await device.thermal();
    if (state == null) return ended(_silent);
    final held = heldBack(state);
    final near = nearThrottling(state);
    if (held != null) {
      coolest = null;
    } else if (near == null) {
      return ended(null);
    } else if (coolest == null || state.skinCelsius! < coolest) {
      coolest = state.skinCelsius;
      coolestAt = watch.elapsed;
    } else if (watch.elapsed - coolestAt >= settled) {
      return ended(null);
    }
    final reason = held ?? near!;
    if (over) return ended(reason);
    // The app does not come back to a dark screen.
    if (await device.screenOn() == false) {
      throw const Failure(
        FailureCode.unavailableCapability,
        'The device\'s screen went off while waiting for it to cool, so the '
        'app cannot come back to it.',
        remediation:
            'Keep the screen on, for example with Developer options > Stay '
            'awake, bring the app back to the screen to measure, and record '
            'again.',
      );
    }
    await Future.any([Future<void>.delayed(poll), giveUp]);
  }
}
