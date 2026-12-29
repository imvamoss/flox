import 'package:flox/src/frames/frame_timing.dart';
import 'package:flox/src/timeline/slice_report.dart';
import 'package:flox/src/timeline/unpainted_frames.dart';
import 'package:test/test.dart';

/// A frame that begins at [startUs] and is on the UI thread for 1 ms.
FrameTiming _frame(int startUs, {int rasterUs = 6000}) => FrameTiming(
  number: startUs,
  startUs: startUs,
  elapsedUs: 1000 + rasterUs,
  buildUs: 1000,
  rasterUs: rasterUs,
  vsyncOverheadUs: 0,
);

/// The phases of a frame that begins at [startUs], as Flutter traces them:
/// layout and paint in every frame, build only when a widget is dirty.
List<Slice> _phases(
  int startUs, {
  bool builds = false,
  int layoutUs = 4,
  int paintUs = 5,
}) {
  Slice at(int offsetUs, String name, int durationUs) =>
      Slice(name, '1.ui', startUs + offsetUs, startUs + offsetUs + durationUs);
  return [
    if (builds) at(100, 'BUILD', 80),
    at(200, 'LAYOUT (root)', layoutUs + 9),
    at(202, 'LAYOUT', layoutUs),
    at(600, 'PAINT (root)', paintUs + 9),
    at(602, 'PAINT', paintUs),
  ];
}

void main() {
  test('counts the frames that neither built nor painted', () {
    final result =
        unpaintedFrames(
          [
            ..._phases(10000, builds: true, paintUs: 600),
            ..._phases(20000),
            ..._phases(30000, paintUs: 175),
            // A list that scrolls builds nothing most of the time and paints
            // little.
            ..._phases(40000, layoutUs: 63, paintUs: 29),
            // A widget that was built and looks the same as before.
            ..._phases(50000, builds: true),
          ],
          [for (var i = 1; i <= 5; i++) _frame(i * 10000, rasterUs: i * 1000)],
        )!;

    expect([for (final frame in result.frames) frame.number], [20000]);
    expect(result.observedCount, 5);
    expect(result.observedRasterUs, 15000);
    expect(result.longestRun, 1);
  });

  test('layout and paint together have to stay below the limit', () {
    UnpaintedFrames of(int layoutUs, int paintUs) =>
        unpaintedFrames(_phases(10000, layoutUs: layoutUs, paintUs: paintUs), [
          _frame(10000),
        ])!;

    expect(of(14, unpaintedLimitUs - 15).frames, hasLength(1));
    expect(of(15, unpaintedLimitUs - 15).frames, isEmpty);
  });

  test('says how many came in a row, whatever the order given', () {
    final result =
        unpaintedFrames(
          [
            ..._phases(10000),
            ..._phases(20000, paintUs: 600),
            ..._phases(30000),
            ..._phases(40000),
            ..._phases(50000),
            ..._phases(60000, paintUs: 600),
            ..._phases(70000),
          ],
          [for (var i = 7; i >= 1; i--) _frame(i * 10000)],
        )!;

    expect(result.frames, hasLength(5));
    expect(result.longestRun, 3);
    expect(result.repaintsUs, [20000, 60000]);
  });

  test('leaves out frames whose events were lost', () {
    final result =
        unpaintedFrames(
          [..._phases(20000), ..._phases(40000)],
          [for (var i = 1; i <= 4; i++) _frame(i * 10000)],
        )!;

    expect(result.observedCount, 2);
    expect(result.frames, hasLength(2));
    // Nobody knows what the one between them did.
    expect(result.longestRun, 1);
  });

  test('is null when the timeline shows no paint phase', () {
    expect(unpaintedFrames(const [], [_frame(10000)]), isNull);
    expect(
      unpaintedFrames(
        [const Slice('GPURasterizer::Draw', '1.raster', 11000, 17000)],
        [_frame(10000)],
      ),
      isNull,
    );
    expect(unpaintedFrames(_phases(10000), const []), isNull);
  });
}
