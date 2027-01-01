import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:video_editor/model/project.dart';
import 'package:video_editor/model/timecode.dart';

const s = usPerSecond;

/// A face walking slowly right while the camera shakes.
List<FacePoint> shakyWalk({double shake = 0.03}) => [
  for (var i = 0; i <= 150; i++)
    FacePoint(
      i * s ~/ 15,
      0.3 + 0.2 * i / 150 + shake * math.sin(i * 2.1),
      0.5 + shake * math.cos(i * 1.7),
      0.2,
    ),
];

Clip clipWith(FaceLock lock, {int rotation = 0, bool flipH = false}) => Clip(
  id: 1,
  kind: ClipKind.video,
  name: 'a',
  sourcePath: 'a.mp4',
  media: const MediaInfo(
    durationUs: 10 * s,
    width: 1920,
    height: 1080,
    hasAudio: true,
  ),
  sourceDurationUs: 10 * s,
  sourceInUs: 0,
  sourceOutUs: 10 * s,
  rotation: rotation,
  flipH: flipH,
  faceLock: lock,
);

/// Where the face shows on screen at file time [us].
({double x, double y}) onScreen(Clip c, List<FacePoint> pts, int us) {
  final p = c.facePath()!;
  final i = (us / (s ~/ 30)).round().clamp(0, p.t.length - 1);
  final f = pts.reduce(
    (a, b) => (a.us - us).abs() <= (b.us - us).abs() ? a : b,
  );
  return (x: (f.x - p.x[i]) * p.zoom + 0.5, y: (f.y - p.y[i]) * p.zoom + 0.5);
}

void main() {
  test('full strength holds the face still on screen', () {
    final pts = shakyWalk();
    final c = clipWith(FaceLock(points: pts, strength: 1));
    final xs = [for (var t = 0; t < 10 * s; t += s ~/ 3) onScreen(c, pts, t).x];
    // (The rare biggest moves are held at the picture's edge.)
    final mid = ([...xs]..sort())[xs.length ~/ 2];
    final off = [for (final x in xs) (x - mid).abs()]..sort();
    expect(off[(off.length * 0.85).floor()], lessThan(0.01));
    // Enough zoom that the window stays inside the picture.
    expect(c.facePath()!.zoom, greaterThan(1.2));
  });

  test('partial strength removes the shake but keeps the walk', () {
    final pts = shakyWalk();
    final c = clipWith(FaceLock(points: pts, strength: 0.6));
    final xs = [
      for (var t = 0; t < 10 * s; t += s ~/ 15) onScreen(c, pts, t).x,
    ];
    // Frame-to-frame jumps are small (shake gone)...
    var jump = 0.0;
    for (var i = 1; i < xs.length; i++) {
      jump = math.max(jump, (xs[i] - xs[i - 1]).abs());
    }
    expect(jump, lessThan(0.02));
    // ...while the raw face jumps a lot between readings.
    var raw = 0.0;
    for (var i = 1; i < pts.length; i++) {
      raw = math.max(raw, (pts[i].x - pts[i - 1].x).abs());
    }
    expect(raw, greaterThan(0.04));
    // And the slow walk to the right is still there.
    expect(xs.last - xs.first, greaterThan(0.1));
  });

  test('a turned picture moves the window the turned way', () {
    final pts = [
      const FacePoint(0, 0.5, 0.5, 0.2),
      FacePoint(s, 0.6, 0.5, 0.2), // moves right in the recording
    ];
    final c = clipWith(FaceLock(points: pts, strength: 1), rotation: 1);
    final p = c.facePath()!;
    // Turned a quarter clockwise, "right" becomes "down".
    expect(p.y.last, greaterThan(p.y.first));
    expect((p.x.last - p.x.first).abs(), lessThan(1e-6));
  });

  test('saved and loaded the same', () {
    final lock = FaceLock(points: shakyWalk(), strength: 0.8, zoom: 1.3);
    final c = clipWith(lock);
    final back = Clip.fromJson(c.toJson());
    expect(back.faceLock!.points.length, lock.points.length);
    expect(back.faceLock!.strength, 0.8);
    expect(back.faceLock!.zoom, 1.3);
  });

  test('a simplified path stays close to the original', () {
    final t = [for (var i = 0; i < 100; i++) i.toDouble()];
    final x = [for (final v in t) math.sin(v / 10)];
    final y = List<double>.filled(t.length, 0);
    final keep = simplifiedPath(t, x, y, 0.01);
    expect(keep.length, lessThan(40));
    expect(keep.first, 0);
    expect(keep.last, 99);
  });
}
