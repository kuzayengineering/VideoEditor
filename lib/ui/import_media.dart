import 'dart:io';

import 'package:flutter/material.dart';

import '../engine/android/android_engine.dart';
import '../engine/media_engine.dart';
import '../model/project.dart';

/// Lets the user pick videos, reads each one, and returns them as clips.
/// Files that can't be read are reported, the rest are still added.
Future<List<Clip>> pickAndReadVideos(
  BuildContext context,
  MediaEngine engine,
) async {
  final List<PickedMedia> picked;
  try {
    picked = await engine.pickVideos();
  } catch (e) {
    if (context.mounted) {
      _showError(context, 'Could not open the video picker.\n\n$e');
    }
    return const [];
  }
  if (picked.isEmpty || !context.mounted) return const [];

  final progress = ValueNotifier<int>(0);
  final status = ValueNotifier<String?>(null);
  final navigator = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: ListenableBuilder(
          listenable: Listenable.merge([progress, status]),
          builder: (context, _) => Row(
            children: [
              const SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(),
              ),
              const SizedBox(width: 20),
              Expanded(
                child: Text(
                  status.value ??
                      'Reading videos… ${progress.value + 1} of '
                          '${picked.length}',
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  final clips = <Clip>[];
  final failures = <String>[];
  for (var i = 0; i < picked.length; i++) {
    progress.value = i;
    final p = picked[i];
    try {
      final info = await engine.probe(p.source);
      if (info.durationUs <= 0) throw Exception('it has no length');
      if (!info.hasVideo || info.width == 0) {
        throw Exception('it has no picture (use "Music" to add sound files)');
      }
      // The photo picker hides real names ("PXL_…"); look it up.
      final real = await engine.realFileName(p.source);
      final name = niceFileName(real ?? p.displayName);
      // A streaming-format download gets an editing copy, so the preview
      // can jump to any frame.
      var source = p.source;
      if (engine is AndroidMediaEngine && await engine.isFragmented(source)) {
        status.value = 'Preparing "$name" for editing (one time)…';
        source = await engine.makeSeekable(
          source,
          onProgress: (f) => status.value =
              'Preparing "$name" for editing (one time)… '
              '${(f * 100).floor()} %',
        );
        status.value = null;
      }
      clips.add(
        Clip(
          id: 0,
          kind: ClipKind.video,
          name: name,
          sourcePath: source,
          media: info,
          sourceDurationUs: info.durationUs,
          sourceInUs: 0,
          sourceOutUs: info.durationUs,
          colorValue: 0xFF263238,
        ),
      );
    } catch (e) {
      failures.add('• ${p.displayName}: $e');
    }
  }
  navigator.pop();
  progress.dispose();
  status.dispose();

  if (failures.isNotEmpty && context.mounted) {
    _showError(
      context,
      'Some files could not be added:\n\n${failures.join('\n')}',
    );
  }
  return clips;
}

/// A file name without its extension ("Trip.mp4" → "Trip").
String niceFileName(String fileName) {
  final dot = fileName.lastIndexOf('.');
  return dot > 0 ? fileName.substring(0, dot) : fileName;
}

void _showError(BuildContext context, String text) {
  showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Something went wrong'),
      content: SingleChildScrollView(child: Text(text)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

/// Lets the user pick music, sound files or videos (whose sound is used),
/// and returns them as audio clips starting at [startUs].
Future<List<Clip>> pickAndReadAudio(
  BuildContext context,
  MediaEngine engine,
  int startUs,
) async {
  // From a video: the gallery picker (with pictures and lengths). From a
  // file: the file browser (music, sound effects, any video file).
  var fromVideo = false;
  if (Platform.isAndroid) {
    final choice = await showModalBottomSheet<bool>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.video_library_outlined),
              title: const Text('Sound from a video'),
              subtitle: const Text('Pick from your videos (with previews)'),
              onTap: () => Navigator.pop(context, true),
            ),
            ListTile(
              leading: const Icon(Icons.library_music_outlined),
              title: const Text('Music or sound file'),
              subtitle: const Text('Browse files'),
              onTap: () => Navigator.pop(context, false),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return const [];
    fromVideo = choice;
  }
  final List<PickedMedia> picked;
  try {
    picked = fromVideo ? await engine.pickVideos() : await engine.pickAudio();
  } catch (e) {
    if (context.mounted) {
      _showError(context, 'Could not open the file picker.\n\n$e');
    }
    return const [];
  }
  if (picked.isEmpty || !context.mounted) return const [];
  final clips = <Clip>[];
  final failures = <String>[];
  for (final p in picked) {
    try {
      final info = await engine.probe(p.source);
      if (!info.hasAudio) throw Exception('it has no sound');
      if (info.durationUs <= 0) throw Exception('it has no length');
      // The gallery picker hides real names ("PXL_…"); look it up.
      final real = fromVideo ? await engine.realFileName(p.source) : null;
      clips.add(
        Clip(
          id: 0,
          kind: ClipKind.audio,
          name: niceFileName(real ?? p.displayName),
          sourcePath: p.source,
          media: info,
          sourceDurationUs: info.durationUs,
          sourceInUs: 0,
          sourceOutUs: info.durationUs,
          startUs: startUs,
          colorValue: 0xFF2E7D32,
        ),
      );
    } catch (e) {
      failures.add('• ${p.displayName}: $e');
    }
  }
  if (failures.isNotEmpty && context.mounted) {
    _showError(
      context,
      'Some files could not be added:\n\n${failures.join('\n')}',
    );
  }
  return clips;
}
