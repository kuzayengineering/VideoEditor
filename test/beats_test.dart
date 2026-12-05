import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_editor/model/beats.dart';

void main() {
  test('beats of a steady 120-a-minute beat are found', () {
    // 20 s of soft noise with a loud hit every 0.5 s, starting at 0.23 s.
    final rnd = math.Random(1);
    final peaks = Uint8List(2000);
    for (var i = 0; i < peaks.length; i++) {
      peaks[i] = 20 + rnd.nextInt(15);
    }
    for (var t = 23; t < peaks.length; t += 50) {
      peaks[t] = 250;
      if (t + 1 < peaks.length) peaks[t + 1] = 180;
      if (t + 2 < peaks.length) peaks[t + 2] = 120;
    }
    final beats = findBeats(peaks, 0, peaks.length);
    expect(beats.length, inInclusiveRange(38, 41));
    for (final b in beats) {
      expect((b - 23) % 50, anyOf(0, 1, 49));
    }
    final every2 = findBeats(peaks, 0, peaks.length, every: 2);
    expect(every2.length, inInclusiveRange(19, 21));
  });
}
