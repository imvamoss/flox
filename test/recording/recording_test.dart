import 'dart:io';

import 'package:flox/src/cpu/cpu_profile.dart';
import 'package:flox/src/output/envelope.dart';
import 'package:flox/src/recording/recording.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/fake_app.dart';

void main() {
  late Directory directory;

  setUp(() => directory = Directory.systemTemp.createTempSync('flox_'));
  tearDown(() => directory.deleteSync(recursive: true));

  final recording = Recording(
    provenance: const {'build_mode': 'profile', 'os': 'android'},
    createdAt: DateTime.utc(2026, 12, 21, 9),
    recordedDurationUs: 15000000,
    refreshRateHz: 120,
    clockStartUs: 1000,
  );
  final frames = [frame(1, startUs: 1500), frame(2, startUs: 18000)];
  const cpu = CpuProfile(
    samplePeriodUs: 1000,
    functions: [CpuFunction(name: 'hot', kind: 'Dart')],
    samples: [
      CpuSample(1200, [0]),
    ],
  );
  const timeline = [
    <String, Object?>{'ph': 'B', 'name': 'Frame', 'ts': 1100, 'tid': 1},
  ];

  File file(String name) => File(p.join(directory.path, name));

  Matcher failsWith(FailureCode code) =>
      throwsA(isA<Failure>().having((failure) => failure.code, 'code', code));

  test('a recording reads back as it was written', () {
    final written = recording.write(
      directory,
      frames: frames,
      cpu: cpu,
      timeline: timeline,
    );
    final saved = Recording.open(directory);
    final (readFrames, framesFile) = saved.frames();

    expect(framesFile.path, written.path);
    expect(framesFile.sha256, written.sha256);
    expect(readFrames.map((f) => f.toJson()), frames.map((f) => f.toJson()));
    expect(saved.cpu().$1.toJson(), cpu.toJson());
    expect(saved.timeline().$1, timeline);
    expect(saved.metadata.provenance, recording.provenance);
    expect(saved.metadata.createdAt, recording.createdAt);
    expect(saved.metadata.recordedDurationUs, 15000000);
    expect(saved.metadata.refreshRateHz, 120);
    expect(saved.metadata.clockStartUs, 1000);
  });

  test('says which artifacts it has', () {
    recording.write(directory, frames: frames, cpu: cpu);
    final saved = Recording.open(directory);

    expect(saved.has(ArtifactRole.frames), isTrue);
    expect(saved.has(ArtifactRole.cpu), isTrue);
    expect(saved.has(ArtifactRole.timeline), isFalse);
  });

  test('asking for an artifact that was not captured is a missing input', () {
    recording.write(directory, frames: frames);

    expect(
      () => Recording.open(directory).cpu(),
      failsWith(FailureCode.missingOrChangedInput),
    );
  });

  test('an edited artifact is rejected, the others still read', () {
    recording.write(directory, frames: frames, cpu: cpu);
    file('cpu.json').writeAsStringSync(
      file('cpu.json').readAsStringSync().replaceFirst('"hot"', '"cold"'),
    );
    final saved = Recording.open(directory);

    expect(() => saved.cpu(), failsWith(FailureCode.missingOrChangedInput));
    expect(saved.frames().$1, hasLength(2));
  });

  test('a missing directory is a missing input', () {
    expect(
      () => Recording.open(Directory(p.join(directory.path, 'absent'))),
      failsWith(FailureCode.missingOrChangedInput),
    );
  });

  test('a manifest that is not JSON is a decode failure', () {
    recording.write(directory, frames: frames);
    file('manifest.json').writeAsStringSync('{');

    expect(
      () => Recording.open(directory),
      failsWith(FailureCode.decodeFailure),
    );
  });

  test('a manifest of another format is a decode failure', () {
    recording.write(directory, frames: frames);
    file(
      'manifest.json',
    ).writeAsStringSync('{"format": "something-else", "version": 1}');

    expect(
      () => Recording.open(directory),
      failsWith(FailureCode.decodeFailure),
    );
  });

  test('a manifest missing a field is a decode failure', () {
    recording.write(directory, frames: frames);
    file('manifest.json').writeAsStringSync(
      file(
        'manifest.json',
      ).readAsStringSync().replaceFirst('"created_at"', '"created"'),
    );

    expect(
      () => Recording.open(directory),
      failsWith(FailureCode.decodeFailure),
    );
  });
}
