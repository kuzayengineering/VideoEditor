import 'dart:async';

import 'package:flutter/foundation.dart';

import '../engine/media_engine.dart';
import '../model/project.dart';

/// Plays the audio-track clips (music, voice-overs, extracted sound) in step
/// with the preview, one small player per clip near the playhead, and keeps
/// every volume and fade up to date as the playhead moves.
class AudioPreviewMixer {
  AudioPreviewMixer(this.engine);

  final MediaEngine engine;
  final Map<int, _Slot> _slots = {};
  double _mainVolume = -1;

  /// Players exist only for clips from a second before the playhead to a
  /// few seconds after it (each holds a decoder; phones have few).
  static const behindUs = 1000000;
  static const aheadUs = 5000000;
  int _centerUs = 0;
  Project? _project;

  /// While exporting: no players at all (the export needs the decoders).
  bool _suspended = false;

  /// While recording a voice-over, other sound is silenced so it isn't
  /// picked up by the microphone.
  bool muted = false;

  static ({String source, int Function(int sourceUs) map}) _sourceFor(Clip c) {
    final proxy = c.reverseProxy;
    if (c.reverseReady && proxy != null) {
      return (source: proxy.path, map: proxy.proxyTimeOf);
    }
    return (source: c.sourcePath!, map: (int us) => us);
  }

  /// The clips whose sound this mixer plays: every audio-track clip, plus
  /// main and picture-in-picture clips with sound effects (their own
  /// players are muted meanwhile), with where each starts on the timeline.
  static List<ClipPlacement> _clipsToPlay(Project project) => [
    for (final t in project.audioTracks)
      for (final p in project.placementsOn(t))
        if (p.clip.isMedia && (p.clip.media?.hasAudio ?? false)) p,
    for (final t in [project.mainTrack, ...project.overlayTracks])
      for (final p in project.placementsOn(t))
        if (hasOwnSound(p.clip)) p,
  ];

  /// A video clip whose sound plays here (with its effects) instead of
  /// from its picture's player.
  static bool hasOwnSound(Clip c) =>
      c.isMedia &&
      c.kind == ClipKind.video &&
      (c.media?.hasAudio ?? false) &&
      c.activeAudioFx != null;

  /// Creates players for new audio clips and removes ones no longer needed,
  /// and keeps each player's sound effects up to date (live).
  void sync(Project project, [int? playheadUs]) {
    _project = project;
    if (playheadUs != null) _centerUs = playheadUs;
    final wanted = <int, Clip>{
      if (!_suspended)
        for (final p in _clipsToPlay(project.leveled()))
          if (p.endUs > _centerUs - behindUs && p.startUs < _centerUs + aheadUs)
            p.clip.id: p.clip,
    };
    for (final id in _slots.keys.toList()) {
      final c = wanted[id];
      if (c == null || _sourceFor(c).source != _slots[id]!.source) {
        unawaited(_slots.remove(id)!.player.dispose());
      }
    }
    for (final entry in wanted.entries) {
      var slot = _slots[entry.key];
      if (slot == null) {
        final source = _sourceFor(entry.value).source;
        final player = engine.createAudioPlayer();
        slot = _slots[entry.key] = _Slot(player, source, player.open(source));
      }
      final fx = entry.value.activeAudioFx;
      if (fx != slot.fx || !slot.fxSent) {
        slot.fx = fx;
        slot.fxSent = true;
        final s = slot;
        unawaited(s.ready.then((_) => s.player.setEffects(fx)));
      }
    }
  }

  /// The playhead moved: open players for clips coming up, close ones left
  /// behind.
  void follow(Project project, int playheadUs) {
    if (!identical(project, _project) ||
        (playheadUs - _centerUs).abs() >= 500000) {
      sync(project, playheadUs);
    }
  }

  /// Number of players open right now.
  int get openPlayers => _slots.length;

  /// Closes every player until [resume] (while exporting).
  void suspend() {
    _suspended = true;
    for (final s in _slots.values) {
      unawaited(s.player.dispose());
    }
    _slots.clear();
  }

  void resume(Project project, int playheadUs) {
    _suspended = false;
    sync(project, playheadUs);
  }

  /// Called on every display refresh: starts, stops and adjusts players.
  void update(
    Project project,
    int playheadUs,
    bool playing,
    PreviewPlayer? main,
  ) {
    follow(project, playheadUs);
    final current = project.mainClipAt(playheadUs);
    if (main != null) {
      var v = current == null
          ? 1.0
          : current.clip.gainAt(playheadUs - current.startUs);
      // Its sound plays from a mixer player (with its effects).
      if (current != null && hasOwnSound(current.clip)) v = 0;
      if (muted) v = 0;
      v = v.clamp(0.0, 1.0);
      if ((v - _mainVolume).abs() > 0.01) {
        _mainVolume = v;
        unawaited(main.setVolume(v));
      }
    }
    for (final p in _clipsToPlay(project)) {
      final c = p.clip;
      final slot = _slots[c.id];
      if (slot == null) continue;
      final offset = playheadUs - p.startUs;
      final active = playing && offset >= 0 && offset < c.durationUs;
      if (active && !slot.playing) {
        slot.playing = true;
        final m = _sourceFor(c);
        final target = m.map(c.sourceTimeAt(offset));
        unawaited(() async {
          await slot.ready;
          await slot.player.setRate(c.speed);
          await slot.player.seek(target);
          if (slot.playing) await slot.player.play();
        }());
      } else if (!active && slot.playing) {
        slot.playing = false;
        unawaited(slot.player.pause());
      }
      if (active) {
        final v = muted ? 0.0 : c.gainAt(offset).clamp(0.0, 1.0);
        if ((v - slot.volume).abs() > 0.01) {
          slot.volume = v;
          unawaited(slot.player.setVolume(v));
        }
      }
    }
  }

  /// Pauses all audio-track players (they restart from the right place on
  /// the next [update] while playing).
  void stopAll() {
    for (final s in _slots.values) {
      if (s.playing) {
        s.playing = false;
        unawaited(s.player.pause());
      }
    }
  }

  void dispose() {
    for (final s in _slots.values) {
      unawaited(s.player.dispose());
    }
    _slots.clear();
  }
}

class _Slot {
  _Slot(this.player, this.source, this.ready);

  final ClipAudioPlayer player;
  final String source;
  final Future<void> ready;
  bool playing = false;
  double volume = -1;
  AudioFx? fx;
  bool fxSent = false;
}

/// Loudness outlines of the sound files, for drawing on the timeline.
class WaveformCache extends ChangeNotifier {
  WaveformCache(this.engine);

  final MediaEngine engine;
  final Map<String, Uint8List?> _peaks = {};
  bool _disposed = false;

  /// 100 values per second, 0–255; null while still being read.
  Uint8List? peaksFor(String source) => _peaks[source];

  /// The loudest moment of [source] between two points (in 1/100 s), so
  /// each clip's waveform can be drawn with that at full height.
  int loudestIn(String source, int from, int to) {
    final p = _peaks[source];
    if (p == null || p.isEmpty) return 0;
    final key = '$source|$from|$to';
    final known = _loudest[key];
    if (known != null) return known;
    var top = 0;
    final a = from.clamp(0, p.length), b = to.clamp(0, p.length);
    for (var i = a; i < b; i++) {
      if (p[i] > top) top = p[i];
    }
    if (_loudest.length > 500) _loudest.clear();
    return _loudest[key] = top;
  }

  final Map<String, int> _loudest = {};

  void ensureFor(Project project) {
    if (!engine.supportsMedia) return;
    for (final t in [
      project.mainTrack,
      ...project.overlayTracks,
      ...project.audioTracks,
    ]) {
      for (final c in t.clips) {
        if (c.media != null && !c.media!.hasAudio) continue;
        final source = c.sourcePath;
        if (!c.isMedia || source == null || _peaks.containsKey(source)) {
          continue;
        }
        _peaks[source] = null;
        _read(source, 0);
      }
    }
  }

  /// Reads [source]'s loudness, trying again a few times if it fails (the
  /// phone's decoders can be busy with the preview and pictures).
  void _read(String source, int attempt) {
    engine
        .waveform(source)
        .then(
          (p) {
            if (_disposed) return;
            if (p.isEmpty && attempt < 3) {
              Future.delayed(Duration(seconds: 2 << attempt), () {
                if (!_disposed) _read(source, attempt + 1);
              });
              return;
            }
            _peaks[source] = p;
            notifyListeners();
          },
          onError: (Object _) {
            if (_disposed || attempt >= 3) return;
            Future.delayed(Duration(seconds: 2 << attempt), () {
              if (!_disposed) _read(source, attempt + 1);
            });
          },
        );
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
