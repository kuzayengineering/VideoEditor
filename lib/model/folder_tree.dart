/// The phone's video folders arranged as a tree ("DCIM" › "Camera"), from
/// the flat list the phone gives (each folder with its place, such as
/// "DCIM/Camera/").
class FolderNode {
  FolderNode(this.name, this.path);

  /// The folder's own name ("Camera"); empty for the top.
  final String name;

  /// Its place from the top ("DCIM/Camera"); empty for the top.
  final String path;

  final List<FolderNode> children = [];

  /// The phone's folder ids whose videos are directly in this folder (more
  /// than one when, say, the phone and a memory card both have one).
  final List<String> ids = [];

  /// Videos directly here.
  int ownCount = 0;

  /// A video to show for it (the newest found).
  String? cover;

  /// Videos here and in every folder inside.
  int get totalCount =>
      ownCount + children.fold(0, (sum, c) => sum + c.totalCount);

  /// The folder at [path] below this one, if there is one.
  FolderNode? find(String path) {
    if (path.isEmpty) return this;
    var node = this;
    for (final part in path.split('/')) {
      if (part.isEmpty) continue;
      final next = node.children.where((c) => c.name == part).firstOrNull;
      if (next == null) return null;
      node = next;
    }
    return node;
  }

  /// The folders from the top down to [path] (the top included).
  List<FolderNode> chain(String path) {
    final out = <FolderNode>[this];
    var node = this;
    for (final part in path.split('/')) {
      if (part.isEmpty) continue;
      final next = node.children.where((c) => c.name == part).firstOrNull;
      if (next == null) break;
      out.add(next);
      node = next;
    }
    return out;
  }

  /// The tree from the phone's folder list (maps with id, name, path,
  /// count and cover).
  static FolderNode build(List<Map> folders) {
    final root = FolderNode('', '');
    for (final f in folders) {
      final raw = (f['path'] as String?) ?? (f['name'] as String? ?? 'Videos');
      final parts = raw.split('/').where((p) => p.isNotEmpty).toList();
      if (parts.isEmpty) parts.add(f['name'] as String? ?? 'Videos');
      var node = root;
      for (final part in parts) {
        var next = node.children.where((c) => c.name == part).firstOrNull;
        if (next == null) {
          next = FolderNode(
            part,
            node.path.isEmpty ? part : '${node.path}/$part',
          );
          node.children.add(next);
        }
        node.cover ??= f['cover'] as String?;
        node = next;
      }
      node.ids.add(f['id'] as String);
      node.ownCount += (f['count'] as num?)?.toInt() ?? 0;
      node.cover ??= f['cover'] as String?;
    }
    void sort(FolderNode n) {
      n.children.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
      n.children.forEach(sort);
    }

    sort(root);
    return root;
  }
}
