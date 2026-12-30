// Generated from skills/flutter-perf/SKILL.md by tool/embed_skill.dart.
// Edit the skill, then run `dart run tool/embed_skill.dart`.

/// The flutter-perf agent skill, as `flox setup` installs it.
const flutterPerfSkill = r'''
---
name: flutter-perf
description: >
  Measure and diagnose Flutter performance with the flox CLI: janky
  frames, slow builds, raster cost, CPU hotspots, startup time, memory growth
  and leaks, and whether a change made things faster. Use when asked why a
  Flutter screen stutters or is slow, why an app's memory grows, to profile
  a Flutter app, or to check that a performance fix worked.
---

# Flutter performance with flox

flox measures a running Flutter app and prints evidence as JSON. Use it
to replace guesses about performance with measurements: find which frames
are slow, which code makes them slow, and whether a change helped.

## Before you start

- The app must be a **profile build on a physical device**. Debug builds are
  several times slower and flox refuses them. Do not work around that.
- Run every command from the Flutter app's directory.
- Run `flox doctor` and fix whatever it reports as `fail`. Before the
  app is launched its `app` check is `skipped`; that is expected. Its `adb`
  check says whether an Android device's own statistics will be added
  (`display`, thermal status, thread times, process memory), and its
  `xctrace` check the same for an iOS device (`display_rate`, thermal
  state, CPU time and memory of the process). Everything else works
  without them.

## Reading the output

Every command prints one JSON object on standard output.

- `ok: false` means failure. Read `error.code` and do what
  `error.remediation` says.
- `metrics` describe the whole recording, whatever `--top` is.
- `rows` are the worst items. `rows_truncated: true` means there were more
  (`rows_observed`) than `--top` allowed; raise `--top` if you need them.
- `complete: false` means data was lost or never captured, so the answer
  covers only part of what you asked. `limitations` say which part.
- Read `limitations` every time. They say what the numbers cannot show.
- Times are microseconds (`_us`). Offsets count from the start of the
  recording.

## The loop

### 1. Start the app

```console
flox launch -- -d <device id> --flavor dev
```

Everything after `--` goes to `flutter run`. `launch` builds in profile mode
and stays in the foreground, so run it in the background or in another
terminal. The app is ready when `.dart_tool/flox/vm_service_uri`
exists; `flox doctor` then reports that a profile build is running.

A first build takes minutes. If the file still has not appeared after that,
read the output of `launch` and look at the device: an install prompt or a
permission dialog on its screen blocks the launch without any error.

Interrupting `launch` stops the app and removes the file. If the user
already has `flutter run --profile` going, pass the URI it printed to later
commands with `--uri` instead.

A profile build that is already installed on an Android device needs no
build:

```console
flox attach --package <application id>
```

It starts the app when it is not running, forwards its VM Service port and
writes the same file as `launch`, in about a second. When the app is
already running, `attach` leaves it alone, and may fail saying that the
line with the address is no longer in the device's log: that happens once
the app has run for a while. `--restart` then stops and starts the
app, which loses its state, a login for instance. Ask the user before
restarting an app they are in the middle of using. After a start by
`attach` the app shows its first screen: have the user, or the `--run`
command, bring it to the screen to measure. A release build has no VM
Service and cannot be attached to. Such an app has its CPU profiler off;
`record` switches it on for the recording and off again after it, and the
frame report says so.

### 2. Record the slow interaction

Bring the app to the screen in question, then record while the interaction
happens. When you can drive the device, hand the interaction to `record` as
a command:

```sh
cat > scroll.sh <<'EOF'
#!/bin/sh
set -e
for i in 1 2 3 4; do adb shell input swipe 540 1800 540 600 150; sleep 0.35; done
for i in 1 2 3 4; do adb shell input swipe 540 600 540 1800 150; sleep 0.35; done
sleep 0.5
EOF
flox record --run "sh scroll.sh" --out rec1
```

The command starts when the recording window opens, and the recording ends
when the command exits, so nothing has to be timed by hand. Write it so that
it ends where it began (scroll down, then back up) and waits for the last
animation to settle. `--duration` is then the longest the command may take
(15 seconds unless you pass more); a command cut off there is reported in
`limitations`. A command that exits with an error saves nothing: read
`error.details.output_tail`, fix the command and record again. Take the
coordinates from a screenshot (`adb exec-out screencap -p > screen.png`)
rather than guessing them.

A failure that says the app stopped answering, or that the connection to
it closed, means the app was lost while flox was using it: it exited, the
device was unplugged, or Android or iOS stopped it because it went to the
background or the screen locked. Nothing was saved. Do not record again
blindly: check that the app is on screen and the device awake (`flox
doctor`), tell the user what happened if they have to bring it back, and
take the whole recording again. If the failure says the CPU profiler or
widget tracing is still on in the app, have the app restarted before any
recording whose timings you will quote.

A failure that says the UI thread does not answer is something else: the
app is alive and frozen, held in a long synchronous call or a deadlock.
That is a finding, not a tooling problem: tell the user what they were
doing when it happened.

A freeze that ends inside a recording does not fail it. Read
`metrics.ui_thread_stalls` in the frame report: each stall is 250 ms or
more that the UI thread spent in one piece of work without beginning a
frame, with the name of that work (`Engine::DispatchPointerDataPacket` is
the handling of a touch, so look at what the tapped widget's handler calls)
and where in the recording it began. Such a recording has few frames and
few CPU samples for its length, and its frame percentiles say nothing of
the freeze: report the stall, do not call the screen smooth. A count of 0
does not prove there was none, since the engine does not trace every kind
of work and the timeline keeps only its last part; null means the
recording cannot tell.

If you cannot drive the device yourself, ask the user to do the interaction:
run `flox record --duration 10s` and tell them to begin when it prints
`Recording for` on standard error. That is the usual way on iOS, which has
no command like `adb shell input`. On iOS a recording also takes about seven
seconds longer than its window, while Xcode saves and reads its trace.

Record 5 to 10 seconds. The app keeps CPU samples and timeline events in
small buffers and overwrites the oldest, so a long recording holds only its
last part. The timeline holds about 400 frames: under four seconds when the
app renders at 120 frames a second. Frame timings are never lost this way.

`record --timeline-chunks` reads the timeline every second or sooner, so the
slices view covers the whole of a longer recording. Each read holds the app up
for about a frame. Use it for a recording you will read with `slices`, not for
the recordings of a `compare`; if you must, use it on both sides.

`record --trace-widgets` has the app name every widget it builds and every
render object it lays out or paints, for the `widgets` view. It slows the UI
thread, so make it a separate recording: never the first one, never the
baseline or candidate of a `compare`, and never the one you quote frame
timings from. Make it when an ordinary recording has shown one of these:

- build is over budget and the CPU views point into framework code, with no
  function of the app standing out (step 4a);
- raster is over budget, and you need to know what is drawn again in each
  frame (step 4b);
- the app renders frames while nobody touches it (step 4c).

A recording directory holds `frames.json`, `cpu.json` and `timeline.json`.
The views below are the supported way to read them, but you may read the
files for an analysis the views do not offer, such as a histogram.

### 3. Read the frame report

`record` prints the frame report, and `flox report <directory>` prints
it again. Look at:

- `frame_count`: if it is near zero, the interaction was not recorded.
  Record again before drawing any conclusion.
- `frame_budget_us`: the time one frame may take on this display.
- `build_us` and `raster_us` percentiles, and `slow_build_count` against
  `slow_raster_count`. These tell you which half of the pipeline is slow.
- `janky_frame_percent`: whether every frame is slow or only some.
- `continuous` and `after_pauses`: the same numbers for the frames drawn
  one after another, and for those within 50 ms of a pause in which the app
  drew nothing. When only `after_pauses` is slow, either the device is
  slower right after a rest, which no change to the drawing code fixes, or
  heavy work begins there, such as a screen that opens. The rows and the
  slices view with `--window` show which.
- `after_pauses.pause_interval_us`: with a `steady_percent` near 100, the
  app wakes up in a rhythm. `median` is how often: look for a timer or an
  animated image of that pace.
- `per_second`: how many frames a second the app drew, and the build and
  raster time they took together.
- `unpainted_frames`: frames in which no widget was built and nothing was
  painted, and the share of the raster time they took. `longest_run` tells
  the cause: up to 4, look for animated images (step 4c); more, look at
  whether an animation is to be seen that moves or fades something. One that
  shows is no waste; one out of sight is.
- `display`, on Android: what the device's compositor showed. `late_frames`
  reached the screen two or more refreshes after the frame before them, and
  `missed_refreshes` is how many refreshes went by without a new frame.
  This is the stutter the user sees. It can be higher than
  `janky_frame_count`, because a frame whose build and raster each fit the
  budget can still miss a refresh when the two together do not. When
  `display` is null, a limitation says why.
- `display_rate`, on iOS: how many frames the display showed in each
  second, whoever drew them. It cannot say which frames were late. With an
  animation running throughout, a `frames_per_second.min` well under the
  display's refresh rate means frames were missed; `report --view device`
  shows in which second. It covers a second or so more than the recording
  does, so do not set `presented_frames` against `frame_count`.
- A limitation naming a thermal status, or CPU cores allowed less than their
  top frequency, means the device was slowing itself down. Record again with
  `--cool-down 5m` before blaming code.

Each row is one janky frame: `offset_us` is when it began, `build_us` and
`raster_us` are its two halves, `elapsed_us` is its whole span, and
`over_budget` names the half that was too slow. `number` is Flutter's own
frame counter, which started with the app, not with the recording.

| What you see | What it means | Next |
| --- | --- | --- |
| Build over budget | Dart code on the UI thread is slow: build, layout, or work done during them | Step 4a |
| Raster over budget | The scene is expensive to draw | Step 4b |
| Neither, but `display.late_frames` is high | Frames fit each half of the budget and still miss refreshes | Treat build and raster p90 together as the cost; step 4a for the larger half |
| Neither, and few late frames | These frames are not the problem | Ask what the user sees; consider startup (below) |
| Many frames though nobody touched the app | Something keeps the app drawing | Step 4c |
| Neither, on iOS, where late frames are not counted | Unknown from the numbers alone | Ask whether the stutter is visible; if so, treat build and raster p90 together as the cost |

```console
flox report --view device <directory>
```

On Android this lists the app's threads by CPU time over the recording,
with the thermal status and battery temperature at both ends. Use it when
frames are slow and the CPU views do not explain it: a thread with a large
`wait_us` was ready to run and had no CPU, so the device was busy with
something else; a busy thread that is neither the main thread nor
`1.raster` is native work that the Dart samples cannot see.

On iOS the rows are the seconds of `display_rate` in order, and the metrics
carry the thermal state and `process_cpu_percent`, the CPU time of the whole
process with 100 as one core busy throughout. There are no threads. A
process far busier than the Dart samples account for is doing native work.

### 4a. Slow build: find the function

```console
flox report --view cpu-packages <directory>
flox report --view cpu-top --package <app package> <directory>
flox report --view cpu-top --sort inclusive <directory>
flox report --view cpu-callers --function <name> <directory>
flox report --view slices <directory>
```

- `cpu-packages` totals CPU time by package, Dart SDK library and native
  library. Start here on a real app: a recording samples a thousand
  functions, and `cpu-top` lists at most 200. The row with the largest
  self time is where the work is; pass its name to `cpu-top --package`.
- `cpu-top` ranks functions by sampled CPU time and gives each one's file
  and line. `--package` takes the `name:` in the app's `pubspec.yaml` and
  keeps the app's own code; drop it to see framework and engine time too.
- `--sort inclusive` ranks by time spent in a function and everything it
  calls. Use it to see which phase holds the time (layout, build, paint),
  and to find the app function above a hot framework or engine function.
- `cpu-callers` lists the direct callers of a function. The compiler
  inlines small functions, so a caller can be missing: the row you get may
  be a level or two above the real call site.
- `slices` splits UI-thread time into build, layout and paint, and shows
  garbage collection pauses.
- To look inside one slow frame, add
  `--window <offset_us>,<offset_us + elapsed_us>` from a frame row. One
  frame holds only a few dozen samples, so trust its top function and not
  much more.

When the time is in framework code and no app function stands out, find the
widget instead. Record the same interaction once more with tracing on:

```console
flox record --trace-widgets --duration 5s --out <another directory>
flox report --view widgets <another directory>
```

- Each row is a widget class in the `build` phase, or a render object class
  in `layout` or `paint`, ranked by `self_us`: the time spent in it, without
  what it contains. A widget of the app with a large `self_us` has a slow
  `build` method. A framework class with a large one is paying for what the
  app handed it: `RenderParagraph` for text, `RenderFlex` for rows and
  columns, `RenderCustomPaint` for a painter.
- `count` against `frames` says how often it ran in a frame. A widget built
  in every frame while nothing on it changes is rebuilt needlessly; look for
  the `setState`, animation or listener above it.
- `total_us` includes everything inside, so it ranks subtrees: the row of
  the app's own widget with the largest `total_us` is the part of the screen
  to open first.
- A name is a class, not a place in the code. Search the screen's code for
  where that class is used.
- The tracing slows the frames it records. Rank with this view, and take
  frame timings and comparisons from recordings made without it.

Rows like `[Native] .../libflutter.so+0x4c428c` are engine code without
symbols. Ignore them when looking for app code.

Use sample counts to rank functions, never to measure time: the sampler
misses ticks, so samples times the period comes out short. Take durations
from frame timings and slices.

Then read the code at the file and line. The measurement says where the
time goes; why it goes there is your reading of the code, and you should
say which is which.

### 4b. Slow raster: look at the timeline

```console
flox report --view slices <directory>
```

CPU samples cover Dart code only, so they show nothing for the raster
thread. Rows on the `raster` thread show how much time drawing takes. They
do not name the widget responsible. Typical causes to look for in the
screen's code are blurs and other image filters, `saveLayer` (from
`Opacity`, `ShaderMask`, clips with anti-aliasing), large or unscaled
images, and many overlapping translucent layers. Treat these as hypotheses
and test each with a change and a comparison.

To narrow down where to look, record the interaction once more with
`--trace-widgets` and read the `paint` rows of the `widgets` view. It does
not time the drawing: a widget only records what to draw on the UI thread.
It does say what was painted again, and how often:

- Divide `count` by `frames`. Dozens of boxes, paddings and paragraphs
  painted in every frame mean a large part of the screen is drawn again
  each time, and the raster thread pays for all of it.
- A render object that belongs to something small, such as an animation or
  a progress indicator, painted in every frame next to those, is the likely
  reason: without a `RepaintBoundary` around it, what shares its layer is
  painted with it. That is a hypothesis; test it with a comparison.

### 4c. Frames on a screen nobody touches, or that paint nothing

An app at rest renders nothing. When a recording made without touching the
app has a `frame_count` far from zero, something keeps it drawing, and the
battery and the device's temperature pay for it. Record a few seconds
without `--run` and with `--trace-widgets`:

```console
flox record --trace-widgets --duration 3s --out <another directory>
flox report --view widgets <another directory>
```

The rows whose `frames` equals `frames_traced` name what runs in every
frame: in the `build` phase, the widget that an animation, a ticker or a
repeated `setState` rebuilds; in the `paint` phase, everything drawn again
with it. Find those classes in the screen's code.

Frames that paint nothing have no such row. When `unpainted_frames` is high
with a `longest_run` of 4 or less, search the screen for GIF and animated
WebP files, local and from the network, and for each one:

- When it is out of sight, scrolled away or behind another page, stop it:
  an `Image` under `TickerMode(enabled: false)` asks for no frames.
- When it is in sight, each picture costs two frames, because Flutter asks
  for one after decoding a picture only to see whether it is due. Fewer
  pictures a second in the file, or a player that asks for a frame only when
  a picture is due, brings that down.

`repaint_interval_us` is the pace of the image. The file can be set to a
little less time a picture, since each waits for a refresh: 45 ms in the
file show as 50 ms on a 120 Hz display. An image of which only an edge is
still in sight runs like one in full view, so check where the scroll ends.

Then record again. Fewer frames are the goal here, so judge the change by
`per_second` and `unpainted_frames`: `raster_us` over all frames can go up,
because more of the frames that are left follow a pause.

### When CPU or timeline data is incomplete

The CPU and slices views report `covered_from_us`, the offset of their
first sample or event. It is normally small. When the buffer overflowed,
`complete` is false and a limitation says the recording "lost its
earliest" samples or events: the view then describes only the recording
from `covered_from_us` on. Record a shorter span, or keep the full
recording for frames and CPU and use `--window` inside the covered part for
slices. When you need slices for a span longer than the timeline holds,
record it again with `--timeline-chunks`.

### 5. Change the code and rebuild

Profile builds have no hot reload. Stop `launch` and start it again after
each change.

### 6. Check that the change helped

One recording before and one after proves little, because runs differ even
when nothing changes. Record the same command at least four times on each
side:

```console
flox record --run "sh scroll.sh" --repeat 4 --cool-down 5m --out before
# change the code, rebuild, launch, return to the same screen
flox record --run "sh scroll.sh" --repeat 4 --cool-down 5m --out after
flox compare --baseline before --candidate after
```

`--repeat` writes `run_1` to `run_4` under `--out` and reports the spread of
each metric between them, which is the noise a change has to exceed. Any one
run can be read with `report`, for example `report --view cpu-top
before/run_2`.

A phone that has warmed up throttles its CPU, and frames can take many times
as long. `--cool-down 5m` waits before each run, for five minutes at most,
until an Android device runs freely again; it returns at once on a cool one.
flox takes the app off the screen for the wait and brings it back, so do not
use the device meanwhile. Let the script begin by going to the screen to
measure, and check that it is there: an app can reload or lock itself when it
comes back. When a limitation says that runs began without the device known
to be cool, wait longer or let the device rest, and do not compare those
runs. Leave the option out on iOS, where the device cannot be asked, and
record the two sides close together there.

`compare` reads only the frames. After each run the app hands over its CPU
samples, and stands still meanwhile: a moment in a small app, seconds in a
large one. `provenance.cpu_samples_read_us` has the time, and a limitation
says so from three seconds on. When it does, add `--no-cpu-samples` to the
runs of both sides. The cpu views do not work on a recording made that way,
so take one recording with the samples for them.

A limitation that says that a recording or a run "has no CPU samples" means
that the app was lost while it gathered them, which a very large app can be on a device
short of memory. The frames and the timeline are still good: go on with the
`slices` view, and record with `--no-cpu-samples` on that device.

When a limitation says that a metric rose or fell "from run to run", the
runs drifted: each was slower, or faster, than the one before, more steadily
than chance orders runs. Their spread is then not noise, and a verdict of
`compare` built on them can come from the order of recording alone. The
limitation says what the device did meanwhile (thermal status, skin
temperature, CPU limit), and each row has `thermal_status`, `skin_c` and
`cpu_limit_percent` for its run. Record that side again with `--cool-down`,
or on iOS after a few minutes with the screen on and the app at rest. If the runs still drift on a
device that stays cool and unlimited, the app itself is changing between
runs: the command does not leave it as it found it, or something
accumulates; say so, and look at `memory`. `--baseline` and `--candidate`
also take single recordings, repeated once for each.

| Verdict | Meaning |
| --- | --- |
| `improved` | Every candidate run is better than every baseline run |
| `regressed` | Every candidate run is worse than every baseline run |
| `no_clear_change` | The runs overlap; the change is within the noise |
| `device_limited` | The slower side was recorded on a device that held its CPU back more, so nothing follows |
| `unknown` | A side has only one run |

Report a change as an improvement only for metrics whose verdict is
`improved`, and quote the numbers. Mention any that `regressed`.

`device_limited` is neither a gain nor a loss. Do not quote its numbers as
one: record both sides again with `--cool-down`.

Each row has a second verdict under `continuous`, over the frames that did
not follow a pause. Look at it before you explain a verdict:

- `regressed`, but `no_clear_change` or `improved` under `continuous`: the
  two sides differ in how often the app paused
  (`baseline_after_pause_counts`, `candidate_after_pause_counts`), and no
  higher cost of a frame shows. Report both verdicts and say so; do not go
  looking for a slower raster in the change.
- `regressed` in both: a frame does cost more.

When a limitation says that one side rendered fewer frames, read
`per_second`. Fewer frames with less total work can be needless drawing that
stopped, which is a gain, or an animation that lost its smoothness. The
numbers do not say which: check what the change was meant to do, and ask the
user when the code does not settle it.

## Memory

For memory that keeps growing, or to see what a screen holds on to:

```console
flox memory --out before.json
# do the suspect action, then undo it: open the screen and leave it
flox memory --baseline before.json --package <app package>
```

`memory` collects garbage first, so what it lists is still referenced. With
`--baseline`, rows are ranked by `bytes_delta`, the growth since that
snapshot, and `metrics.heap_used_delta_bytes` is the growth of the whole
heap. Read it like this:

- A class of the app whose `instances_delta` matches how often the action
  was done (one per visit, or one per item loaded) and that should have been
  released is being retained. Find what holds it: a static or long-lived
  collection, a listener or stream subscription never cancelled, a
  controller never disposed, a closure captured by something that outlives
  the screen.
- Growth once is not a leak: caches fill and code loads lazily. Repeat the
  action and compare against the newer snapshot (`--baseline` and `--out`
  may name the same file). Memory that grows by the same amount every time
  is retained.
- Drop `--package` to see everything: growth in `_List`, `_Map` or string
  classes belongs to whatever app object holds them, since a class's bytes
  count its own objects only.
- Rows of package `vm` are compiled code and metadata, not app objects.
- Rows count the Dart heap only. On Android, `metrics.process` is the
  whole process by category and `metrics.process_delta` its growth since
  the baseline. The Dart heap is inside `private_other_bytes`. Growth in
  `native_heap_bytes` or `graphics_bytes` with a flat Dart heap points at
  images, textures, a plugin or the engine: look for image caches,
  undisposed `ui.Image`s, video or map views and platform channels, and
  say that this is inferred, since nothing here names the allocating code.
  These numbers move by a megabyte or two on an idle app, so trust only
  growth well beyond that and that repeats.
- On iOS, `metrics.process` is not split by kind:
  `physical_footprint_bytes` is the figure iOS holds against the app. If it
  grows well beyond the Dart heap's growth, and does so again on repeating
  the action, the rest is native memory: the same suspects as above.
  Reading it takes about ten seconds.
- When `process` is null (no `adb`, no Xcode), a heap that stays flat does
  not clear the app of growing native memory.

`--snapshot <file>` reports on a saved snapshot again without an app, for
another `--top`, `--sort` or `--package`.

## Startup time

```console
flox startup --runs 5 -- <flutter run arguments>
```

This launches the app five times and reports time to the first frame for
each. Times start when the Flutter engine starts, so native startup before
that is not included. The app is left running after the last launch.

Each launch builds first, and gets twenty minutes. A failure that says a run
had not finished and was stopped comes with the end of Flutter's output in
`error.details.output_tail`: if that shows a build still going, pass a
longer `--timeout` (up to `60m`); if it shows the app being installed or
started, look at the device or ask the user to, since an install prompt or
a permission dialog blocks a launch without any error.

## Rules of evidence

- Quote numbers from the output. Do not round a result into a claim it does
  not support.
- Separate what was measured from what you infer from reading code.
- If a measurement is incomplete or empty, say so and measure again. Do not
  fill the gap with a guess.
- Never present a result from a debug build, an emulator or a simulator as
  representative.
''';
