import 'dart:math' as math;
import 'dart:typed_data';

/// Finds the beats in a piece of music from its loudness outline ([peaks]:
/// 100 values a second, as the timeline's waveforms use), between [from]
/// and [to] (indexes into [peaks]). Works on the device; nothing is sent
/// anywhere.
///
/// How: where the sound suddenly gets louder ("onsets"), the most likely
/// steady tempo between 60 and 180 beats a minute (the onsets repeating
/// best at that spacing, nudged towards 120), the grid of beats that lands
/// on the most onsets, and each beat moved onto the onset right next to it.
/// Returns the beats as indexes into [peaks]; every [every]th beat only.
List<int> findBeats(Uint8List peaks, int from, int to, {int every = 1}) {
  final a = from.clamp(0, peaks.length), b = to.clamp(0, peaks.length);
  final n = b - a;
  if (n < 200) return const [];
  // Loudness on a log scale, then how much it rises at each moment.
  final e = Float64List(n);
  for (var i = 0; i < n; i++) {
    e[i] = math.log(1 + 20 * peaks[a + i] / 255);
  }
  final onset = Float64List(n);
  for (var i = 3; i < n; i++) {
    final before = (e[i - 1] + e[i - 2] + e[i - 3]) / 3;
    onset[i] = math.max(0, e[i] - before);
  }
  // Remove the slow rise and fall (keep the sharp hits).
  var mean = 0.0;
  for (final v in onset) {
    mean += v;
  }
  mean /= n;
  for (var i = 0; i < n; i++) {
    onset[i] = math.max(0, onset[i] - mean);
  }

  // Tempo: the spacing (in 1/100 s) at which onsets repeat best.
  const minLag = 33, maxLag = 100; // 180 … 60 beats a minute
  var bestLag = 50;
  var bestScore = -1.0;
  final scores = Float64List(maxLag + 2);
  for (var lag = minLag; lag <= maxLag + 1; lag++) {
    var s = 0.0;
    for (var i = lag; i < n; i++) {
      s += onset[i] * onset[i - lag];
    }
    // A gentle preference for tempos near 120 a minute (lag 50).
    final w = math.exp(-0.5 * math.pow(math.log(lag / 50) / math.log(2), 2));
    scores[lag] = s * (0.5 + 0.5 * w);
  }
  for (var lag = minLag; lag <= maxLag; lag++) {
    if (scores[lag] > bestScore) {
      bestScore = scores[lag];
      bestLag = lag;
    }
  }
  if (bestScore <= 0) return const [];
  // A finer spacing from the neighbours (the true one is rarely whole).
  var period = bestLag.toDouble();
  if (bestLag > minLag && bestLag < maxLag) {
    final l = scores[bestLag - 1], c = scores[bestLag], r = scores[bestLag + 1];
    final d = l - 2 * c + r;
    if (d < 0) period += 0.5 * (l - r) / d;
  }

  // Where the grid starts: the offset that lands on the most onsets.
  var bestPhase = 0.0;
  var bestSum = -1.0;
  for (var ph = 0.0; ph < period; ph += 1) {
    var s = 0.0;
    for (var t = ph; t < n; t += period) {
      s += onset[t.round().clamp(0, n - 1)];
    }
    if (s > bestSum) {
      bestSum = s;
      bestPhase = ph;
    }
  }

  // Each beat snapped onto the strongest onset close to it.
  final out = <int>[];
  final reach = math.max(2, (period * 0.12).round());
  var k = 0;
  for (var t = bestPhase; t < n; t += period, k++) {
    if (k % every != 0) continue;
    final c = t.round();
    var best = c.clamp(0, n - 1);
    for (var i = c - reach; i <= c + reach; i++) {
      if (i < 0 || i >= n) continue;
      if (onset[i] > onset[best]) best = i;
    }
    out.add(a + best);
  }
  return out;
}
