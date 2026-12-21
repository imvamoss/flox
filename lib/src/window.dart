import 'output/envelope.dart';

/// A span of a recording, as microsecond offsets from its start. This is the
/// same origin as `offset_us` in the frame report.
final class Window {
  const Window(this.startUs, this.endUs);

  /// Parses `<start>,<end>`.
  factory Window.parse(String text) {
    final parts = text.split(',').map((part) => int.tryParse(part.trim()));
    if (parts.length == 2) {
      final [start, end] = parts.toList();
      if (start != null && end != null && start >= 0 && end > start) {
        return Window(start, end);
      }
    }
    throw Failure(
      FailureCode.invalidInput,
      '--window must be <start>,<end> in microseconds from the start of the '
      'recording, with end after start, not "$text".',
      remediation:
          'For one frame of the frame report, use its offset_us and '
          'offset_us + elapsed_us.',
    );
  }

  final int startUs;
  final int endUs;

  bool contains(int offsetUs) => offsetUs >= startUs && offsetUs < endUs;

  Map<String, Object?> toJson() => {'start_us': startUs, 'end_us': endUs};
}
