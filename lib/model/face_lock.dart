import 'dart:math' as math;

/// Where the followed face was at one moment of the file: [us] is the
/// file's own time; [x], [y] (the face's middle) and [size] (its width)
/// are fractions of the upright picture as recorded (before the app turns,
/// mirrors or crops it), y from the top.
class FacePoint {
  const FacePoint(this.us, this.x, this.y, this.size);

  final int us;
  final double x;
  final double y;
  final double size;

  @override
  bool operator ==(Object other) =>
      other is FacePoint &&
      other.us == us &&
      other.x == x &&
      other.y == y &&
      other.size == size;

  @override
  int get hashCode => Object.hash(us, x, y, size);
}

/// The window of the picture to show at one moment: its middle ([x], [y],
/// fractions of the clip's turned and cropped picture) and how much it is
/// enlarged ([zoom] ≥ 1; the window is 1/zoom of the picture each way).
typedef FaceWindow = ({double x, double y});

/// Face lock: the picture moves so a person's face stays steady, as if the
/// camera had been held still on them.
///
/// The face is found ahead of time ([points], from the phone's face
/// finder). Where the face moves, the picture is shifted the other way, so
/// on screen the face follows a smoothed version of its own path: the
/// camera's shake is taken out and the person's own movement kept. [strength]
/// sets how smooth: at 1 the face stays put.
///
/// The picture is enlarged a little ([zoom], or enough for the movement when
/// null) so the shifted window never shows past the picture's edges.
class FaceLock {
  FaceLock({required List<FacePoint> points, this.strength = 0.7, this.zoom})
    : points = List.unmodifiable(
        [...points]..sort((a, b) => a.us.compareTo(b.us)),
      );

  final List<FacePoint> points;

  /// 0–1: how steady the face is held (1: it doesn't move at all).
  final double strength;

  /// How much the picture is enlarged (1.0–[maxZoom]); null works it out
  /// from how far the face moves.
  final double? zoom;

  static const maxZoom = 2.0;

  /// The zoom worked out automatically is kept between these.
  static const minAutoZoom = 1.05, maxAutoZoom = 1.6;

  bool get isActive => points.length >= 2 && strength > 0;

  FaceLock copyWith({double? strength, double? zoom, bool autoZoom = false}) =>
      FaceLock(
        points: points,
        strength: strength ?? this.strength,
        zoom: autoZoom ? null : (zoom ?? this.zoom),
      );

  /// How far apart the smoothed path's steps are (file time).
  static const gridUs = 1000000 ~/ 15;

  /// The face's way through the file, smoothed: per grid step from the
  /// first point, how far the face is from where it's shown (x, y), in
  /// fractions of the upright picture. Worked out once.
  late final ({int startUs, List<double> dx, List<double> dy}) _shake =
      _shakeOf();

  ({int startUs, List<double> dx, List<double> dy}) _shakeOf() {
    final start = points.first.us;
    final n = ((points.last.us - start) / gridUs).floor() + 1;
    final fx = List<double>.filled(n, 0), fy = List<double>.filled(n, 0);
    // The face's place at each step (straight lines through gaps).
    var j = 0;
    for (var i = 0; i < n; i++) {
      final t = start + i * gridUs;
      while (j + 1 < points.length - 1 && points[j + 1].us <= t) {
        j++;
      }
      final a = points[j], b = points[math.min(j + 1, points.length - 1)];
      final span = b.us - a.us;
      final k = span <= 0 ? 0.0 : ((t - a.us) / span).clamp(0.0, 1.0);
      fx[i] = a.x + (b.x - a.x) * k;
      fy[i] = a.y + (b.y - a.y) * k;
    }
    // Where it's shown: at full strength its average place; otherwise its
    // path, smoothed over about sigma seconds (stronger: smoother).
    final List<double> gx, gy;
    if (strength >= 0.999) {
      final mx = fx.reduce((a, b) => a + b) / n;
      final my = fy.reduce((a, b) => a + b) / n;
      gx = List.filled(n, mx);
      gy = List.filled(n, my);
    } else {
      final sigma = 0.3 / (1 - strength) * 15; // in grid steps
      gx = smoothed(fx, sigma);
      gy = smoothed(fy, sigma);
    }
    return (
      startUs: start,
      dx: [for (var i = 0; i < n; i++) fx[i] - gx[i]],
      dy: [for (var i = 0; i < n; i++) fy[i] - gy[i]],
    );
  }

  /// How far the face is from where it's shown at the file's moment
  /// [sourceUs] (fractions of the upright picture).
  ({double dx, double dy}) shakeAt(int sourceUs) {
    final s = _shake;
    final n = s.dx.length;
    final p = ((sourceUs - s.startUs) / gridUs).clamp(0.0, (n - 1).toDouble());
    final i = p.floor(), k = p - i;
    final i2 = math.min(i + 1, n - 1);
    return (
      dx: s.dx[i] + (s.dx[i2] - s.dx[i]) * k,
      dy: s.dy[i] + (s.dy[i2] - s.dy[i]) * k,
    );
  }

  /// Every step's shake (for the automatic zoom).
  Iterable<({double dx, double dy})> get _allShake sync* {
    final s = _shake;
    for (var i = 0; i < s.dx.length; i++) {
      yield (dx: s.dx[i], dy: s.dy[i]);
    }
  }

  /// A gaussian-like smoothing (three passes of a moving average), [sigma]
  /// in steps; the ends average only what's there.
  static List<double> smoothed(List<double> v, double sigma) {
    if (v.length < 2 || sigma < 0.5) return [...v];
    final r = math.max(1, (math.sqrt(4 * sigma * sigma + 1) / 2).round());
    var cur = [...v];
    for (var pass = 0; pass < 3; pass++) {
      final n = cur.length;
      final sum = List<double>.filled(n + 1, 0);
      for (var i = 0; i < n; i++) {
        sum[i + 1] = sum[i] + cur[i];
      }
      cur = [
        for (var i = 0; i < n; i++)
          () {
            final a = math.max(0, i - r), b = math.min(n - 1, i + r);
            return (sum[b + 1] - sum[a]) / (b - a + 1);
          }(),
      ];
    }
    return cur;
  }

  Map<String, Object?> toJson() => {
    'p': [
      for (final p in points) ...[
        p.us,
        (p.x * 10000).round(),
        (p.y * 10000).round(),
        (p.size * 10000).round(),
      ],
    ],
    'strength': strength,
    if (zoom != null) 'zoom': zoom,
  };

  static FaceLock? fromJson(Object? json) {
    if (json is! Map) return null;
    final raw = json['p'];
    if (raw is! List) return null;
    final points = <FacePoint>[];
    for (var i = 0; i + 3 < raw.length; i += 4) {
      points.add(
        FacePoint(
          (raw[i] as num).toInt(),
          (raw[i + 1] as num) / 10000,
          (raw[i + 2] as num) / 10000,
          (raw[i + 3] as num) / 10000,
        ),
      );
    }
    if (points.length < 2) return null;
    final z = (json['zoom'] as num?)?.toDouble();
    return FaceLock(
      points: points,
      strength: ((json['strength'] as num?)?.toDouble() ?? 0.7).clamp(0.0, 1.0),
      zoom: z?.clamp(1.0, maxZoom),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is FaceLock &&
      other.strength == strength &&
      other.zoom == zoom &&
      (identical(other.points, points) || _samePoints(other.points, points));

  static bool _samePoints(List<FacePoint> a, List<FacePoint> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(strength, zoom, points.length);
}

/// How a clip shows its picture, for turning face-lock shifts measured in
/// the upright picture into the clip's turned, mirrored and cropped one.
class FaceFrame {
  const FaceFrame({
    required this.rotation,
    required this.flipH,
    required this.flipV,
    required this.cropWidth,
    required this.cropHeight,
  });

  /// Quarter turns clockwise.
  final int rotation;
  final bool flipH;
  final bool flipV;
  final double cropWidth;
  final double cropHeight;

  /// A shift in the upright picture as a shift in the shown picture.
  ({double dx, double dy}) map(double dx, double dy) {
    var x = dx, y = dy;
    switch (rotation % 4) {
      case 1: // (x, y) → (1 − y, x)
        (x, y) = (-dy, dx);
      case 2:
        (x, y) = (-dx, -dy);
      case 3: // (x, y) → (y, 1 − x)
        (x, y) = (dy, -dx);
    }
    if (flipH) x = -x;
    if (flipV) y = -y;
    return (dx: x / cropWidth, dy: y / cropHeight);
  }
}

/// The face lock's zoom for a clip shown as [frame]: [lock.zoom], or enough
/// that the window stays inside the picture nearly all the time (it is
/// held at the edge for the rare biggest moves).
double faceZoomOf(FaceLock lock, FaceFrame frame) {
  final z = lock.zoom;
  if (z != null) return z.clamp(1.0, FaceLock.maxZoom);
  final devs = [
    for (final s in lock._allShake)
      () {
        final m = frame.map(s.dx, s.dy);
        return math.max(m.dx.abs(), m.dy.abs());
      }(),
  ]..sort();
  if (devs.isEmpty) return FaceLock.minAutoZoom;
  final dev = devs[((devs.length - 1) * 0.95).round()];
  final need = dev >= 0.49 ? FaceLock.maxAutoZoom : 1 / (1 - 2 * dev);
  return need.clamp(FaceLock.minAutoZoom, FaceLock.maxAutoZoom);
}

/// The window's middle at the file's moment [sourceUs], for a clip shown as
/// [frame] with [zoom]: moved with the face's shake, kept inside the
/// picture.
FaceWindow faceWindowAt(
  FaceLock lock,
  FaceFrame frame,
  double zoom,
  int sourceUs,
) {
  final s = lock.shakeAt(sourceUs);
  final m = frame.map(s.dx, s.dy);
  final half = 0.5 / zoom;
  return (
    x: (0.5 + m.dx).clamp(half, 1 - half),
    y: (0.5 + m.dy).clamp(half, 1 - half),
  );
}

/// Keeps the fewest points of a path (times [t], values [x], [y]) that
/// still follow it within [tolerance] (Ramer–Douglas–Peucker).
List<int> simplifiedPath(
  List<double> t,
  List<double> x,
  List<double> y,
  double tolerance,
) {
  final n = t.length;
  if (n <= 2) return [for (var i = 0; i < n; i++) i];
  final keep = List<bool>.filled(n, false);
  keep[0] = keep[n - 1] = true;
  final stack = <(int, int)>[(0, n - 1)];
  while (stack.isNotEmpty) {
    final (a, b) = stack.removeLast();
    var worst = -1.0, at = -1;
    for (var i = a + 1; i < b; i++) {
      final k = (t[i] - t[a]) / (t[b] - t[a]);
      final e = math.max(
        (x[a] + (x[b] - x[a]) * k - x[i]).abs(),
        (y[a] + (y[b] - y[a]) * k - y[i]).abs(),
      );
      if (e > worst) {
        worst = e;
        at = i;
      }
    }
    if (at >= 0 && worst > tolerance) {
      keep[at] = true;
      stack
        ..add((a, at))
        ..add((at, b));
    }
  }
  return [
    for (var i = 0; i < n; i++)
      if (keep[i]) i,
  ];
}
