import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../app_services.dart';
import '../app_settings.dart';
import '../engine/android/android_engine.dart';
import '../engine/media_engine.dart';
import '../model/project.dart';
import '../model/timecode.dart';
import '../secure/vault.dart';
import 'canvas_sheet.dart';
import 'captions_sheet.dart';
import 'audio_preview.dart';
import 'clip_tools.dart';
import 'editor_controller.dart';
import 'export_progress_screen.dart';
import 'export_sheet.dart';
import 'filter_sheet.dart';
import 'pip_view.dart';
import 'import_media.dart';
import 'markers_sheet.dart';
import 'missing_files.dart';
import 'effects_sheet.dart';
import '../effects/parts_model.dart';
import 'pip_sheets.dart';
import 'recolor_sheet.dart';
import 'body_sheets.dart';
import 'preview_view.dart';
import 'reorder_screen.dart';
import 'sound_sheets.dart';
import 'reverse_jobs.dart';
import 'text_render.dart';
import 'text_sheet.dart';
import 'thumbnail_cache.dart';
import 'timeline_view.dart';
import 'tool_panel.dart';
import 'tools.dart';
import 'transition_sheet.dart';
import 'voiceover_sheet.dart';
import 'keep_behind_route.dart';

class EditorScreen extends StatefulWidget {
  const EditorScreen({super.key, required this.project, this.autosave = true});

  final Project project;

  /// Save changes automatically (off for the demo project).
  final bool autosave;

  @override
  State<EditorScreen> createState() => _EditorHostState();
}

/// Holds the tool panels (shown below the video), so every tool in the
/// editor can open one.
class _EditorHostState extends State<EditorScreen> {
  final _panels = ToolPanelController();

  @override
  void dispose() {
    _panels.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ToolPanelScope(
    controller: _panels,
    child: _Editor(project: widget.project, autosave: widget.autosave),
  );
}

class _Editor extends StatefulWidget {
  const _Editor({required this.project, required this.autosave});

  final Project project;
  final bool autosave;

  @override
  State<_Editor> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<_Editor>
    with SingleTickerProviderStateMixin {
  late final EditorController c = EditorController(widget.project);
  late final Ticker _ticker = createTicker(_onTick);
  Duration _lastTick = Duration.zero;

  late AppServices _services;
  MediaEngine get _engine => _services.engine;
  ThumbnailCache? _thumbs;
  WaveformCache? _waves;
  AudioPreviewMixer? _mixer;
  ReverseJobs? _reverses;
  PreviewPlayer? _preview;
  Widget? _previewWidget;
  PipPlayers? _pipPlayers;
  PipGestures? _pipGestures;
  Timer? _saveTimer;
  Project? _lastSaved;

  /// Leaving the app stops playback (decoding video out of sight would
  /// only cost battery, and Android closes apps that work hard unseen).
  late final _life = AppLifecycleListener(onHide: () => c.pause());

  @override
  void initState() {
    super.initState();
    _life;
    c.addListener(_syncTicker);
    c.addListener(_onProjectMaybeChanged);
    _lastSaved = widget.project;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_thumbs != null) return;
    _services = AppServices.of(context);
    // While a tool panel is open for a clip, playing repeats that clip.
    final panels = ToolPanelScope.maybeOf(context);
    panels?.addListener(
      () => c.setLoopSelected(
        // (The transition picker plays across the cut itself.)
        panels.current != null && panels.current!.title != 'Transition',
      ),
    );
    _thumbs = ThumbnailCache(_engine)..ensureFor(c.project);
    _waves = WaveformCache(_engine)..ensureFor(c.project);
    _reverses = ReverseJobs(_engine);
    // A downloaded recolour model: make it known before the preview starts.
    if (Platform.isAndroid) {
      Future.wait([for (final m in DownloadableModel.all) m.check()])
          .then((ok) {
            if (ok.any((x) => x) && mounted) c.refreshPreview();
          });
    }
    // A saved project may have reversed clips whose copies were never
    // finished (e.g. the app was closed): pick those back up. Its
    // transitions need their preview clips too.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _resumeReverses(c.project);
      _renderTransitions(c.project);
      _fixStreamingFiles();
    });
    if (_engine.supportsMedia) {
      final preview = _engine.createPreview();
      _preview = preview;
      _previewWidget = preview.buildView(context);
      _mixer = AudioPreviewMixer(_engine);
      c.attachPreview(preview, audio: _mixer);
      _pipPlayers = PipPlayers(_engine, c);
      _pipGestures = PipGestures(c);
      unawaited(_checkMissing());
      c.addListener(_sourcesChanged);
      // Reconnect to an export that is still running (e.g. the app was
      // closed and reopened during an export).
      _engine.runningExport().then((job) async {
        if (job == null || !mounted) return;
        await c.suspendPreview();
        if (mounted) await _showProgress(job);
        if (mounted) c.resumePreview();
      });
    }
  }

  @override
  void dispose() {
    _life.dispose();
    _flushSave();
    _ticker.dispose();
    c.dispose();
    _thumbs?.dispose();
    _waves?.dispose();
    _mixer?.dispose();
    _reverses?.dispose();
    _preview?.dispose();
    _pipPlayers?.dispose();
    _pipGestures?.dispose();
    super.dispose();
  }

  void _onProjectMaybeChanged() {
    final project = c.project;
    if (!identical(project, _lastSeen)) {
      _lastSeen = project;
      _lastEditMs = DateTime.now().millisecondsSinceEpoch;
    }
    if (c.history.inGesture) return;
    // Only when the project or play/pause changed: this runs on every
    // screen update while playing, and working out what each clip needs
    // isn't free.
    if (!identical(project, _lastChecked) || c.playing != _lastPlaying) {
      _lastChecked = project;
      _lastPlaying = c.playing;
      _renderTransitions(project);
      _cancelOutdatedRender();
    }
    if (identical(project, _lastSaved)) return;
    _thumbs?.ensureFor(project);
    _waves?.ensureFor(project);
    _resumeReverses(project);
    if (!widget.autosave || _services.store == null) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), _flushSave);
  }

  void _flushSave() {
    _saveTimer?.cancel();
    _saveTimer = null;
    final project = c.project;
    if (!widget.autosave || identical(project, _lastSaved)) return;
    _lastSaved = project;
    unawaited(_services.store?.save(project));
  }

  Future<void> _addMedia() async {
    c.pause();
    final clips = await pickAndReadVideos(context, _engine);
    if (clips.isEmpty || !mounted) return;
    c.insertMedia(clips);
    _toast(
      clips.length == 1 ? 'Added 1 video' : 'Added ${clips.length} videos',
    );
    // Streaming-format videos added: repackaged once.
    unawaited(_fixStreamingFiles());
  }

  /// Adds videos as picture in picture, starting at the playhead (one after
  /// another if several), and selects the first.
  Future<void> _addPip() async {
    c.pause();
    final clips = await pickAndReadVideos(context, _engine);
    if (clips.isEmpty || !mounted) return;
    var project = c.project;
    var start = c.playheadUs >= project.durationUs ? 0 : c.playheadUs;
    final firstId = project.nextId;
    for (final clip in clips) {
      project = project.addOverlay(
        clip.copyWith(startUs: start, transition: null, clearTransition: true),
      );
      start += clip.durationUs;
    }
    c.apply(project);
    c.select(firstId);
    _toast(
      'Drag the picture to move it, pinch to resize, twist to turn. '
      'It plays on top of the main video.',
    );
  }

  /// Filter with nothing selected: picks the main clip at the playhead.
  void _filterAtPlayhead() {
    final p = c.project.mainClipAt(c.playheadUs);
    if (p == null) {
      _toast('Add a video first.');
      return;
    }
    c.select(p.clip.id);
    showFilterSheet(context, c, _thumbs);
  }

  /// Adds a text at the playhead (3 seconds, or to the end of the video)
  /// and opens the text editor.
  Future<void> _addText() async {
    c.pause();
    final start =
        c.playheadUs >= c.project.durationUs && c.project.durationUs > 0
        ? 0
        : c.playheadUs;
    final room = c.project.durationUs - start;
    final length = room >= 1000000 ? room.clamp(1000000, 3000000) : 3000000;
    // Starts as the date the clip under the playhead was recorded, as
    // large as fits across the picture.
    var spec = TextSpec(opacity: AppSettings.instance.textOpacity);
    final clip = c.project.mainClipAt(start)?.clip;
    var date = clip?.media?.createdAt;
    if (date == null && clip?.sourcePath != null && _engine.supportsMedia) {
      try {
        date =
            (await _engine
                    .probe(clip!.sourcePath!)
                    .timeout(const Duration(seconds: 3)))
                .createdAt;
      } catch (_) {}
      if (!mounted) return;
    }
    if (date != null) {
      spec = spec.copyWith(text: longDate(date.toLocal()));
      spec = spec.copyWith(size: _fitWidth(spec));
    }
    final project = c.project.addText(
      Clip.text(spec, startUs: start, durationUs: length),
    );
    c.apply(project);
    final id = c.project.textTracks
        .expand((t) => t.clips)
        .reduce((a, b) => a.id > b.id ? a : b)
        .id;
    c.select(id);
    showTextSheet(context, c, id);
  }

  /// The letter size at which [spec]'s text spans 90 % of the picture's
  /// width.
  double _fitWidth(TextSpec spec) {
    const h = 1000.0;
    final probe = layoutText(spec.copyWith(size: 0.1, scale: 1), h);
    final w = probe.width;
    probe.dispose();
    if (w <= 0) return spec.size;
    final frameW = h * c.project.canvas.value;
    return (0.1 * frameW * 0.9 / w).clamp(0.02, 0.25);
  }

  Future<void> _reorder(int clipId) async {
    c.pause();
    final order = await Navigator.of(context).push<List<int>>(
      KeepBehindRoute(
        builder: (_) => ReorderScreen(
          project: c.project,
          thumbnails: _thumbs,
          highlightClipId: clipId,
        ),
      ),
    );
    if (order != null) c.apply(c.project.reorderMain(order));
  }

  Future<void> _addMusic() async {
    c.pause();
    final clips = await pickAndReadAudio(context, _engine, c.playheadUs);
    if (clips.isEmpty || !mounted) return;
    var project = c.project;
    for (final clip in clips) {
      project = project.addAudio(clip);
    }
    c.apply(project);
    _toast(
      clips.length == 1
          ? 'Added "${clips.single.name}" at the playhead'
          : 'Added ${clips.length} sounds at the playhead',
    );
  }

  Future<void> _crop() async {
    final sel = c.selected;
    if (sel == null || !sel.clip.isMedia) return;
    c.pause();
    final clip = sel.clip;
    final offset = (c.playheadUs - sel.startUs).clamp(0, clip.durationUs);
    File? frame;
    try {
      final files = await _engine.thumbnails(clip.sourcePath!, clip.media!, [
        clip.sourceTimeAt(offset),
      ], height: 720);
      if (files.first != null) frame = File(files.first!);
    } catch (_) {}
    if (!mounted) return;
    final others = c.sameSourceAs(clip.id).length;
    final picked = await Navigator.of(context)
        .push<({CropRect rect, bool all})>(
          KeepBehindRoute(
            fullscreenDialog: true,
            builder: (_) => CropScreen(
              clip: clip,
              frame: frame,
              canvas: c.project.canvas,
              others: others,
            ),
          ),
        );
    if (picked == null) return;
    final rect = picked.rect;
    if (picked.all) {
      // The other clips first; this one gets its crop just below.
      c.applyToSameSource(
        clip.id,
        (p, id, _) =>
            p.updateClip(id, (x) => x.copyWith(crop: rect, clearFill: true)),
      );
    }
    final onMain = sel.track.kind == TrackKind.main;
    if (!onMain) {
      c.updateSelected((x) => x.copyWith(crop: rect, clearFill: true));
      return;
    }
    if (c.cropSelected(rect)) {
      _toast('The video frame now has the cropped shape.');
      return;
    }
    final now = c.selected?.clip;
    if (now != null && !now.matchesShape(c.project.canvas.value) && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: const Text(
              'The crop has a different shape from the video frame.',
            ),
            duration: const Duration(seconds: 6),
            action: SnackBarAction(
              label: 'Use this shape',
              onPressed: c.matchCanvasToSelected,
            ),
          ),
        );
    }
  }

  Future<void> _toggleReverse() async {
    final sel = c.selected;
    if (sel == null) return;
    c.pause();
    if (sel.clip.reversed) {
      c.updateSelected((x) => x.copyWith(reversed: false));
      return;
    }
    c.updateSelected((x) => x.copyWith(reversed: true));
    final clip = c.project.placementOf(sel.clip.id)?.clip;
    if (clip != null && !clip.reverseReady) {
      _toast(
        'Making the reversed copy in the background. You can keep editing; '
        'the clip plays forwards until it\'s ready.',
      );
      _startReverse(clip);
    }
  }

  /// Loop: a copy of the selected clip right after it, playing the other
  /// way, so the video ends where it started (plays as an endless loop).
  void _makeLoop() {
    final sel = c.selected;
    if (sel == null || !sel.clip.isMedia) return;
    c.pause();
    final id = c.loopSelected();
    if (id == null) return;
    final copy = c.project.placementOf(id)?.clip;
    if (copy != null && copy.reversed && !copy.reverseReady) {
      _toast(
        'Loop added: the copy plays backwards once its reversed version is '
        'made (in the background).',
      );
      _startReverse(copy);
    }
  }

  /// Starts (or joins) the background reversal for [clip].
  void _startReverse(Clip clip) {
    final jobs = _reverses;
    if (jobs == null) return;
    jobs
        .start(clip)
        .then(
          (proxy) {
            if (!mounted) return;
            c.attachReverseProxy(clip.id, proxy);
            final engine = _engine;
            final note = engine is AndroidMediaEngine
                ? engine.lastReverseNote
                : null;
            if (note != null) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  duration: const Duration(seconds: 10),
                  content: Text(
                    '"${clip.name}" was reversed the slower way. $note',
                  ),
                  action: SnackBarAction(
                    label: 'Copy',
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: note)),
                  ),
                ),
              );
            }
          },
          onError: (Object e) {
            if (!mounted) return;
            // Give up on reversing this clip so it isn't retried endlessly.
            c.apply(
              c.project.updateClip(clip.id, (x) => x.copyWith(reversed: false)),
            );
            _alert('Can\'t reverse "${clip.name}"', '$e');
          },
        );
  }

  final Set<String> _transitionsInFlight = {};
  Future<void> _transitionQueue = Future.value();

  /// When the project last changed, and the preview clip being made now.
  Project? _lastSeen;
  Project? _lastChecked;
  bool _lastPlaying = false;
  int _lastEditMs = 0;
  String? _renderingKey;

  /// The preview clips the project needs as it is now.
  Set<String> _neededKeys() {
    final p = c.project;
    return {
      for (var i = 0; i < p.mainTrack.clips.length; i++) p.speedKey(i),
      for (var i = 0; i + 1 < p.mainTrack.clips.length; i++) p.transitionKey(i),
    };
  }

  /// Waits until nothing is playing and the project has been left alone
  /// for a couple of seconds, so a preview clip is never made at the same
  /// time as heavy playback, or for a setting that's about to change.
  Future<void> _waitQuiet() async {
    while (mounted &&
        (c.playing ||
            DateTime.now().millisecondsSinceEpoch - _lastEditMs < 2000)) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  /// Whether the queued preview clip [key] should still be made now (else
  /// it's dropped, and queued again if it's ever needed).
  Future<bool> _startRender(String key) async {
    await _waitQuiet();
    if (!mounted) return false;
    if (!_neededKeys().contains(key)) {
      _transitionsInFlight.remove(key);
      c.setTransitionPreparing(key, false);
      return false;
    }
    if (c.playing) {
      // Play was pressed again in the meantime: wait for the next pause.
      _dropRender(key);
      return false;
    }
    _renderingKey = key;
    return true;
  }

  /// Stops making a preview clip for a setting that has since changed
  /// (e.g. a speed tapped through on the way to another).
  void _cancelOutdatedRender() {
    final key = _renderingKey;
    final engine = _engine;
    if (key == null || engine is! AndroidMediaEngine) return;
    // Also while playing: playing and making a copy at once is the heaviest
    // load there is. It starts again from the beginning once paused.
    if (c.playing || !_neededKeys().contains(key)) {
      _renderingKey = null;
      unawaited(engine.cancelPreviewRender());
    }
  }

  /// After a render was stopped: free to be queued again.
  void _dropRender(String key) {
    _transitionsInFlight.remove(key);
    _lastChecked = null; // look again: it may still be needed
    c.setTransitionPreparing(key, false);
  }

  static String _reason(Object e) {
    if (e is PlatformException) return e.message ?? e.code;
    final text = '$e';
    return text.startsWith('Exception: ') ? text.substring(11) : text;
  }

  /// Pre-renders each transition for the preview, one at a time, in the
  /// background. Until one is ready the preview dips through black.
  void _renderTransitions(Project project) {
    if (!_engine.supportsAllTransitions || !_engine.supportsMedia) return;
    if (Platform.isAndroid) _renderSpeedClips(project);
    // Mixed live by the preview player: nothing to make.
    if (c.transitionsLive(project)) return;
    for (var i = 0; i + 1 < project.mainTrack.clips.length; i++) {
      if (project.transitionUsAfter(i) <= 0) continue;
      final key = project.transitionKey(i);
      if (c.transitionFiles.containsKey(key) ||
          !_transitionsInFlight.add(key)) {
        continue;
      }
      final mini = project.transitionPreviewProject(i);
      if (mini == null || !mini.mainTrack.clips.every((x) => x.isMedia)) {
        continue;
      }
      c.setTransitionPreparing(key, true);
      _transitionQueue = _transitionQueue.then((_) async {
        if (!await _startRender(key)) return;
        try {
          await _renderTransitionClip(mini, key);
        } finally {
          _renderingKey = null;
        }
      });
    }
  }

  Future<void> _renderTransitionClip(Project mini, String key) async {
    for (var attempt = 1; ; attempt++) {
      try {
        final path = await _engine.renderPreviewClip(mini, key);
        if (!mounted) return;
        if (path != null) {
          c.addTransitionFile(key, path);
        } else {
          c.setTransitionPreparing(key, false);
        }
        return;
      } catch (e) {
        if (!mounted) return;
        // The phone can take a video decoder back for something else
        // (the preview, another app) mid-render: try again.
        final why = _reason(e);
        if (why == 'cancelled') return _dropRender(key);
        if (attempt < 4 && _decoderTakenBack(why)) {
          await Future<void>.delayed(Duration(seconds: 2 * attempt));
          continue;
        }
        // The preview keeps the dip-through-black stand-in.
        c.setTransitionError(key, why);
        return;
      }
    }
  }

  static bool _decoderTakenBack(String why) =>
      why.contains('resource manager') ||
      why.contains('reclaim') ||
      why.contains('NO_MEMORY') ||
      why.contains('Invalid to call during release') ||
      // No hardware decoder free at that moment (the backup one can't do
      // 10-bit HDR).
      why.contains('DECODER_INIT_FAILED');

  /// Android: clips at a changed speed, or cropped, turned or mirrored, get
  /// a ready-to-play copy made in the background (like transitions), so the
  /// preview's simple player can play them, without the lag and the hitch
  /// at cuts the effects player shows.
  void _renderSpeedClips(Project project) {
    for (var i = 0; i < project.mainTrack.clips.length; i++) {
      final key = project.speedKey(i);
      if (key.isEmpty ||
          c.transitionFiles.containsKey(key) ||
          !_transitionsInFlight.add(key)) {
        continue;
      }
      final mini = project.speedPreviewProject(i)!;
      c.setTransitionPreparing(key, true);
      _transitionQueue = _transitionQueue.then((_) async {
        if (!await _startRender(key)) return;
        try {
          final path = await _engine.renderPreviewClip(mini, key);
          if (!mounted) return;
          if (path != null) {
            c.addTransitionFile(key, path);
          } else {
            c.setTransitionPreparing(key, false);
          }
        } catch (e) {
          // It keeps playing through the effects player (not tried again,
          // unless it was only stopped).
          if (!mounted) return;
          if (_reason(e) == 'cancelled') {
            _dropRender(key);
          } else {
            c.setTransitionPreparing(key, false);
          }
        } finally {
          _renderingKey = null;
        }
      });
    }
  }

  /// Files already checked for the streaming format (this run).
  static final Set<String> _checkedSources = {};

  /// Videos in a streaming format (downloads) can't be jumped around in:
  /// each gets a one-time editing copy (same picture and sound), and the
  /// project's clips switch to it. Projects made before this was checked at
  /// import are fixed when they open.
  Future<void> _fixStreamingFiles() async {
    final engine = _engine;
    if (engine is! AndroidMediaEngine) return;
    final sources = {
      for (final p in c.project.allPlacements)
        if (p.clip.kind == ClipKind.video && p.clip.sourcePath != null)
          p.clip.sourcePath!,
    };
    for (final source in sources) {
      if (!_checkedSources.add(source) || source.startsWith('/')) continue;
      if (!await engine.isFragmented(source) || !mounted) continue;
      await _prepareCopy(source, reencode: false);
    }
  }

  /// Re-process: an editing copy of the selected clip's video with a full
  /// frame every second, for videos the preview can't jump around in. Only
  /// the parts the project uses are copied (with a few seconds spare on each
  /// side, so clips can still be lengthened a little).
  Future<void> _reprocessSelected() async {
    final clip = c.selected?.clip;
    final source = clip?.sourcePath;
    if (clip == null || source == null || _engine is! AndroidMediaEngine) {
      return;
    }
    c.pause();
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Re-process for editing?'),
        content: Text(
          'Makes an editing copy of "${clip.name}" with a full frame every '
          'second, so the preview can jump to and step through any frame. '
          'Only the parts of the video this project uses are copied (plus '
          '$_spareSeconds seconds on each side, so clips can still be '
          'lengthened a little). It is re-compressed once at a very high '
          'quality (the difference is hard to see). Every clip from this '
          'video uses the copy. You can stop it at any time.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Re-process'),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;
    await _prepareCopy(
      source,
      reencode: true,
      ranges: _usedRanges(source, clip.sourceDurationUs),
    );
  }

  static const _spareSeconds = 5;

  /// The parts of [source] the project's clips use, each with a few seconds
  /// spare on both sides; parts close together are joined into one.
  List<(int, int)> _usedRanges(String source, int durationUs) {
    const spare = _spareSeconds * 1000000;
    const joinGap = 30 * 1000000;
    final parts = <(int, int)>[
      for (final p in c.project.allPlacements)
        if (p.clip.sourcePath == source)
          (
            // Whole milliseconds, the copy's own precision.
            math.max(0, p.clip.sourceInUs - spare) ~/ 1000 * 1000,
            (durationUs > 0
                    ? math.min(durationUs, p.clip.sourceOutUs + spare)
                    : p.clip.sourceOutUs + spare) ~/
                1000 *
                1000,
          ),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    final merged = <(int, int)>[];
    for (final r in parts) {
      if (merged.isNotEmpty && r.$1 - merged.last.$2 < joinGap) {
        final last = merged.removeLast();
        merged.add((last.$1, math.max(last.$2, r.$2)));
      } else {
        merged.add(r);
      }
    }
    return merged;
  }

  /// Makes the editing copy of [source] (with progress and a Stop button)
  /// and switches every clip from it to the copy. With [ranges], one copy is
  /// made per part, and clip times are moved to match the copy.
  Future<void> _prepareCopy(
    String source, {
    required bool reencode,
    List<(int, int)>? ranges,
  }) async {
    final engine = _engine;
    if (engine is! AndroidMediaEngine || !mounted) return;
    final name = _nameOf(source);
    final progress = ValueNotifier<double>(0);
    final stopping = ValueNotifier<bool>(false);
    final navigator = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('Preparing a video for editing'),
          content: ValueListenableBuilder<double>(
            valueListenable: progress,
            builder: (context, f, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  reencode
                      ? 'Re-processing the parts of "$name" this project '
                            'uses (one time)…'
                      : '"$name" is saved in a streaming format, which '
                            'can\'t be jumped around in. The app makes an '
                            'editing copy once (the same picture and sound, '
                            'no quality lost).',
                ),
                const SizedBox(height: 16),
                LinearProgressIndicator(value: f > 0 ? f : null),
                if (f > 0) Text('${(f * 100).floor()} %'),
              ],
            ),
          ),
          actions: [
            ValueListenableBuilder<bool>(
              valueListenable: stopping,
              builder: (context, stop, _) => TextButton(
                onPressed: stop
                    ? null
                    : () {
                        stopping.value = true;
                        engine.cancelEditingCopy();
                      },
                child: Text(stop ? 'Stopping…' : 'Stop'),
              ),
            ),
          ],
        ),
      ),
    );
    final parts = ranges ?? const [(0, -1)];
    final copies = <String>[];
    try {
      for (var i = 0; i < parts.length && !stopping.value; i++) {
        final (start, end) = parts[i];
        copies.add(
          await engine.makeSeekable(
            source,
            reencode: reencode,
            startUs: start,
            endUs: end,
            onProgress: (f) => progress.value = (i + f) / parts.length,
          ),
        );
      }
    } catch (e) {
      if (mounted && !stopping.value) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('"$name" could not be prepared: $e')),
        );
      }
    } finally {
      navigator.pop();
    }
    final stopped = stopping.value;
    progress.dispose();
    stopping.dispose();
    if (!mounted) return;
    if (stopped) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Stopped. "$name" was not changed.')),
      );
      return;
    }
    if (copies.length != parts.length) return;
    if (ranges == null) {
      var project = c.project;
      for (final p in project.allPlacements.toList()) {
        if (p.clip.sourcePath == source) {
          project = project.updateClip(
            p.clip.id,
            (x) => x.copyWith(sourcePath: copies.single),
          );
        }
      }
      c.apply(project);
      return;
    }
    c.apply(_switchToPartCopies(source, ranges, copies));
  }

  /// The project with every clip from [source] using the part copy that
  /// holds it, its times moved to match where that part starts.
  Project _switchToPartCopies(
    String source,
    List<(int, int)> ranges,
    List<String> copies,
  ) {
    int? partOf(int inUs, int outUs) {
      for (var i = 0; i < ranges.length; i++) {
        if (inUs >= ranges[i].$1 && outUs <= ranges[i].$2) return i;
      }
      return null;
    }

    var project = c.project;
    for (final p in project.allPlacements.toList()) {
      final clip = p.clip;
      final anchor = clip.anchor;
      final anchorPart = anchor != null && anchor.source == source
          ? partOf(anchor.sourceUs, anchor.sourceUs)
          : null;
      final part = clip.sourcePath == source
          ? partOf(clip.sourceInUs, clip.sourceOutUs)
          : null;
      if (part == null && anchorPart == null) continue;
      project = project.updateClip(clip.id, (x) {
        var y = x;
        if (anchorPart != null) {
          final start = ranges[anchorPart].$1;
          y = y.copyWith(
            anchor: ClipAnchor(
              anchor!.clipId,
              copies[anchorPart],
              anchor.sourceUs - start,
            ),
          );
        }
        if (part != null) {
          final (start, end) = ranges[part];
          final length = end - start;
          final proxy = y.reverseProxy;
          y = y.copyWith(
            sourcePath: copies[part],
            sourceInUs: y.sourceInUs - start,
            sourceOutUs: y.sourceOutUs - start,
            sourceDurationUs: length,
            media: y.media?.withDuration(length),
            markers: [
              for (final m in y.markers)
                if (m.sourceUs >= start && m.sourceUs <= end)
                  m.copyWith(sourceUs: m.sourceUs - start),
            ],
            reverseProxy: proxy == null
                ? null
                : ReverseProxy(
                    proxy.path,
                    proxy.sourceInUs - start,
                    proxy.sourceOutUs - start,
                  ),
          );
        }
        return y;
      });
    }
    return project;
  }

  String _nameOf(String source) => c.project.allPlacements
      .firstWhere((p) => p.clip.sourcePath == source)
      .clip
      .name;

  /// How the selected clip's file is built (to read, or copy and send).
  Future<void> _showVideoInfo() async {
    final engine = _engine;
    final clip = c.selected?.clip;
    if (engine is! AndroidMediaEngine || clip?.sourcePath == null) return;
    final report = await engine.videoReport(clip!.sourcePath!);
    if (!mounted) return;
    final text = '${clip.name}\n$report';
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Video info'),
        content: SingleChildScrollView(
          child: SelectableText(
            text,
            style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Clipboard.setData(ClipboardData(text: text)),
            child: const Text('Copy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// Reversed clips whose copy is missing (e.g. after trimming) get one made
  /// in the background automatically.
  void _resumeReverses(Project project) {
    final jobs = _reverses;
    if (jobs == null || !_engine.supportsMedia) return;
    for (final clip in project.mainTrack.clips) {
      if (clip.isMedia &&
          clip.reversed &&
          !clip.reverseReady &&
          jobs.progressFor(clip) == null) {
        _startReverse(clip);
      }
    }
  }

  /// Before exporting: wait for any reversed copies still being made, with a
  /// progress bar.
  Future<bool> _ensureReversesReady() async {
    final jobs = _reverses;
    final pending = [
      for (final clip in c.project.mainTrack.clips)
        if (clip.isMedia && clip.reversed && !clip.reverseReady) clip,
    ];
    if (pending.isEmpty || jobs == null) return true;
    final navigator = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('Finishing reversed clips'),
          content: ListenableBuilder(
            listenable: jobs,
            builder: (context, _) {
              final values = [
                for (final p in pending) jobs.progressFor(p) ?? 1.0,
              ];
              final avg = values.reduce((a, b) => a + b) / values.length;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LinearProgressIndicator(value: avg > 0 ? avg : null),
                  const SizedBox(height: 12),
                  Text(
                    pending.length == 1
                        ? 'Making the backwards copy of "${pending.single.name}"…'
                        : 'Making backwards copies of ${pending.length} clips…',
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    try {
      for (final clip in pending) {
        final proxy = await jobs.start(clip);
        if (!mounted) return false;
        c.attachReverseProxy(clip.id, proxy);
      }
      navigator.pop();
      return true;
    } catch (e) {
      navigator.pop();
      if (mounted) await _alert('Can\'t reverse', '$e');
      return false;
    }
  }

  /// Media files the project uses that can't be found (moved or deleted).
  List<MissingFile> _missing = const [];

  Set<String> _sources = const {};

  /// Clips added or removed (or an undo): check the files again.
  void _sourcesChanged() {
    final now = c.project.mediaSources.keys.toSet();
    if (setEquals(now, _sources)) return;
    _sources = now;
    unawaited(_checkMissing());
  }

  Future<void> _checkMissing() async {
    _sources = c.project.mediaSources.keys.toSet();
    final missing = await findMissing(_engine, c.project);
    if (mounted) setState(() => _missing = missing);
  }

  Future<void> _findMissing() async {
    c.pause();
    final left = await findMovedFiles(context, c, _engine, _missing);
    if (!mounted) return;
    setState(() => _missing = left);
    // Check again (another clip may have used the same place).
    await _checkMissing();
  }

  /// The real name of the file [clip] came from. In a secure project the
  /// clip plays from a decrypted copy with a coded name, so the name comes
  /// from its library item instead.
  Future<String?> _exportNameOf(Clip? clip) async {
    final path = clip?.sourcePath;
    if (path == null) return null;
    final vault = SecureVault.instance;
    final id = vault?.itemIdOf(path);
    if (id != null) return vault!.item(id)?.name;
    return _engine.realFileName(path);
  }

  Future<void> _export() async {
    c.pause();
    if (_missing.isNotEmpty) {
      await _alert(
        'Some files are missing',
        'Find the missing files first (the "Find" button above the video): '
            'the export needs every clip\'s file.',
      );
      return;
    }
    if (!await showExportSheet(context, c, _engine) || !mounted) return;
    if (!await _ensureReversesReady() || !mounted) return;
    final problem = await _engine.checkExport(c.project, c.exportSettings);
    if (!mounted) return;
    if (problem != null) {
      await _alert('Can\'t export with these settings', problem);
      return;
    }
    try {
      // Draw the texts at the export size (the same drawing as the preview).
      final dims = c.exportSettings.dimensionsFor(c.project.canvas);
      final textDir = Directory(
        '${Directory.systemTemp.path}/video_editor_texts_${c.project.id}',
      );
      if (await textDir.exists()) await textDir.delete(recursive: true);
      final textImages = await renderTextImages(
        c.project,
        dims.width,
        dims.height,
        textDir,
      );
      if (!mounted) return;
      // The export gets the phone's video decoders; the preview comes back
      // when the progress screen closes.
      // Named after the newest clip's real file name (clips added before
      // the app could see real names only know a number).
      final nameClip = exportNameClip(c.project);
      final realName = await _exportNameOf(nameClip);
      if (!mounted) return;
      await c.suspendPreview();
      final job = await _engine.startExport(
        ExportRequest(
          project: c.project,
          settings: c.exportSettings,
          fileName: exportFileName(c.project, realName: realName),
          textImages: textImages,
        ),
      );
      if (mounted) await _showProgress(job);
    } catch (e) {
      if (mounted) await _alert('Export could not start', '$e');
    } finally {
      if (mounted) c.resumePreview();
    }
  }

  Future<void> _showProgress(ExportJob job) => Navigator.of(context).push(
    KeepBehindRoute<void>(
      fullscreenDialog: true,
      builder: (_) => ExportProgressScreen(job: job),
    ),
  );

  Future<void> _alert(String title, String text) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: SelectableText(text)),
      actions: [
        // (To send the exact message on.)
        TextButton(
          onPressed: () =>
              Clipboard.setData(ClipboardData(text: '$title\n$text')),
          child: const Text('Copy'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('OK'),
        ),
      ],
    ),
  );

  void _syncTicker() {
    if (c.playing && !_ticker.isActive) {
      _lastTick = Duration.zero;
      _ticker.start();
    } else if (!c.playing && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    final delta = elapsed - _lastTick;
    _lastTick = elapsed;
    c.advancePlayback(delta.inMicroseconds);
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
      );
  }

  void _split() {
    if (!c.splitAtPlayhead()) {
      _toast(
        'Move the playhead inside a clip (not on its very edge) to split it.',
      );
    }
  }

  Future<void> _rename() async {
    final field = TextEditingController(text: c.project.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Project name'),
        content: TextField(
          controller: field,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, field.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    field.dispose();
    if (name != null) c.rename(name);
  }

  /// Which set of tools shows (each set remembers its own scrolling).
  String _toolsKind() {
    final sel = c.selected;
    if (sel == null) return 'none';
    if (sel.clip.kind == ClipKind.text) return 'text';
    if (sel.track.kind == TrackKind.overlay) return 'pip';
    if (sel.clip.kind == ClipKind.audio) return 'audio';
    return 'main';
  }

  /// The tool buttons, with those whose effect is on for the selected
  /// clip highlighted.
  List<EditorTool> _tools() {
    final tools = _toolList();
    final sel = c.selected;
    if (sel == null) return tools;
    final x = sel.clip;
    final fx = x.activeAudioFx;
    bool on(String label) => switch (label) {
      'Volume' => (x.volume - 1).abs() > 0.005,
      'Fade' => x.fadeInUs > 0 || x.fadeOutUs > 0,
      'Speed' => (x.speed - 1).abs() > 0.005,
      'Pitch' => fx != null && fx.pitch != 0,
      'Equalizer' => fx != null && fx.hasEq,
      'Reverb' => fx != null && fx.reverb != null && fx.reverbAmount > 0.001,
      'Delay' => fx != null && fx.delayMs != null && fx.delayAmount > 0.001,
      'Noise' => fx != null && fx.noise != null && fx.noiseAmount > 0.001,
      'Rotate' => x.rotation % 4 != 0 || (x.pip?.angle ?? 0) != 0,
      'Mirror' => x.flipH || x.flipV,
      'Crop' => !x.crop.isFull,
      'Fit frame' => x.fills,
      'Un-reverse' => x.reversed,
      'Opacity' => x.opacity < 0.999,
      'Blend' => (x.pip?.blend ?? PipBlend.normal) != PipBlend.normal,
      'Cutout' => x.cutout || (x.pip?.cutout ?? false),
      'Recolor' => x.partColors?.isActive ?? false,
      'Eye color' => x.eyeColor?.isActive ?? false,
      'Face lock' => x.activeFaceLock != null,
      'Outfit' => x.outfit?.isActive ?? false,
      'Filter' => x.gradeParams != null,
      'Transition' => x.transition != null,
      'Markers & beats' => x.markers.isNotEmpty,
      _ => false,
    };
    return [for (final t in tools) t.withActive(on(t.label))];
  }

  List<EditorTool> _toolList() {
    final sel = c.selected;
    final split = EditorTool(
      'Split',
      Icons.content_cut,
      stage: 0,
      onTap: _split,
    );
    if (sel == null) {
      return [
        EditorTool(
          'Add media',
          Icons.video_library_outlined,
          stage: 1,
          onTap: _engine.supportsMedia ? _addMedia : null,
        ),
        split,
        EditorTool(
          'Canvas',
          Icons.aspect_ratio,
          stage: 0,
          onTap: () => showCanvasSheet(context, c),
        ),
        EditorTool(
          'Music',
          Icons.library_music_outlined,
          stage: 3,
          onTap: _engine.supportsMedia ? _addMusic : null,
        ),
        EditorTool(
          'Voice-over',
          Icons.mic_none,
          stage: 3,
          onTap: _engine.supportsMedia
              ? () => showVoiceOverSheet(context, c, _engine)
              : null,
        ),
        EditorTool('Text', Icons.text_fields, stage: 4, onTap: _addText),
        EditorTool(
          'PiP',
          Icons.picture_in_picture_alt_outlined,
          stage: 4,
          onTap: _engine.supportsMedia ? _addPip : null,
        ),
        EditorTool(
          'Effects',
          Icons.auto_awesome_outlined,
          stage: 4,
          onTap: _engine.supportsMedia
              ? () => showEffectsSheet(context, c, _engine)
              : null,
        ),
        EditorTool(
          'Filter',
          Icons.photo_filter_outlined,
          stage: 5,
          onTap: _filterAtPlayhead,
        ),
        EditorTool(
          'Captions',
          Icons.closed_caption_outlined,
          stage: 7,
          onTap: _engine.supportsMedia
              ? () => showCaptionsSheet(context, c, _engine)
              : null,
        ),
        EditorTool(
          'Background',
          Icons.wallpaper,
          stage: 2,
          onTap: () => showBackgroundSheet(context, c, _engine),
        ),
        EditorTool(
          'Markers & beats',
          Icons.flag_outlined,
          stage: 0,
          onTap: () {
            // The main clip under the playhead.
            final p = c.project.mainClipAt(c.playheadUs);
            if (p == null || !p.clip.isMedia) {
              _toast('Move the playhead onto a video first');
              return;
            }
            c.select(p.clip.id);
            showMarkersSheet(context, c, _waves);
          },
        ),
      ];
    }
    final common = [
      split,
      if (sel.clip.isMedia)
        EditorTool(
          'Markers & beats',
          Icons.flag_outlined,
          stage: 0,
          onTap: () => showMarkersSheet(context, c, _waves),
        ),
      EditorTool(
        'Copy',
        Icons.copy_outlined,
        stage: 0,
        onTap: c.duplicateSelected,
      ),
      EditorTool(
        'Delete',
        Icons.delete_outline,
        stage: 0,
        onTap: c.deleteSelected,
      ),
      EditorTool(
        'Volume',
        Icons.volume_up_outlined,
        stage: 3,
        onTap: sel.clip.isMedia ? () => showVolumeSheet(context, c) : null,
      ),
      EditorTool(
        'Fade',
        Icons.trending_up,
        stage: 3,
        onTap: sel.clip.isMedia ? () => showFadeSheet(context, c) : null,
      ),
      EditorTool(
        'Speed',
        Icons.speed,
        stage: 2,
        onTap: () => showSpeedSheet(context, c),
      ),
      EditorTool(
        'Pitch',
        Icons.multitrack_audio,
        stage: 6,
        onTap: sel.clip.isMedia ? () => showPitchSheet(context, c) : null,
      ),
      EditorTool(
        'Equalizer',
        Icons.equalizer,
        stage: 6,
        onTap: sel.clip.isMedia ? () => showEqualizerSheet(context, c) : null,
      ),
      EditorTool(
        'Reverb',
        Icons.surround_sound_outlined,
        stage: 6,
        onTap: sel.clip.isMedia ? () => showReverbSheet(context, c) : null,
      ),
      EditorTool(
        'Delay',
        Icons.repeat,
        stage: 6,
        onTap: sel.clip.isMedia ? () => showDelaySheet(context, c) : null,
      ),
      EditorTool(
        'Noise',
        Icons.noise_aware,
        stage: 6,
        onTap: sel.clip.isMedia ? () => showNoiseSheet(context, c) : null,
      ),
    ];
    if (sel.clip.kind == ClipKind.text) {
      return [
        EditorTool(
          'Edit',
          Icons.edit_outlined,
          stage: 4,
          onTap: () => showTextSheet(context, c, sel.clip.id),
        ),
        EditorTool(
          'Animation',
          Icons.animation,
          stage: 4,
          onTap: () => showTextSheet(context, c, sel.clip.id, initialTab: 3),
        ),
        split,
        EditorTool(
          'Copy',
          Icons.copy_outlined,
          stage: 0,
          onTap: c.duplicateSelected,
        ),
        EditorTool(
          'Delete',
          Icons.delete_outline,
          stage: 0,
          onTap: c.deleteSelected,
        ),
      ];
    }
    if (sel.track.kind == TrackKind.overlay) {
      return [
        ...common,
        EditorTool(
          'Rotate',
          Icons.rotate_90_degrees_cw_outlined,
          stage: 2,
          onTap: c.rotateSelected,
        ),
        EditorTool('Mirror', Icons.flip, stage: 2, onTap: c.mirrorSelected),
        EditorTool('Crop', Icons.crop, stage: 2, onTap: _crop),
        EditorTool(
          'Opacity',
          Icons.opacity,
          stage: 2,
          onTap: () => showOpacitySheet(context, c),
        ),
        EditorTool(
          'Blend',
          Icons.layers_outlined,
          stage: 4,
          onTap: () => showBlendSheet(context, c),
        ),
        EditorTool(
          'Cutout',
          Icons.person_outline,
          stage: 4,
          onTap: () => showCutoutSheet(context, c),
        ),
        EditorTool(
          'Recolor',
          Icons.palette_outlined,
          stage: 7,
          onTap: () => showRecolorSheet(context, c),
        ),
        EditorTool(
          'Eye color',
          Icons.visibility_outlined,
          stage: 7,
          onTap: () => showEyeColorSheet(context, c),
        ),
        EditorTool(
          'Outfit',
          Icons.checkroom_outlined,
          stage: 7,
          onTap: () => showOutfitSheet(context, c),
        ),
        EditorTool(
          'Filter',
          Icons.photo_filter_outlined,
          stage: 5,
          onTap: () => showFilterSheet(context, c, _thumbs),
        ),
        EditorTool(
          'Full size',
          Icons.fit_screen_outlined,
          stage: 4,
          onTap: () => c.apply(
            c.project.updateClip(
              sel.clip.id,
              (x) => x.copyWith(pip: const PipLayout(x: 0.5, y: 0.5, size: 1)),
            ),
          ),
        ),
        EditorTool(
          sel.clip.reversed ? 'Un-reverse' : 'Reverse',
          Icons.settings_backup_restore,
          stage: 2,
          onTap: _toggleReverse,
        ),
      ];
    }
    if (sel.clip.kind == ClipKind.audio) {
      return [
        ...common,
        // Sound played backwards (made in the background, like video).
        if (Platform.isAndroid)
          EditorTool(
            sel.clip.reversed ? 'Un-reverse' : 'Reverse',
            Icons.settings_backup_restore,
            stage: 2,
            onTap: sel.clip.isMedia ? _toggleReverse : null,
          ),
      ];
    }
    return [
      ...common,
      EditorTool(
        'Rotate',
        Icons.rotate_90_degrees_cw_outlined,
        stage: 2,
        onTap: sel.clip.isMedia ? c.rotateSelected : null,
      ),
      EditorTool(
        'Mirror',
        Icons.flip,
        stage: 2,
        onTap: sel.clip.isMedia ? c.mirrorSelected : null,
      ),
      EditorTool(
        'Crop',
        Icons.crop,
        stage: 2,
        onTap: sel.clip.isMedia ? _crop : null,
      ),
      if (sel.clip.isMedia &&
          (sel.clip.fills || !sel.clip.matchesShape(c.project.canvas.value)))
        EditorTool(
          sel.clip.fills ? 'Fit frame' : 'Fill frame',
          sel.clip.fills ? Icons.fit_screen_outlined : Icons.fullscreen,
          stage: 2,
          onTap: c.toggleFillSelected,
        ),
      EditorTool(
        sel.clip.reversed ? 'Un-reverse' : 'Reverse',
        Icons.settings_backup_restore,
        stage: 2,
        onTap: sel.clip.isMedia ? _toggleReverse : null,
      ),
      EditorTool(
        'Loop',
        Icons.all_inclusive,
        stage: 2,
        onTap: sel.clip.isMedia ? _makeLoop : null,
      ),
      if (Platform.isAndroid && sel.clip.kind == ClipKind.video)
        EditorTool(
          'Re-process',
          Icons.build_circle_outlined,
          stage: 0,
          onTap: _reprocessSelected,
        ),
      if (Platform.isAndroid && sel.clip.isMedia)
        EditorTool('Info', Icons.info_outline, stage: 0, onTap: _showVideoInfo),
      EditorTool(
        'Opacity',
        Icons.opacity,
        stage: 2,
        onTap: sel.clip.isMedia ? () => showOpacitySheet(context, c) : null,
      ),
      if (sel.clip.kind == ClipKind.video)
        EditorTool(
          'Face lock',
          Icons.center_focus_strong,
          stage: 7,
          onTap: sel.clip.isMedia
              ? () => showFaceLockSheet(context, c, _engine)
              : null,
        ),
      EditorTool(
        'Filter',
        Icons.photo_filter_outlined,
        stage: 5,
        onTap: () => showFilterSheet(context, c, _thumbs),
      ),
      EditorTool(
        'Transition',
        Icons.compare_arrows,
        stage: 4,
        onTap: () {
          final i = c.project.mainTrack.clips.indexWhere(
            (x) => x.id == sel.clip.id,
          );
          // (The last clip's: the fade out at the very end.)
          if (i >= 0) showTransitionSheet(context, c, _engine, i);
        },
      ),
      EditorTool(
        'Extract audio',
        Icons.music_video_outlined,
        stage: 3,
        onTap: sel.clip.isMedia && (sel.clip.media?.hasAudio ?? false)
            ? () {
                c.extractAudioOfSelected();
                _toast('The sound is now on its own audio track.');
              }
            : null,
      ),
      EditorTool(
        'Cutout',
        Icons.person_outline,
        stage: 7,
        onTap: sel.clip.isMedia ? () => showCutoutSheet(context, c) : null,
      ),
      EditorTool(
        'Recolor',
        Icons.palette_outlined,
        stage: 7,
        onTap: sel.clip.isMedia ? () => showRecolorSheet(context, c) : null,
      ),
      EditorTool(
        'Eye color',
        Icons.visibility_outlined,
        stage: 7,
        onTap: sel.clip.isMedia ? () => showEyeColorSheet(context, c) : null,
      ),
      EditorTool(
        'Outfit',
        Icons.checkroom_outlined,
        stage: 7,
        onTap: sel.clip.isMedia ? () => showOutfitSheet(context, c) : null,
      ),
    ];
  }

  Map<ShortcutActivator, VoidCallback> get _shortcuts => {
    const SingleActivator(LogicalKeyboardKey.space): c.togglePlay,
    const SingleActivator(LogicalKeyboardKey.arrowLeft): () => c.stepFrame(-1),
    const SingleActivator(LogicalKeyboardKey.arrowRight): () => c.stepFrame(1),
    const SingleActivator(LogicalKeyboardKey.keyZ, control: true): c.undo,
    const SingleActivator(LogicalKeyboardKey.keyY, control: true): c.redo,
    const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true):
        c.redo,
    const SingleActivator(LogicalKeyboardKey.keyS): _split,
    const SingleActivator(LogicalKeyboardKey.keyD, control: true):
        c.duplicateSelected,
    const SingleActivator(LogicalKeyboardKey.delete): c.deleteSelected,
    const SingleActivator(LogicalKeyboardKey.backspace): c.deleteSelected,
    // Seconds, cuts, start and end.
    const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true): () =>
        c.nudge(-usPerSecond),
    const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true): () =>
        c.nudge(usPerSecond),
    const SingleActivator(LogicalKeyboardKey.arrowUp): () => c.jumpToCut(-1),
    const SingleActivator(LogicalKeyboardKey.arrowDown): () => c.jumpToCut(1),
    const SingleActivator(LogicalKeyboardKey.home): () {
      c.pause();
      c.seek(0, exact: true);
    },
    const SingleActivator(LogicalKeyboardKey.end): () {
      c.pause();
      c.seek(c.project.durationUs, exact: true);
    },
    const SingleActivator(LogicalKeyboardKey.keyK): c.togglePlay,
    // Timeline zoom.
    const SingleActivator(LogicalKeyboardKey.equal): () =>
        c.setZoom(c.pixelsPerSecond * 1.25),
    const SingleActivator(LogicalKeyboardKey.numpadAdd): () =>
        c.setZoom(c.pixelsPerSecond * 1.25),
    const SingleActivator(LogicalKeyboardKey.minus): () =>
        c.setZoom(c.pixelsPerSecond / 1.25),
    const SingleActivator(LogicalKeyboardKey.numpadSubtract): () =>
        c.setZoom(c.pixelsPerSecond / 1.25),
    // Adding and exporting.
    const SingleActivator(LogicalKeyboardKey.keyI, control: true): () {
      if (_engine.supportsMedia) _addMedia();
    },
    const SingleActivator(LogicalKeyboardKey.keyT, control: true): _addText,
    const SingleActivator(LogicalKeyboardKey.keyE, control: true): _export,
    const SingleActivator(LogicalKeyboardKey.f1): _showShortcuts,
    const SingleActivator(LogicalKeyboardKey.slash, shift: true):
        _showShortcuts,
    const SingleActivator(LogicalKeyboardKey.escape): () {
      final panels = ToolPanelScope.maybeOf(context);
      if (panels?.current != null) {
        panels!.close();
      } else {
        c.select(null);
      }
    },
  };

  /// The list of keyboard shortcuts (F1 or ?).
  void _showShortcuts() {
    const rows = [
      ('Space or K', 'Play / pause'),
      ('← →', 'One frame back / forward'),
      ('Shift + ← →', 'One second back / forward'),
      ('↑ ↓', 'Previous / next cut'),
      ('Home / End', 'Start / end of the video'),
      ('S', 'Split at the playhead'),
      ('Ctrl + D', 'Copy the selected clip'),
      ('Delete', 'Delete the selected clip'),
      ('Ctrl + Z', 'Undo'),
      ('Ctrl + Y', 'Redo'),
      ('+ / −', 'Zoom the timeline in / out'),
      ('Ctrl + I', 'Add media'),
      ('Ctrl + T', 'Add text'),
      ('Ctrl + E', 'Export'),
      ('Esc', 'Close the tool / unselect'),
      ('F1 or ?', 'This list'),
    ];
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Keyboard shortcuts'),
        content: SingleChildScrollView(
          child: Table(
            columnWidths: const {0: IntrinsicColumnWidth()},
            children: [
              for (final (keys, what) in rows)
                TableRow(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(0, 4, 16, 4),
                      child: Text(
                        keys,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(what),
                    ),
                  ],
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  /// True while a text box has the keyboard (typing must not trigger the
  /// editor's shortcuts: Backspace in an empty box would delete the clip).
  bool get _typing {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final typing = _typing;
    for (final entry in _shortcuts.entries) {
      if (!entry.key.accepts(event, HardwareKeyboard.instance)) continue;
      // While typing only Escape (close the tool) still works.
      if (typing && event.logicalKey != LogicalKeyboardKey.escape) {
        return KeyEventResult.ignored;
      }
      entry.value();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final panels = ToolPanelScope.watch(context)!;
    final panel = panels.current;
    // The on-screen keyboard doesn't squeeze the editor (that made the
    // video and its texts shrink while typing): the tool panel rises above
    // it instead, over the bottom of the screen.
    final keyboard = math.max(
      0.0,
      MediaQuery.viewInsetsOf(context).bottom -
          MediaQuery.viewPaddingOf(context).bottom,
    );
    final keyboardUp = keyboard > 0;
    return PopScope<Project>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // Back closes an open tool first.
        if (panels.current != null) {
          panels.close();
        } else {
          Navigator.of(context).pop(c.project);
        }
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Builder(
          builder: (context) => ListenableBuilder(
            listenable: c,
            builder: (context, _) => Scaffold(
              resizeToAvoidBottomInset: false,
              appBar: AppBar(
                leading: BackButton(
                  onPressed: () => Navigator.of(context).pop(c.project),
                ),
                titleSpacing: 0,
                title: InkWell(
                  onTap: _rename,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      c.project.name,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                actions: [
                  if (!Platform.isAndroid)
                    IconButton(
                      tooltip: 'Keyboard shortcuts (F1)',
                      icon: const Icon(Icons.keyboard_outlined),
                      onPressed: _showShortcuts,
                    ),
                  TextButton.icon(
                    onPressed: () => showCanvasSheet(context, c),
                    icon: const Icon(Icons.aspect_ratio, size: 18),
                    label: Text(c.project.canvas.label),
                  ),
                  const SizedBox(width: 4),
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: FilledButton(
                      onPressed: _export,
                      child: const Text('Export'),
                    ),
                  ),
                ],
              ),
              body: SafeArea(
                // The keyboard doesn't move the bottom edge (see below).
                maintainBottomViewPadding: true,
                child: LayoutBuilder(
                  builder: (context, box) {
                    final panelHeight = (box.maxHeight - 170).clamp(
                      0.0,
                      (box.maxHeight * 0.5).clamp(240.0, 330.0),
                    );
                    return Stack(
                      children: [
                        Column(
                          children: [
                            if (_missing.isNotEmpty)
                              MissingFilesBar(
                                missing: _missing,
                                onFind: _findMissing,
                              ),
                            Expanded(
                              child: PreviewView(
                                controller: c,
                                player: _previewWidget,
                                thumbnails: _thumbs,
                                onEditText: (id) =>
                                    showTextSheet(context, c, id),
                                pipPlayers: _pipPlayers,
                                pipGestures: _pipGestures,
                                reverseJobs: _reverses,
                              ),
                            ),
                            _TransportBar(controller: c),
                            const Divider(height: 1),
                            // A tool's settings take the place of the
                            // timeline and toolbar, so they never cover the
                            // video.
                            if (panel != null)
                              SizedBox(height: panelHeight)
                            else ...[
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxHeight: 230,
                                ),
                                child: SingleChildScrollView(
                                  child: TimelineView(
                                    controller: c,
                                    thumbnails: _thumbs,
                                    waveforms: _waves,
                                    onLongPressClip: _reorder,
                                    reverseJobs: _reverses,
                                    onTransitionTap: (i) => showTransitionSheet(
                                      context,
                                      c,
                                      _engine,
                                      i,
                                    ),
                                  ),
                                ),
                              ),
                              const Divider(height: 1),
                              ToolBar(tools: _tools(), memoryKey: _toolsKind()),
                            ],
                          ],
                        ),
                        // The panel always sits in this same place in the
                        // layout, so a text box in it keeps the keyboard
                        // while the panel rises above the keyboard.
                        if (panel != null)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: keyboard,
                            height: keyboardUp
                                ? math.min(120.0, panelHeight)
                                : panelHeight,
                            child: ToolPanelView(
                              key: ObjectKey(panel),
                              panel: panel,
                              onDone: () => panels.close(panel),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Time display, undo/redo, frame step and play/pause.
class _TransportBar extends StatelessWidget {
  const _TransportBar({required this.controller});

  final EditorController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final fps = c.project.frameRate;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '${formatTimecode(c.playheadUs, fps)} / '
                    '${formatTimecode(c.project.durationUs, fps)}',
                    style: textTheme.titleSmall?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                Text(
                  'min : sec : frame · ${fps.round()} fps',
                  style: textTheme.labelSmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurface
                        .withValues(alpha: 0.5),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Undo (Ctrl+Z)',
            onPressed: c.history.canUndo ? c.undo : null,
            icon: const Icon(Icons.undo),
          ),
          IconButton(
            tooltip: 'Redo (Ctrl+Y)',
            onPressed: c.history.canRedo ? c.redo : null,
            icon: const Icon(Icons.redo),
          ),
          IconButton(
            tooltip: 'Back one frame (←)',
            onPressed: () => c.stepFrame(-1),
            icon: const Icon(Icons.skip_previous),
          ),
          IconButton.filled(
            tooltip: c.playing ? 'Pause (Space)' : 'Play (Space)',
            onPressed: c.togglePlay,
            icon: Icon(c.playing ? Icons.pause : Icons.play_arrow),
          ),
          IconButton(
            tooltip: 'Forward one frame (→)',
            onPressed: () => c.stepFrame(1),
            icon: const Icon(Icons.skip_next),
          ),
        ],
      ),
    );
  }
}
