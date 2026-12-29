import 'package:flox/src/frames/frame_timing.dart';
import 'package:flox/src/timeline/slice_report.dart';
import 'package:flox/src/timeline/ui_stalls.dart';
import 'package:test/test.dart';

import '../support/fake_app.dart';

Map<String, Object?> _event(String phase, String name, int ts, {int tid = 1}) =>
    {'ph': phase, 'name': name, 'ts': ts, 'tid': tid};

Map<String, Object?> _threadName(int tid, String name) => {
  'ph': 'M',
  'name': 'thread_name',
  'tid': tid,
  'args': {'name': name},
};

const _second = 1000000;

List<UiStall>? _stalls(
  List<Map<String, Object?>> events,
  List<FrameTiming> frames,
) => uiStalls(recordedSlices(events, frames), frames);

void main() {
  final threads = [_threadName(1, '1.ui (1)'), _threadName(2, '1.raster (2)')];

  test('finds the work that held the UI thread, longest first', () {
    final stalls = _stalls(
      [
        ...threads,
        _event('B', 'Frame', 1000),
        _event('E', 'Frame', 3000),
        _event('B', 'Engine::DispatchPlatformMessage', 1 * _second),
        _event('E', 'Engine::DispatchPlatformMessage', 1 * _second + 300000),
        _event('B', 'Engine::DispatchPointerDataPacket', 2 * _second),
        // What it calls on the way is part of it, not a stall of its own.
        _event(
          'B',
          'RuntimeController::DispatchPointerDataPacket',
          2 * _second,
        ),
        _event(
          'E',
          'RuntimeController::DispatchPointerDataPacket',
          17 * _second,
        ),
        _event('E', 'Engine::DispatchPointerDataPacket', 17 * _second),
      ],
      [frame(1, startUs: 1000)],
    );

    expect(stalls, [
      (
        name: 'Engine::DispatchPointerDataPacket',
        startUs: 2 * _second,
        durationUs: 15 * _second,
      ),
      (
        name: 'Engine::DispatchPlatformMessage',
        startUs: 1 * _second,
        durationUs: 300000,
      ),
    ]);
  });

  test('leaves out short work, other threads and the frames', () {
    final stalls = _stalls(
      [
        ...threads,
        // Under the threshold.
        _event('B', 'Engine::DispatchPointerDataPacket', 1000),
        _event('E', 'Engine::DispatchPointerDataPacket', 201000),
        // A slow raster is a slow frame, on another thread.
        _event('B', 'GPURasterizer::Draw', 1 * _second, tid: 2),
        _event('E', 'GPURasterizer::Draw', 2 * _second, tid: 2),
        // A frame that took a second to build has its own timings.
        _event('B', 'VsyncProcessCallback', 3 * _second),
        _event('B', 'Animator::BeginFrame', 3 * _second + 10),
        _event('E', 'Animator::BeginFrame', 4 * _second),
        _event('E', 'VsyncProcessCallback', 4 * _second),
      ],
      [frame(1, startUs: 3 * _second + 20, buildUs: _second)],
    );

    expect(stalls, isEmpty);
  });

  test('knows the UI thread by where frames are built, whatever its name', () {
    final stalls = _stalls(
      [
        _threadName(7, 'main (7)'),
        _event('B', 'Animator::BeginFrame', 1000, tid: 7),
        _event('E', 'Animator::BeginFrame', 2000, tid: 7),
        _event('B', 'Engine::DispatchPointerDataPacket', _second, tid: 7),
        _event('E', 'Engine::DispatchPointerDataPacket', 2 * _second, tid: 7),
      ],
      [frame(1, startUs: 1000)],
    );

    expect(stalls, hasLength(1));
  });

  test('says nothing when the events show no UI thread', () {
    expect(_stalls([], []), isNull);
    expect(
      _stalls([
        _threadName(2, '1.raster (2)'),
        _event('B', 'GPURasterizer::Draw', 0, tid: 2),
        _event('E', 'GPURasterizer::Draw', _second, tid: 2),
      ], []),
      isNull,
    );
  });

  test('does not make a stall of events lost from the buffer', () {
    // The end of the first slice and the begin of the last were
    // overwritten; a frame in between left no event at all.
    final stalls = _stalls(
      [
        ...threads,
        _event('B', 'Frame', 1000),
        _event('E', 'Frame', 2000),
        _event('B', 'Engine::DispatchPointerDataPacket', 3000),
        _event('E', 'Engine::DispatchPointerDataPacket', 5 * _second),
      ],
      [frame(1, startUs: 1000), frame(2, startUs: 2 * _second)],
    );

    expect(stalls, isEmpty);
  });
}
