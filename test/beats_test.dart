import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_editor/model/beats.dart';

/// [length] values of soft noise around [floor], with a hit at each of
/// [hits] (a sharp rise to [top], dying away).
Uint8List sound(int length, List<int> hits, {int floor = 20, int top = 250}) {
  final rnd = math.Random(1);
  final peaks = Uint8List(length);
  for (var i = 0; i < length; i++) {
    peaks[i] = (floor + rnd.nextInt(15)).clamp(0, 255);
  }
  for (final t in hits) {
    for (var d = 0; d < 8 && t + d < length; d++) {
      final v = floor + (top - floor) * math.pow(0.7, d);
      peaks[t + d] = math.max(peaks[t + d], v.round().clamp(0, 255));
    }
  }
  return peaks;
}

void expectNear(List<int> found, List<int> hits) {
  expect(found.length, hits.length, reason: '$found');
  for (var i = 0; i < hits.length; i++) {
    expect((found[i] - hits[i]).abs(), lessThanOrEqualTo(1), reason: '$i');
  }
}

void main() {
  test('a steady beat', () {
    final hits = [for (var t = 23; t < 2000; t += 50) t];
    final peaks = sound(2000, hits);
    expectNear(findBeats(peaks, 0, peaks.length), hits);
    final every2 = findBeats(peaks, 0, peaks.length, every: 2);
    expect(every2.length, (hits.length + 1) ~/ 2);
  });

  test('a beat that speeds up and slows down', () {
    // Gaps from 0.8 s down to 0.25 s and back.
    final hits = <int>[];
    var t = 30;
    for (var i = 0; i < 40; i++) {
      hits.add(t);
      t += (25 + 55 * (0.5 + 0.5 * math.cos(i / 40 * 2 * math.pi))).round();
    }
    final peaks = sound(t + 50, hits);
    expectNear(findBeats(peaks, 0, peaks.length), hits);
  });

  test('hits over loud music', () {
    final hits = [for (var t = 40; t < 1500; t += 37) t];
    final peaks = sound(1500, hits, floor: 140, top: 235);
    expectNear(findBeats(peaks, 0, peaks.length), hits);
  });

  test('no beats in a quiet stretch, and only inside the range', () {
    final hits = [for (var t = 20; t < 600; t += 45) t];
    final peaks = sound(1200, hits); // 600-1200: soft noise only
    final found = findBeats(peaks, 100, 1200);
    expect(found.every((b) => b >= 100 && b < 600), isTrue, reason: '$found');
    expectNear(found, hits.where((h) => h >= 100).toList());
  });
}
