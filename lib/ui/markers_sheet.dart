import 'package:flutter/material.dart';

import '../model/beats.dart';
import '../model/project.dart';
import '../model/timecode.dart';
import 'audio_preview.dart';
import 'editor_controller.dart';
import 'tool_panel.dart';

/// Markers on the selected clip: add one at the playhead, find the beats
/// of its sound, rename, nudge or delete them; for sound and
/// picture-in-picture clips, line them up with the main video's markers
/// (or the main video with theirs).
Future<void> showMarkersSheet(
  BuildContext context,
  EditorController c,
  WaveformCache? waves,
) {
  final id = c.selectedClipId;
  if (id == null) return Future.value();
  c.pause();
  return showToolPanel(
    context,
    title: 'Markers',
    builder: (context) => _MarkersPanel(c: c, clipId: id, waves: waves),
  );
}

bool _addAt(EditorController c, int clipId, int timeUs) {
  final p = c.project.placementOf(clipId);
  if (p == null || timeUs < p.startUs || timeUs >= p.endUs) return false;
  final at = p.clip.sourceTimeAt(timeUs - p.startUs);
  final list = [
    for (final m in p.clip.markers)
      if ((m.sourceUs - at).abs() > 1000) m,
    ClipMarker(at),
  ]..sort((a, b) => a.sourceUs.compareTo(b.sourceUs));
  c.apply(c.project.updateClip(clipId, (x) => x.copyWith(markers: list)));
  return true;
}

class _MarkersPanel extends StatefulWidget {
  const _MarkersPanel({required this.c, required this.clipId, this.waves});

  final EditorController c;
  final int clipId;
  final WaveformCache? waves;

  @override
  State<_MarkersPanel> createState() => _MarkersPanelState();
}

class _MarkersPanelState extends State<_MarkersPanel> {
  int _every = 1;
  double _sensitivity = 0.5;

  EditorController get c => widget.c;

  void _set(List<ClipMarker> list) {
    list.sort((a, b) => a.sourceUs.compareTo(b.sourceUs));
    c.apply(
      c.project.updateClip(widget.clipId, (x) => x.copyWith(markers: list)),
    );
  }

  void _say(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  void _findBeats(ClipPlacement p) {
    final clip = p.clip;
    final peaks = widget.waves?.peaksFor(clip.sourcePath ?? '');
    if (peaks == null || peaks.isEmpty) {
      _say('The sound is still being read. Try again in a moment.');
      return;
    }
    final lo = (clip.reversed ? clip.sourceInUs : clip.sourceInUs) ~/ 10000;
    final hi = clip.sourceOutUs ~/ 10000;
    final beats = findBeats(
      peaks,
      lo,
      hi,
      every: _every,
      sensitivity: _sensitivity,
    );
    if (beats.isEmpty) {
      _say('No beats stood out in this clip. Try "More" to find softer hits.');
      return;
    }
    // Beats replace the markers inside the clip (others are kept).
    final kept = [
      for (final m in clip.markers)
        if (m.sourceUs < clip.sourceInUs || m.sourceUs > clip.sourceOutUs) m,
    ];
    _set([...kept, for (final b in beats) ClipMarker(b * 10000)]);
    _say(
      'Found ${beats.length} beat${beats.length == 1 ? '' : 's'}. Too many '
      'or too few? Try "Fewer" or "More" and find them again.',
    );
  }

  void _match(bool layerToMain) {
    final (next, problem) = layerToMain
        ? c.project.matchLayerToMain(widget.clipId)
        : c.project.matchMainToLayer(widget.clipId);
    if (next == null) {
      _say(problem ?? 'It could not be done.');
      return;
    }
    c.apply(next);
    _say(
      layerToMain
          ? 'Done: the clip now meets the video\'s markers (Undo to go back).'
          : 'Done: the video now meets this clip\'s markers (Undo to go back).',
    );
  }

  Future<void> _rename(ClipMarker m) async {
    final controller = TextEditingController(text: m.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Marker name'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Used as the chapter title',
          ),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || !mounted) return;
    final clip = c.project.placementOf(widget.clipId)?.clip;
    if (clip == null) return;
    _set([
      for (final x in clip.markers) x == m ? x.copyWith(name: name.trim()) : x,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final p = c.project.placementOf(widget.clipId);
        if (p == null) return const SizedBox.shrink();
        final clip = p.clip;
        final visible = clip.visibleMarkers;
        final layer =
            p.track.kind == TrackKind.overlay ||
            p.track.kind == TrackKind.audio;
        final canAdd = c.playheadUs >= p.startUs && c.playheadUs < p.endUs;
        // (Videos whose sound is unknown are tried too.)
        final hasSound =
            clip.kind == ClipKind.audio ||
            clip.kind == ClipKind.video && (clip.media?.hasAudio ?? true);
        final frame = (c.project.frameUs * clip.speed).round();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  icon: const Icon(Icons.flag_outlined),
                  label: const Text('Add at playhead'),
                  onPressed: canAdd
                      ? () => _addAt(c, widget.clipId, c.playheadUs)
                      : null,
                ),
                if (visible.isNotEmpty)
                  TextButton(
                    onPressed: () => _set([
                      for (final m in clip.markers)
                        if (!visible.any((v) => v.$1 == m)) m,
                    ]),
                    child: const Text('Remove all'),
                  ),
              ],
            ),
            if (hasSound) ...[
              const SizedBox(height: 12),
              Text('Beats', style: theme.textTheme.titleSmall),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final (n, label) in const [
                    (1, 'Every beat'),
                    (2, 'Every 2nd'),
                    (4, 'Every 4th'),
                  ])
                    ChoiceChip(
                      label: Text(label),
                      selected: _every == n,
                      onSelected: (_) => setState(() => _every = n),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final (v, label) in const [
                    (0.2, 'Fewer'),
                    (0.5, 'Normal'),
                    (0.85, 'More'),
                  ])
                    ChoiceChip(
                      label: Text(label),
                      selected: _sensitivity == v,
                      onSelected: (_) => setState(() => _sensitivity = v),
                    ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.graphic_eq),
                    label: const Text('Find beats'),
                    onPressed: () => _findBeats(p),
                  ),
                ],
              ),
            ],
            if (layer) ...[
              const SizedBox(height: 12),
              Text(
                'Line up with the main video',
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => _match(true),
                    child: const Text('Fit this clip to the video'),
                  ),
                  OutlinedButton(
                    onPressed: () => _match(false),
                    child: const Text('Fit the video to this clip'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Each stretch between markers is sped up or slowed down so the '
                'markers meet, in order, starting with the nearest pair. Sound '
                'keeps its pitch.',
                style: theme.textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 8),
            if (visible.isEmpty)
              Text(
                'No markers on this clip yet. Markers on the main video also '
                'become chapters in the exported video.',
                style: theme.textTheme.bodySmall,
              )
            else
              for (final (i, (m, off)) in visible.indexed)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    radius: 13,
                    backgroundColor: const Color(0xFFFFD54F),
                    child: Text(
                      '${i + 1}',
                      style: const TextStyle(color: Colors.black, fontSize: 12),
                    ),
                  ),
                  title: Text(m.name.isEmpty ? 'Marker ${i + 1}' : m.name),
                  subtitle: Text(
                    formatTimecode(p.startUs + off, c.project.frameRate),
                  ),
                  onTap: () => c.seek(p.startUs + off, exact: true),
                  trailing: PopupMenuButton<String>(
                    onSelected: (v) {
                      final others = [
                        for (final x in clip.markers)
                          if (x != m) x,
                      ];
                      switch (v) {
                        case 'rename':
                          _rename(m);
                        case 'earlier':
                          _set([
                            ...others,
                            m.copyWith(
                              sourceUs:
                                  m.sourceUs - (clip.reversed ? -frame : frame),
                            ),
                          ]);
                        case 'later':
                          _set([
                            ...others,
                            m.copyWith(
                              sourceUs:
                                  m.sourceUs + (clip.reversed ? -frame : frame),
                            ),
                          ]);
                        case 'delete':
                          _set(others);
                      }
                    },
                    itemBuilder: (context) => const [
                      PopupMenuItem(value: 'rename', child: Text('Rename')),
                      PopupMenuItem(
                        value: 'earlier',
                        child: Text('1 frame earlier'),
                      ),
                      PopupMenuItem(
                        value: 'later',
                        child: Text('1 frame later'),
                      ),
                      PopupMenuItem(value: 'delete', child: Text('Delete')),
                    ],
                  ),
                ),
          ],
        );
      },
    );
  }
}
