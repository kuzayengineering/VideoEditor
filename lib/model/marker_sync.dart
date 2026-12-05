import 'dart:math' as math;

import 'project.dart';

/// A marker on the main video, where it is on the timeline.
class TimelineMarker {
  const TimelineMarker(this.timeUs, this.clipId, this.marker);

  final int timeUs;
  final int clipId;
  final ClipMarker marker;
}

/// Lining clips up by their markers: a sound or picture-in-picture clip is
/// cut at its markers and each piece sped up or slowed down so its markers
/// land on the main video's (or the other way round), e.g. a song's beats
/// on a dance video's moves. Sound keeps its pitch at any speed.
extension MarkerSync on Project {
  /// The main video's markers, in timeline order.
  List<TimelineMarker> get mainMarkers => [
    for (final p in placementsOn(mainTrack))
      for (final (m, off) in p.clip.visibleMarkers)
        TimelineMarker(p.startUs + off, p.clip.id, m),
  ]..sort((a, b) => a.timeUs.compareTo(b.timeUs));

  /// Chapters for export: (start, title), from the main video's markers,
  /// with one at the start if the first marker isn't there.
  List<(int, String)> get chapters {
    final ms = mainMarkers;
    if (ms.isEmpty) return const [];
    final out = <(int, String)>[];
    if (ms.first.timeUs > frameUs) out.add((0, 'Start'));
    for (final m in ms) {
      if (out.isNotEmpty && m.timeUs - out.last.$1 < frameUs) continue;
      out.add((
        m.timeUs,
        m.marker.name.isEmpty ? 'Chapter ${out.length + 1}' : m.marker.name,
      ));
    }
    return out;
  }

  int _nearest(List<int> times, int t) {
    var best = 0;
    for (var i = 1; i < times.length; i++) {
      if ((times[i] - t).abs() < (times[best] - t).abs()) best = i;
    }
    return best;
  }

  /// Replaces the clip with [pieces] on its row (a new row of the same kind
  /// if they don't fit there).
  Project _replaceOnRow(ClipPlacement p, List<Clip> pieces) {
    final others = [
      for (final c in p.track.clips)
        if (c.id != p.clip.id) c,
    ];
    final fits = pieces.every(
      (n) => others.every((c) => n.endUs <= c.startUs || n.startUs >= c.endUs),
    );
    List<Track> swap(List<Track> rows, Track t) => [
      for (final r in rows) r.id == t.id ? t : r,
    ];
    if (fits) {
      final row = p.track.withClips(
        [...others, ...pieces]..sort((a, b) => a.startUs.compareTo(b.startUs)),
      );
      return p.track.kind == TrackKind.overlay
          ? copyWith(overlayTracks: swap(overlayTracks, row))
          : copyWith(audioTracks: swap(audioTracks, row));
    }
    final emptied = p.track.withClips(others);
    final row = Track(
      id: nextId,
      kind: p.track.kind,
      clips: List.unmodifiable(pieces),
    );
    return p.track.kind == TrackKind.overlay
        ? copyWith(
            overlayTracks: [...swap(overlayTracks, emptied), row],
            nextId: nextId + 1,
          )
        : copyWith(
            audioTracks: [...swap(audioTracks, emptied), row],
            nextId: nextId + 1,
          );
  }

  String? _layerProblem(ClipPlacement? p) {
    if (p == null) return 'Select a sound or picture-in-picture clip.';
    if (p.track.kind != TrackKind.overlay && p.track.kind != TrackKind.audio) {
      return 'Select a sound or picture-in-picture clip.';
    }
    if (p.clip.reversed) return 'Un-reverse the clip first.';
    if (p.clip.visibleMarkers.isEmpty) return 'Add markers to this clip first.';
    if (mainMarkers.isEmpty) return 'Add markers to the main video first.';
    return null;
  }

  static String _speedText(double s) => '${s.toStringAsFixed(2)}×';

  /// Cuts clip [clipId] (sound or picture in picture) at its markers and
  /// changes each piece's speed so its markers land on the main video's
  /// markers, in order, starting with the main marker nearest its first.
  /// Before the first and after the last pair it keeps its own speed.
  /// Returns the new project, or why it can't be done.
  (Project?, String?) matchLayerToMain(int clipId) {
    final p = placementOf(clipId);
    final problem = _layerProblem(p);
    if (problem != null) return (null, problem);
    final clip = p!.clip;
    final own = [for (final (m, _) in clip.visibleMarkers) m.sourceUs];
    final main = [for (final m in mainMarkers) m.timeUs];
    final firstAt =
        p.startUs + ((own.first - clip.sourceInUs) / clip.speed).round();
    final j0 = _nearest(main, firstAt);
    final n = math.min(own.length, main.length - j0);

    // Each piece: source range, speed, timeline start.
    final pieces = <(int, int, double, int)>[];
    final v0 = clip.speed;
    var headIn = clip.sourceInUs;
    var headStart = main[j0] - ((own.first - headIn) / v0).round();
    if (headStart < 0) {
      headIn += (-headStart * v0).round();
      headStart = 0;
    }
    pieces.add((headIn, own.first, v0, headStart));
    for (var k = 0; k + 1 < n; k++) {
      final span = main[j0 + k + 1] - main[j0 + k];
      if (span <= 0) continue;
      final speed = (own[k + 1] - own[k]) / span;
      if (speed < Clip.minSpeed - 1e-6 || speed > Clip.maxSpeed + 1e-6) {
        return (
          null,
          'Markers ${k + 1} and ${k + 2} would need ${_speedText(speed)} '
              'speed (it can be ${_speedText(Clip.minSpeed)} to '
              '${_speedText(Clip.maxSpeed)}). Move or remove markers so the '
              'gaps are closer in length.',
        );
      }
      pieces.add((own[k], own[k + 1], speed, main[j0 + k]));
    }
    pieces.add((own[n - 1], clip.sourceOutUs, v0, main[j0 + n - 1]));

    var next = nextId;
    final clips = <Clip>[];
    for (final (a, b, speed, start) in pieces) {
      if (((b - a) / speed) < frameUs) continue;
      final first = clips.isEmpty;
      clips.add(
        clip.copyWith(
          id: first ? clip.id : next++,
          sourceInUs: a,
          sourceOutUs: b,
          speed: speed.clamp(Clip.minSpeed, Clip.maxSpeed).toDouble(),
          startUs: start,
          fadeInUs: first ? clip.fadeInUs : 0,
          fadeOutUs: 0,
        ),
      );
    }
    if (clips.isEmpty) return (null, 'Nothing would be left of the clip.');
    clips[clips.length - 1] = clips.last.copyWith(fadeOutUs: clip.fadeOutUs);
    return (copyWith(nextId: next)._replaceOnRow(p, clips), null);
  }

  /// The other way round: the main video is cut at its markers and each
  /// stretch sped up or slowed down so its markers fall as far apart as
  /// clip [clipId]'s markers; then the clip is moved so the first pair
  /// lines up. Returns the new project, or why it can't be done.
  (Project?, String?) matchMainToLayer(int clipId) {
    final p = placementOf(clipId);
    final problem = _layerProblem(p);
    if (problem != null) return (null, problem);
    final clip = p!.clip;
    final own = [for (final (_, off) in clip.visibleMarkers) p.startUs + off];
    final mainList = mainMarkers;
    final main = [for (final m in mainList) m.timeUs];
    final j0 = _nearest(main, own.first);
    final n = math.min(own.length, main.length - j0);

    // Cut the main video at each paired marker (nothing moves).
    var q = this;
    for (var k = 0; k < n; k++) {
      q = q.splitAt(main[j0 + k]);
    }
    // The main clips between each pair of markers, and their new speed.
    final changes = <int, double>{};
    final placements = q.placementsOn(q.mainTrack);
    for (var k = 0; k + 1 < n; k++) {
      final from = main[j0 + k], to = main[j0 + k + 1];
      final want = own[k + 1] - own[k];
      if (want <= 0 || to <= from) continue;
      final factor = (to - from) / want;
      for (final pl in placements) {
        if (pl.startUs >= from - frameUs ~/ 2 &&
            pl.endUs <= to + frameUs ~/ 2) {
          final s = pl.clip.speed * factor;
          if (s < Clip.minSpeed - 1e-6 || s > Clip.maxSpeed + 1e-6) {
            return (
              null,
              'The main video between markers ${j0 + k + 1} and '
                  '${j0 + k + 2} would need ${_speedText(s)} speed (it can '
                  'be ${_speedText(Clip.minSpeed)} to '
                  '${_speedText(Clip.maxSpeed)}).',
            );
          }
          changes[pl.clip.id] = s;
        }
      }
    }
    for (final e in changes.entries) {
      q = q.setSpeed(e.key, e.value);
    }
    // Move the clip so its first marker meets the main marker again.
    final moved = q.mainMarkers;
    if (j0 >= moved.length) return (q, null);
    final shift = moved[j0].timeUs - own.first;
    final start = math.max(0, p.startUs + shift);
    q = q.updateClip(
      clipId,
      (c) => c.copyWith(startUs: start, anchor: q.anchorAt(start)),
    );
    // Overlapping its neighbours now: a row of its own.
    final after = q.placementOf(clipId)!;
    final clash = after.track.clips.any(
      (c) =>
          c.id != clipId &&
          !(after.clip.endUs <= c.startUs || after.clip.startUs >= c.endUs),
    );
    if (clash) q = q.moveLayerClip(clipId, start, newTrack: true);
    return (q, null);
  }
}
