import 'dart:io';

import 'fine_slider.dart';

import 'package:flutter/material.dart';

import '../effects/parts_model.dart';
import '../engine/media_engine.dart';
import '../model/project.dart';
import 'editor_controller.dart';
import 'tool_panel.dart';

const _eyeColors = <(String, int)>[
  ('Blue', 0xFF4A90D9),
  ('Ice blue', 0xFF9AD0F5),
  ('Green', 0xFF3FA34D),
  ('Hazel', 0xFF9C7A3C),
  ('Gray', 0xFF9AA5AE),
  ('Amber', 0xFFE0A030),
  ('Violet', 0xFF8E5CC9),
  ('Red', 0xFFD03030),
];

const _clothColors = <int>[
  0xFF111111, // black
  0xFFFFFFFF, // white
  0xFF9E9E9E, // grey
  0xFFE53935, // red
  0xFFEC407A, // pink
  0xFFAB47BC, // purple
  0xFF1E3A8A, // navy
  0xFF29B6F6, // light blue
  0xFF2E7D32, // green
  0xFFFFB300, // yellow
  0xFFD7B899, // nude
  0xFF6D4C41, // brown
];

/// Eye colour: a new iris colour for the people in the selected clip.
Future<void> showEyeColorSheet(BuildContext context, EditorController c) {
  final id = c.selectedClipId;
  if (id == null) return Future.value();
  c.pause();
  return showToolPanel(
    context,
    title: 'Eye color',
    builder: (context) => _ModelGate(
      c: c,
      models: [DownloadableModel.face],
      intro:
          'Change the color of people\'s eyes, or brighten them. Only the '
          'eye itself changes, not the eyelids.',
      child: (context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final clip = c.project.placementOf(id)?.clip;
          if (clip == null) return const SizedBox.shrink();
          final e = clip.eyeColor ?? const EyeColor();
          final theme = Theme.of(context);
          void set(EyeColor v) =>
              c.apply(c.project.updateClip(id, (x) => x.copyWith(eyeColor: v)));
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RemoveEffectButton(
                label: 'Remove eye color',
                onPressed: clip.eyeColor == null
                    ? null
                    : () => c.apply(
                        c.project.updateClip(
                          id,
                          (x) => x.copyWith(clearEyeColor: true),
                        ),
                      ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('Own color'),
                    selected: e.color == 0,
                    onSelected: (_) => set(e.copyWith(color: 0)),
                  ),
                  for (final (name, col) in _eyeColors)
                    ChoiceChip(
                      avatar: CircleAvatar(backgroundColor: Color(col)),
                      label: Text(name),
                      selected: e.color == col,
                      onSelected: (_) => set(e.copyWith(color: col)),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text('Color strength', style: theme.textTheme.titleSmall),
              FineSlider(
                value: e.strength,
                onChanged: (v) => c.liveEdit(
                  (now) => now.updateClip(
                    id,
                    (x) => x.copyWith(
                      eyeColor: (x.eyeColor ?? const EyeColor()).copyWith(
                        strength: v,
                      ),
                    ),
                  ),
                ),
                onChangeEnd: (_) => c.endLiveEdit(),
              ),
              Text('Brighten', style: theme.textTheme.titleSmall),
              FineSlider(
                value: e.brighten,
                onChanged: (v) => c.liveEdit(
                  (now) => now.updateClip(
                    id,
                    (x) => x.copyWith(
                      eyeColor: (x.eyeColor ?? const EyeColor()).copyWith(
                        brighten: v,
                      ),
                    ),
                  ),
                ),
                onChangeEnd: (_) => c.endLiveEdit(),
              ),
              Text(
                'Brighten lifts the whole eye (whites and color) without '
                'changing its color; it works with or without a new color. '
                'Works best when faces are fairly large and looking towards '
                'the camera. Exports with eye color take longer.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          );
        },
      ),
    ),
  );
}

/// Outfit: tight-fitting clothes on bare skin (shirt, gloves, socks,
/// stockings) that follow the body.
Future<void> showOutfitSheet(BuildContext context, EditorController c) {
  final id = c.selectedClipId;
  if (id == null) return Future.value();
  c.pause();
  return showToolPanel(
    context,
    title: 'Outfit',
    builder: (context) => _ModelGate(
      c: c,
      models: [DownloadableModel.pose, DownloadableModel.parts],
      intro:
          'Add tight-fitting clothes where skin is bare: a shirt, gloves, '
          'socks or stockings, which follow the body as it moves.',
      child: (context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final clip = c.project.placementOf(id)?.clip;
          if (clip == null) return const SizedBox.shrink();
          final o = clip.outfit ?? const Outfit();
          final theme = Theme.of(context);
          void set(Outfit v) =>
              c.apply(c.project.updateClip(id, (x) => x.copyWith(outfit: v)));
          void live(Outfit Function(Outfit o) change) => c.liveEdit(
            (now) => now.updateClip(
              id,
              (x) => x.copyWith(outfit: change(x.outfit ?? const Outfit())),
            ),
          );
          Widget colors(String label, int value, Outfit Function(int) pick) =>
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 6),
                    child: Text(label, style: theme.textTheme.titleSmall),
                  ),
                  SizedBox(
                    height: 40,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        _Swatch(
                          selected: value == 0,
                          onTap: () => set(pick(0)),
                          child: const Icon(Icons.block, size: 18),
                        ),
                        for (final col in _clothColors)
                          _Swatch(
                            selected: value == col,
                            color: Color(col),
                            onTap: () => set(pick(col)),
                          ),
                      ],
                    ),
                  ),
                ],
              );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RemoveEffectButton(
                label: 'Remove outfit',
                onPressed: clip.outfit == null
                    ? null
                    : () => c.apply(
                        c.project.updateClip(
                          id,
                          (x) => x.copyWith(clearOutfit: true),
                        ),
                      ),
              ),
              colors('Shirt', o.shirt, (v) => o.copyWith(shirt: v)),
              if (o.shirt != 0)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(
                    spacing: 8,
                    children: [
                      for (final (n, label) in const [
                        (0, 'No sleeves'),
                        (1, 'Short sleeves'),
                        (2, 'Long sleeves'),
                      ])
                        ChoiceChip(
                          label: Text(label),
                          selected: o.sleeves == n,
                          onSelected: (_) => set(o.copyWith(sleeves: n)),
                        ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Wrap(
                  spacing: 8,
                  children: [
                    for (final pt in OutfitPattern.values)
                      ChoiceChip(
                        label: Text(pt.label),
                        selected: o.pattern == pt,
                        onSelected: (_) => set(o.copyWith(pattern: pt)),
                      ),
                  ],
                ),
              ),
              colors('Gloves', o.gloves, (v) => o.copyWith(gloves: v)),
              colors('Socks', o.socks, (v) => o.copyWith(socks: v)),
              colors('Stockings', o.stockings, (v) => o.copyWith(stockings: v)),
              if (o.stockings != 0) ...[
                const SizedBox(height: 6),
                Text('Stockings reach', style: theme.textTheme.bodySmall),
                Slider(
                  // Left: higher up the thigh; right: just above the knee.
                  min: 0.05,
                  max: 0.9,
                  value: o.stockingTop.clamp(0.05, 0.9),
                  label: o.stockingTop < 0.25
                      ? 'High thigh'
                      : (o.stockingTop < 0.6 ? 'Mid thigh' : 'Above knee'),
                  divisions: 17,
                  onChanged: (v) => live((x) => x.copyWith(stockingTop: v)),
                  onChangeEnd: (_) => c.endLiveEdit(),
                ),
              ],
              const SizedBox(height: 6),
              Text('See-through', style: theme.textTheme.titleSmall),
              FineSlider(
                max: 0.9,
                value: o.sheer.clamp(0.0, 0.9),
                onChanged: (v) => live((x) => x.copyWith(sheer: v)),
                onChangeEnd: (_) => c.endLiveEdit(),
              ),
              Text(
                'Painted onto bare skin, like a skin-tight garment. Works best '
                'with one person, fairly large in the picture; edges may '
                'shimmer in fast movement. Exports with outfits take longer.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          );
        },
      ),
    ),
  );
}

/// Shows [intro] and a download button until [models] are on the device,
/// then [child].
class _ModelGate extends StatefulWidget {
  const _ModelGate({
    required this.c,
    required this.models,
    required this.intro,
    required this.child,
  });

  final EditorController c;
  final List<DownloadableModel> models;
  final String intro;
  final WidgetBuilder child;

  @override
  State<_ModelGate> createState() => _ModelGateState();
}

class _ModelGateState extends State<_ModelGate> {
  bool? _have;
  double? _progress;
  String? _error;

  @override
  void initState() {
    super.initState();
    Future.wait([for (final m in widget.models) m.check()]).then((ok) {
      if (mounted) setState(() => _have = ok.every((x) => x));
    });
  }

  int get _bytes => widget.models
      .where((m) => m.path == null)
      .fold(0, (sum, m) => sum + m.bytes);

  Future<void> _download() async {
    setState(() {
      _progress = 0;
      _error = null;
    });
    try {
      final total = _bytes;
      var done = 0;
      for (final m in widget.models) {
        if (m.path != null) continue;
        await m.ensure(
          onProgress: (f) {
            if (mounted) {
              setState(() => _progress = (done + f * m.bytes) / total);
            }
          },
        );
        done += m.bytes;
      }
      widget.c.refreshPreview();
      if (mounted) setState(() => _have = true);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _progress = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (!Platform.isAndroid) {
      return Text(
        'This works in the phone app for now.',
        style: theme.textTheme.bodyMedium,
      );
    }
    final have = _have;
    if (have == null) return const SizedBox(height: 60);
    if (have) return widget.child(context);
    final mb = (_bytes / 1e6).toStringAsFixed(0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${widget.intro}\n\nIt needs a one-time download of $mb MB '
          '(Google\'s MediaPipe models). After that it works offline, on the '
          'phone: your videos are never uploaded.',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 12),
        if (_progress != null)
          LinearProgressIndicator(value: _progress! > 0 ? _progress : null)
        else
          FilledButton.icon(
            icon: const Icon(Icons.download),
            label: Text('Download ($mb MB)'),
            onPressed: _download,
          ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(
            _error!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ],
      ],
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.selected,
    required this.onTap,
    this.color,
    this.child,
  });

  final bool selected;
  final VoidCallback onTap;
  final Color? color;
  final Widget? child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: InkWell(
      customBorder: const CircleBorder(),
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color,
          border: Border.all(
            color: selected
                ? Theme.of(context).colorScheme.primary
                : Colors.white24,
            width: selected ? 3 : 1,
          ),
        ),
        child: child,
      ),
    ),
  );
}

/// "Remove eye color" (etc.): turns the effect fully off for this clip, so
/// the preview no longer runs it at all.
class RemoveEffectButton extends StatelessWidget {
  const RemoveEffectButton({
    super.key,
    required this.label,
    required this.onPressed,
  });

  final String label;

  /// Null when the clip doesn't have the effect.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: OutlinedButton.icon(
      icon: const Icon(Icons.restart_alt, size: 18),
      label: Text(label),
      onPressed: onPressed,
    ),
  );
}

/// Face lock: the picture moves so a chosen face stays steady (main-track
/// video clips).
Future<void> showFaceLockSheet(
  BuildContext context,
  EditorController c,
  MediaEngine engine,
) {
  final id = c.selectedClipId;
  if (id == null) return Future.value();
  c.pause();
  return showToolPanel(
    context,
    title: 'Face lock',
    builder: (context) => _ModelGate(
      c: c,
      models: [DownloadableModel.face],
      intro:
          'Steady the video on a person\'s face: the picture moves and '
          'zooms in a little so the face stays put while the camera shakes.',
      child: (context) => _FaceLockPanel(c: c, engine: engine, id: id),
    ),
  );
}

class _FaceLockPanel extends StatefulWidget {
  const _FaceLockPanel({
    required this.c,
    required this.engine,
    required this.id,
  });

  final EditorController c;
  final MediaEngine engine;
  final int id;

  @override
  State<_FaceLockPanel> createState() => _FaceLockPanelState();
}

class _FaceLockPanelState extends State<_FaceLockPanel> {
  /// Choosing the face (a new face lock, or "Find again").
  bool _choosing = false;
  File? _frame;
  Offset? _tap;
  double? _progress;
  String? _message;

  EditorController get c => widget.c;

  Clip? get _clip => c.project.placementOf(widget.id)?.clip;

  @override
  void initState() {
    super.initState();
    if (_clip?.faceLock == null) _startChoosing();
  }

  @override
  void dispose() {
    if (_progress != null) widget.engine.cancelFaceTrack();
    super.dispose();
  }

  Future<void> _startChoosing() async {
    setState(() {
      _choosing = true;
      _tap = null;
      _message = null;
    });
    final clip = _clip;
    final p = c.project.placementOf(widget.id);
    if (clip == null || p == null || !clip.isMedia) return;
    final offset = (c.playheadUs - p.startUs).clamp(0, clip.durationUs);
    try {
      final files = await widget.engine.thumbnails(
        clip.sourcePath!,
        clip.media!,
        [clip.sourceTimeAt(offset)],
        height: 480,
        exact: true,
      );
      if (files.first != null && mounted) {
        setState(() => _frame = File(files.first!));
      }
    } catch (_) {}
  }

  Future<void> _find() async {
    final clip = _clip;
    final model = DownloadableModel.face.path;
    if (clip == null || model == null) return;
    setState(() {
      _progress = 0;
      _message = null;
    });
    try {
      final points = await widget.engine.trackFace(
        clip,
        model: model,
        tapX: _tap?.dx,
        tapY: _tap?.dy,
        onProgress: (f) {
          if (mounted && _progress != null) setState(() => _progress = f);
        },
      );
      if (!mounted) return;
      if (points.length < 2) {
        setState(() => _message = 'No face was found in this clip.');
        return;
      }
      // How much of the clip the face was found in.
      final expected = clip.sourceLengthUs / FaceLock.gridUs + 1;
      final share = (points.length / expected * 100).clamp(0, 100).round();
      final old = _clip?.faceLock;
      c.apply(
        c.project.updateClip(
          widget.id,
          (x) => x.copyWith(
            faceLock: FaceLock(
              points: points,
              strength: old?.strength ?? 0.7,
              zoom: old?.zoom,
            ),
          ),
        ),
      );
      setState(() {
        _choosing = false;
        _message = share >= 95
            ? null
            : 'The face was found in $share% of the clip; where it was '
                  'missing, the picture glides between the nearest places '
                  'it was seen.';
      });
    } catch (e) {
      if (mounted) {
        setState(
          () => _message = '$e'.contains('cancelled')
              ? null
              : 'Finding the face failed: $e',
        );
      }
    } finally {
      if (mounted) setState(() => _progress = null);
    }
  }

  void _setLock(FaceLock Function(FaceLock) change, {bool live = false}) {
    if (live) {
      c.liveEdit(
        (now) => now.updateClip(
          widget.id,
          (x) => x.faceLock == null
              ? x
              : x.copyWith(faceLock: change(x.faceLock!)),
        ),
      );
    } else {
      c.apply(
        c.project.updateClip(
          widget.id,
          (x) => x.faceLock == null
              ? x
              : x.copyWith(faceLock: change(x.faceLock!)),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final clip = _clip;
        if (clip == null) return const SizedBox.shrink();
        final lock = clip.faceLock;
        final busy = _progress != null;
        final note = _message == null
            ? null
            : Text(
                _message!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color:
                      _message!.startsWith('Finding') ||
                          _message!.startsWith('No face')
                      ? theme.colorScheme.error
                      : null,
                ),
              );
        if (_choosing || lock == null) {
          final m = clip.media;
          // (The file's upright shape, before the clip's own turning.)
          final aspect = m == null || m.height == 0
              ? 16 / 9
              : m.width / m.height;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Tap the face to follow, then Find the face. (Without a '
                'tap, the biggest face is followed.) The phone looks '
                'through the whole clip once; it can take about as long as '
                'the clip.',
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 10),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: AspectRatio(
                    aspectRatio: aspect,
                    child: LayoutBuilder(
                      builder: (context, box) => GestureDetector(
                        onTapDown: busy
                            ? null
                            : (d) => setState(
                                () => _tap = Offset(
                                  (d.localPosition.dx / box.maxWidth).clamp(
                                    0.0,
                                    1.0,
                                  ),
                                  (d.localPosition.dy / box.maxHeight).clamp(
                                    0.0,
                                    1.0,
                                  ),
                                ),
                              ),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (_frame != null)
                              Image.file(_frame!, fit: BoxFit.fill)
                            else
                              const ColoredBox(color: Colors.black26),
                            if (_tap != null)
                              Positioned(
                                left: _tap!.dx * box.maxWidth - 22,
                                top: _tap!.dy * box.maxHeight - 22,
                                width: 44,
                                height: 44,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Colors.yellowAccent,
                                      width: 3,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (busy) ...[
                LinearProgressIndicator(
                  value: _progress! > 0 ? _progress : null,
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Text(
                      'Finding the face… ${(_progress! * 100).round()}%',
                      style: theme.textTheme.bodySmall,
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: widget.engine.cancelFaceTrack,
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
              ] else
                Row(
                  children: [
                    FilledButton.icon(
                      icon: const Icon(Icons.center_focus_strong),
                      label: const Text('Find the face'),
                      onPressed: _find,
                    ),
                    if (lock != null) ...[
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: () => setState(() => _choosing = false),
                        child: const Text('Back'),
                      ),
                    ],
                  ],
                ),
              ?note,
            ],
          );
        }
        final autoZoom = lock.zoom == null;
        final zoomNow = faceZoomOf(lock, clip.faceFrame);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            RemoveEffectButton(
              label: 'Remove face lock',
              onPressed: () => c.apply(
                c.project.updateClip(
                  widget.id,
                  (x) => x.copyWith(clearFaceLock: true),
                ),
              ),
            ),
            Text('Lock strength', style: theme.textTheme.titleSmall),
            FineSlider(
              value: lock.strength,
              onChanged: (v) =>
                  _setLock((l) => l.copyWith(strength: v), live: true),
              onChangeEnd: (_) => c.endLiveEdit(),
            ),
            Text(
              'At 100 the face stays exactly in place. Lower keeps the '
              'person\'s own movement and only takes out the shake.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Text('Zoom', style: theme.textTheme.titleSmall),
                const Spacer(),
                Text(
                  '${((zoomNow - 1) * 100).round()}% larger',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(width: 8),
                FilterChip(
                  label: const Text('Automatic'),
                  selected: autoZoom,
                  onSelected: (on) => _setLock(
                    (l) => on
                        ? l.copyWith(autoZoom: true)
                        : l.copyWith(zoom: zoomNow),
                  ),
                ),
              ],
            ),
            FineSlider(
              value: ((zoomNow - 1) / (FaceLock.maxZoom - 1)).clamp(0.0, 1.0),
              onChanged: (v) => _setLock(
                (l) => l.copyWith(zoom: 1 + v * (FaceLock.maxZoom - 1)),
                live: true,
              ),
              onChangeEnd: (_) => c.endLiveEdit(),
            ),
            Text(
              'More zoom gives the picture room to move without showing its '
              'edges, but crops more away. Automatic picks enough for how '
              'much the face moves.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              icon: const Icon(Icons.center_focus_strong),
              label: const Text('Choose the face again'),
              onPressed: _startChoosing,
            ),
            ?note,
          ],
        );
      },
    );
  }
}
