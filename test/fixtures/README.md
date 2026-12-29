# Fixtures

`build_jank/` is a real recording of the example app's `/build-jank` screen
being scrolled, made with `flox record` on a Pixel 8 at 120 Hz. The
fixture exists to pin the report, not as a benchmark.

`build_jank_short/` is a 700 ms recording of the same screen on the same
device, with CPU samples and timeline events. It is short to keep the
timeline small. The phone was warm and throttling when it was made, so its
builds are slower than those in `build_jank/`.

`animated_images/` is a 1.5 second recording of the `/animated-images`
screen on the same device, left alone, with timeline events and without CPU
samples.

`memory/before.json` and `memory/after.json` are two snapshots that
`flox memory --out` took of the example app on the same device: one on
its `/retained-memory` screen as it opened, one after three taps of its
button.

`android/` holds what `adb` printed for the example app on the same device
(Android 16) while its `/build-jank` screen was scrolled: the SurfaceFlinger
time statistics, the App Summary of `dumpsys meminfo`, the head of
`dumpsys thermalservice`, and one line per thread with its `schedstat`. The
parsers are tested against them, with expected values counted by code that
does not use flox.

`ios/` holds three tables that `xctrace export` wrote, one at a time, from
a seven second trace of the example app scrolling its `/build-jank` screen
by itself on an iPhone 15 Pro Max (iOS 27.4, Xcode 26.2), with the Core
Animation FPS, Thermal State and Activity Monitor instruments. They are as
exported. `devices.json` beside them is written by hand in the shape of
`devicectl list devices`, with made-up names and identifiers.

The project and its example app were renamed after the recordings and the
Android files were captured.
The names inside them were changed to match and the digests recomputed; no
number was touched.

Each `*.json` file beside the directories is the output of the `flox`
command listed for it in `test/golden_report_test.dart`, with absolute paths
replaced by `<recording>` or `<repo>`. Before a golden file is replaced,
its numbers are recomputed from the fixture by code that does not use
flox.
