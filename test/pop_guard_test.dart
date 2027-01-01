import 'package:flutter_test/flutter_test.dart';
import 'package:video_editor/model/project.dart';
import 'package:video_editor/model/timecode.dart';

const s = usPerSecond;

Clip video(String name, {int inS = 0, int outS = 4}) => Clip(
  id: 0,
  kind: ClipKind.video,
  name: name,
  sourcePath: '$name.mp4',
  media: const MediaInfo(
    durationUs: 60 * s,
    width: 1920,
    height: 1080,
    hasAudio: true,
  ),
  sourceDurationUs: 60 * s,
  sourceInUs: inS * s,
  sourceOutUs: outS * s,
);

void main() {
  test('hard cuts get tiny fades; a plain split does not', () {
    var p = Project.empty(
      id: 'p',
      frameRate: 30,
    ).insertMedia([video('a', outS: 6), video('b')]);
    // Split a at 3 s: a1 and a2 carry on the same recording.
    p = p.splitAt(3 * s, clipId: p.mainTrack.clips.first.id);
    final clips = p.withPopGuards().mainTrack.clips;
    expect(clips.length, 3);
    const g = Project.popGuardUs;
    expect(clips[0].fadeInUs, g); // the very start
    expect(clips[0].fadeOutUs, 0); // the split: no jump in the sound
    expect(clips[1].fadeInUs, 0);
    expect(clips[1].fadeOutUs, g); // a → b: a hard cut
    expect(clips[2].fadeInUs, g);
    expect(clips[2].fadeOutUs, g); // the very end
  });

  test('longer fades are kept', () {
    var p = Project.empty(id: 'p', frameRate: 30).insertMedia([video('a')]);
    p = p.updateClip(
      p.mainTrack.clips.first.id,
      (x) => x.copyWith(fadeInUs: s),
    );
    final c = p.withPopGuards().mainTrack.clips.single;
    expect(c.fadeInUs, s);
    expect(c.fadeOutUs, Project.popGuardUs);
  });
}
