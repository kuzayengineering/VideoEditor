import 'dart:io';

import 'package:flutter/material.dart';

import '../app_settings.dart';
import '../app_services.dart';
import '../captions/speech_models.dart';
import '../engine/android/android_engine.dart';
import '../effects/parts_model.dart';
import '../secure/secure_home.dart';
import '../secure/vault.dart';

/// The app's options.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = AppSettings.instance;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListenableBuilder(
        listenable: settings,
        builder: (context, _) => ListView(
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.contrast),
              title: const Text('Neutral colors'),
              subtitle: const Text(
                'Shows the app in shades of gray only, so its colors never '
                'influence how you judge or choose the colors in your video.',
              ),
              value: settings.neutralColors,
              onChanged: (v) => settings.neutralColors = v,
            ),
            ListTile(
              leading: const Icon(Icons.text_fields),
              title: const Text('New text opacity'),
              subtitle: Slider(
                min: 0.1,
                max: 1,
                divisions: 18,
                value: settings.textOpacity,
                label: '${(settings.textOpacity * 100).round()}%',
                onChanged: (v) => settings.textOpacity = v,
              ),
              trailing: Text('${(settings.textOpacity * 100).round()}%'),
            ),
            if (Platform.isAndroid) const _SmoothPreview(),
            const Divider(),
            const _DownloadedModels(),
            // Kept out of the way, at the very end.
            if (Platform.isAndroid && SecureVault.instance != null) ...[
              const SizedBox(height: 48),
              ListTile(
                dense: true,
                leading: const Icon(Icons.lock_outline, size: 20),
                title: const Text('Secure projects'),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        SecureHomeScreen(vault: SecureVault.instance!),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Smooth preview: small copies of the videos for the preview, on or off,
/// with the space they take and a way to delete them.
class _SmoothPreview extends StatefulWidget {
  const _SmoothPreview();

  @override
  State<_SmoothPreview> createState() => _SmoothPreviewState();
}

class _SmoothPreviewState extends State<_SmoothPreview> {
  int? _bytes;

  AndroidMediaEngine? get _engine {
    final e = AppServices.of(context).engine;
    return e is AndroidMediaEngine ? e : null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_bytes == null) _measure();
  }

  Future<void> _measure() async {
    final bytes = await _engine?.previewCopiesBytes() ?? 0;
    if (mounted) setState(() => _bytes = bytes);
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppSettings.instance;
    final mb = ((_bytes ?? 0) / (1024 * 1024)).round();
    return Column(
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.speed),
          title: const Text('Smooth preview'),
          subtitle: const Text(
            'The preview plays small copies of your videos (720p, made once '
            'in the background), so dragging the timeline keeps up with your '
            'finger. Exports always use the original files.',
          ),
          value: settings.smoothPreview,
          onChanged: (v) => settings.smoothPreview = v,
        ),
        ListTile(
          leading: const Icon(Icons.delete_outline),
          title: const Text('Delete smooth-preview copies'),
          subtitle: Text(
            _bytes == null
                ? 'Measuring…'
                : '$mb MB. They are made again when needed.',
          ),
          enabled: (_bytes ?? 0) > 0,
          onTap: () async {
            await _engine?.deletePreviewCopies();
            await _measure();
          },
        ),
      ],
    );
  }
}

/// The models downloaded for captions and the people effects: their size,
/// and a way to delete each (it is downloaded again if needed).
class _DownloadedModels extends StatefulWidget {
  const _DownloadedModels();

  @override
  State<_DownloadedModels> createState() => _DownloadedModelsState();
}

typedef _Item = ({
  String title,
  String subtitle,
  int bytes,
  Future<void> Function() delete,
});

class _DownloadedModelsState extends State<_DownloadedModels> {
  List<_Item>? _items;
  final _speech = SpeechModelStore();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final items = <_Item>[];
    for (final m in DownloadableModel.all) {
      if (await m.check()) {
        items.add((
          title: m.label,
          subtitle: 'For ${m.usedFor}',
          bytes: m.bytes,
          delete: m.delete,
        ));
      }
    }
    for (final a in CaptionAccuracy.values) {
      for (final english in [true, false]) {
        final m = SpeechModel.of(a, english: english);
        if (await _speech.pathIfPresent(m) != null) {
          items.add((
            title: 'Speech (${a.label}${english ? ', English' : ''})',
            subtitle: 'For Captions',
            bytes: m.bytes,
            delete: () => _speech.delete(m),
          ));
        }
      }
    }
    if (mounted) setState(() => _items = items);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final items = _items;
    final total = items?.fold<int>(0, (s, i) => s + i.bytes) ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          leading: const Icon(Icons.download_done_outlined),
          title: const Text('Downloaded models'),
          subtitle: Text(
            items == null
                ? 'Checking…'
                : items.isEmpty
                ? 'None yet. Captions, Recolor, Eye color and Outfit download '
                      'theirs the first time they are used.'
                : '${(total / 1e6).toStringAsFixed(0)} MB in all. They work '
                      'offline; deleting one just means it downloads again '
                      'when next needed.',
          ),
        ),
        for (final i in items ?? const <_Item>[])
          ListTile(
            contentPadding: const EdgeInsets.only(left: 72, right: 8),
            title: Text(i.title),
            subtitle: Text(
              '${i.subtitle} · ${(i.bytes / 1e6).toStringAsFixed(1)} MB',
            ),
            trailing: IconButton(
              tooltip: 'Delete',
              icon: Icon(Icons.delete_outline, color: theme.colorScheme.error),
              onPressed: () async {
                await i.delete();
                await _load();
              },
            ),
          ),
      ],
    );
  }
}
