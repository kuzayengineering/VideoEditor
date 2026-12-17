import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../engine/media_engine.dart';
import 'secure_import.dart';
import 'vault.dart';

/// What the library is opened to pick (null: just to look and manage).
enum LibraryPick { videos, any }

/// The encrypted videos and sounds: add, rename, save a normal copy to the
/// phone, delete. Opened with [pick] it returns the chosen items.
class SecureLibraryScreen extends StatefulWidget {
  const SecureLibraryScreen({
    super.key,
    required this.vault,
    required this.engine,
    this.pick,
  });

  final SecureVault vault;
  final MediaEngine engine;
  final LibraryPick? pick;

  @override
  State<SecureLibraryScreen> createState() => _SecureLibraryScreenState();
}

class _SecureLibraryScreenState extends State<SecureLibraryScreen> {
  SecureVault get vault => widget.vault;
  final Map<String, Future<Uint8List?>> _thumbs = {};
  final Set<String> _chosen = {};
  int? _bytes;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  Future<void> _measure() async {
    final b = await vault.bytesUsed();
    if (mounted) setState(() => _bytes = b);
  }

  List<VaultItem> get _shown {
    final all = [...vault.items]
      ..sort((a, b) => b.addedMs.compareTo(a.addedMs));
    if (widget.pick == LibraryPick.videos) {
      return [
        for (final i in all)
          if (!i.audio) i,
      ];
    }
    return all;
  }

  Future<void> _add() async {
    final audio = await showModalBottomSheet<bool>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.video_library_outlined),
              title: const Text('Videos'),
              onTap: () => Navigator.pop(context, false),
            ),
            ListTile(
              leading: const Icon(Icons.library_music_outlined),
              title: const Text('Music or sound files'),
              onTap: () => Navigator.pop(context, true),
            ),
          ],
        ),
      ),
    );
    if (audio == null || !mounted) return;
    final added = await importFromPhone(
      context,
      vault,
      widget.engine,
      audio: audio,
    );
    if (!mounted) return;
    setState(() {
      if (widget.pick != null) _chosen.addAll(added.map((i) => i.id));
    });
    _measure();
  }

  Future<void> _manage(VaultItem item) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(item.name, maxLines: 2),
              subtitle: Text(_details(item)),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Rename'),
              onTap: () => Navigator.pop(context, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.save_alt),
              title: const Text('Save a normal copy to the phone'),
              subtitle: Text(
                item.audio
                    ? 'To Music/Video Editor (anyone using the phone can see it)'
                    : 'To Movies/Video Editor (anyone using the phone can see it)',
              ),
              onTap: () => Navigator.pop(context, 'save'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Delete'),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'rename':
        final name = await askName(context, 'Rename', item.name);
        if (name != null) await vault.renameItem(item.id, name);
      case 'save':
        try {
          final where = await withProgress(
            context,
            'Saving a copy…',
            (_) => vault.saveToPhone(item),
          );
          if (mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text('Saved to $where')));
          }
        } catch (e) {
          if (mounted) showSecureError(context, 'Could not save it', e);
        }
      case 'delete':
        await _delete(item);
    }
    if (mounted) setState(() {});
  }

  Future<void> _delete(VaultItem item) async {
    final users = vault.projectsUsing(item.id);
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete "${item.name}"?'),
        content: Text(
          'The encrypted copy is deleted for good.'
          '${users.isEmpty ? '' : '\n\nIt is used in: ${users.map((p) => '"${p.name}"').join(', ')}. '
                    'Those projects will show it as missing.'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    await vault.deleteItem(item.id);
    _thumbs.remove(item.id);
    _chosen.remove(item.id);
    _measure();
  }

  static String _duration(int us) {
    final s = (us / 1e6).round();
    final m = s ~/ 60;
    final h = m ~/ 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m % 60)}:${two(s % 60)}' : '$m:${two(s % 60)}';
  }

  static String size(int bytes) {
    if (bytes >= 1 << 30) return '${(bytes / (1 << 30)).toStringAsFixed(1)} GB';
    if (bytes >= 1 << 20) return '${(bytes / (1 << 20)).toStringAsFixed(0)} MB';
    return '${(bytes / 1024).ceil()} KB';
  }

  String _details(VaultItem i) => [
    _duration(i.durationUs),
    if (!i.audio && i.height > 0) '${i.width}×${i.height}',
    if (i.hdr) 'HDR',
    size(i.size),
  ].join(' · ');

  Widget _tile(VaultItem item) {
    final picking = widget.pick != null;
    final chosen = _chosen.contains(item.id);
    final scheme = Theme.of(context).colorScheme;
    final thumb = item.audio
        ? null
        : _thumbs.putIfAbsent(item.id, () => vault.thumbnail(item.id));
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: picking
          ? () => setState(
              () => chosen ? _chosen.remove(item.id) : _chosen.add(item.id),
            )
          : () => _manage(item),
      onLongPress: picking ? () => _manage(item) : null,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: chosen ? scheme.primary : Colors.transparent,
            width: 3,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(
                      color: scheme.surfaceContainerHighest,
                      child: thumb == null
                          ? const Icon(Icons.music_note, size: 36)
                          : FutureBuilder<Uint8List?>(
                              future: thumb,
                              builder: (_, snap) => snap.data == null
                                  ? const Icon(Icons.movie_outlined, size: 36)
                                  : Image.memory(snap.data!, fit: BoxFit.cover),
                            ),
                    ),
                    Positioned(
                      right: 4,
                      bottom: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          _duration(item.durationUs),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ),
                    if (chosen)
                      Positioned(
                        left: 4,
                        top: 4,
                        child: Icon(Icons.check_circle, color: scheme.primary),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 4, 2, 0),
              child: Text(
                item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _shown;
    final picking = widget.pick != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          picking ? 'Choose from the secure library' : 'Secure library',
        ),
        bottom: _bytes == null
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(20),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    '${vault.items.length} items · ${size(_bytes!)} encrypted',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ),
              ),
      ),
      floatingActionButton: picking && _chosen.isNotEmpty
          ? FloatingActionButton.extended(
              onPressed: () => Navigator.pop(context, [
                for (final i in items)
                  if (_chosen.contains(i.id)) i,
              ]),
              icon: const Icon(Icons.check),
              label: Text('Add ${_chosen.length}'),
            )
          : FloatingActionButton.extended(
              onPressed: _add,
              icon: const Icon(Icons.add),
              label: const Text('Add from phone'),
            ),
      body: items.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'Nothing here yet. Tap "Add from phone": an encrypted copy '
                  'of each video or sound is kept here, and you can then '
                  'delete the phone\'s own copy.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : GridView.builder(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 88),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 160,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 0.85,
              ),
              itemCount: items.length,
              itemBuilder: (_, i) => _tile(items[i]),
            ),
    );
  }
}

/// Asks for a name; null when cancelled or empty.
Future<String?> askName(BuildContext context, String title, String current) {
  final controller = TextEditingController(text: current);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        onSubmitted: (v) =>
            Navigator.pop(context, v.trim().isEmpty ? null : v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final v = controller.text.trim();
            Navigator.pop(context, v.isEmpty ? null : v);
          },
          child: const Text('OK'),
        ),
      ],
    ),
  );
}
