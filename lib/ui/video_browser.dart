import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/media_engine.dart';
import '../model/timecode.dart';

const _channel = MethodChannel('ve/engine');

/// The app's own video browser (phone): folders like a file browser, and in
/// each the videos with thumbnail, file name, length, size and date. Pick
/// one or more and tap Add. Read from the phone's media list only.
Future<List<PickedMedia>> browseVideos(BuildContext context) async {
  final picked = await Navigator.of(context).push<List<PickedMedia>>(
    MaterialPageRoute(builder: (_) => const _Folders()),
  );
  return picked ?? const [];
}

/// Thumbnails, made once per video while the app runs.
final Map<String, Future<Uint8List?>> _thumbs = {};

Future<Uint8List?> _thumb(String uri) => _thumbs.putIfAbsent(
  uri,
  () => _channel
      .invokeMethod<Uint8List>('videoThumb', {'uri': uri, 'size': 256})
      .catchError((Object _) => null),
);

class _Thumb extends StatelessWidget {
  const _Thumb(this.uri, {this.label});

  final String uri;
  final String? label;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(6),
    child: SizedBox(
      width: 88,
      height: 56,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(
            color: Colors.black26,
            child: FutureBuilder<Uint8List?>(
              future: _thumb(uri),
              builder: (context, s) => s.data == null
                  ? const Icon(Icons.movie_outlined, color: Colors.white38)
                  : Image.memory(
                      s.data!,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                    ),
            ),
          ),
          if (label != null)
            Positioned(
              right: 3,
              bottom: 3,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  child: Text(
                    label!,
                    style: const TextStyle(color: Colors.white, fontSize: 11),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class _Folders extends StatefulWidget {
  const _Folders();

  @override
  State<_Folders> createState() => _FoldersState();
}

class _FoldersState extends State<_Folders> {
  late final Future<List<Map>> _folders = _channel
      .invokeListMethod<Map>('videoFolders')
      .then((v) => v ?? const <Map>[]);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Choose a folder')),
    body: FutureBuilder<List<Map>>(
      future: _folders,
      builder: (context, s) {
        if (s.hasError) {
          return Center(child: Text('Could not read your videos: ${s.error}'));
        }
        final list = s.data;
        if (list == null) {
          return const Center(child: CircularProgressIndicator());
        }
        if (list.isEmpty) {
          return const Center(
            child: Text('No videos found (or the app may not see them).'),
          );
        }
        return ListView(
          children: [
            for (final f in list)
              ListTile(
                leading: _Thumb(f['cover'] as String),
                title: Text(f['name'] as String),
                subtitle: Text(
                  [
                    if (f['path'] != null) f['path'] as String,
                    '${f['count']} video${f['count'] == 1 ? '' : 's'}',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () async {
                  final picked = await Navigator.of(context)
                      .push<List<PickedMedia>>(
                        MaterialPageRoute(
                          builder: (_) => _Videos(
                            folder: f['id'] as String,
                            name: f['name'] as String,
                          ),
                        ),
                      );
                  if (picked != null && context.mounted) {
                    Navigator.of(context).pop(picked);
                  }
                },
              ),
          ],
        );
      },
    ),
  );
}

class _Videos extends StatefulWidget {
  const _Videos({required this.folder, required this.name});

  final String folder;
  final String name;

  @override
  State<_Videos> createState() => _VideosState();
}

class _VideosState extends State<_Videos> {
  late final Future<List<Map>> _videos = _channel
      .invokeListMethod<Map>('videosIn', {'folder': widget.folder})
      .then((v) => v ?? const <Map>[]);
  final List<Map> _chosen = [];

  static String _size(num bytes) => bytes >= 1e9
      ? '${(bytes / 1e9).toStringAsFixed(1)} GB'
      : '${(bytes / 1e6).toStringAsFixed(bytes >= 1e8 ? 0 : 1)} MB';

  static String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.name),
      actions: [
        if (_chosen.isNotEmpty)
          TextButton(
            onPressed: () => Navigator.of(context).pop([
              for (final v in _chosen)
                PickedMedia(v['uri'] as String, v['name'] as String),
            ]),
            child: Text('Add (${_chosen.length})'),
          ),
      ],
    ),
    body: FutureBuilder<List<Map>>(
      future: _videos,
      builder: (context, s) {
        final list = s.data;
        if (list == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return ListView(
          children: [
            for (final v in list)
              CheckboxListTile(
                value: _chosen.contains(v),
                onChanged: (on) => setState(
                  () => on == true ? _chosen.add(v) : _chosen.remove(v),
                ),
                secondary: _Thumb(
                  v['uri'] as String,
                  label: formatShortDuration(
                    ((v['durationMs'] as num?)?.toInt() ?? 0) * 1000,
                  ),
                ),
                title: Text(
                  v['name'] as String,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${_size((v['size'] as num?) ?? 0)} · '
                  '${_date((v['dateMs'] as num?)?.toInt() ?? 0)}',
                ),
              ),
          ],
        );
      },
    ),
  );
}
