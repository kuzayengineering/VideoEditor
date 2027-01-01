import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../effects/parts_model.dart';
import '../model/export_settings.dart';
import '../model/project.dart';

/// A video file chosen by the user, before it has been examined.
class PickedMedia {
  const PickedMedia(this.source, this.displayName);

  /// File path (Windows) or content:// address (Android).
  final String source;
  final String displayName;
}

/// One stretch of the main track, as the preview player needs it.
class PreviewSegment {
  const PreviewSegment(
    this.source,
    this.inUs,
    this.outUs, {
    this.speed = 1.0,
    this.clip,
    this.dipInUs = 0,
    this.dipOutUs = 0,
    this.blendOutUs = 0,
    this.fileDurationUs = 0,
    this.gradeOf,
    this.cutoutFill = 0xFF000000,
  });

  /// The colour behind the people when the clip has a person cutout (the
  /// project's background colour).
  final int cutoutFill;

  /// For a ready-made copy of a clip: the clip whose filter is applied on
  /// top while previewing (copies are made without it, so the filter can
  /// be changed live).
  final Clip? gradeOf;

  /// Length of the whole file, for pieces that aren't a clip (a pre-made
  /// transition).
  final int fileDurationUs;

  /// Fade-through-black at the start / end (sound fades with it).
  final int dipInUs;
  final int dipOutUs;

  /// The end overlaps a mixing transition: the sound fades out over this
  /// long while the next clip's fades in.
  final int blendOutUs;

  /// From a clip: backwards clips use their reversed copy.
  factory PreviewSegment.of(
    Clip c, {
    int dipInUs = 0,
    int dipOutUs = 0,
    int blendOutUs = 0,
    int cutoutFill = 0xFF000000,
  }) {
    final proxy = c.reverseProxy;
    if (c.reversed &&
        proxy != null &&
        proxy.covers(c.sourceInUs, c.sourceOutUs)) {
      return PreviewSegment(
        proxy.path,
        proxy.proxyTimeOf(c.sourceOutUs),
        proxy.proxyTimeOf(c.sourceInUs),
        speed: c.speed,
        clip: c,
        dipInUs: dipInUs,
        dipOutUs: dipOutUs,
        blendOutUs: blendOutUs,
        cutoutFill: cutoutFill,
      );
    }
    return PreviewSegment(
      c.sourcePath!,
      c.sourceInUs,
      c.sourceOutUs,
      speed: c.speed,
      clip: c,
      dipInUs: dipInUs,
      dipOutUs: dipOutUs,
      blendOutUs: blendOutUs,
      cutoutFill: cutoutFill,
    );
  }

  final String source;
  final int inUs;
  final int outUs;
  final double speed;

  /// The clip this came from (for rotation, crop and so on).
  final Clip? clip;

  int get lengthUs => outUs - inUs;

  /// Length on the timeline (after speed).
  int get timelineUs => (lengthUs / speed).round();

  bool get hasEffects =>
      (clip?.hasLook ?? false) ||
      gradeOf?.gradeParams != null ||
      (speed - 1).abs() > 0.0001;

  Map<String, Object?> toMap() {
    final c = clip;
    return {
      'source': source,
      'inUs': inUs,
      'outUs': outUs,
      'speed': speed,
      if (c == null && fileDurationUs > 0) 'sourceDurationUs': fileDurationUs,
      if (c == null && gradeOf?.gradeParams != null) ...{
        'clipId': gradeOf!.id,
        'grade': gradeOf!.gradeParams!.values,
        'transfer': gradeOf!.media?.transfer.name ?? 'sdr',
      },
      if (c != null) ...{
        'hasAudio': c.media?.hasAudio ?? true,
        'frameRate': c.media?.frameRate ?? 30,
        // Reversed copies are only as long as the range they cover.
        'sourceDurationUs': c.reverseReady
            ? c.reverseProxy!.sourceOutUs - c.reverseProxy!.sourceInUs
            : c.sourceDurationUs,
        'rotation': c.rotation,
        'flipH': c.flipH,
        'flipV': c.flipV,
        'crop': c.crop.toJson(),
        'opacity': c.opacity,
        if (c.smoothsSlowMo) 'smooth': true,
        if (c.cutout) ...{'cutout': true, 'cutoutFill': cutoutFill},
        if ((c.partColors?.isActive ?? false) &&
            PartsModel.instance.path != null) ...{
          'recolor': c.partColors!.colors,
          'recolorStrength': c.partColors!.strength,
          'partsModel': PartsModel.instance.path,
        },
        if ((c.eyeColor?.isActive ?? false) &&
            DownloadableModel.face.path != null) ...{
          'eyeColor': c.eyeColor!.color,
          'eyeStrength': c.eyeColor!.strength,
          'eyeBright': c.eyeColor!.brighten,
          'faceModel': DownloadableModel.face.path,
        },
        if ((c.outfit?.isActive ?? false) &&
            DownloadableModel.pose.path != null &&
            DownloadableModel.parts.path != null) ...{
          'outfit': c.outfit!.colors,
          'outfitSleeves': c.outfit!.sleeves,
          'outfitTop': c.outfit!.stockingTop,
          'outfitSheer': c.outfit!.sheer,
          'outfitPattern': c.outfit!.pattern.index,
          'poseModel': DownloadableModel.pose.path,
          'partsModel': DownloadableModel.parts.path,
        },
        if (c.facePath() case final f?)
          'faceLock': {'t': f.t, 'x': f.x, 'y': f.y, 'zoom': f.zoom},
        'volume': c.volume,
        'fadeInUs': c.effectiveFades.fadeIn > dipInUs
            ? c.effectiveFades.fadeIn
            : dipInUs,
        'fadeOutUs': c.effectiveFades.fadeOut > dipOutUs
            ? c.effectiveFades.fadeOut
            : dipOutUs,
        if (blendOutUs > 0) 'blendOutUs': blendOutUs,
        if (c.activeAudioFx != null) 'audioFx': c.activeAudioFx!.toEngineMap(),
        if (c.gradeParams != null) ...{
          'clipId': c.id,
          'grade': c.gradeParams!.values,
          'transfer': c.media?.transfer.name ?? 'sdr',
        },
      },
    };
  }

  @override
  bool operator ==(Object other) =>
      other is PreviewSegment &&
      other.source == source &&
      other.inUs == inUs &&
      other.outUs == outUs &&
      other.speed == speed &&
      other.dipInUs == dipInUs &&
      other.dipOutUs == dipOutUs &&
      other.blendOutUs == blendOutUs &&
      other.clip?.rotation == clip?.rotation &&
      other.clip?.flipH == clip?.flipH &&
      other.clip?.flipV == clip?.flipV &&
      other.clip?.crop == clip?.crop &&
      other.clip?.opacity == clip?.opacity &&
      other.clip?.cutout == clip?.cutout &&
      other.clip?.partColors == clip?.partColors &&
      other.clip?.eyeColor == clip?.eyeColor &&
      other.clip?.outfit == clip?.outfit &&
      other.clip?.faceLock == clip?.faceLock &&
      other.cutoutFill == cutoutFill &&
      other.clip?.grade == clip?.grade &&
      other.gradeOf?.grade == gradeOf?.grade;

  @override
  int get hashCode => Object.hash(source, inUs, outUs, speed);
}

/// Main-track clips that can be previewed / exported, in order.
///
/// Transitions overlap neighbouring clips. With a pre-rendered transition
/// (in [transitionFiles], by [Project.transitionKey]) the clips are cut
/// short by its full length and the rendered piece plays in between.
/// "Through black/white" (and, unless [blend], every other kind as a
/// stand-in) take half the transition off each clip and dip through the
/// colour. With [blend] (Android), mixing transitions keep the outgoing
/// clip whole and start the next clip after the overlap; the incoming part
/// comes from a second layer (see [blendLayersOf]).
List<PreviewSegment> segmentsOf(
  Project project, {
  Map<String, String> transitionFiles = const {},
  bool blend = false,
}) {
  final clips = project.mainTrack.clips;
  final n = clips.length;
  final head = List.filled(n, 0), tail = List.filled(n, 0);
  final dipHead = List.filled(n, 0), dipTail = List.filled(n, 0);
  final blendOut = List.filled(n, 0);
  final rendered = <int, (String, int)>{};
  for (var i = 0; i + 1 < n; i++) {
    final d = project.transitionUsAfter(i);
    if (d <= 0) continue;
    final file = transitionFiles[project.transitionKey(i)];
    if (file != null) {
      tail[i] = d;
      head[i + 1] = d;
      rendered[i] = (file, d);
    } else if (blend && !clips[i].transition!.kind.isDip) {
      head[i + 1] = d;
      blendOut[i] = d;
    } else {
      tail[i] = d ~/ 2;
      head[i + 1] = d - d ~/ 2;
      dipTail[i] = tail[i];
      dipHead[i + 1] = head[i + 1];
    }
  }
  final out = <PreviewSegment>[];
  // Each clip's sound as played (with the project's leveling); the keys of
  // ready-made copies come from the project as it is.
  final played = project.leveled().mainTrack.clips;
  for (var i = 0; i < n; i++) {
    final c = played[i];
    if (!c.isMedia) continue;
    final copyKey = project.speedKey(i);
    final atSpeed = copyKey.isEmpty ? null : transitionFiles[copyKey];
    if (atSpeed != null) {
      // A ready-made copy at its speed (preview only): the part between
      // any transitions.
      out.add(
        PreviewSegment(
          atSpeed,
          head[i],
          c.durationUs - tail[i],
          fileDurationUs: c.durationUs,
          gradeOf: c.grade == null ? null : c,
        ),
      );
    } else {
      out.add(
        PreviewSegment.of(
          c.trimmedBy(headUs: head[i], tailUs: tail[i]),
          dipInUs: dipHead[i],
          dipOutUs: dipTail[i],
          blendOutUs: blendOut[i],
          cutoutFill: project.background.colorValue,
        ),
      );
    }
    final r = rendered[i];
    // The pre-made file holds the transition with a little either side
    // (three times its length); its middle third plays here.
    if (r != null) {
      out.add(PreviewSegment(r.$1, r.$2, 2 * r.$2, fileDurationUs: 3 * r.$2));
    }
  }
  return out;
}

/// One transition that mixes two clips, as Android draws it.
class BlendWindow {
  const BlendWindow(this.startUs, this.durationUs, this.code);

  final int startUs;
  final int durationUs;

  /// Which picture ([TransitionKind.code]).
  final int code;

  Map<String, Object?> toMap() => {
    'startUs': startUs,
    'durationUs': durationUs,
    'code': code,
  };

  @override
  bool operator ==(Object other) =>
      other is BlendWindow &&
      other.startUs == startUs &&
      other.durationUs == durationUs &&
      other.code == code;

  @override
  int get hashCode => Object.hash(startUs, durationUs, code);
}

/// What Android needs to mix clips during transitions: a second picture
/// layer, lined up with [segmentsOf] (`blend: true`), that holds each
/// incoming clip's start while the first layer still shows the outgoing
/// clip's end, plus the sound of those starts.
class BlendLayers {
  const BlendLayers(this.layerB, this.windows, this.audio);

  /// Same length as the main layer; outside transitions it shows the same
  /// clips (it is silent).
  final List<PreviewSegment> layerB;
  final List<BlendWindow> windows;

  /// The incoming clips' sound during each transition (fades in), as
  /// audio-track entries with `startUs`.
  final List<Map<String, Object?>> audio;

  @override
  bool operator ==(Object other) =>
      other is BlendLayers &&
      listEquals(other.layerB, layerB) &&
      listEquals(other.windows, windows) &&
      other.audio.length == audio.length;

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(layerB), Object.hashAll(windows));
}

/// Why [project]'s transitions can't be mixed live right now (null if
/// they can), in words: the first clip that stops it.
String? liveBlockReasonOf(Project project, Map<String, String> copies) {
  final clips = project.mainTrack.clips;
  for (var i = 0; i < clips.length; i++) {
    final c = clips[i];
    if (!c.isMedia) continue;
    final n = 'Clip ${i + 1}';
    if (c.opacity < 0.999) return '$n is see-through';
    if (c.cutout) return '$n has Cutout';
    if (c.partColors?.isActive ?? false) return '$n has Recolor';
    if (c.eyeColor?.isActive ?? false) return '$n has Eye color';
    if (c.outfit?.isActive ?? false) return '$n has Outfit';
    if (c.smoothsSlowMo) return '$n has smooth slow motion';
    final key = project.speedKey(i);
    if (key.isNotEmpty && !copies.containsKey(key)) {
      return '$n (speed, crop or turn) is still being prepared';
    }
  }
  return null;
}

/// True when Android can mix [project]'s transitions live, with two plain
/// players: every piece of both layers plays as it is, or with only a filter
/// (speed, crop, turn and the people effects need the slower ways).
bool liveBlendable(List<PreviewSegment> layerA, BlendLayers? layers) {
  bool plain(PreviewSegment s) {
    if ((s.speed - 1).abs() > 0.0001) return false;
    final c = s.clip;
    if (c == null) return true;
    return c.rotation == 0 &&
        !c.flipH &&
        !c.flipV &&
        c.crop.isFull &&
        c.opacity >= 0.999 &&
        !c.cutout &&
        !c.smoothsSlowMo &&
        !(c.partColors?.isActive ?? false) &&
        !(c.eyeColor?.isActive ?? false) &&
        !(c.outfit?.isActive ?? false) &&
        c.activeFaceLock == null;
  }

  return layers != null && layerA.every(plain) && layers.layerB.every(plain);
}

/// The second layer for mixing transitions, or null if there are none.
/// With [transitionFiles] (the preview), clips that have a ready-made copy
/// (speed, crop, turn) play from it, as in [segmentsOf].
BlendLayers? blendLayersOf(
  Project project, {
  Map<String, String> transitionFiles = const {},
}) {
  final clips = project.mainTrack.clips;
  final n = clips.length;
  final placements = project.placementsOn(project.mainTrack);
  final head = List.filled(n, 0), tail = List.filled(n, 0);
  final windows = <BlendWindow>[];
  final audio = <Map<String, Object?>>[];
  for (var i = 0; i + 1 < n; i++) {
    final d = project.transitionUsAfter(i);
    if (d <= 0) continue;
    final kind = clips[i].transition!.kind;
    if (kind.isDip) {
      tail[i] = d ~/ 2;
      head[i + 1] = d - d ~/ 2;
      continue;
    }
    tail[i] = d;
    final start = placements[i + 1].startUs;
    windows.add(BlendWindow(start, d, kind.code));
    final next = project.leveled().mainTrack.clips[i + 1];
    if (next.isMedia && (next.media?.hasAudio ?? false)) {
      audio.add({
        ...PreviewSegment.of(
          next.trimmedBy(tailUs: next.durationUs - d),
          cutoutFill: project.background.colorValue,
        ).toMap(),
        'fadeInUs': d,
        'fadeOutUs': 0,
        'startUs': start,
        'hasVideo': true,
      });
    }
  }
  if (windows.isEmpty) return null;
  PreviewSegment piece(int i) {
    final c = clips[i];
    final key = project.speedKey(i);
    final copy = key.isEmpty ? null : transitionFiles[key];
    if (copy != null) {
      return PreviewSegment(
        copy,
        head[i],
        c.durationUs - tail[i],
        fileDurationUs: c.durationUs,
        gradeOf: c.grade == null ? null : c,
      );
    }
    return PreviewSegment.of(
      c.trimmedBy(headUs: head[i], tailUs: tail[i]),
      cutoutFill: project.background.colorValue,
    );
  }

  return BlendLayers(
    [
      for (var i = 0; i < n; i++)
        if (clips[i].isMedia) piece(i),
    ],
    windows,
    audio,
  );
}

/// One picture-in-picture layer for Android: a picture layer as long as the
/// video, holding the track's clips at their times (sized to their box) and
/// unseen filler from the main video in between (Media3 can't leave gaps
/// in HDR), plus where and when each clip shows.
class PipLayerPlan {
  const PipLayerPlan(this.segments, this.windows);

  final List<Map<String, Object?>> segments;
  final List<Map<String, Object?>> windows;
}

/// The picture-in-picture layers, lined up with [base] (the main layer).
List<PipLayerPlan> pipLayersOf(
  Project project,
  List<PreviewSegment> base, {
  required int canvasWidth,
  required int canvasHeight,
}) {
  final videoUs = base.fold(0, (t, s) => t + s.timelineUs);

  // The main layer's pieces from [from] to [to], as silent tiny filler.
  List<Map<String, Object?>> filler(int from, int to) {
    final out = <Map<String, Object?>>[];
    var t = 0;
    for (final s in base) {
      final end = t + s.timelineUs;
      final a = math.max(from, t), b = math.min(to, end);
      if (b > a) {
        out.add({
          ...s.toMap(),
          'inUs': s.inUs + ((a - t) * s.speed).round(),
          'outUs': s.inUs + ((b - t) * s.speed).round(),
          'fadeInUs': 0,
          'fadeOutUs': 0,
          'opacity': 1.0,
          'boxW': 32,
          'boxH': 18,
          'silent': true,
        });
      }
      t = end;
    }
    return out;
  }

  final layers = <PipLayerPlan>[];
  for (final track in project.overlayTracks) {
    final segments = <Map<String, Object?>>[];
    final windows = <Map<String, Object?>>[];
    var cursor = 0;
    final clips = [...track.clips]
      ..sort((a, b) => a.startUs.compareTo(b.startUs));
    for (var clip in clips) {
      final pip = clip.pip;
      if (!clip.isMedia || pip == null || clip.startUs >= videoUs) continue;
      if (clip.startUs < cursor) continue;
      if (clip.endUs > videoUs) {
        clip = clip.trimmedBy(tailUs: clip.endUs - videoUs);
      }
      if (clip.startUs > cursor) segments.addAll(filler(cursor, clip.startUs));
      final d = clip.displaySize;
      int even(double v) => math.max(2, (v / 2).round() * 2);
      final w = even(pip.size * canvasWidth);
      final h = even(d.width > 0 ? w * d.height / d.width : w * 9 / 16);
      segments.add({
        ...PreviewSegment.of(clip).toMap(),
        'opacity': 1.0,
        'fadeInUs': 0,
        'fadeOutUs': 0,
        'boxW': w,
        'boxH': h,
        'silent': true,
        if (pip.cutout) 'cutout': true,
      });
      windows.add({
        'startUs': clip.startUs,
        'endUs': clip.startUs + clip.durationUs,
        'x': pip.x,
        'y': pip.y,
        'w': w / canvasWidth,
        'h': h / canvasHeight,
        'angle': pip.angle,
        'opacity': clip.opacity,
        'blend': pip.blend.index,
      });
      cursor = clip.startUs + clip.durationUs;
    }
    if (windows.isEmpty) continue;
    if (cursor < videoUs) segments.addAll(filler(cursor, videoUs));
    layers.add(PipLayerPlan(segments, windows));
  }
  return layers;
}

/// One dip through a colour on the timeline. [shape]: 0 to the colour and
/// back (between clips), 1 from the colour (the start), 2 to it (the end).
typedef Dip = ({int startUs, int durationUs, int color, int shape});

/// How much of [d]'s colour covers the picture at [timeUs] (0–1).
double dipAmount(Dip d, int timeUs) {
  if (timeUs < d.startUs || timeUs >= d.startUs + d.durationUs) return 0;
  final p = (timeUs - d.startUs) / d.durationUs;
  return switch (d.shape) {
    1 => 1 - p,
    2 => p,
    _ => 1 - (2 * p - 1).abs(),
  };
}

/// A custom-zoom piece as sent to the phone's export.
Map<String, Object?> zoomSpanMap(ZoomSpan z) => {
  'startUs': z.startUs,
  'endUs': z.endUs,
  'from': z.from.toJson(),
  'to': z.to.toJson(),
};

/// [d] as sent to the phone's player and export.
Map<String, Object?> dipMap(Dip d) => {
  'startUs': d.startUs,
  'durationUs': d.durationUs,
  'color': d.color,
  'shape': d.shape,
};

/// Where the dips through black/white happen on the timeline: every
/// transition without a pre-rendered copy, or with [blend] only the
/// "through black/white" ones. Mixing kinds dip through black as a
/// stand-in.
List<Dip> dipsOf(
  Project project, {
  Map<String, String> transitionFiles = const {},
  bool blend = false,
}) {
  final ps = project.placementsOn(project.mainTrack);
  final clips = project.mainTrack.clips;
  final open = project.openingUs, close = project.closingUs;
  return [
    if (open > 0)
      (
        startUs: 0,
        durationUs: open,
        color: project.opening!.kind.dipColor,
        shape: 1,
      ),
    if (close > 0 && ps.isNotEmpty)
      (
        startUs: ps.last.endUs - close,
        durationUs: close,
        color: project.closing!.kind.dipColor,
        shape: 2,
      ),
    for (var i = 0; i + 1 < ps.length; i++)
      if (project.transitionUsAfter(i) > 0 &&
          transitionFiles[project.transitionKey(i)] == null &&
          (!blend || clips[i].transition!.kind.isDip))
        (
          startUs: ps[i + 1].startUs,
          durationUs: project.transitionUsAfter(i),
          color: clips[i].transition!.kind.dipColor,
          shape: 0,
        ),
  ];
}

/// Plays one audio-track clip during preview.
abstract class ClipAudioPlayer {
  Future<void> open(String source);

  /// Jumps to [sourceUs] in the file.
  Future<void> seek(int sourceUs);
  Future<void> play();
  Future<void> pause();

  /// 0.0–1.0 (preview can't go louder than the file).
  Future<void> setVolume(double volume);
  Future<void> setRate(double rate);

  /// The clip's sound effects (null: none). Can change while playing.
  Future<void> setEffects(AudioFx? fx);
  Future<void> dispose();
}

/// Plays one picture-in-picture clip in the preview. Times are timeline
/// time from the start of the clip.
abstract class OverlayPlayer {
  /// The picture, upright, filling its box (turn, mirror and crop are added
  /// by the screen).
  Widget buildView(BuildContext context);

  /// Loads the clip's part of its file (from [PreviewSegment.of]).
  /// [cutout]: hide all but the people (where supported).
  Future<void> open(PreviewSegment segment, {bool cutout = false});
  Future<void> seek(int offsetUs, {bool exact = true});
  Future<void> play();
  Future<void> pause();

  /// 0.0–1.0.
  Future<void> setVolume(double volume);
  Future<void> dispose();
}

/// What the preview's frame-by-frame effects are doing.
class PreviewStatus {
  const PreviewStatus({this.busy, this.busyMs = 0, this.error, this.copies});

  /// Smooth-preview copies being made, in words, if any.
  final String? copies;

  /// The effect a frame is waiting for (e.g. 'Eye color'), if any.
  final String? busy;

  /// How long that frame has waited.
  final int busyMs;

  /// The last problem, in words.
  final String? error;

  static const idle = PreviewStatus();
}

/// Shows the edit while editing.
abstract class PreviewPlayer {
  /// The video picture.
  Widget buildView(BuildContext context);

  /// Replaces what is being previewed. The playhead position is kept.
  /// [canvasWidth]/[canvasHeight] give the output shape.
  Future<void> setTimeline(
    List<PreviewSegment> segments, {
    int canvasWidth = 1920,
    int canvasHeight = 1080,
    BlendLayers? blends,
  });

  /// True if this player mixes clips during transitions itself (it then
  /// gets [segmentsOf] with `blend: true` plus [blendLayersOf]).
  bool get blendsTransitions;

  /// True if the player itself draws turn/mirror/crop/opacity and the black
  /// bars for these segments (the picture then fills the whole canvas).
  /// False means the screen applies them around the plain video.
  bool drawsEffects(List<PreviewSegment> segments);

  Future<void> play();
  Future<void> pause();

  /// While paused, the player is tuned for many quick jumps (scrubbing and
  /// frame stepping); it is switched off before playing.
  Future<void> setScrubbing(bool on);

  /// True if the player draws filters itself and can change their values
  /// live (by clip id) without rebuilding.
  bool get gradesLive;
  Future<void> setGrades(Map<int, List<double>> grades);

  /// Frees the player's decoders (while exporting). The next [setTimeline]
  /// starts it again.
  Future<void> suspend();

  /// Jumps to a timeline position. [exact] lands on the exact frame (slower);
  /// otherwise a quick-to-reach frame (a key frame) up to [toleranceUs] away
  /// may be shown instead, for fast scrubbing.
  Future<void> seek(int timeUs, {bool exact = true, int toleranceUs = 0});

  /// Current timeline position.
  Future<int> position();

  /// What frame-by-frame effects (Eye color, Outfit, Recolor) are doing.
  Future<PreviewStatus> status();

  /// Forgets the last [PreviewStatus.error] (once it has been read).
  Future<void> clearError();

  /// Loudness of the video's own sound (0.0–1.0).
  Future<void> setVolume(double volume);

  Future<void> dispose();
}

enum ExportState { preparing, running, finishing, done, failed, cancelled }

class ExportProgress {
  const ExportProgress(
    this.state, {
    this.fraction = 0,
    this.message,
    this.outputLocation,
    this.verification,
  });

  final ExportState state;

  /// 0.0 to 1.0.
  final double fraction;

  /// Error or status text.
  final String? message;

  /// Where the finished file was saved (shown to the user).
  final String? outputLocation;

  /// Result of checking the finished file. `null` until done.
  final ExportVerification? verification;

  bool get finished =>
      state == ExportState.done ||
      state == ExportState.failed ||
      state == ExportState.cancelled;
}

/// Checks a finished export against what was expected, so a broken file
/// (missing or frozen frames) is caught before it gets shared.
class ExportVerification {
  const ExportVerification({
    required this.expectedFrames,
    required this.actualFrames,
    required this.expectedDurationUs,
    required this.actualDurationUs,
    this.isHdr,
    this.toleranceFrames,
  });

  /// How many frames the count may differ by (rounding at cuts). Defaults to
  /// a small allowance based on length.
  final int? toleranceFrames;

  final int expectedFrames;
  final int actualFrames;
  final int expectedDurationUs;
  final int actualDurationUs;

  /// HDR signalling found in the file (null if it couldn't be read).
  final bool? isHdr;

  /// True when the frame count matches (within [toleranceFrames]).
  bool get ok {
    final tolerance =
        toleranceFrames ?? (expectedFrames / 600).ceil().clamp(1, 3);
    return (actualFrames - expectedFrames).abs() <= tolerance;
  }

  String describe() => ok
      ? 'Checked: $actualFrames frames, as expected.'
      : 'Warning: expected $expectedFrames frames but the file has '
            '$actualFrames. Please check the video before sharing it.';
}

/// The pictures of one text overlay, drawn by the app for the exporters.
class TextImages {
  const TextImages({
    required this.fullPath,
    required this.width,
    required this.height,
    this.typewriterPaths = const [],
  });

  /// The whole text (transparent PNG).
  final String fullPath;
  final int width;
  final int height;

  /// For typewriter animations: the picture with i letters at index i (all
  /// the same size as the full one). Empty otherwise.
  final List<String> typewriterPaths;

  Map<String, Object?> toMap() => {
    'full': fullPath,
    'width': width,
    'height': height,
    'typewriter': typewriterPaths,
  };
}

class ExportRequest {
  const ExportRequest({
    required this.project,
    required this.settings,
    required this.fileName,
    this.textImages = const {},
  });

  /// Pictures of the text overlays, by clip id.
  final Map<int, TextImages> textImages;

  final Project project;
  final ExportSettings settings;

  /// File name without folder, e.g. "My trip 2026-11-09 1530.mp4".
  final String fileName;
}

/// A running export.
abstract class ExportJob {
  Stream<ExportProgress> get progress;
  ExportProgress get latest;
  Future<void> cancel();
}

/// What a platform can do: import, examine, preview and export media.
abstract class MediaEngine {
  /// False on platforms without a video engine (e.g. tests): the app then
  /// only offers the demo project.
  bool get supportsMedia;

  /// Asks the user to choose videos.
  Future<List<PickedMedia>> pickVideos();

  /// Asks the user to choose music, sounds, or videos whose sound to use.
  Future<List<PickedMedia>> pickAudio();

  /// Reads size, frame rate, HDR type and so on (works for sound-only
  /// files too: then [MediaInfo.hasVideo] is false).
  Future<MediaInfo> probe(String source);

  /// The loudness outline of a file's sound: 100 values per second, each
  /// 0–255. Empty if the file has no sound.
  Future<Uint8List> waveform(String source);

  /// Writes the sound of [source] from [inUs] to [outUs] to [output] for
  /// speech recognition: 16,000 samples a second, mono, 32-bit floats.
  Future<void> speechAudio(String source, int inUs, int outUs, String output);

  ClipAudioPlayer createAudioPlayer();

  /// Small preview images at the given source times. Returns one file path
  /// per requested time (null where a frame couldn't be made).
  Future<List<String?>> thumbnails(
    String source,
    MediaInfo info,
    List<int> timesUs, {
    int height = 120,
    // The exact frame at each time (slower) rather than the nearest key
    // frame.
    bool exact = false,
  });

  /// Prepares a backwards copy of [clip]'s range (see [ReverseProxy]).
  /// [onProgress] receives 0.0–1.0. Throws if this platform can't do it.
  Future<ReverseProxy> prepareReverse(
    Clip clip, {
    void Function(double fraction)? onProgress,
  });

  /// Follows one face through [clip] (face lock): the one nearest [tapX],
  /// [tapY] (fractions of the upright picture) at the start, or the
  /// biggest. [onProgress] receives 0.0–1.0. Throws if this platform can't
  /// (see [supportsFaceLock]) or when [cancelFaceTrack] stops it.
  Future<List<FacePoint>> trackFace(
    Clip clip, {
    required String model,
    double? tapX,
    double? tapY,
    void Function(double fraction)? onProgress,
  }) => Future.error(UnsupportedError('Face lock needs the phone app'));

  /// Stops [trackFace].
  Future<void> cancelFaceTrack() async {}

  /// Whether faces can be found here (the Windows version can still export
  /// clips whose face was found on the phone).
  bool get supportsFaceLock => false;

  /// Whether colored or blurred backgrounds can be exported here.
  bool get supportsBackgrounds;

  /// Whether transitions are pre-rendered for the preview here.
  bool get supportsAllTransitions;

  /// Renders a small project (a transition with a little either side) to a
  /// preview-quality video file, or returns null if this platform doesn't.
  /// Throws (with a readable reason) if it fails.
  Future<String?> renderPreviewClip(Project project, String key);

  /// Asks the user to choose a folder to save exports to.
  /// Returns an opaque folder reference, or null if cancelled.
  Future<String?> pickOutputFolder();

  /// Removes the timeline pictures made for [sources].
  Future<void> deleteThumbnails(Set<String> sources);

  /// Which of [sources] can no longer be opened (moved, renamed or deleted).
  Future<Set<String>> missingSources(Iterable<String> sources);

  /// Where [source] was filmed, as an ISO 6709 string such as
  /// "+37.4219-122.0840/" (null if not recorded or not readable).
  Future<String?> locationOf(String source) async => null;

  /// The real file name of [source] (e.g. "PXL_20261120_153012345.mp4"),
  /// where the way it was picked hid it; null if unknown.
  Future<String?> realFileName(String source) async => null;

  /// Asks the user to choose a folder to look for missing files in.
  Future<String?> pickSearchFolder();

  /// The video and sound files in [folder] and its subfolders.
  Future<List<PickedMedia>> mediaFilesIn(String folder);

  /// Human-readable name for a folder reference (null = default folder).
  String describeFolder(String? folder);

  /// Explains export limits on this platform for the given settings, or
  /// returns null if they are fine.
  Future<String?> checkExport(Project project, ExportSettings settings);

  PreviewPlayer createPreview();

  /// A player for one picture-in-picture clip in the preview (null where
  /// there's no real video).
  OverlayPlayer? createOverlayPlayer();

  Future<ExportJob> startExport(ExportRequest request);

  /// An export that is still running (e.g. after the app was reopened).
  Future<ExportJob?> runningExport();
}

/// Used where no engine exists (tests, unsupported platforms).
class NoMediaEngine implements MediaEngine {
  const NoMediaEngine();

  @override
  Future<List<FacePoint>> trackFace(
    Clip clip, {
    required String model,
    double? tapX,
    double? tapY,
    void Function(double fraction)? onProgress,
  }) => Future.error(UnsupportedError('Face lock needs the phone app'));

  @override
  Future<void> cancelFaceTrack() async {}

  @override
  bool get supportsFaceLock => false;

  @override
  bool get supportsMedia => false;

  @override
  Future<List<PickedMedia>> pickVideos() async => const [];

  @override
  Future<MediaInfo> probe(String source) =>
      Future.error(UnsupportedError('No video engine on this platform'));

  @override
  Future<List<PickedMedia>> pickAudio() async => const [];

  @override
  Future<Uint8List> waveform(String source) async => Uint8List(0);

  @override
  Future<void> speechAudio(String s, int inUs, int outUs, String output) =>
      Future.error(UnsupportedError('No video engine on this platform'));

  @override
  ClipAudioPlayer createAudioPlayer() =>
      throw UnsupportedError('No video engine on this platform');

  @override
  Future<List<String?>> thumbnails(
    String source,
    MediaInfo info,
    List<int> timesUs, {
    int height = 120,
    bool exact = false,
  }) async => List.filled(timesUs.length, null);

  @override
  Future<String?> pickOutputFolder() async => null;

  @override
  Future<void> deleteThumbnails(Set<String> sources) async {}

  @override
  Future<Set<String>> missingSources(Iterable<String> sources) async => {};

  @override
  Future<String?> realFileName(String source) async => null;

  @override
  Future<String?> locationOf(String source) async => null;

  @override
  Future<String?> pickSearchFolder() async => null;

  @override
  Future<List<PickedMedia>> mediaFilesIn(String folder) async => const [];

  @override
  Future<ReverseProxy> prepareReverse(
    Clip clip, {
    void Function(double fraction)? onProgress,
  }) => Future.error(UnsupportedError('No video engine on this platform'));

  @override
  bool get supportsBackgrounds => true;

  @override
  bool get supportsAllTransitions => true;

  @override
  Future<String?> renderPreviewClip(Project project, String key) async => null;

  @override
  String describeFolder(String? folder) => folder ?? 'Default folder';

  @override
  Future<String?> checkExport(Project project, ExportSettings settings) async =>
      'Exporting is not available on this platform.';

  @override
  OverlayPlayer? createOverlayPlayer() => null;

  @override
  PreviewPlayer createPreview() =>
      throw UnsupportedError('No video engine on this platform');

  @override
  Future<ExportJob> startExport(ExportRequest request) =>
      Future.error(UnsupportedError('No video engine on this platform'));

  @override
  Future<ExportJob?> runningExport() async => null;
}

/// Text overlays as the Android exporter needs them: timing (cut to the
/// video's length), position, animations and pictures.
List<Map<String, Object?>> textLayersFor(
  Project project,
  Map<int, TextImages> images,
) {
  // The video's length (transitions make it shorter than the clips added up).
  final ps = project.placementsOn(project.mainTrack);
  final videoUs = ps.isEmpty ? 0 : ps.last.endUs;
  return [
    for (final t in project.textTracks)
      for (final c in t.clips)
        if (c.text != null && images[c.id] != null && c.startUs < videoUs)
          {
            ...images[c.id]!.toMap(),
            'startUs': c.startUs,
            'durationUs': (c.durationUs < videoUs - c.startUs)
                ? c.durationUs
                : videoUs - c.startUs,
            'x': c.text!.x,
            'y': c.text!.y,
            'animIn': c.text!.animIn.name,
            'animInUs': c.text!.animInUs,
            'animOut': c.text!.animOut.name,
            'animOutUs': c.text!.animOutUs,
            'charCount': c.text!.text.runes.length,
          },
  ];
}
