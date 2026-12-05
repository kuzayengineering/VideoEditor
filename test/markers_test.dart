import 'package:flutter_test/flutter_test.dart';
import 'package:video_editor/model/project.dart';
import 'package:video_editor/model/timecode.dart';

const s = usPerSecond;

Clip video(String name, int seconds) => Clip(
  id: 0,
  kind: ClipKind.video,
  name: name,
  sourcePath: '$name.mp4',
  media: const MediaInfo(durationUs: 60 * s, width: 1920, height: 1080),
  sourceDurationUs: 60 * s,
  sourceInUs: 0,
  sourceOutUs: seconds * s,
);

Clip song(int seconds, {int startUs = 0}) => Clip(
  id: 0,
  kind: ClipKind.audio,
  name: 'song',
  sourcePath: 'song.mp3',
  media: const MediaInfo(
    durationUs: 120 * s,
    width: 0,
    height: 0,
    hasVideo: false,
  ),
  sourceDurationUs: 120 * s,
  sourceInUs: 0,
  sourceOutUs: seconds * s,
  startUs: startUs,
);

/// A 20 s main video with markers at 2, 6 and 8 s.
Project base() {
  var p = Project.empty(id: 'p', frameRate: 30).insertMedia([video('v', 20)]);
  final v = p.mainTrack.clips.first.id;
  p = p.updateClip(
    v,
    (c) => c.copyWith(
      markers: const [ClipMarker(2 * s), ClipMarker(6 * s), ClipMarker(8 * s)],
    ),
  );
  return p;
}

void main() {
  test('markers survive saving and show where they are', () {
    final p = base();
    final again = Project.fromJson(p.toJson());
    expect(again.mainMarkers.map((m) => m.timeUs), [2 * s, 6 * s, 8 * s]);
    expect(again.chapters.first, (0, 'Start'));
    expect(again.chapters.length, 4);
  });

  test('a song is stretched so its markers land on the video\'s', () {
    // Song markers at 1, 3 and 4 s (gaps 2 s and 1 s); video gaps 4 s, 2 s.
    var p = base().addAudio(
      song(10).copyWith(
        markers: const [
          ClipMarker(1 * s),
          ClipMarker(3 * s),
          ClipMarker(4 * s),
        ],
      ),
    );
    final id = p.audioTracks.first.clips.first.id;
    final (q, problem) = p.matchLayerToMain(id);
    expect(problem, isNull);
    final pieces = q!.audioTracks.expand((t) => t.clips).toList()
      ..sort((a, b) => a.startUs.compareTo(b.startUs));
    // Head (0–1 s at 1×), 1–3 s at 0.5×, 3–4 s at 0.5×, tail at 1×.
    expect(pieces.length, 4);
    expect(pieces[0].startUs, 1 * s);
    expect(pieces[1].startUs, 2 * s);
    expect(pieces[1].speed, closeTo(0.5, 1e-9));
    expect(pieces[2].startUs, 6 * s);
    expect(pieces[2].speed, closeTo(0.5, 1e-9));
    expect(pieces[3].startUs, 8 * s);
    expect(pieces[3].speed, 1.0);
  });

  test('impossible speeds are explained, not done', () {
    var p = base().addAudio(
      song(10).copyWith(
        markers: const [ClipMarker(1 * s), ClipMarker(1 * s + 100000)],
      ),
    );
    final id = p.audioTracks.first.clips.first.id;
    final (q, problem) = p.matchLayerToMain(id);
    expect(q, isNull);
    expect(problem, contains('speed'));
  });

  test('the main video is stretched to a song\'s markers', () {
    // Song at 2 s with markers 1 s and 3 s in (timeline 3 s and 5 s):
    // the video's 2→6 s stretch (4 s) must become 2 s long.
    var p = base().addAudio(
      song(
        10,
        startUs: 2 * s,
      ).copyWith(markers: const [ClipMarker(1 * s), ClipMarker(3 * s)]),
    );
    final id = p.audioTracks.first.clips.first.id;
    final (q, problem) = p.matchMainToLayer(id);
    expect(problem, isNull);
    final ms = q!.mainMarkers.map((m) => m.timeUs).toList();
    expect(ms[1] - ms[0], 2 * s);
    // The song moved so its first marker meets the video's first.
    final songNow = q.placementOf(id)!;
    expect(songNow.startUs + 1 * s, ms[0]);
  });
}
