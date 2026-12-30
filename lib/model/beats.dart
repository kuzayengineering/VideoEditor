import 'dart:math' as math;
import 'dart:typed_data';

/// Finds the beats in a clip's sound from its loudness outline ([peaks]:
/// 100 values a second, as the timeline's waveforms use), between [from]
/// and [to] (indexes into [peaks]). Works on the device; nothing is sent
/// anywhere.
///
/// No steady tempo is assumed (real recordings speed up and slow down):
/// a beat is any sudden rise in loudness that stands out from the sound
/// around it (the second and a half either side), at least [minGap]
/// apart. [sensitivity] (0 to 1) is how much it must stand out: higher
/// finds softer hits too. Returns the beats as indexes into [peaks]; every
/// [every]th beat only.
List<int> findBeats(
  Uint8List peaks,
  int from,
  int to, {
  int every = 1,
  double sensitivity = 0.5,
  int minGap = 12,
}) {
  final a = from.clamp(0, peaks.length), b = to.clamp(0, peaks.length);
  final n = b - a;
  if (n < 50) return const [];
  // Loudness on a log scale (like hearing), smoothed over brief dips (the
  // outline of a held note wobbles), then how sharply it rises at each
  // moment: above the average of the 40 ms just before.
  final raw = Float64List(n);
  for (var i = 0; i < n; i++) {
    raw[i] = math.log(1 + 30 * peaks[a + i] / 255);
  }
  final e = Float64List(n);
  for (var i = 0; i < n; i++) {
    e[i] = math.max(
      raw[i],
      math.max(i > 0 ? raw[i - 1] : 0, i + 1 < n ? raw[i + 1] : 0),
    );
  }
  final rise = Float64List(n);
  for (var i = 6; i < n; i++) {
    final before = (e[i - 3] + e[i - 4] + e[i - 5] + e[i - 6]) / 4;
    rise[i] = math.max(0, e[i] - before);
  }
  // Running sums, for the average and spread of the rises nearby.
  final sum = Float64List(n + 1), sq = Float64List(n + 1);
  for (var i = 0; i < n; i++) {
    sum[i + 1] = sum[i] + rise[i];
    sq[i + 1] = sq[i] + rise[i] * rise[i];
  }
  // And the loudest moment nearby (so faint noise in a quiet part, or
  // between songs, isn't taken for a beat).
  const window = 150; // 1.5 s each side
  final loudest = _slidingMax(e, window);

  final k = 2.0 - 1.6 * sensitivity.clamp(0.0, 1.0); // 2.0 … 0.4
  final candidates = <int>[];
  for (var i = 1; i < n - 1; i++) {
    final r = rise[i];
    if (r <= 0) continue;
    // A peak of the rise (within 30 ms either side).
    var top = true;
    for (var j = math.max(0, i - 3); j <= math.min(n - 1, i + 3); j++) {
      if (rise[j] > r || (rise[j] == r && j < i)) {
        top = false;
        break;
      }
    }
    if (!top) continue;
    final lo = math.max(0, i - window), hi = math.min(n, i + window + 1);
    final count = hi - lo;
    final mean = (sum[hi] - sum[lo]) / count;
    final spread = math.sqrt(
      math.max(0, (sq[hi] - sq[lo]) / count - mean * mean),
    );
    if (r < mean + k * spread) continue;
    // Clearly a rise (not a flicker) in a part that isn't near-silent.
    if (r < 0.08 || e[i] < 0.35 * loudest[i]) continue;
    candidates.add(i);
  }

  if (candidates.isEmpty) return const [];
  // Small next to the clip's real hits (hiss in a quiet stretch): left
  // out. "Real hits": the strongest tenth of what was found.
  final sizes = [for (final i in candidates) rise[i]]..sort();
  final strong = sizes[(sizes.length * 0.9).floor().clamp(0, sizes.length - 1)];
  final least = strong * (0.4 - 0.3 * sensitivity.clamp(0.0, 1.0));

  // Too close together: the stronger one stays.
  final kept = <int>[];
  for (final i in candidates.where((i) => rise[i] >= least)) {
    if (kept.isNotEmpty && i - kept.last < minGap) {
      if (rise[i] > rise[kept.last]) kept[kept.length - 1] = i;
      continue;
    }
    kept.add(i);
  }
  return [
    for (var j = 0; j < kept.length; j += math.max(1, every)) a + kept[j],
  ];
}

/// The largest of [x] within [r] either side of each position.
Float64List _slidingMax(Float64List x, int r) {
  final n = x.length;
  final out = Float64List(n);
  final queue = List<int>.filled(n, 0);
  var head = 0, tail = 0;
  var next = 0;
  for (var i = 0; i < n; i++) {
    final hi = math.min(n - 1, i + r);
    while (next <= hi) {
      while (tail > head && x[queue[tail - 1]] <= x[next]) {
        tail--;
      }
      queue[tail++] = next++;
    }
    while (queue[head] < i - r) {
      head++;
    }
    out[i] = x[queue[head]];
  }
  return out;
}
