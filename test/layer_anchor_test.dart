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
  sourceInUs: 10 * s,
  sourceOutUs: (10 + seconds) * s,
);

/// Main video a (0-4 s) and b (4-8 s), a text at 5 s (1 s into b) and a
/// sound clip at 1 s (in a).
EditorController setUp() {
  var p = Project.empty(id: 'p', frameRate: 30)
      .insertMedia([video('a', 4), video('b', 4)])
      .addText(Clip.text(const TextSpec(text: 'Hi'), startUs: 5 * s))
      .addAudio(
        Clip(
          id: 0,
          kind: ClipKind.audio,
          name: 'music',
          sourcePath: 'music.mp3',
          media: const MediaInfo(durationUs: 30 * s, width: 0, height: 0),
          sourceDurationUs: 30 * s,
          sourceInUs: 0,
          sourceOutUs: 2 * s,
          startUs: 1 * s,
        ),
      );
  return EditorController(p);
}

int startOf(EditorController c, String name) => [
  for (final t in [...c.project.textTracks, ...c.project.audioTracks])
    for (final x in t.clips)
      if (x.name == name) x.startUs,
].single;

int idOf(EditorController c, String name) =>
    c.project.mainTrack.clips.firstWhere((x) => x.name == name).id;

void main() {
  test('adding a clip earlier moves the layers with their frames', () {
    final c = setUp();
    c.apply(c.project.insertMedia([video('intro', 2)], index: 0));
    expect(startOf(c, 'Hi'), 7 * s);
    expect(startOf(c, 'music'), 3 * s);
    c.undo();
    expect(startOf(c, 'Hi'), 5 * s);
    expect(startOf(c, 'music'), 1 * s);
  });

  test('speeding up an earlier clip pulls later layers in', () {
    final c = setUp();
    c.apply(c.project.updateClip(idOf(c, 'a'), (x) => x.copyWith(speed: 2)));
    // a is now 2 s long: b starts at 2 s, the text 1 s into it.
    expect(startOf(c, 'Hi'), 3 * s);
    // The sound sat 1 s into a (its 1 s of film): now 0.5 s in.
    expect(startOf(c, 'music'), 500000);
  });

  test('slowing the clip a layer is on keeps it on its frame', () {
    final c = setUp();
    c.apply(c.project.updateClip(idOf(c, 'b'), (x) => x.copyWith(speed: 0.5)));
    expect(startOf(c, 'Hi'), 6 * s);
    expect(startOf(c, 'music'), 1 * s);
  });

  test('a moved layer sticks to its new frame', () {
    final c = setUp();
    final text = c.project.textTracks.single.clips.single;
    c.apply(c.project.moveAudioClip(text.id, 2 * s)); // now in a
    expect(startOf(c, 'Hi'), 2 * s);
    c.apply(c.project.insertMedia([video('intro', 3)], index: 0));
    expect(startOf(c, 'Hi'), 5 * s);
  });

  test('a split clip keeps its layers on the right half', () {
    final c = setUp();
    c.apply(c.project.splitAt(6 * s)); // b becomes 4-6 and 6-8
    c.apply(c.project.insertMedia([video('intro', 2)], index: 0));
    expect(startOf(c, 'Hi'), 7 * s);
  });

  test('anchors are saved with the project', () {
    final c = setUp();
    final text = c.project.textTracks.single.clips.single;
    expect(text.anchor, isNotNull);
    final back = Project.fromJson(c.project.toJson());
    expect(back.textTracks.single.clips.single.anchor, text.anchor);
  });

  test('Loop adds a backwards copy right after the clip', () {
    final c = setUp();
    final a = idOf(c, 'a');
    c.select(a);
    final copy = c.loopSelected()!;
    final clips = c.project.mainTrack.clips;
    expect(clips.map((x) => x.id).take(2), [a, copy]);
    expect(clips[1].reversed, isTrue);
    expect(clips[1].sourceInUs, clips[0].sourceInUs);
    expect(c.project.durationUs, 12 * s);
    // Layers after it moved along with their frames.
    expect(startOf(c, 'Hi'), 9 * s);
    // One undo step.
    c.undo();
    expect(c.project.mainTrack.clips.length, 2);
  });

  test(
    'deleting a main clip deletes the text on it, keeps sound elsewhere',
    () {
      final c = setUp(); // a 0-4 s, b 4-8 s; 'Hi' at 5 s (on b); music at 1 s
      final b = c.project.mainTrack.clips[1].id;
      c.select(b);
      c.deleteSelected();
      expect(c.project.textTracks.expand((t) => t.clips), isEmpty);
      expect(startOf(c, 'music'), 1 * s);
      c.undo();
      expect(startOf(c, 'Hi'), 5 * s);
    },
  );

  test('deleting a main clip keeps text on other clips', () {
    final c = setUp();
    c.select(c.project.mainTrack.clips[0].id);
    c.deleteSelected();
    expect(startOf(c, 'Hi'), 1 * s); // b moved up 4 s, and its text too
    // The sound started on a and ended on a: it went with it.
    expect(c.project.audioTracks.expand((t) => t.clips), isEmpty);
  });

  test('a layer running on into the next clip keeps that part', () {
    final c = setUp(); // a 0-4 s, b 4-8 s
    final music = c.project.audioTracks.single.clips.single;
    // Music from 3 s to 6 s: 1 s on a, 2 s on b.
    c.apply(c.project.moveAudioClip(music.id, 3 * s));
    c.apply(c.project.trimEnd(music.id, 1 * s));
    expect(startOf(c, 'music'), 3 * s);
    c.select(idOf(c, 'a'));
    c.deleteSelected();
    final m = c.project.audioTracks.single.clips.single;
    // Now starts where b starts (0 s), without its first second.
    expect(m.startUs, 0);
    expect(m.durationUs, 2 * s);
    expect(m.sourceInUs, 1 * s);
    // And it stays with b's first frame.
    c.apply(c.project.insertMedia([video('intro', 2)], index: 0));
    expect(startOf(c, 'music'), 2 * s);
  });
}
