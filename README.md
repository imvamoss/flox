<p align="center">
  <img src="doc/logo.png" width="140" alt="flox logo">
</p>

<h1 align="center">flox</h1>

<p align="center">
  <a href="https://github.com/imvamoss/flox/actions/workflows/ci.yml"><img src="https://github.com/imvamoss/flox/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="https://codecov.io/gh/imvamoss/flox"><img src="https://codecov.io/gh/imvamoss/flox/graph/badge.svg" alt="Coverage"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/imvamoss/flox" alt="License: MIT"></a>
</p>

<p align="center">
  <strong>Bounded runtime performance evidence for Flutter apps, built for coding agents.</strong>
</p>

A coding agent can read your Flutter code, but it cannot see where a running
app spends its time. `flox` measures a profile build through the Dart VM
Service and returns small, typed JSON: frame timings, CPU hotspots, startup
time. The agent forms the hypothesis and edits the code; `flox` reports what
was observed and what the observation cannot establish.

## Contents

- [Install](#install)
- [Quick start](#quick-start)
- [Use it from a coding agent](#use-it-from-a-coding-agent)
- [Commands](#commands)
- [Starting the app](#starting-the-app)
- [Recording](#recording)
- [Reading a recording](#reading-a-recording)
- [Did the change help?](#did-the-change-help)
- [Startup time](#startup-time)
- [Memory](#memory)
- [What the device saw](#what-the-device-saw)
- [When the app stops answering](#when-the-app-stops-answering)
- [Output](#output)
- [Tested devices](#tested-devices)
- [Principles](#principles)
- [Roadmap](#roadmap)
- [Development](#development)

## Install

Install from [pub.dev](https://pub.dev/packages/flox). It needs the Dart SDK,
which comes with Flutter:

```console
dart pub global activate flox
```

Pub puts the `flox` command in `~/.pub-cache/bin`; add that directory to
`PATH` if it is not there yet. To work on flox itself, compile a checkout
into a directory on your `PATH`, and again after each change:

```console
dart compile exe bin/flox.dart -o <directory on PATH>/flox
```

Do not use `dart pub global activate --source path` for this. A command
installed that way resolves its dependencies on every start and pub prints
that to standard output, before the JSON and before the first message of the
MCP server.

Set `FLOX_FLUTTER="fvm flutter"`, or pass `--flutter`, to use another
Flutter command.

## Quick start

Run these from the directory of a Flutter app, with a device connected: an
Android device, or an iPhone or iPad with Developer Mode on.

```console
flox doctor                    # checks Flutter, the devices and the app
flox launch -- --flavor dev    # profile build; stays in the foreground
flox record --duration 15s     # in another terminal, while you use the app
flox report --view cpu-top <recording>
```

`record` prints the frame report and the directory of the recording, which
`report` then reads. Scrolling the example app's `/build-jank` screen on a
Pixel 8 gave these metrics:

```json
{
  "frame_count": 418,
  "refresh_rate_hz": 120.00000762939453,
  "frame_budget_us": 8333,
  "build_us": {"p50": 1527, "p90": 19142, "p99": 22437, "max": 27028},
  "raster_us": {"p50": 1862, "p90": 2980, "p99": 3633, "max": 6134},
  "slow_build_count": 196,
  "slow_raster_count": 0,
  "janky_frame_count": 196,
  "janky_frame_percent": 46.9
}
```

Building is slow and rastering is not. On the same screen,
`report --view cpu-top --package flox_example` names the function to blame:

```json
{
  "function": "expensiveChecksum",
  "kind": "Dart",
  "uri": "package:flox_example/scenarios/build_jank.dart",
  "line": 40,
  "self_samples": 262,
  "self_percent": 75.1,
  "inclusive_samples": 262,
  "inclusive_percent": 75.1
}
```

On an iPhone 15 Pro Max the same view names the same function, with 72.6%
of the samples.

## Use it from a coding agent

There are two ways in, and they offer the same commands.

### As a skill

```console
flox setup            # this project: .claude/skills/flutter-perf
flox setup --user     # every project: ~/.claude/skills/flutter-perf
flox setup --dir <skills directory>
```

`setup` installs the `flutter-perf` skill, which teaches an agent the loop:
record, read the frame report, follow slow builds into the CPU views and
slow rasters into the timeline, and confirm a fix with `compare`. The skill
is [skills/flutter-perf/SKILL.md](skills/flutter-perf/SKILL.md); the default
locations are the ones Claude Code reads.

### As an MCP server

`flox mcp` serves the commands as tools over the
[Model Context Protocol](https://modelcontextprotocol.io), on standard input
and output, for clients that call tools instead of running commands:

```json
{
  "mcpServers": {
    "flox": {"command": "flox", "args": ["mcp"]}
  }
}
```

No separate server has to be running: the client starts `flox mcp` itself
and stops it when it is done. The server speaks revision 2026-07-28 of the
protocol, and the ones before it that begin with a handshake, back to
2024-11-05.

| Tool | Does |
| --- | --- |
| `doctor`, `attach`, `record`, `report`, `compare`, `memory`, `startup` | The command of the same name; each option is an argument, with `-` written as `_` |
| `launch` | Builds and runs the app in profile mode, and returns its `uri_file` once it is up |
| `stop_app` | Stops that app; the server also stops it on exit |
| `guide` | Returns the skill's text |

Every tool answers with the same JSON envelope as the command line, written
on one line: a model pays for indentation and does not need it. Its advice
names tools and arguments (`report view=slices`) where the command line names
commands and options, since a client may have no shell. The server
runs one tool at a time. `record`'s `run` and `repeat` arguments run a
shell command on your machine, so the server offers them only when started
as `flox mcp --allow-run`.

**A client opened from the Dock or a launcher.** A client started from a
terminal hands its `PATH` on to the server. One opened from the Dock or a
launcher has only the system's short `PATH`: it may not find `flox`, and
flox in turn finds neither `flutter` nor `adb` (`doctor` then says
"`flutter` could not be started"). For such a client, name the command by
its full path and give the server a `PATH`:

```json
{
  "mcpServers": {
    "flox": {
      "command": "/Users/you/.pub-cache/bin/flox",
      "args": ["mcp"],
      "env": {
        "PATH": "/Users/you/.pub-cache/bin:/path/to/flutter/bin:/path/to/platform-tools:/usr/bin:/bin"
      }
    }
  }
}
```

## Commands

| Command | Does |
| --- | --- |
| [`doctor`](#doctor) | Checks the Flutter tool, the connected devices, `adb`, `xctrace` and the running app |
| [`launch`](#launch) | Builds the app in the current directory and runs it in profile mode |
| [`attach`](#attach) | Finds or starts a profile build already installed on an Android device |
| [`record`](#recording) | Saves the frames, CPU samples and timeline of a time window, and reports the frames |
| [`report`](#reading-a-recording) | Reads a saved recording: frames, CPU, timeline, widgets, device |
| [`compare`](#did-the-change-help) | Says which frame metrics a change made better or worse, and which it did not clearly move |
| [`startup`](#startup-time) | Reports the time to the first frame over several launches |
| [`memory`](#memory) | Lists the classes that hold the Dart heap, and what grew since a snapshot |
| [`setup`](#as-a-skill) | Installs the agent skill |
| [`mcp`](#as-an-mcp-server) | Serves the commands as MCP tools |

`flox help <command>` lists the options of a command.

### `doctor`

```console
flox doctor
```

`doctor` says whether this machine and the app are ready to measure. Each
check is a row with a `status`, a `detail` and, when there is something to
do about it, a `remediation`:

- `ok`: ready.
- `warn`: usable with a drawback, such as an emulator as the only device.
- `fail`: to be put right first, such as a missing Flutter tool or a debug
  build.
- `skipped`: not there to check, such as an app that has not been launched
  yet. Without `adb` or `xctrace`, recordings only lack what the device
  itself reports.

## Starting the app

flox measures a profile build that is already running. There are three ways
to have one.

### `launch`

```console
flox launch -- --flavor dev
```

`launch` runs `flutter run --profile` and passes everything after `--` to
it. It leaves the VM Service URI in `.dart_tool/flox/vm_service_uri`, where
`record` and `doctor` find it.

### `attach`

```console
flox attach --package com.example.app
```

`attach` does without the build. It takes a profile build that is already
installed on an Android device, by its application id, starts it when it is
not running, forwards its VM Service port with `adb` and leaves the URI in
the same file. On a Pixel 8 the example app was started and attached in
about a second. There is nothing like it for iOS yet.

An app that is already running is left alone, and found only while the line
it wrote at its start is still in the device's log. That log is small
(256 KiB on that Pixel 8, 5 MiB on a Galaxy A16), so after a while the line
is gone. `attach` then says so and takes `--restart`, which stops the app
and starts it again. The app then shows its first screen and has lost what
it had in memory, so use the app up to the screen you want before recording.

### An app you started yourself

Pass `--uri` with the URI that `flutter run --profile` printed.

## Recording

```console
flox record --duration 15s           # while you use the app
flox record --run ./scroll.sh        # or let a script use the app
```

`record` saves the frame timings, the CPU samples and the timeline events of
the recording window, then prints the frame report and the recording's
directory (`provenance.recording`). It refuses a debug build. When you use
the app by hand, `record` writes `Recording for <duration>` to standard
error when its window opens; start then.

**The CPU profiler.** An app that `flutter run` started already samples the
CPU and records its timeline, so nothing extra is switched on in it. An app
opened another way, from the launcher for instance, has its CPU profiler
off: `record` switches it on for the recording and off again after it, and
says so (`cpu_profiler_started` in the recording's provenance). On the
example app that made no frame metric worse: six scripted runs with the
profiler on against six with it off.

### Driving the app with a script

With `--run <command>`, `record` drives the app itself. The command, for
instance a script of `adb shell input` gestures, starts when the recording
window opens, and the recording ends when it exits; `--duration` is then the
longest it may take. A command that fails saves nothing.

The command has to leave the app where it found it, so that each run shows
the same thing. Nothing on a Mac can swipe on an iPhone the way `adb` does
on Android, so on iOS the command only sets the length of the window while
a person, or the app itself, does the scrolling.

### Repeated runs and drift

`--repeat <n>` records the command that many times over, into `run_1`,
`run_2` and so on under `--out`, and reports the spread of every frame
metric across the runs.

With three runs or more it also says whether they drifted: when the median
build or raster time rose or fell from run to run as steadily as chance
orders runs at most one time in ten, and by a tenth or more, a limitation
says so and `drift` has the numbers. On a Pixel 8 that started cool, six
runs of the example's build-jank screen went from a median build of 1.07 ms
to 1.53 ms in order, while the skin temperature rose by one degree and the
system reported no throttling at all. The spread of such runs is not noise,
and their median describes a device that was changing.

### Waiting for the device to cool

On Android, `--cool-down <longest wait>` holds each recording back until the
device is not slowing itself down and has some room to warm up:

```console
flox record --run ./scroll.sh --repeat 4 --cool-down 5m --out before
```

The recording begins when the system allows every CPU core its top frequency
and the surface of the device is a degree or more below the temperature at
which it begins to throttle, which the device itself names, or has not cooled
any further for half a minute. Where the limits cannot be read, the thermal
status has to be 0. The wait is for each run, and
`cool_down_us` in the rows says how long it was. When the time is up, or on
Ctrl-C, the recording goes ahead and a limitation says why the device was
still warm.

While it waits, flox takes the app off the screen, as the home button does,
because an app with an animation draws all the time and keeps the device
warm. Then it brings the app back, connects again and records two seconds
later. The app keeps running, but one that reloads or locks itself when it
comes back does not show the screen it left: begin the `--run` command by going to
the screen to measure. A limitation says which recordings this concerns.
Without a need to wait, the app stays where it is.

Keep the screen of the device on meanwhile ("Stay awake" in the developer
options): a device whose screen went off gives a failure. On iOS the device
cannot be asked, and a limitation says so.

### Long recordings

The VM keeps CPU samples and timeline events in fixed-size buffers and
overwrites the oldest, so a long recording holds only its last part. Frame
timings do not go through those buffers and are always whole.

- **CPU samples.** How long the buffer lasts depends on how busy the Dart
  code is and how deep its stacks are. On a Pixel 8, 90 seconds of scrolling
  the example's smooth list kept every sample; 90 seconds on its build-jank
  screen kept only the last 44. A larger app has deeper stacks and fills the
  buffer sooner, so start from the default 15 seconds.
- **Timeline events.** The buffer holds about 400 frames' worth: under four
  seconds for an app rendering at 120 frames a second, longer when frames
  are fewer. Record a short span when you need the `slices` view, or pass
  `--timeline-chunks`.

`--timeline-chunks` reads the timeline every second, or sooner when the app
writes events faster than that, and keeps all of it. Each read holds the app
up for about a frame (on a Pixel 8, a smooth 120 Hz list went from 0.2–0.8%
janky frames to 1.0–1.3%), so it is off by default, and a recording made
with it says so in its frame report. Do not mix the two kinds in one
`compare`.

### Leaving the CPU samples out

```console
flox record --run ./scroll.sh --repeat 4 --no-cpu-samples --out before
```

Reading the CPU samples is the slow part of ending a recording: the app
goes through every function it holds, sampled or not, and its UI thread
stands still meanwhile. The cost grows with the amount of Dart code in the
app, not with the length of the recording.

flox asks the VM for the samples as a Perfetto trace
(`getPerfettoCpuSamples`), in which a function is a name and a number, and
then looks up the file and line of the sampled functions alone. The older
`getCpuSamples` describes every function of the program at length; flox uses
it only when the VM has no other. Reading 3 seconds of samples from
generated apps, in profile mode on a Linux desktop:

| Dart code (`libapp.so`) | `getCpuSamples` | flox |
| --- | --- | --- |
| 28 MB | 8.8 s, 158 MB | 1.1 s, 4 MB |
| 51 MB | 16.6 s, 303 MB | 1.8 s, 7 MB |
| 97 MB | 43.4 s, 594 MB | 3.4 s, 14 MB |

The app gathers its answer in the memory of the device: 1.4 GB more for the
largest of these with `getCpuSamples`, 0.7 GB with the trace. A device short
of memory can stop an app for that. The recording then keeps its frames and
its timeline, and says why it has no CPU samples.

In the cpu views, a closure has the line of the member it is written in. When
the app does not answer where its functions are defined, the views say so and
have `complete` set to false.

It happens after the window has closed, so the frame metrics are not
affected. A recording keeps how long it took
(`provenance.cpu_samples_read_us`), and from three seconds on a limitation
says so.

`--no-cpu-samples` skips the read. The CPU profiler is not switched on
either, in an app that has it off. The cpu views of `report` do not work on
such a recording, and say why. Use it for runs that only `compare` will
read, which looks at the frames alone.

### Which widget took the time

```console
flox record --trace-widgets --duration 5s
flox report --view widgets <directory>
```

The `slices` view says how long each frame spent building, laying out and
painting, but not which widget took the time. `record --trace-widgets` has
the framework name each widget it builds and each render object it lays out
or paints in the timeline, and `report --view widgets` totals them by class
and phase.

Each row has the time spent in the widget itself (`self_us`), with what it
contains (`total_us`), how often it ran and in how many frames. A name is a
class, so every `ListTile` on the screen is one row.

Use it to find the widget and not to measure: the tracing itself takes time
on the UI thread. On a Pixel 8, the example's build-jank screen went from a
median build of 1.4 ms to 2.1 ms and from 18.0% janky frames to 19.3% over
six scripted runs each; an app with more widgets on screen pays more. A
recording made this way says so in every report, and `compare` warns when
it is given one. `record` switches the tracing off again when it ends.

A traced app fills its timeline buffer several times a second, so `record`
reads the timeline as it goes, as often as the app writes. The app stops for
tens of milliseconds to answer each read, in the middle of whatever it was
doing; the view leaves out the slices that were open at those moments
(`slices_during_timeline_reads`) instead of charging the stop to a widget.

## Reading a recording

`report` reads a saved recording, so one measurement answers several
questions:

| View | Shows | Options |
| --- | --- | --- |
| `frames` (default) | Frame timings and the janky frames | |
| `cpu-packages` | Sampled CPU time totalled by package, SDK library and native library | `--sort`, `--window` |
| `cpu-top` | Sampled functions ranked by CPU time, with file and line | `--package`, `--sort`, `--window` |
| `cpu-callers` | Direct callers of one function | `--function`, `--window` |
| `slices` | Timeline slices (build, layout, paint, raster) totalled by thread | `--window` |
| `widgets` | Widgets built and render objects laid out and painted, ranked by their own time; needs `record --trace-widgets` | `--window` |
| `device` | What the device itself reported; see [What the device saw](#what-the-device-saw) | |

`--window <start>,<end>` limits a view to part of the recording, in
microseconds from its start. To look inside one janky frame, pass its
`offset_us` and `offset_us + elapsed_us` from the frame report.

### The frame report

The metrics are the ones shown in the [quick start](#quick-start). The
command also returns `inputs`, `provenance`, the janky frames as `rows`,
and `limitations`.

- Times are microseconds, measured by the Flutter engine for each frame.
- A frame is janky when its build time or its raster time alone exceeds the
  frame budget.
- Percentiles are nearest-rank.
- `rows` lists janky frames worst first, up to `--top`; `rows_observed` is
  how many there were.

### Frames after a pause

When an app has nothing to draw, it rests, and a device can be slower at the
first frames after a rest than at the same frames drawn without one. On a
Pixel 8, the first frame after a pause of a large app took one and a half to
almost two times as long to raster, with every step of the raster thread
slower and none called more often. So a screen that pauses more often shows
higher percentiles though no frame costs more. The frame report has the two
kinds apart; this is one recording of that app:

```json
"per_second": {"frames": 74.0, "build_us": 103390, "raster_us": 585930},
"continuous": {
  "frame_count": 145,
  "build_us": {"p50": 1104, "p90": 2006, "p99": 3073, "max": 3376},
  "raster_us": {"p50": 5975, "p90": 9072, "p99": 11576, "max": 11700},
  "janky_frame_percent": 15.2
},
"after_pauses": {
  "pause_count": 58,
  "pause_interval_us": {"median": 49915, "steady_percent": 68},
  "frame_count": 153,
  "build_us": {"p50": 1267, "p90": 2954, "p99": 3799, "max": 3977},
  "raster_us": {"p50": 8928, "p90": 12886, "p99": 15123, "max": 15573},
  "janky_frame_percent": 61.4
}
```

- A pause is one refresh interval of the display or longer with no frame in
  progress. Waiting for a frame that is late is not a pause.
- `after_pauses` has the frames that began within 50 ms of the end of a
  pause, `continuous` all others. Every frame is in one of them. The first
  frame of a recording is in `continuous`, since nothing says what came
  before it.
- `pause_interval_us` is the middle time from the end of one pause to the
  end of the next, and `steady_percent` how many of these times are within
  half a refresh of it. Near 100, something asks for frames in a rhythm: a
  timer, or an animated image.
- `per_second` is the number of frames, and the build and raster time of
  all of them, for each second of the recording: what the drawing costs the
  device, however it is spread over frames.

A frame after a pause can also be slow because heavy work begins there, such
as a screen that opens after a tap. `continuous` leaves that out too, so it
explains the metrics over all frames and does not replace them.

### Frames that painted nothing

A frame can go through the whole pipeline without a widget built or anything
painted, and the raster thread draws it all the same. The frame report
counts these from the timeline. This is the example's `/animated-images`
screen, which shows two GIFs and is not touched:

```json
"unpainted_frames": {
  "observed_frames": 53,
  "frame_count": 26,
  "frame_percent": 49.1,
  "raster_us": 74875,
  "raster_percent": 44.5,
  "longest_run": 2,
  "repaint_interval_us": {"median": 58281, "steady_percent": 95}
}
```

Half of the frames show nothing new. When Flutter has decoded a picture of
an animated image, it asks for a frame to see whether the picture is due,
finds that it is not, and asks for another one when it is.

- `observed_frames` is how many frames the timeline shows the work of; the
  percentages are of these. Without a timeline `unpainted_frames` is null.
- A frame counts when it has no `BUILD` slice and its layout and paint took
  less than 30 µs together, which is what walking two empty lists takes. On
  a Pixel 8 that found 9 in 10 of the frames that changed nothing, and none
  among 312 frames of a list being scrolled. A slower device can leave more
  of them out.
- `longest_run` is the most that came one after another, and tells causes
  apart. An animated image leaves one or two between frames that do paint.
  An animation that only moves or fades a layer paints nothing either, in
  every frame it runs: there runs were 22 frames and longer. Those frames do
  show something, and the timeline does not tell them from an animation that
  runs out of sight.

- `repaint_interval_us` is the time from one frame that paints again, right
  after one that did not, to the next such frame. With one animated image
  this is its pace, also when a picture takes so long to decode that the
  empty frame has a pause of its own before it and `pause_interval_us` shows
  no rhythm.

When at least a tenth of the frames, and 20 or more, are like this, a
limitation says so, with the likely cause and the rhythm. `record --repeat`
has the share for each run (`unpainted_frame_percent`). `compare` reads no
timeline; there, `per_second` shows the frames that went away.

### The CPU and slice views

The VM samples only threads that run Dart code, so a raster problem does not
show up in the CPU views. Use the `slices` view for the raster thread.

The CPU and slice views say where their data begins (`covered_from_us`).
When frames were rendered before that point, the view sets `complete` to
false and says so in `limitations`: it then describes only the recording
from `covered_from_us` on. The slices view also counts the frames that left
no events anywhere in the recording (`frames_without_events`).

### UI thread stalls

A UI thread that is held up for a while leaves next to nothing in the
frames: a 25-second recording with a 15-second block came back whole with 3
frames and a handful of CPU samples, because Flutter draws no frame
meanwhile and the VM takes no sample of a thread that sleeps. The timeline
has it, though, and the frame report reads it from there:

```json
"ui_thread_stalls": {
  "threshold_us": 250000,
  "count": 1,
  "total_us": 15004207,
  "longest": [
    {
      "name": "Engine::DispatchPointerDataPacket",
      "offset_us": 1896388,
      "duration_us": 15004207
    }
  ]
}
```

A stall is a quarter of a second or more that the UI thread spent in one
piece of work without beginning a frame; here, the handling of a touch. A
limitation says the same in words. Two scripted scrolls of the example's
build-jank screen, one of them with `--trace-widgets`, gave a count of 0.

A tool that reads the app holds its UI thread up too, and shows the same
way: when another program read the CPU samples three times during a
recording, the report had three stalls of 0.6 to 0.7 seconds in
`DartIsolate::HandleMessage`.

The stalls are only as good as the timeline:

- Work the engine does not trace there is not seen, nor anything older than
  what the timeline's buffer still held, so a count of 0 does not prove
  there was none.
- `ui_thread_stalls` is null when the recording has no timeline or the
  timeline does not show the UI thread, as in a recording in which nothing
  happened.

## Did the change help?

Record the same interaction several times before a change and several times
after it, then compare the two sets:

```console
flox record --run ./scroll.sh --repeat 4 --out before
# change the code, rebuild, launch again
flox record --run ./scroll.sh --repeat 4 --out after
flox compare --baseline before --candidate after
```

`--baseline` and `--candidate` each take a recording or a directory of
runs, and can be repeated. `compare` reads only the frames, so both sides
can be recorded with
[`--no-cpu-samples`](#leaving-the-cpu-samples-out).

`compare` reports the build and raster percentiles and the janky share of
each run, the median of each side, and a verdict for each metric:

| Verdict | Meaning |
| --- | --- |
| `improved` | Every candidate run is better than every baseline run |
| `regressed` | Every candidate run is worse than every baseline run |
| `no_clear_change` | The runs overlap, whatever the medians say |
| `device_limited` | The sides separate, but the device was held back more on the slower one |
| `unknown` | A side has one run, so the variation between runs is not known |

Two sets of runs of the same build can separate by chance.
`separation_by_chance_percent` says how often: a third of the time with two
runs a side, under 3% with four. On a Pixel 8, two sets of four runs of one
build of the example gave `no_clear_change` for all seven metrics, and a
build with a quarter of the work per item gave `improved` for build p90
(20.0 ms to 11.3 ms) and the janky share (45.8% to 28.7%).

### When the device was warm on one side

A warm device limits its CPU, and frames get slower whatever the code. How
much cannot be worked out: with its cores limited to about half their top
frequency, a Pixel 8 scrolled the same build of the example with 130 frames
instead of 340, and a median build of 25 ms instead of 1.6 ms, because an app
that falls behind builds more in each frame. So `compare` gives `improved` or
`regressed` only when at least two runs on each side were made without the
slower side being held back more than the faster one, by `cpu_limit_percent`
where the device tells it and by `thermal_status` otherwise. Everything else
that separates is `device_limited`, and says nothing about the change. Two
limits within a tenth of each other count as the same.

An improvement measured on the warmer side stands: the device cannot have
caused it.

### When one side pauses more often

A change can alter how often the app draws, and with it the mix of frames
that the percentiles describe. Each row therefore has a second verdict under
`continuous`, over the frames that did not
[follow a pause](#frames-after-a-pause), and a limitation names the metrics
whose verdict differs between the two. In one comparison of a large app, a
change that took needless rebuilds away gave `regressed` for raster p90
(8.5 ms to 11.6 ms) and `no_clear_change` under `continuous` (8.5 ms to
8.4 ms): the new build paused 58 times in four seconds, the old one never.

`per_second` has the frames and the total build and raster time of a second
on each side. `compare` points at it when one side rendered over 20% more
frames than the other, or at least 10% more in every run. Fewer frames can
be needless drawing that stopped or smoothness that was lost, and only
someone who knows what the change was meant to do can say which.

`continuous` is null when a run has fewer than 30 such frames.

### Keeping the runs comparable

Runs are only comparable when they do the same thing on a device in the
same state.

- **Record both sides with [`--cool-down`](#waiting-for-the-device-to-cool)**
  and close together. A phone that has warmed up throttles its CPU: on the
  Pixel 8 the same build of the example took 30 ms per item instead of 17 ms
  after a spell of heavy use.
- **Drive both sides with the same `--run` command.** On the Pixel 8, two
  sets of four scripted runs of one build rendered 360 to 396 frames each
  and compared as `no_clear_change` on all seven metrics.

`compare` refuses recordings made at different refresh rates, and says when
the two sides were not driven by the same command.

## Startup time

```console
flox startup --runs 5 -- --flavor dev
```

`startup` launches the app several times with Flutter's startup tracing and
reports the time to the first frame for each run, with the minimum, median
and maximum.

A launch that has not finished within `--timeout` (twenty minutes unless
you pass another, an hour at most) is stopped and reported as a failure
with the end of Flutter's output: an install prompt on the device blocks a
launch without any error.

## Memory

```console
flox memory --out before.json
# use the app: open and close a screen, load a list
flox memory --baseline before.json --package <app package>
```

`memory` collects garbage in the running app, then lists the classes whose
objects hold the most of the Dart heap. With `--baseline` it ranks them by
how much they grew since that snapshot. On the example app's
`/retained-memory` screen, three taps of its button show up as:

```json
{
  "class": "RetainedRecord",
  "library": "package:flox_example/scenarios/retained_memory.dart",
  "package": "flox_example",
  "instances": 30000,
  "bytes": 480000,
  "instances_delta": 30000,
  "bytes_delta": 480000
}
```

`--snapshot <file>` reports on a saved snapshot without an app, `--sort`
ranks by `bytes`, `instances` or `growth`, and `--no-gc` leaves garbage in
the count. Growth between two snapshots is not by itself a leak; repeat the
action and compare again.

The rows cover the Dart heap of the main isolate only.

### The memory of the whole process

On Android, with `adb`, the metrics also carry the memory of the whole
process as the system counts it, and with `--baseline` what each part grew
by:

```json
{
  "process_delta": {
    "java_heap_bytes": 221184,
    "native_heap_bytes": 1044480,
    "code_bytes": 0,
    "stack_bytes": 8192,
    "graphics_bytes": 0,
    "private_other_bytes": 23101440,
    "system_bytes": 65536,
    "total_pss_bytes": 24440832
  }
}
```

That is the same screen after a million more records: 22.3 MB more Dart
heap, which Android counts under `private_other`. Memory that grows under
`native_heap` or `graphics` while the Dart heap stays flat belongs to the
engine, a plugin, decoded images or textures. These numbers say which kind
of memory grew, not which code allocated it, and they move by a megabyte or
two between two readings of an idle app.

On iOS, with Xcode, `process` is what a three second trace of the Activity
Monitor instrument says of the app, which takes about ten seconds:

```json
{
  "process": {
    "physical_footprint_bytes": 229705592,
    "resident_bytes": 151748608,
    "anonymous_bytes": 94044160,
    "compressed_bytes": 7061504,
    "purgeable_bytes": 2342912
  }
}
```

`physical_footprint_bytes` is the figure iOS holds against an app when
memory runs short. It is not split by kind of memory, and it moved by four
megabytes between readings of the example app while it scrolled.

## What the device saw

`record` also asks the device itself, so that slow code can be told from a
busy or warm device. `--no-device-stats` skips all of it, and `--device`
names the device when several are connected: the serial on Android, the
UDID on iOS.

### Android

Needs `adb` on `PATH`. Nothing here needs root or a debuggable app.

**Frames shown late.** The frame report gains what the compositor showed of
the app's surface:

```json
{
  "display": {
    "presented_frames": 362,
    "dropped_frames": 0,
    "on_time_frames": 206,
    "late_frames": 156,
    "late_frame_percent": 43.1,
    "missed_refreshes": 297,
    "gaps_over_100ms": 0,
    "refresh_rate_switches": 2
  }
}
```

A late frame reached the screen two or more refreshes after the one before
it. That is the stutter a person sees, where `janky_frame_count` is the
engine's own account of which frames took too long. The two can differ: on
the example's smooth list, 28 to 43 frames of about 620 were shown late
although only two or three exceeded the budget in build or in raster alone.

`dumpsys gfxinfo`, the usual source of such numbers, counts only frames
drawn by Android's own UI toolkit and reports a single frame for a Flutter
app, so flox reads SurfaceFlinger instead.

**Heat.** `report --view device` adds how warm the device was at both ends
of the recording: its thermal status, the temperatures of its surface
(`skin_c`), CPU, GPU and battery, and `cpu_limit_percent`, the share of its
top frequency that the system allowed each group of CPU cores. A limit
under 100 is the system holding the CPU back, which is how a warm phone
slows down, and the limit can move from one minute to the next while the
temperature stays where it is. Not every phone lets `adb` read the limit: a
Pixel 8 does, a Galaxy A16 and a Galaxy A06 do not, and it is then left
out.

**CPU time by thread.** The same view lists the CPU time of each thread of
the app:

```json
{"thread": "ox.flox_example", "tid": 22484, "cpu_us": 3333982, "cpu_percent": 48.3, "wait_us": 30452}
{"thread": "1.raster", "tid": 22530, "cpu_us": 929563, "cpu_percent": 13.5, "wait_us": 8839}
```

`wait_us` is time a thread was ready to run and had no CPU, which tells a
busy device from slow code.

A device that has cooled keeps its thermal status at 1 for minutes after it
freed its CPU. The Pixel 8 scrolled the example as fast then as before it was
warm, so a status of 1 with a limit of 100 is no reason for concern.
`skin_throttling_c` is the surface temperature at which throttling begins.

**Warnings.** A recording made while the device limited its own speed says
so. `compare` withholds a verdict that this can explain
([`device_limited`](#when-the-device-was-warm-on-one-side)), and warns when
the CPU was limited for any recording, when the thermal statuses differ on a
device that does not tell its limits, and when the runs of a side drifted in
the order they were recorded.

### iOS

Needs Xcode. `record` runs Xcode's `xctrace` beside the recording, and the
frame report gains how many frames a second the display showed:

```json
{
  "display_rate": {
    "seconds": 11,
    "presented_frames": 636,
    "frames_per_second": {"min": 53.0, "median": 57.0, "max": 60.0}
  }
}
```

That is ten seconds of the example's `/build-jank` screen scrolling by
itself on an iPhone 15 Pro Max, swiping for 600 ms of every second. The
same recording holds 611 frames at 120 Hz, 12.3% of them janky, with a
build time of 0.1 ms at the median and 36 ms at the 99th percentile.

`report --view device` lists those seconds one by one, with the thermal
state and the CPU time of the whole process. That is less than Android
gives: frames a second where Android times every frame, and one CPU figure
where Android has one for each thread.

The trace costs about seven seconds on top of each recording. It did not
change what is measured: four recordings with it against four without
showed no clear change in any frame metric.

Two instruments that promise more were tried on an iPhone 15 Pro Max and
left out:

- **Animation Hitches** reported no hitch on the example's janky screen, as
  `gfxinfo` does on Android.
- **Display** does time every frame shown, but `xctrace` crashed at the end
  of more than half the recordings made with it and left a trace that
  cannot be read (Xcode 26.2 against iOS 27.4).

## When the app stops answering

No request to the app waits without limit.

### The app is gone

An app can stop answering in the middle of a recording: it exits, its
device is unplugged, or Android or iOS stops it because it went to the
background or the screen locked. `record` then ends with a failure that
says so, saves nothing and stops the `--run` command, where it would
otherwise report a recording without frames.

It does not wait for the recording to end: every five seconds flox asks the
app's VM whether it is still there. In a recording that had almost a minute
left, the failure came within a second of the example app being
force-stopped on a Pixel 8, and 16 seconds after it was terminated on an
iPhone 15 Pro Max, where the service that `flutter run` puts in front of
the app keeps the connection open.

When flox had switched the CPU profiler or widget tracing on in an app it
then lost, the failure says that they are still on.

### The UI thread is blocked

An app whose UI thread is held up, by a long synchronous call or a
deadlock, is another case: its VM still answers, the app itself does not.
flox then says that the UI thread does not answer, after 10 seconds for a
small request and after 2 minutes for the CPU samples, the timeline or the
heap, which a large app takes seconds to write.

The example's `/blocked-ui` screen holds the UI thread in `sleep`: a
recording started during a 15-second block was refused after 10 seconds,
and one that a 3-minute block outlasted failed 2 minutes after its window
closed. When only the CPU samples are still to be read, the recording is
saved without them.

A block that ends inside the recording does not fail it. The frame report
names it instead, under [UI thread stalls](#ui-thread-stalls).

## Output

Every command prints one JSON document to stdout.

```json
{
  "schema_version": 1,
  "ok": true,
  "operation": "report",
  "inputs": [{"path": "/abs/path/trace.json", "sha256": "…"}],
  "provenance": {"build_mode": "profile"},
  "metrics": {},
  "rows": [],
  "rows_observed": 0,
  "rows_truncated": false,
  "complete": true,
  "limitations": []
}
```

| Field | Says |
| --- | --- |
| `metrics` | Everything that was measured |
| `rows` | The ranked detail, cut off at `--top` |
| `rows_observed`, `rows_truncated` | How many rows there were, and whether some were left out |
| `complete` | False when part of what was asked for was lost or never captured; it is about the data, not the rows |
| `limitations` | What the numbers cannot show, and which part is missing when `complete` is false |

A failure has `"ok": false` and an `error` with a `code`, a `message` and,
where one exists, the `remediation` that would let the same request succeed.
The exit code follows the error code:

| Code | Exit | Meaning |
| --- | --- | --- |
| `INVALID_INPUT` | 64 | Unknown command, bad flag or bad value |
| `DECODE_FAILURE` | 65 | An artifact is not the format it claims to be |
| `MISSING_OR_CHANGED_INPUT` | 66 | A recording is absent, or was edited after it was made |
| `UNAVAILABLE_CAPABILITY` | 69 | A tool, device or app capability is missing |
| `INTERNAL` | 70 | A bug in flox |
| `IO_FAILURE` | 74 | Reading or writing a file failed |

## Tested devices

flox has been run on four phones so far:

| Phone | System | |
| --- | --- | --- |
| Pixel 8 | Android 16 | |
| Galaxy A16 (SM-A165F) | Android 16 | Low-end MediaTek device, 4 GB of memory |
| Galaxy A06 (SM-A065F) | Android 14 | Low-end MediaTek device, 4 GB of memory |
| iPhone 15 Pro Max | iOS | |

On the A06 the example's expensive list item took 29 ms to build where the
Pixel 8 took 17.5 ms.

What flox reads from the app's Dart VM is the same everywhere. What it reads
from the device itself (`adb`, `xctrace`) can differ between makers and
system versions; a part a device does not give is null, with a limitation
saying so.

## Principles

- **Bounded.** Every result has a row limit and says how many rows it left out.
  Raw traces stay on disk; the agent never has to read one.
- **Honest.** Results carry their provenance (device, build mode, SDK,
  revision) and a list of limitations. A profile shows where time went. It does
  not prove a cause or an improvement.
- **Profile builds only.** Debug builds and simulators give numbers that do not
  transfer to users' devices, so flox refuses to report them.
- **Local.** No hosted service, no project configuration, no telemetry.

## Roadmap

1. **Frames (done).** `doctor`, `launch`, `record`, and a frame report: build
   and raster percentiles, frames over budget, the worst frames.
2. **CPU and startup (done).** Top functions by self and inclusive time,
   callers, a slice view for one time window, time to first frame over
   repeated runs.
3. **Compare and skill (done).** Baseline against candidate over repeated
   runs, and an agent skill that teaches the investigation loop.
4. **Memory, scenarios and MCP (done).** The Dart heap by class and its
   growth between snapshots, recordings driven by a script and repeated, and
   an MCP server over the same commands.
5. **Device statistics (done).** On Android, read through `adb`: what the
   compositor showed of the app, thermal status, CPU time by thread and the
   memory of the whole process. On iOS, read through Xcode's `xctrace`:
   frames shown a second, thermal state, and the CPU time and memory of the
   process.
6. **Later.** The time of every frame shown on iOS, once `xctrace` records
   it without crashing.

Not planned: parsing Perfetto traces of the system. A system trace is a
binary file of tens of megabytes that flox could only hand over unread, which
is the opposite of a bounded answer. The questions it was wanted for (was the
frame shown late, did the thread get a CPU, was the device throttling) are
answered above from sources a few kilobytes long. The CPU samples are another
matter: the Dart VM hands them over in the same format, and flox reads all of
that answer.

## Development

Requires Dart 3.7 or newer. The example app requires Flutter 3.29 or newer.

```console
dart pub get
dart format --output=none --set-exit-if-changed bin lib test
dart analyze --fatal-infos
dart test
dart run bin/flox.dart --help
```

The [example app](example/README.md) has screens with known performance
problems. It is the target for tests and demos.

## License

MIT
