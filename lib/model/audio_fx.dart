import 'dart:math' as math;

/// Kinds of space for the reverb (each a set of reflections).
enum ReverbKind {
  room('Room'),
  hall('Hall'),
  church('Church'),
  cave('Cave');

  const ReverbKind(this.label);
  final String label;
}

/// Kinds of noise to reduce (each with suitable filters).
enum NoiseKind {
  hiss('Hiss / background', 'Steady noise: fans, air conditioning, hiss'),
  wind('Wind', 'Low rumble and buffeting from wind on the microphone'),
  road('Road / traffic', 'Engine and tyre rumble, steady traffic noise'),
  hum('Hum', 'Electrical hum (50 or 60 Hz) from cables and lights'),
  breath('Breathing', 'Quietens breaths and small noises between words');

  const NoiseKind(this.label, this.description);
  final String label;
  final String description;
}

/// Ready-made equalizer settings (gains for [AudioFx.eqFrequencies]).
enum EqPreset {
  flat('Flat', [0, 0, 0, 0, 0, 0, 0]),
  voice('Voice clarity', [-6, -3, -1, 1, 4, 3, 1]),
  bass('Bass boost', [6, 4, 1, 0, 0, 0, 0]),
  treble('Treble boost', [0, 0, 0, 0, 2, 4, 6]),
  warm('Warm', [2, 3, 1, 0, 0, -2, -3]),
  rumble('Less rumble', [-12, -6, 0, 0, 0, 0, 0]),
  telephone('Telephone', [-12, -12, 0, 4, 3, -12, -12]);

  const EqPreset(this.label, this.gains);
  final String label;
  final List<double> gains;
}

/// A clip's sound effects: noise reduction, pitch, equalizer, delay,
/// reverb and leveling.
///
/// One description, two engines: the Windows version turns it into FFmpeg
/// filters ([ffmpegFilters], used by both its preview player and its
/// export); Android runs the same equalizer maths and echo taps in its own
/// audio processor ([toEngineMap]).
class AudioFx {
  const AudioFx({
    this.pitch = 0,
    this.eq = const [0, 0, 0, 0, 0, 0, 0],
    this.reverb,
    this.reverbAmount = 0.35,
    this.delayMs,
    this.delayRepeats = 0.4,
    this.delayAmount = 0.4,
    this.noise,
    this.noiseAmount = 0.6,
    this.level = 0,
  });

  /// How strongly loud and quiet parts are evened out (0 = off, to 1):
  /// a compressor that turns loud parts down, the whole lifted back up,
  /// and a limiter so peaks never distort.
  final double level;

  bool get levels => level > 0.001;

  /// The leveler's settings for [level]: sound above [levelThresholdDb]
  /// is turned down by [levelRatio] (3 means 3 dB louder in, 1 dB out),
  /// then everything is lifted by [levelMakeupDb]; peaks stop at
  /// [limitDb].
  double get levelThresholdDb => -10 - 20 * level;
  double get levelRatio => 1.5 + 4.5 * level;
  double get levelMakeupDb => -levelThresholdDb * (1 - 1 / levelRatio) * 0.6;
  static const levelAttackMs = 15.0;
  static const levelReleaseMs = 250.0;
  static const limitDb = -1.0;

  /// The kind of noise to reduce, or null for none.
  final NoiseKind? noise;

  /// How strongly (0–1).
  final double noiseAmount;

  /// Semitones up (+) or down (−), from −12 to 12. The speed doesn't change.
  final int pitch;

  /// Gain of each equalizer band in dB (−12 to 12).
  final List<double> eq;

  /// The space, or null for no reverb.
  final ReverbKind? reverb;

  /// How much reverb (0–1).
  final double reverbAmount;

  /// Time between echoes, or null for no delay.
  final double? delayMs;

  /// How strongly each echo repeats (0.1–0.8).
  final double delayRepeats;

  /// How loud the echoes are (0–1).
  final double delayAmount;

  /// Centre of each equalizer band (Hz).
  static const eqFrequencies = <double>[60, 150, 400, 1000, 2400, 6000, 15000];

  /// Width of each band (FFmpeg's "Q").
  static const eqQ = 1.0;

  static const none = AudioFx();

  bool get hasEq => eq.any((g) => g.abs() > 0.05);

  bool get isNeutral =>
      pitch == 0 &&
      !hasEq &&
      (reverb == null || reverbAmount <= 0.001) &&
      (delayMs == null || delayAmount <= 0.001) &&
      (noise == null || noiseAmount <= 0.001) &&
      !levels;

  /// How much the pitch is multiplied by.
  double get pitchFactor => math.pow(2, pitch / 12).toDouble();

  AudioFx copyWith({
    int? pitch,
    List<double>? eq,
    ReverbKind? reverb,
    bool clearReverb = false,
    double? reverbAmount,
    double? delayMs,
    bool clearDelay = false,
    double? delayRepeats,
    double? delayAmount,
    NoiseKind? noise,
    bool clearNoise = false,
    double? noiseAmount,
    double? level,
  }) => AudioFx(
    pitch: (pitch ?? this.pitch).clamp(-12, 12),
    eq: eq ?? this.eq,
    reverb: clearReverb ? null : (reverb ?? this.reverb),
    reverbAmount: (reverbAmount ?? this.reverbAmount).clamp(0.0, 1.0),
    delayMs: clearDelay ? null : (delayMs ?? this.delayMs),
    delayRepeats: (delayRepeats ?? this.delayRepeats).clamp(0.1, 0.8),
    delayAmount: (delayAmount ?? this.delayAmount).clamp(0.0, 1.0),
    noise: clearNoise ? null : (noise ?? this.noise),
    noiseAmount: (noiseAmount ?? this.noiseAmount).clamp(0.0, 1.0),
    level: (level ?? this.level).clamp(0.0, 1.0),
  );

  /// Fixed filters for the kind of noise: (type, Hz, Q), type "hp"
  /// (high-pass, removes rumble below) or "notch" (removes one tone).
  List<({String type, double hz, double q})> get noiseFilters =>
      switch (noise) {
        NoiseKind.wind => const [(type: 'hp', hz: 150, q: 0.707)],
        NoiseKind.road => const [(type: 'hp', hz: 80, q: 0.707)],
        NoiseKind.hum => [
          for (final hz in const [50.0, 100.0, 150.0, 60.0, 120.0, 180.0])
            (type: 'notch', hz: hz, q: 12.0),
        ],
        _ => const [],
      };

  /// How much the background noise is turned down (dB), by the denoiser.
  double get denoiseDb => switch (noise) {
    null || NoiseKind.hum => 0,
    NoiseKind.hiss => 24 * noiseAmount,
    NoiseKind.wind || NoiseKind.road => 18 * noiseAmount,
    NoiseKind.breath => 8 * noiseAmount,
  };

  /// For breathing: sound quieter than this level (0–1) is turned down by
  /// up to [gateRangeDb].
  double get gateThreshold => 0.004 + 0.03 * noiseAmount;
  double get gateRangeDb => 24 * noiseAmount;

  /// Reflections of the reverb: (delay in ms, loudness).
  List<({double ms, double gain})> get reverbTaps {
    final kind = reverb;
    if (kind == null || reverbAmount <= 0.001) return const [];
    final (times, first, keep) = switch (kind) {
      ReverbKind.room => (const [12.0, 19, 27, 34, 43, 53, 64, 77], 0.55, 0.82),
      ReverbKind.hall => (
        const [23.0, 37, 51, 67, 83, 101, 121, 143, 167, 193],
        0.5,
        0.86,
      ),
      ReverbKind.church => (
        const [41.0, 67, 97, 131, 167, 211, 257, 307, 361, 421, 487],
        0.5,
        0.88,
      ),
      ReverbKind.cave => (
        const [73.0, 131, 197, 269, 349, 439, 541, 653],
        0.55,
        0.85,
      ),
    };
    return [
      for (var i = 0; i < times.length; i++)
        (
          ms: times[i].toDouble(),
          gain: reverbAmount * first * math.pow(keep, i).toDouble(),
        ),
    ];
  }

  /// The echoes of the delay: (delay in ms, loudness).
  List<({double ms, double gain})> get delayTaps {
    final ms = delayMs;
    if (ms == null || delayAmount <= 0.001) return const [];
    return [
      for (var i = 1; i <= 4; i++)
        (
          ms: ms * i,
          gain: delayAmount * math.pow(delayRepeats, i - 1).toDouble(),
        ),
    ];
  }

  /// FFmpeg audio filters for these effects (for 48 kHz stereo input), or
  /// null for none. Order: noise reduction, pitch, equalizer, delay, reverb.
  String? ffmpegFilters() {
    if (isNeutral) return null;
    final parts = <String>[];
    if (noise != null && noiseAmount > 0.001) {
      for (final f in noiseFilters) {
        parts.add(
          f.type == 'hp'
              ? 'highpass=f=${f.hz.toStringAsFixed(0)}:p=2:t=q:w=${f.q}'
              : 'bandreject=f=${f.hz.toStringAsFixed(0)}:t=q:w=${f.q}',
        );
      }
      if (noise == NoiseKind.road) {
        parts.add(
          'equalizer=f=200:t=q:w=0.7:g=${(-6 * noiseAmount).toStringAsFixed(2)}',
        );
      }
      if (denoiseDb > 0.5) {
        parts.add('afftdn=nr=${denoiseDb.toStringAsFixed(1)}:nf=-50:tn=1');
      }
      if (noise == NoiseKind.breath) {
        parts.add(
          'agate=threshold=${gateThreshold.toStringAsFixed(4)}:ratio=4:'
          'range=${math.pow(10, -gateRangeDb / 20).toStringAsFixed(4)}:'
          'attack=5:release=150',
        );
      }
    }
    if (pitch != 0) {
      final k = pitchFactor;
      // Play faster (higher), back to 48 kHz, then slow back down keeping
      // the new pitch.
      parts.addAll([
        'asetrate=${(48000 * k).toStringAsFixed(3)}',
        'aresample=48000',
        'atempo=${(1 / k).toStringAsFixed(6)}',
      ]);
    }
    for (var i = 0; i < eq.length; i++) {
      if (eq[i].abs() <= 0.05) continue;
      parts.add(
        'equalizer=f=${eqFrequencies[i].toStringAsFixed(0)}:t=q:'
        'w=${eqQ.toStringAsFixed(2)}:g=${eq[i].toStringAsFixed(2)}',
      );
    }
    for (final taps in [delayTaps, reverbTaps]) {
      if (taps.isEmpty) continue;
      parts.add(
        'aecho=1:1:${taps.map((t) => t.ms.toStringAsFixed(1)).join('|')}:'
        '${taps.map((t) => t.gain.toStringAsFixed(4)).join('|')}',
      );
    }
    if (levels) parts.add(levelerFilters(this));
    return parts.join(',');
  }

  /// FFmpeg filters for the leveler of [fx] (compressor, then limiter).
  static String levelerFilters(AudioFx fx) {
    String lin(double db) => math.pow(10, db / 20).toStringAsFixed(6);
    return 'acompressor=threshold=${lin(fx.levelThresholdDb)}:'
        'ratio=${fx.levelRatio.toStringAsFixed(3)}:'
        'attack=${levelAttackMs.toStringAsFixed(0)}:'
        'release=${levelReleaseMs.toStringAsFixed(0)}:'
        'makeup=${lin(fx.levelMakeupDb)}:detection=peak:link=maximum,'
        '${limiterFilter()}';
  }

  /// FFmpeg's limiter at [limitDb] (also used on a project's finished mix).
  static String limiterFilter() =>
      'alimiter=limit=${math.pow(10, limitDb / 20).toStringAsFixed(6)}:'
      'attack=5:release=50:level=disabled';

  /// For Android's audio processor: pitch factor, equalizer bands
  /// [frequency, Q, gain dB] and echo taps [ms, gain] (delay, then reverb).
  Map<String, Object?> toEngineMap() => {
    if (noise != null && noiseAmount > 0.001)
      'noise': {
        'filters': [
          for (final f in noiseFilters) [f.type, f.hz, f.q],
          if (noise == NoiseKind.road) ['peak', 200.0, 0.7, -6 * noiseAmount],
        ],
        'denoiseDb': denoiseDb,
        if (noise == NoiseKind.breath) ...{
          'gateThreshold': gateThreshold,
          'gateRangeDb': gateRangeDb,
        },
      },
    'pitch': pitchFactor,
    'eq': [
      for (var i = 0; i < eq.length; i++)
        if (eq[i].abs() > 0.05) [eqFrequencies[i], eqQ, eq[i]],
    ],
    'delayTaps': [
      for (final t in delayTaps) [t.ms, t.gain],
    ],
    'reverbTaps': [
      for (final t in reverbTaps) [t.ms, t.gain],
    ],
    if (levels)
      'level': {
        'thresholdDb': levelThresholdDb,
        'ratio': levelRatio,
        'makeupDb': levelMakeupDb,
        'attackMs': levelAttackMs,
        'releaseMs': levelReleaseMs,
        'limitDb': limitDb,
      },
  };

  /// The equalizer's effect at [hz], in dB (for drawing its curve): the
  /// same peaking filters FFmpeg's "equalizer" and Android use.
  double eqResponseDb(double hz, {double sampleRate = 48000}) {
    var total = 0.0;
    for (var i = 0; i < eq.length; i++) {
      if (eq[i].abs() <= 0.05) continue;
      total += peakingResponseDb(eqFrequencies[i], eqQ, eq[i], hz, sampleRate);
    }
    return total;
  }

  @override
  bool operator ==(Object other) =>
      other is AudioFx &&
      other.pitch == pitch &&
      _listEq(other.eq, eq) &&
      other.reverb == reverb &&
      other.reverbAmount == reverbAmount &&
      other.delayMs == delayMs &&
      other.delayRepeats == delayRepeats &&
      other.delayAmount == delayAmount &&
      other.noise == noise &&
      other.noiseAmount == noiseAmount &&
      other.level == level;

  @override
  int get hashCode => Object.hash(
    pitch,
    Object.hashAll(eq),
    reverb,
    reverbAmount,
    delayMs,
    delayRepeats,
    delayAmount,
    noise,
    noiseAmount,
    level,
  );

  /// True if two sets of equalizer gains are the same.
  static bool sameGains(List<double> a, List<double> b) => _listEq(a, b);

  static bool _listEq(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Map<String, Object?> toJson() => {
    if (pitch != 0) 'pitch': pitch,
    if (hasEq) 'eq': eq,
    if (reverb != null) 'reverb': reverb!.name,
    'reverbAmount': reverbAmount,
    if (delayMs != null) 'delayMs': delayMs,
    'delayRepeats': delayRepeats,
    'delayAmount': delayAmount,
    if (noise != null) 'noise': noise!.name,
    'noiseAmount': noiseAmount,
    if (levels) 'level': level,
  };

  static AudioFx? fromJson(Object? json) {
    if (json is! Map) return null;
    final eq = [
      for (final g in json['eq'] as List? ?? const [0, 0, 0, 0, 0, 0, 0])
        (g as num).toDouble().clamp(-12.0, 12.0),
    ];
    return AudioFx(
      pitch: ((json['pitch'] as num?)?.toInt() ?? 0).clamp(-12, 12),
      eq: eq.length == eqFrequencies.length ? eq : AudioFx.none.eq,
      reverb: ReverbKind.values.asNameMap()[json['reverb']],
      reverbAmount: ((json['reverbAmount'] as num?)?.toDouble() ?? 0.35).clamp(
        0.0,
        1.0,
      ),
      delayMs: (json['delayMs'] as num?)?.toDouble(),
      delayRepeats: ((json['delayRepeats'] as num?)?.toDouble() ?? 0.4).clamp(
        0.1,
        0.8,
      ),
      delayAmount: ((json['delayAmount'] as num?)?.toDouble() ?? 0.4).clamp(
        0.0,
        1.0,
      ),
      noise: NoiseKind.values.asNameMap()[json['noise']],
      noiseAmount: ((json['noiseAmount'] as num?)?.toDouble() ?? 0.6).clamp(
        0.0,
        1.0,
      ),
      level: ((json['level'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
    );
  }
}

/// Coefficients of a peaking equalizer band (the "Audio EQ Cookbook"
/// formulas, as in FFmpeg's equalizer): b0, b1, b2, a0, a1, a2.
List<double> peakingCoefficients(
  double freq,
  double q,
  double gainDb,
  double sampleRate,
) {
  final a = math.pow(10, gainDb / 40).toDouble();
  final w0 = 2 * math.pi * freq / sampleRate;
  final alpha = math.sin(w0) / (2 * q);
  final cosw = math.cos(w0);
  return [
    1 + alpha * a,
    -2 * cosw,
    1 - alpha * a,
    1 + alpha / a,
    -2 * cosw,
    1 - alpha / a,
  ];
}

/// How much one peaking band changes the level at [hz], in dB.
double peakingResponseDb(
  double freq,
  double q,
  double gainDb,
  double hz,
  double sampleRate,
) {
  final c = peakingCoefficients(freq, q, gainDb, sampleRate);
  final w = 2 * math.pi * hz / sampleRate;
  // |H(e^jw)| for H = (b0 + b1 z^-1 + b2 z^-2) / (a0 + a1 z^-1 + a2 z^-2).
  double mag(double c0, double c1, double c2) {
    final re = c0 + c1 * math.cos(w) + c2 * math.cos(2 * w);
    final im = -c1 * math.sin(w) - c2 * math.sin(2 * w);
    return math.sqrt(re * re + im * im);
  }

  final h = mag(c[0], c[1], c[2]) / mag(c[3], c[4], c[5]);
  return 20 * math.log(h) / math.ln10;
}
