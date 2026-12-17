import 'package:flutter/material.dart';

import '../engine/media_engine.dart';
import 'library_screen.dart';
import 'vault.dart';
import '../ui/keep_behind_route.dart';

/// Shows a "please wait" box with a changing message while [work] runs.
Future<T> withProgress<T>(
  BuildContext context,
  String first,
  Future<T> Function(void Function(String text) say) work,
) async {
  final text = ValueNotifier<String>(first);
  final navigator = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(),
            ),
            const SizedBox(width: 20),
            Expanded(
              child: ValueListenableBuilder<String>(
                valueListenable: text,
                builder: (_, t, _) => Text(t),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  try {
    return await work((t) => text.value = t);
  } finally {
    navigator.pop();
    text.dispose();
  }
}

void showSecureError(BuildContext context, String title, Object error) {
  showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SelectableText('$error'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

/// Asks the phone for videos ([audio] false) or sound files and puts an
/// encrypted copy of each into the library, then offers to delete the
/// phone's own copies. Returns the new items.
Future<List<VaultItem>> importFromPhone(
  BuildContext context,
  SecureVault vault,
  MediaEngine engine, {
  required bool audio,
}) async {
  final List<PickedMedia> picked;
  try {
    picked = audio ? await engine.pickAudio() : await engine.pickVideos();
  } catch (e) {
    if (context.mounted) {
      showSecureError(context, 'Could not open the picker', e);
    }
    return const [];
  }
  if (picked.isEmpty || !context.mounted) return const [];
  final added = <VaultItem>[];
  final failures = <String>[];
  final done = <String>[];
  await withProgress(context, 'Encrypting…', (say) async {
    for (var i = 0; i < picked.length; i++) {
      final p = picked[i];
      final real = await _realName(engine, p.source);
      final name = real ?? p.displayName;
      try {
        final item = await vault.importMedia(
          engine,
          p,
          realName: name,
          onProgress: (step, f) => say(
            '$step "$name" (${i + 1} of ${picked.length})… '
            '${(f * 100).floor()} %',
          ),
        );
        added.add(item);
        done.add(p.source);
      } catch (e) {
        failures.add('• $name: $e');
      }
    }
  });
  if (!context.mounted) return added;
  if (failures.isNotEmpty) {
    showSecureError(
      context,
      'Some files could not be added',
      failures.join('\n'),
    );
  }
  if (done.isNotEmpty) await offerDeleteOriginals(context, vault, done);
  return added;
}

Future<String?> _realName(MediaEngine engine, String source) async {
  try {
    return await engine.realFileName(source);
  } catch (_) {
    return null;
  }
}

/// After encrypting: offers to delete the phone's own (readable) copies.
Future<void> offerDeleteOriginals(
  BuildContext context,
  SecureVault vault,
  List<String> sources,
) async {
  final deletable = <String>[];
  for (final s in sources) {
    try {
      if (await vault.crypto.canDeleteOriginal(s)) deletable.add(s);
    } catch (_) {}
  }
  if (!context.mounted) return;
  final others = sources.length - deletable.length;
  final n = sources.length;
  final yes = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(n == 1 ? 'Delete the original?' : 'Delete the originals?'),
      content: Text(
        '${n == 1 ? 'An encrypted copy is' : 'Encrypted copies are'} now in '
        'your secure library (checked by reading ${n == 1 ? 'it' : 'them'} '
        'back). The phone still has the normal, readable '
        '${n == 1 ? 'file' : 'files'}.'
        '${deletable.isEmpty
            ? '\n\nThe app can\'t delete files from that '
                  'place; delete them yourself if you want them gone.'
            : others > 0
            ? '\n\n$others of them are in a place the app '
                  'can\'t delete from; delete those yourself.'
            : ''}'
        '${deletable.isNotEmpty ? '\n\nAndroid will ask you to confirm.' : ''}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(deletable.isEmpty ? 'OK' : 'Keep'),
        ),
        if (deletable.isNotEmpty)
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              deletable.length == 1
                  ? 'Delete it'
                  : 'Delete ${deletable.length}',
            ),
          ),
      ],
    ),
  );
  if (yes != true) return;
  try {
    final gone = await vault.crypto.deleteOriginals(deletable);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          gone == 0
              ? 'Nothing was deleted.'
              : gone == 1
              ? 'Deleted the original.'
              : 'Deleted $gone originals.',
        ),
      ),
    );
  } catch (e) {
    if (context.mounted) showSecureError(context, 'Could not delete them', e);
  }
}

/// Inside a secure project: picks videos ([audio] false) or sounds, from
/// the secure library or from the phone (encrypted into the library
/// first). Returns their decrypted working copies to edit.
Future<List<PickedMedia>> pickSecureMedia(
  BuildContext context,
  SecureVault vault,
  MediaEngine engine, {
  required bool audio,
}) async {
  final from = await showModalBottomSheet<String>(
    context: context,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.enhanced_encryption_outlined),
            title: const Text('Secure library'),
            subtitle: Text(
              audio
                  ? 'Sounds, or the sound of videos, already encrypted'
                  : 'Videos already encrypted',
            ),
            onTap: () => Navigator.pop(context, 'library'),
          ),
          ListTile(
            leading: const Icon(Icons.video_library_outlined),
            title: Text(audio ? 'A video from the phone' : 'From the phone'),
            subtitle: const Text('An encrypted copy is added to the library'),
            onTap: () => Navigator.pop(context, 'video'),
          ),
          if (audio)
            ListTile(
              leading: const Icon(Icons.library_music_outlined),
              title: const Text('A music or sound file from the phone'),
              subtitle: const Text('An encrypted copy is added to the library'),
              onTap: () => Navigator.pop(context, 'audio'),
            ),
        ],
      ),
    ),
  );
  if (from == null || !context.mounted) return const [];
  List<VaultItem> items;
  if (from == 'library') {
    items =
        await Navigator.of(context).push<List<VaultItem>>(
          KeepBehindRoute(
            builder: (_) => SecureLibraryScreen(
              vault: vault,
              engine: engine,
              pick: audio ? LibraryPick.any : LibraryPick.videos,
            ),
          ),
        ) ??
        const [];
  } else {
    items = await importFromPhone(
      context,
      vault,
      engine,
      audio: from == 'audio',
    );
  }
  if (items.isEmpty || !context.mounted) return const [];
  final result = <PickedMedia>[];
  try {
    await withProgress(context, 'Decrypting…', (say) async {
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        final path = await vault.workingCopy(
          item,
          onProgress: (f) => say(
            'Decrypting "${item.name}" (${i + 1} of ${items.length})… '
            '${(f * 100).floor()} %',
          ),
        );
        result.add(PickedMedia(path, '${item.name}.${item.ext}'));
      }
    });
  } catch (e) {
    if (context.mounted) showSecureError(context, 'Could not decrypt it', e);
  }
  return result;
}
