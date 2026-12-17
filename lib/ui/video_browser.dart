import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_settings.dart';
import '../engine/media_engine.dart';
import '../model/folder_tree.dart';
import '../model/timecode.dart';
import 'keep_behind_route.dart';

const _channel = MethodChannel('ve/engine');

/// The app's own video browser (phone): the folders as a tree, level by
/// level like a file browser, and in each folder its videos with
/// thumbnail, file name, length, size and date. Pick one or more and tap
/// Add. It opens in the folder last added from. Read from the phone's media
/// list only.
Future<List<PickedMedia>> browseVideos(BuildContext context) async {
  final picked = await Navigator.of(
    context,
  ).push<List<PickedMedia>>(KeepBehindRoute(builder: (_) => const _Browser()));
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

class _Browser extends StatefulWidget {
  const _Browser();

  @override
  State<_Browser> createState() => _BrowserState();
}

class _BrowserState extends State<_Browser> {
  FolderNode? _root;
  Object? _error;

  /// The folders from the top to the one shown.
  List<FolderNode> _chain = const [];

  /// The videos directly in the folder shown (null while reading).
  List<Map>? _videos;
  final List<Map> _chosen = [];

  FolderNode get _here => _chain.last;

  @override
  void initState() {
    super.initState();
    _channel
        .invokeListMethod<Map>('videoFolders')
        .then((v) {
          if (!mounted) return;
          final root = FolderNode.build(v ?? const <Map>[]);
          setState(() {
            _root = root;
            _chain = root.chain(AppSettings.instance.lastVideoFolder);
          });
          _readVideos();
        })
        .catchError((Object e) {
          if (mounted) setState(() => _error = e);
        });
  }

  Future<void> _readVideos() async {
    final node = _here;
    setState(() => _videos = node.ids.isEmpty ? const [] : null);
    if (node.ids.isEmpty) return;
    final all = <Map>[];
    for (final id in node.ids) {
      all.addAll(
        await _channel.invokeListMethod<Map>('videosIn', {'folder': id}) ??
            const <Map>[],
      );
    }
    all.sort(
      (a, b) =>
          ((b['dateMs'] as num?) ?? 0).compareTo((a['dateMs'] as num?) ?? 0),
    );
    if (mounted && identical(node, _here)) setState(() => _videos = all);
  }

  void _open(FolderNode node) {
    setState(() {
      _chain = [..._chain, node];
      _chosen.clear();
    });
    _readVideos();
  }

  void _up() {
    if (_chain.length <= 1) return;
    setState(() {
      _chain = _chain.sublist(0, _chain.length - 1);
      _chosen.clear();
    });
    _readVideos();
  }

  void _add() {
    AppSettings.instance.lastVideoFolder = _here.path;
    Navigator.of(context).pop([
      for (final v in _chosen)
        PickedMedia(v['uri'] as String, v['name'] as String),
    ]);
  }

  static String _size(num bytes) => bytes >= 1e9
      ? '${(bytes / 1e9).toStringAsFixed(1)} GB'
      : '${(bytes / 1e6).toStringAsFixed(bytes >= 1e8 ? 0 : 1)} MB';

  static String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final atTop = _chain.length <= 1;
    return PopScope(
      // The back button goes up a folder first.
      canPop: atTop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _up();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: atTop
              ? null
              : IconButton(
                  icon: const Icon(Icons.arrow_upward),
                  tooltip: 'Up a folder',
                  onPressed: _up,
                ),
          title: Text(atTop ? 'Choose a video' : _here.name),
          actions: [
            if (_chosen.isNotEmpty)
              TextButton(
                onPressed: _add,
                child: Text('Add (${_chosen.length})'),
              ),
          ],
          bottom: atTop
              ? null
              : PreferredSize(
                  preferredSize: const Size.fromHeight(28),
                  child: _Breadcrumbs(
                    chain: _chain,
                    onTap: (i) {
                      setState(() {
                        _chain = _chain.sublist(0, i + 1);
                        _chosen.clear();
                      });
                      _readVideos();
                    },
                  ),
                ),
        ),
        body: _body(),
      ),
    );
  }

  Widget _body() {
    if (_error != null) {
      return Center(child: Text('Could not read your videos: $_error'));
    }
    final root = _root;
    if (root == null) return const Center(child: CircularProgressIndicator());
    if (root.totalCount == 0) {
      return const Center(
        child: Text('No videos found (or the app may not see them).'),
      );
    }
    final here = _here;
    final videos = _videos;
    return ListView(
      children: [
        for (final f in here.children)
          ListTile(
            leading: Stack(
              clipBehavior: Clip.none,
              children: [
                if (f.cover != null)
                  _Thumb(f.cover!)
                else
                  const SizedBox(width: 88, height: 56),
                const Positioned(
                  left: -4,
                  top: -4,
                  child: Icon(Icons.folder, size: 20),
                ),
              ],
            ),
            title: Text(f.name),
            subtitle: Text(
              '${f.totalCount} video${f.totalCount == 1 ? '' : 's'}'
              '${f.children.isEmpty ? '' : ' · ${f.children.length} '
                        'folder${f.children.length == 1 ? '' : 's'}'}',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _open(f),
          ),
        if (here.ids.isNotEmpty && here.children.isNotEmpty) const Divider(),
        if (videos == null && here.ids.isNotEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          ),
        for (final v in videos ?? const <Map>[])
          CheckboxListTile(
            value: _chosen.contains(v),
            onChanged: (on) =>
                setState(() => on == true ? _chosen.add(v) : _chosen.remove(v)),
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
  }
}

/// "Phone › DCIM › Camera": tap a level to go back to it.
class _Breadcrumbs extends StatelessWidget {
  const _Breadcrumbs({required this.chain, required this.onTap});

  final List<FolderNode> chain;
  final void Function(int index) onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 28,
    child: ListView(
      scrollDirection: Axis.horizontal,
      reverse: true,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      children: [
        Row(
          children: [
            for (var i = 0; i < chain.length; i++) ...[
              if (i > 0) const Icon(Icons.chevron_right, size: 16),
              InkWell(
                onTap: i == chain.length - 1 ? null : () => onTap(i),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    i == 0 ? 'Phone' : chain[i].name,
                    style: TextStyle(
                      fontWeight: i == chain.length - 1
                          ? FontWeight.bold
                          : FontWeight.normal,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    ),
  );
}
