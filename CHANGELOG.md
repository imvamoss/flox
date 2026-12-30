# Changelog

## 0.1.0

- `doctor` checks the Flutter tool, the connected devices and the running app.
- `launch` runs the app in profile mode and publishes its VM Service URI.
- Connecting waits for an app that is still starting: its VM Service is up
  before Flutter is, by seconds on a slow phone.
- `attach --package <id>` does the same for a profile build already
  installed on an Android device, without building: it starts the app when
  needed, finds its VM Service in the device's log and forwards the port.
- `record` saves the frame timings of a running profile build and reports
  build and raster percentiles, frames over budget and the worst frames. It
  refuses debug builds.
- `record` also saves the CPU samples and timeline events of the window.
  `--no-cpu-samples` leaves the samples out, for runs that only `compare`
  reads: the app stands still while it hands them over, for seconds in a
  large app. A recording keeps how long that took (`cpu_samples_read_us`).
- The CPU samples are read as a Perfetto trace, which is smaller than the
  answer to `getCpuSamples`, up to forty times for a large app, and takes
  such an app half the memory: it could be too slow to answer, or be stopped
  by its device. An app that is lost all the same leaves a recording with its
  frames and its timeline, which says why it has no CPU samples.
- `report` reads a saved recording. Views: `frames`, `cpu-packages`,
  `cpu-top`, `cpu-callers` and `slices`; `--window` limits the CPU and slice
  views to a time span.
  These views say where their data begins and report themselves incomplete
  when the VM overwrote the start of the recording.
- `record --timeline-chunks` reads the timeline every second while
  recording, so the slices view covers recordings longer than the app's
  timeline buffer. Recordings and reports carry `timeline_reads`.
- The slices view reports `frames_without_events` and flags a gap in the
  middle of a recording, not only a lost start.
- `record --trace-widgets` has the app name each widget it builds and each
  render object it lays out or paints, and `report --view widgets` ranks
  them by their own time. The tracing is switched off again after the
  recording; reports of such a recording say that it slowed the frames.
- While it reads the timeline as it records, `record` reads sooner from an
  app that writes events faster than its buffer holds for a second.
- The timeline views no longer pair a begin with the end of a later slice
  when the events between them were lost.
- `record --run <command>` drives the app with a shell command for the
  length of the recording, and `--repeat` records it several times over and
  reports the spread between runs. `compare` takes such a directory of runs
  as one side.
- `memory` lists the classes that hold the Dart heap of the running app, and
  with `--baseline` what grew since an earlier snapshot.
- On Android, `record` also reads what the device reports through `adb`:
  the frames the compositor showed late (`display` in the frame report),
  thermal status and battery temperature, and the CPU and wait time of each
  thread. `report --view device` shows them; `--no-device-stats` skips
  them. `compare` warns when its sides were recorded at different thermal
  statuses.
- On Android, each recording also keeps the temperatures of the device's
  surface, CPU and GPU, and the share of its top frequency that the system
  allowed each group of CPU cores (`cpu_limit_percent`). A recording made
  under a limit says so, and so does `compare`.
- The frame report tells the frames that follow a pause of the app
  (`after_pauses`) from the others (`continuous`), because a device can be
  slower right after a rest, and gives the frames and the build and raster
  time of a second (`per_second`).
- The frame report counts the frames in which no widget was built and nothing
  painted (`unpainted_frames`), with the raster time they took, and says when
  they look like the work of an animated image. It also says how regularly
  the app pauses (`pause_interval_us`) and paints again after such a frame
  (`repaint_interval_us`).
- `compare` gives a second verdict on each metric over the `continuous`
  frames, says when it differs from the first, and has `per_second` for both
  sides. It now also mentions a difference in frame counts of 10% or more
  when the two sides do not overlap.
- `record --cool-down <longest wait>` holds each recording back until an
  Android device allows its CPU the top frequency and has room to warm up.
  The app is off the screen meanwhile and comes back by itself.
- `compare` no longer calls a side improved or regressed when the device was
  held back more on the slower one: the verdict is then `device_limited`.
- A thermal status of 1 is no longer called slow when the device says that
  its CPU is not limited.
- `record --repeat` and `compare` say when the runs drifted: when the
  median build or raster time rose or fell from run to run more steadily
  than chance orders runs, by a tenth or more.
- On Android, `memory` adds the memory of the whole process by category
  (`process`), and with `--baseline` what each grew by (`process_delta`).
- `doctor` says whether `adb` can reach a device.
- `record` switches the CPU profiler on for the recording when the app has
  it off, as an app opened from the launcher does, so that such an app has
  CPU samples too.
- A command gives up after ten seconds, with what to do, when the app
  accepts the connection and does not answer, as an app that Android
  stopped in the background does.
- On iOS, `record` runs Xcode's `xctrace` beside the recording and reads
  from its trace how many frames a second the display showed
  (`display_rate` in the frame report), the thermal state and the CPU time
  of the process; `memory` reads the footprint of the process the same way.
  `doctor` says whether `xctrace` can reach a device.
- `mcp` serves the commands as tools over the Model Context Protocol, with
  `launch`, `stop_app` and `guide` tools of its own.
- Commands that take options only reject anything else instead of ignoring
  it.
- `startup` launches the app several times and reports time to first frame.
  A launch that takes longer than `--timeout` is stopped.
- `compare` sets the frame metrics of candidate recordings against baseline
  recordings and says which differences exceed the variation between runs.
- `record` announces on standard error when its window opens and closes.
- The frame report names what held the UI thread up between frames
  (`ui_thread_stalls`), read from the timeline: a freeze of the app leaves
  no frame to measure.
- No request to the app waits without limit: an app that exits, is
  unplugged or is stopped by its system fails the command with a message
  that says so, at once when the connection closes and within seconds
  otherwise. An app whose UI thread is held up while its VM still answers
  is told apart from one that is gone. A command always exits when it is
  done, and a `--run` command that is stopped no longer runs its next line.
- `setup` installs the `flutter-perf` agent skill.
- Every command prints one JSON envelope: evidence on success, a typed failure
  otherwise. `rows_truncated` says when `--top` cut the rows; `complete` is
  false only when data was lost.
- Example Flutter app with a smooth control screen, two janky ones, one
  that retains memory and one that blocks its UI thread.
