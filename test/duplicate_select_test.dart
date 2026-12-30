import 'package:flutter_test/flutter_test.dart';
import 'package:video_editor/model/project.dart';
import 'package:video_editor/model/timecode.dart';
import 'package:video_editor/ui/editor_controller.dart';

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

void main() {
  test('after Copy the new copy is selected', () {
    final c = EditorController(
      Project.empty(
        id: 'p',
        frameRate: 30,
      ).insertMedia([video('a', 4), video('b', 3)]),
    );
    final a = c.project.mainTrack.clips.first.id;
    c.select(a);
    c.duplicateSelected();
    final clips = c.project.mainTrack.clips;
    expect(clips.length, 3);
    expect(clips[1].name, 'a');
    expect(c.selected?.clip.id, clips[1].id);
    expect(c.selected?.clip.id, isNot(a));
    // The playhead is on the copy's last frame (it runs 4-8 s at 30 fps).
    expect(c.playheadUs, frameStartUs(239, 30));

    // Undo removes the copy.
    c.undo();
    expect(c.project.mainTrack.clips.length, 2);
  });
}
