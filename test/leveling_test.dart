import 'package:flutter_test/flutter_test.dart';
import 'package:video_editor/model/project.dart';
import 'package:video_editor/model/timecode.dart';

const s = usPerSecond;

Clip video(String name) => Clip(
  id: 0,
  kind: ClipKind.video,
  name: name,
  sourcePath: '$name.mp4',
  media: const MediaInfo(
    durationUs: 10 * s,
    width: 1920,
    height: 1080,
    hasAudio: true,
  ),
  sourceDurationUs: 10 * s,
  sourceInUs: 0,
  sourceOutUs: 4 * s,
);

void main() {
  test('a clip\'s leveling is saved and sent to the engines', () {
    final fx = AudioFx.none.copyWith(level: 0.5);
    expect(fx.isNeutral, isFalse);
    expect(AudioFx.fromJson(fx.toJson()), fx);
    expect(fx.ffmpegFilters(), contains('acompressor='));
    expect(fx.ffmpegFilters(), contains('alimiter='));
    final level = fx.toEngineMap()['level'] as Map;
    expect(level['ratio'], fx.levelRatio);
    expect(AudioFx.none.toEngineMap().containsKey('level'), isFalse);
  });

  test('the project\'s leveling goes to clips without their own', () {
    var p = Project.empty(
      id: 'p',
      frameRate: 30,
    ).insertMedia([video('a'), video('b')]);
    final b = p.mainTrack.clips[1].id;
    p = p.updateClip(
      b,
      (x) => x.copyWith(audioFx: AudioFx.none.copyWith(level: 0.9)),
    );
    expect(identical(p.leveled(), p), isTrue); // off: nothing changes
    p = p.copyWith(leveling: 0.4);
    expect(Project.fromJson(p.toJson()).leveling, 0.4);
    final played = p.leveled();
    expect(played.mainTrack.clips[0].audioFx!.level, 0.4);
    expect(played.mainTrack.clips[1].audioFx!.level, 0.9); // its own
    expect(p.mainTrack.clips[0].audioFx, isNull); // the saved project
    expect(identical(p.leveled(), played), isTrue); // worked out once
  });
}
