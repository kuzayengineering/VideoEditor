import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import '../../model/export_settings.dart';
import '../../model/project.dart';
import '../../secure/external_screen.dart';
import '../media_engine.dart';

const _channel = MethodChannel('ve/engine');

/// The Android video engine, built on Google's Media3 (ExoPlayer for preview,
/// Transformer for export). The heavy lifting happens in Kotlin; see
/// android/app/src/main/kotlin/.../ExportService.kt.
class AndroidMediaEngine implements MediaEngine {
  @override
  bool get supportsMedia => true;

  @override
  Future<List<PickedMedia>> pickVideos() async {
    final list =
        await ExternalScreen.run(
          () => _channel.invokeListMethod<Map>('pickVideos'),
        ) ??
        const [];
    return [
      for (final m in list)
        PickedMedia(m['source'] as String, m['name'] as String),
    ];
  }

  @override
  Future<MediaInfo> probe(String source) async {
    final map = await _channel.invokeMapMethod<String, Object?>('probe', {
      'source': source,
    });
    return MediaInfo.fromJson(map!);
  }

  @override
  Future<List<PickedMedia>> pickAudio() async {
    final list =
        await ExternalScreen.run(
          () => _channel.invokeListMethod<Map>('pickAudio'),
        ) ??
        const [];
    return [
      for (final m in list)
        PickedMedia(m['source'] as String, m['name'] as String),
    ];
  }

  @override
  Future<void> speechAudio(String source, int inUs, int outUs, String output) =>
      _channel.invokeMethod('speechAudio', {
        'source': source,
        'inUs': inUs,
        'outUs': outUs,
        'output': output,
      });

  @override
  Future<Uint8List> waveform(String source) async =>
      await _channel.invokeMethod<Uint8List>('waveform', {'source': source}) ??
      Uint8List(0);

  int _nextAudioId = 1;

  @override
  ClipAudioPlayer createAudioPlayer() => _AndroidClipAudio(_nextAudioId++);

  @override
  Future<List<String?>> thumbnails(
    String source,
    MediaInfo info,
    List<int> timesUs, {
    int height = 120,
    bool exact = false,
  }) async {
    final list = await _channel.invokeListMethod<String?>('thumbnails', {
      'source': source,
      'timesUs': timesUs,
      'height': height,
      'exact': exact,
    });
    return list ?? List.filled(timesUs.length, null);
  }

  @override
  bool get supportsBackgrounds => false;

  @override
  bool get supportsAllTransitions => true;

  /// Stops the preview clip being made (it's no longer needed).
  Future<void> cancelPreviewRender() async {
    try {
      await _channel.invokeMethod('cancelRender');
    } catch (_) {}
  }

  /// Makes the transition's little video for the preview (in the
  /// background, with the same blending as the export), in HDR if the clips
  /// are HDR. The preview then plays it in place of the cut.
  @override
  Future<String?> renderPreviewClip(Project project, String key) async {
    final dir = await Directory(
      '${(await getApplicationCacheDirectory()).path}/transitions',
    ).create(recursive: true);
    final out = File('${dir.path}/$key.mp4');
    if (await out.exists()) return out.path;
    // Same size as the preview player's picture.
    final ratio = project.canvas.value;
    final w = ratio >= 1 ? 1920.0 : 1920 * ratio;
    final h = ratio >= 1 ? 1920 / ratio : 1920.0;
    final result = await _channel.invokeMethod<Map>('renderTransition', {
      'segments': [
        for (final seg in segmentsOf(project, blend: true)) seg.toMap(),
      ],
      ..._blendArgs(blendLayersOf(project)),
      'dips': [for (final d in dipsOf(project, blend: true)) dipMap(d)],
      'width': (w / 2).round() * 2,
      'height': (h / 2).round() * 2,
      'frameRate': project.frameRate.round(),
      'path': '${out.path}.part.mp4',
    });
    if (result?['ok'] != true) {
      throw Exception(result?['error'] ?? 'unknown problem');
    }
    await File('${out.path}.part.mp4').rename(out.path);
    return out.path;
  }

  @override
  Future<ReverseProxy> prepareReverse(
    Clip clip, {
    void Function(double fraction)? onProgress,
  }) async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/reversed');
    await dir.create(recursive: true);
    // Sound clips: only the sound is reversed (its own file).
    final soundOnly = clip.kind == ClipKind.audio;
    final key =
        '${clip.sourcePath.hashCode.toUnsigned(32).toRadixString(16)}_'
        '${clip.sourceInUs}_${clip.sourceOutUs}${soundOnly ? '_sound' : ''}';
    final out = File('${dir.path}/$key.${soundOnly ? 'm4a' : 'mp4'}');
    lastReverseNote = null;
    if (!await out.exists()) {
      // Ask for progress while the phone works on it.
      final timer = Timer.periodic(const Duration(milliseconds: 300), (
        _,
      ) async {
        final p = await _channel.invokeMethod<double>('reverseProgress', {
          'output': out.path,
        });
        if (p != null) onProgress?.call(p);
      });
      try {
        await _channel.invokeMethod<String>('reverse', {
          'source': clip.sourcePath,
          'inUs': clip.sourceInUs,
          'outUs': clip.sourceOutUs,
          'output': out.path,
          'audioOnly': soundOnly,
        });
        lastReverseNote = await _channel.invokeMethod<String>('reverseNote');
      } on PlatformException catch (e) {
        throw Exception(e.message ?? 'Reversing failed.');
      } finally {
        timer.cancel();
      }
    }
    onProgress?.call(1);
    return ReverseProxy(out.path, clip.sourceInUs, clip.sourceOutUs);
  }

  @override
  bool get supportsFaceLock => true;

  @override
  Future<List<FacePoint>> trackFace(
    Clip clip, {
    required String model,
    double? tapX,
    double? tapY,
    void Function(double fraction)? onProgress,
  }) async {
    final timer = Timer.periodic(const Duration(milliseconds: 300), (_) async {
      final p = await _channel.invokeMethod<double>('trackFaceProgress');
      if (p != null) onProgress?.call(p);
    });
    try {
      final raw = await _channel.invokeListMethod<double>('trackFace', {
        'source': clip.sourcePath,
        'fromUs': clip.sourceInUs,
        'toUs': clip.sourceOutUs,
        'model': model,
        'tapX': ?tapX,
        'tapY': ?tapY,
      });
      final r = raw ?? const [];
      return [
        for (var i = 0; i + 3 < r.length; i += 4)
          FacePoint(r[i].round(), r[i + 1], r[i + 2], r[i + 3]),
      ];
    } on PlatformException catch (e) {
      throw Exception(e.message ?? 'Finding the face failed.');
    } finally {
      timer.cancel();
    }
  }

  @override
  Future<void> cancelFaceTrack() => _channel.invokeMethod('cancelTrackFace');

  @override
  Future<String?> pickOutputFolder() =>
      ExternalScreen.run(() => _channel.invokeMethod<String>('pickFolder'));

  @override
  Future<void> deleteThumbnails(Set<String> sources) =>
      _channel.invokeMethod('deleteThumbnails', {'sources': sources.toList()});

  @override
  Future<String?> locationOf(String source) async {
    try {
      return await _channel.invokeMethod<String>('locationOf', {
        'source': source,
      });
    } catch (_) {
      return null;
    }
  }

  /// How the last reverse went, if it needed the slower way (and why).
  String? lastReverseNote;

  /// True when [source] is a streaming-format (fragmented) MP4, which
  /// can't be jumped around in well (see Seekable.kt).
  Future<bool> isFragmented(String source) async {
    try {
      return await _channel.invokeMethod<bool>('isFragmented', {
            'source': source,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// The longest time between full frames found in [source] (sampled).
  Future<int> keyFrameGapUs(String source) async {
    try {
      return (await _channel.invokeMethod<num>('keyFrameGap', {
            'source': source,
          }))?.toInt() ??
          0;
    } catch (_) {
      return 0;
    }
  }

  /// How [source] is built, in words.
  Future<String> videoReport(String source) async {
    try {
      return await _channel.invokeMethod<String>('videoReport', {
            'source': source,
          }) ??
          '';
    } on PlatformException catch (e) {
      return 'Could not read it: ${e.message}';
    }
  }

  /// Makes (once) the editing copy of [source]: repackaged with an index
  /// (a streaming-format file), or with [reencode] re-compressed with a
  /// full frame every second (full frames far apart). Returns its path.
  Future<String> makeSeekable(
    String source, {
    bool reencode = false,
    int startUs = 0,
    int endUs = -1,
    void Function(double fraction)? onProgress,
  }) async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/editable');
    await dir.create(recursive: true);
    final out = File(
      '${dir.path}/${source.hashCode.toUnsigned(32).toRadixString(16)}'
      '${reencode ? 'k' : ''}'
      '${startUs > 0 || endUs > 0 ? '_${startUs}_$endUs' : ''}.mp4',
    );
    if (await out.exists()) return out.path;
    final timer = Timer.periodic(const Duration(milliseconds: 300), (_) async {
      final p = await _channel.invokeMethod<double>('seekableProgress');
      if (p != null) onProgress?.call(p);
    });
    try {
      await _channel.invokeMethod<String>(
        reencode ? 'reencodeForEditing' : 'makeSeekable',
        {
          'source': source,
          'output': out.path,
          'startUs': startUs,
          'endUs': endUs,
        },
      );
    } on PlatformException catch (e) {
      throw Exception(e.message ?? 'The editing copy could not be made.');
    } finally {
      timer.cancel();
    }
    return out.path;
  }

  /// Smooth-preview copies (small copies the preview plays) on or off.
  Future<void> setSmoothPreview(bool on) =>
      _channel.invokeMethod<void>('previewSmooth', {'on': on});

  /// Space the smooth-preview copies take, in bytes.
  Future<int> previewCopiesBytes() async =>
      (await _channel.invokeMethod<num>('previewCopiesBytes'))?.toInt() ?? 0;

  /// Deletes the smooth-preview copies (made again when needed).
  Future<void> deletePreviewCopies() =>
      _channel.invokeMethod<void>('previewCopiesDelete');

  /// Deletes only these videos' smooth-preview copies.
  Future<void> deletePreviewCopiesFor(Set<String> sources) =>
      _channel.invokeMethod<void>('previewCopiesDeleteFor', {
        'sources': sources.toList(),
      });

  /// Stops the editing copy being made (its half-made file is removed).
  Future<void> cancelEditingCopy() =>
      _channel.invokeMethod<void>('cancelEditingCopy');

  @override
  Future<String?> realFileName(String source) async {
    try {
      return await _channel.invokeMethod<String>('realFileName', {
        'source': source,
      });
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Set<String>> missingSources(Iterable<String> sources) async {
    final list = await _channel.invokeListMethod<String>('missingSources', {
      'sources': sources.toList(),
    });
    return {...?list};
  }

  @override
  Future<String?> pickSearchFolder() =>
      ExternalScreen.run(() => _channel.invokeMethod<String>('pickFolder'));

  @override
  Future<List<PickedMedia>> mediaFilesIn(String folder) async {
    final list =
        await _channel.invokeListMethod<Map>('mediaFilesIn', {
          'folder': folder,
        }) ??
        const [];
    return [
      for (final m in list)
        PickedMedia(m['source'] as String, m['name'] as String),
    ];
  }

  @override
  String describeFolder(String? folder) {
    if (folder == null) return 'Movies / Video Editor';
    // content://…/tree/primary%3AMovies%2FTrips → "Movies/Trips"
    final tree = Uri.decodeComponent(folder.split('/tree/').last);
    final path = tree.contains(':')
        ? tree.substring(tree.indexOf(':') + 1)
        : tree;
    return path.isEmpty ? 'Phone storage' : path;
  }

  @override
  Future<String?> checkExport(Project project, ExportSettings settings) async {
    final clips = [
      for (final c in project.mainTrack.clips)
        if (c.isMedia) c,
    ];
    if (clips.isEmpty) return 'Add a video first.';
    if (!project.background.isPlainBlack) {
      return 'Colored and blurred backgrounds can\'t be exported on Android '
          'yet. Set the background back to black.';
    }
    // Picture-in-picture videos count too: they're mixed into the same
    // picture.
    final transfers = {
      for (final c in clips) c.media!.transfer,
      for (final t in project.overlayTracks)
        for (final c in t.clips)
          if (c.isMedia) c.media!.transfer,
    };
    final range = settings.dynamicRange;
    if (range.isHdr) {
      if (transfers.length == 1 && transfers.single == ColorTransfer.sdr) {
        return 'All your clips are SDR, so there is no HDR to keep. Choose SDR.';
      }
      if (transfers.contains(ColorTransfer.sdr)) {
        return 'On Android, an HDR export can\'t mix HDR and SDR clips yet. '
            'Choose SDR, or use only HDR clips. (Mixing arrives in a later '
            'update; the Windows version can already do it.)';
      }
      final wanted = range == DynamicRange.hlg
          ? ColorTransfer.hlg
          : ColorTransfer.pq;
      if (transfers.any((t) => t != wanted)) {
        final have = transfers.first == ColorTransfer.hlg
            ? 'HDR · HLG'
            : 'HDR · HDR10';
        return 'On Android, HDR exports keep your clips\' own HDR format. '
            'Your clips are $have, so choose "$have".';
      }
    }
    return null;
  }

  @override
  PreviewPlayer createPreview() => AndroidPreviewPlayer();

  @override
  OverlayPlayer? createOverlayPlayer() => AndroidOverlayPlayer();

  AndroidExportJob? _job;

  @override
  Future<ExportJob> startExport(ExportRequest request) async {
    final problem = await checkExport(request.project, request.settings);
    if (problem != null) throw Exception(problem);
    final s = request.settings;
    // (Every clip's sound with the project's leveling, and tiny fades at
    // hard cuts so they don't click.)
    final project = request.project.leveled().withPopGuards();
    final clips = [
      for (final c in project.mainTrack.clips)
        if (c.isMedia) c,
    ];
    final dims = s.dimensionsFor(project.canvas);
    // Transitions: mixing ones use a second picture layer; "through
    // black/white" trim the clips and dip (see segmentsOf / blendLayersOf).
    final segments = segmentsOf(project, blend: true);
    final blends = blendLayersOf(project);
    // Media3 keeps the source frame rate when it is lower than the target
    // (it never invents frames), so the expected count follows suit.
    var frames = 0;
    var durationUs = 0;
    for (final seg in segments) {
      // Slowed down, a clip shows its frames for longer (×0.5 of a 60 fps
      // video gives 30 new frames a second); sped up, frames beyond the
      // export's rate are dropped.
      // (Smooth slow motion makes in-between frames up to the full rate.)
      final own = seg.clip!.smoothsSlowMo
          ? s.frameRate
          : seg.clip!.media!.frameRate * seg.speed;
      final fps = own < s.frameRate ? own : s.frameRate;
      frames += (seg.timelineUs * fps / 1000000).round();
      durationUs += seg.timelineUs;
    }
    await _channel.invokeMethod('startExport', {
      'segments': [for (final seg in segments) seg.toMap()],
      ..._blendArgs(blends),
      'pips': [
        for (final l in pipLayersOf(
          project,
          segments,
          canvasWidth: dims.width,
          canvasHeight: dims.height,
        ))
          {'segments': l.segments, 'windows': l.windows},
      ],
      // If mixing fails on the phone: every transition as a dip instead.
      if (blends != null || project.overlayTracks.isNotEmpty) ...{
        'fallbackSegments': [
          for (final seg in segmentsOf(project)) seg.toMap(),
        ],
        'fallbackDips': [for (final d in dipsOf(project)) dipMap(d)],
      },
      'dips': [for (final d in dipsOf(project, blend: true)) dipMap(d)],
      'zooms': [for (final z in project.zoomSpans) zoomSpanMap(z)],
      if (project.levels) 'limitDb': AudioFx.limitDb,
      'texts': textLayersFor(project, request.textImages),
      'audioTracks': [
        // Picture-in-picture clips' own sound.
        for (final t in project.overlayTracks)
          [
            for (final a in t.clips)
              if (a.isMedia && (a.media?.hasAudio ?? false))
                {
                  ...PreviewSegment.of(a).toMap(),
                  'startUs': a.startUs,
                  'hasVideo': true,
                },
          ],
        for (final t in project.audioTracks)
          [
            for (final a in t.clips)
              // (Reversed: its reversed copy, sound only, once made.)
              if (a.isMedia && (!a.reversed || a.reverseReady))
                {
                  ...PreviewSegment.of(a).toMap(),
                  'startUs': a.startUs,
                  'hasVideo': !a.reversed && (a.media?.hasVideo ?? false),
                },
          ],
      ],
      'width': dims.width,
      'height': dims.height,
      'frameRate': s.frameRate,
      'bitrate': s.videoBitrateFor(project.canvas, project: project),
      'codec': s.codec.name,
      'range': s.dynamicRange.name,
      'folder': s.outputFolder,
      'fileName': request.fileName,
      if (!s.writesDate) 'noDate': true,
      if (s.writesDate && s.creationTime != null)
        'createdAtMs': s.creationTime!.millisecondsSinceEpoch,
      if (s.keepLocation && s.location != null) 'location': s.location,
      if (s.chapters)
        'chapters': [
          for (final (at, title) in project.chapters)
            {'startUs': at, 'title': title},
        ],
      'expectedFrames': frames,
      'expectedDurationUs': durationUs,
    });
    final job = AndroidExportJob._(clips.length);
    _job = job;
    job._startPolling();
    return job;
  }

  @override
  Future<ExportJob?> runningExport() async {
    final existing = _job;
    if (existing != null && !existing.latest.finished) return existing;
    final status = await _channel.invokeMapMethod<String, Object?>(
      'exportStatus',
    );
    final state = status?['state'];
    if (state == 'preparing' || state == 'running' || state == 'finishing') {
      final job = AndroidExportJob._(1);
      _job = job;
      job._startPolling();
      return job;
    }
    return null;
  }
}

class AndroidExportJob implements ExportJob {
  AndroidExportJob._(this._clipCount);

  final int _clipCount;
  final _controller = StreamController<ExportProgress>.broadcast();
  Timer? _timer;
  ExportProgress _latest = const ExportProgress(ExportState.preparing);

  @override
  ExportProgress get latest => _latest;

  @override
  Stream<ExportProgress> get progress => _controller.stream;

  void _startPolling() {
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => _poll());
  }

  Future<void> _poll() async {
    final Map<String, Object?>? s;
    try {
      s = await _channel.invokeMapMethod<String, Object?>('exportStatus');
    } catch (_) {
      return;
    }
    if (s == null) return;
    final state = switch (s['state']) {
      'preparing' => ExportState.preparing,
      'running' => ExportState.running,
      'finishing' => ExportState.finishing,
      'done' => ExportState.done,
      'cancelled' => ExportState.cancelled,
      'failed' => ExportState.failed,
      _ => ExportState.preparing,
    };
    final v = (s['verification'] as Map?)?.cast<String, Object?>();
    final verification = v == null
        ? null
        : ExportVerification(
            expectedFrames: (v['expectedFrames'] as num).toInt(),
            actualFrames: (v['actualFrames'] as num).toInt(),
            expectedDurationUs: (v['expectedDurationUs'] as num).toInt(),
            actualDurationUs: (v['actualDurationUs'] as num).toInt(),
            isHdr: v['isHdr'] as bool?,
            // Each clip boundary may round by a frame on Android.
            toleranceFrames: _clipCount + 1,
          );
    final p = ExportProgress(
      state,
      fraction: (s['fraction'] as num?)?.toDouble() ?? 0,
      message: state == ExportState.done && verification != null
          ? verification.describe()
          : s['message'] as String?,
      outputLocation: s['location'] as String?,
      verification: verification,
    );
    _latest = p;
    if (!_controller.isClosed) _controller.add(p);
    if (p.finished) {
      _timer?.cancel();
      await _controller.close();
    }
  }

  @override
  Future<void> cancel() => _channel.invokeMethod('cancelExport');
}

/// Preview on Android: Media3's ExoPlayer drawing into a native SurfaceView,
/// which shows real HDR on the Pixel's HDR screen.
/// The second layer and transition windows, for the method channel.
Map<String, Object?> _blendArgs(BlendLayers? b) => b == null
    ? const {}
    : {
        'layerB': [for (final s in b.layerB) s.toMap()],
        'blends': [for (final w in b.windows) w.toMap()],
        'blendAudio': b.audio,
      };

class AndroidPreviewPlayer implements PreviewPlayer {
  @override
  Widget buildView(BuildContext context) => PlatformViewLink(
    viewType: 've/preview',
    surfaceFactory: (context, controller) => AndroidViewSurface(
      controller: controller as AndroidViewController,
      gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
      hitTestBehavior: PlatformViewHitTestBehavior.transparent,
    ),
    onCreatePlatformView: (params) =>
        PlatformViewsService.initExpensiveAndroidView(
            id: params.id,
            viewType: 've/preview',
            layoutDirection: TextDirection.ltr,
            creationParamsCodec: const StandardMessageCodec(),
            onFocus: () => params.onFocusChanged(true),
          )
          ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
          ..create(),
  );

  @override
  Future<void> setTimeline(
    List<PreviewSegment> segments, {
    int canvasWidth = 1920,
    int canvasHeight = 1080,
    BlendLayers? blends,
  }) => _channel.invokeMethod('previewSetTimeline', {
    'segments': [for (final s in segments) s.toMap()],
    ..._blendArgs(blends),
    'canvasWidth': canvasWidth,
    'canvasHeight': canvasHeight,
  });

  /// Mixes transitions live (two players side by side) when every clip
  /// around them plays as is or with only a filter; otherwise transitions
  /// play from little pre-made videos (see renderPreviewClip).
  @override
  bool get blendsTransitions => true;

  @override
  bool drawsEffects(List<PreviewSegment> segments) =>
      segments.any((s) => s.hasEffects);

  @override
  Future<void> play() => _channel.invokeMethod('previewPlay');

  @override
  Future<void> pause() => _channel.invokeMethod('previewPause');

  @override
  Future<void> setScrubbing(bool on) =>
      _channel.invokeMethod('previewScrubbing', {'on': on});

  @override
  bool get gradesLive => true;

  @override
  Future<void> setGrades(Map<int, List<double>> grades) =>
      _channel.invokeMethod('previewGrades', {
        'grades': {for (final e in grades.entries) '${e.key}': e.value},
      });

  @override
  Future<void> suspend() => _channel.invokeMethod('previewSuspend');

  @override
  Future<void> seek(int timeUs, {bool exact = true, int toleranceUs = 0}) =>
      _channel.invokeMethod('previewSeek', {
        'timeUs': timeUs,
        'exact': exact,
        'toleranceUs': toleranceUs,
      });

  @override
  Future<void> setVolume(double volume) =>
      _channel.invokeMethod('previewVolume', {'volume': volume});

  @override
  Future<int> position() async =>
      (await _channel.invokeMethod<num>('previewPosition'))?.toInt() ?? 0;

  @override
  Future<PreviewStatus> status() async {
    final m = await _channel.invokeMapMethod<String, Object?>('previewStatus');
    if (m == null) return PreviewStatus.idle;
    return PreviewStatus(
      busy: m['busy'] as String?,
      busyMs: (m['busyMs'] as num?)?.toInt() ?? 0,
      error: m['error'] as String?,
      copies: m['copies'] as String?,
    );
  }

  @override
  Future<void> clearError() => _channel.invokeMethod('previewClearError');

  @override
  Future<void> dispose() =>
      _channel.invokeMethod('previewSetTimeline', {'segments': <Object>[]});
}

class _AndroidClipAudio implements ClipAudioPlayer {
  _AndroidClipAudio(this.id);

  final int id;

  @override
  Future<void> open(String source) =>
      _channel.invokeMethod('audioOpen', {'id': id, 'source': source});

  @override
  Future<void> seek(int sourceUs) =>
      _channel.invokeMethod('audioSeek', {'id': id, 'sourceUs': sourceUs});

  @override
  Future<void> play() => _channel.invokeMethod('audioPlay', {'id': id});

  @override
  Future<void> pause() => _channel.invokeMethod('audioPause', {'id': id});

  @override
  Future<void> setVolume(double volume) =>
      _channel.invokeMethod('audioVolume', {'id': id, 'volume': volume});

  @override
  Future<void> setRate(double rate) =>
      _channel.invokeMethod('audioRate', {'id': id, 'rate': rate});

  @override
  Future<void> setEffects(AudioFx? fx) => _channel.invokeMethod(
    'audioEffects',
    {'id': id, 'fx': (fx ?? AudioFx.none).toEngineMap()},
  );

  @override
  Future<void> dispose() => _channel.invokeMethod('audioRelease', {'id': id});
}

/// One picture-in-picture clip in the Android preview: a separate player
/// drawing into a Flutter texture, which the screen moves, sizes and turns.
class AndroidOverlayPlayer implements OverlayPlayer {
  AndroidOverlayPlayer() {
    _ready = _channel.invokeMethod<num>('overlayCreate').then((id) {
      _textureId.value = id?.toInt();
      return id?.toInt();
    });
  }

  late final Future<int?> _ready;
  final _textureId = ValueNotifier<int?>(null);
  final _turns = ValueNotifier<int>(0);
  bool _disposed = false;

  @override
  Widget buildView(BuildContext context) => ValueListenableBuilder<int?>(
    valueListenable: _textureId,
    builder: (context, id, _) => id == null
        ? const SizedBox.expand()
        : ValueListenableBuilder<int>(
            valueListenable: _turns,
            builder: (context, turns, _) => RotatedBox(
              quarterTurns: turns,
              child: Texture(textureId: id),
            ),
          ),
  );

  Future<void> _call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    final id = await _ready;
    if (id == null || _disposed) return;
    await _channel.invokeMethod(method, {'id': id, ...args});
  }

  @override
  Future<void> open(PreviewSegment segment, {bool cutout = false}) async {
    final id = await _ready;
    if (id == null || _disposed) return;
    final turns = await _channel.invokeMethod<num>('overlayOpen', {
      'id': id,
      'source': segment.source,
      'inUs': segment.inUs,
      'outUs': segment.outUs,
      'speed': segment.speed,
      'cutout': cutout,
    });
    _turns.value = turns?.toInt() ?? 0;
  }

  @override
  Future<void> seek(int offsetUs, {bool exact = true}) =>
      _call('overlaySeek', {'offsetUs': offsetUs, 'exact': exact});

  @override
  Future<void> play() => _call('overlayPlay');

  @override
  Future<void> pause() => _call('overlayPause');

  @override
  Future<void> setVolume(double volume) =>
      _call('overlayVolume', {'volume': volume});

  @override
  Future<void> dispose() async {
    await _call('overlayRelease');
    _disposed = true;
  }
}
