import 'package:flox/src/frames/frame_pauses.dart';
import 'package:flox/src/frames/frame_timing.dart';
import 'package:test/test.dart';

/// A frame whose vsync came at [vsyncUs] and that was done [elapsedUs] later.
FrameTiming _at(int vsyncUs, {int elapsedUs = 5000, int overheadUs = 0}) =>
    FrameTiming(
      number: vsyncUs,
      startUs: vsyncUs + overheadUs,
      elapsedUs: elapsedUs,
      buildUs: 1000,
      rasterUs: 2000,
      vsyncOverheadUs: overheadUs,
    );

void main() {
  FramesByPause split(List<FrameTiming> frames) =>
      splitByPauses(frames, refreshIntervalUs: 10000);
  List<int> numbers(List<FrameTiming> frames) => [
    for (final frame in frames) frame.number,
  ];

  test('a pause is a whole refresh with no frame in progress', () {
    // Done at 5000: 9999 us of rest is none, 10000 us is one.
    expect(split([_at(0), _at(14999)]).pauseEndsUs, isEmpty);
    expect(split([_at(0), _at(15000)]).pauseEndsUs, hasLength(1));
  });

  test('waiting for a slow frame is no pause', () {
    final result = split([_at(0, elapsedUs: 90000), _at(95000)]);

    expect(result.pauseEndsUs, isEmpty);
    expect(numbers(result.continuous), [0, 95000]);
  });

  test('a frame still in progress counts, though a later one ended', () {
    final result = split([
      _at(0, elapsedUs: 40000),
      _at(10000, elapsedUs: 5000),
      _at(45000),
    ]);

    expect(result.pauseEndsUs, isEmpty);
  });

  test('the time from vsync to build belongs to the frame', () {
    // Its build began at 16000, but its vsync came at 12000.
    expect(split([_at(0), _at(12000, overheadUs: 4000)]).pauseEndsUs, isEmpty);
  });

  test('frames within 50 ms of the end of a pause follow it', () {
    final result = split([
      _at(0),
      for (var i = 0; i < 8; i++) _at(100000 + i * 10000),
    ]);

    expect(result.pauseEndsUs, hasLength(1));
    expect(numbers(result.afterPauses), [
      100000,
      110000,
      120000,
      130000,
      140000,
      150000,
    ]);
    expect(numbers(result.continuous), [0, 160000, 170000]);
  });

  test('frames that arrive out of order are put in order', () {
    final result = split([_at(20000), _at(0), _at(10000)]);

    expect(result.pauseEndsUs, isEmpty);
    expect(numbers(result.continuous), [0, 10000, 20000]);
  });

  test('no frames, no pauses', () {
    final result = split([]);

    expect(result.pauseEndsUs, isEmpty);
    expect(result.continuous, isEmpty);
    expect(result.afterPauses, isEmpty);
  });

  group('rhythmOf', () {
    Rhythm? rhythm(List<int> timesUs) =>
        rhythmOf(timesUs, refreshIntervalUs: 10000);

    test('counts the intervals close to the middle one', () {
      // 45, 50, 55, 56 and 100 ms: three of them within 5 ms of 55.
      expect(rhythm([0, 50000, 95000, 150000, 206000, 306000]), (
        count: 6,
        medianUs: 55000,
        steadyPercent: 60,
      ));
      expect(rhythm([0, 50000, 100000]), (
        count: 3,
        medianUs: 50000,
        steadyPercent: 100,
      ));
    });

    test('needs two of them', () {
      expect(rhythm([]), isNull);
      expect(rhythm([50000]), isNull);
    });
  });
}
