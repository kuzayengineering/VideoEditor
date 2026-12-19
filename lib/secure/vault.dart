import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../data/project_files.dart';
import '../engine/android/android_engine.dart';
import '../engine/media_engine.dart';
import '../model/project.dart';
import 'vault_crypto.dart';

/// A video or sound kept encrypted in the secure library.
class VaultItem {
  const VaultItem({
    required this.id,
    required this.name,
    required this.ext,
    required this.audio,
    required this.size,
    required this.addedMs,
    this.durationUs = 0,
    this.width = 0,
    this.height = 0,
    this.hdr = false,
  });

  final String id;

  /// Its name without the extension ("PXL_20261120_153012345").
  final String name;

  /// File extension, lowercase, without the dot ("mp4").
  final String ext;

  /// A sound file (no picture).
  final bool audio;

  /// Size of the encrypted file, in bytes.
  final int size;
  final int addedMs;
  final int durationUs;
  final int width;
  final int height;
  final bool hdr;

  VaultItem renamed(String to) => VaultItem(
    id: id,
    name: to,
    ext: ext,
    audio: audio,
    size: size,
    addedMs: addedMs,
    durationUs: durationUs,
    width: width,
    height: height,
    hdr: hdr,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'ext': ext,
    if (audio) 'audio': true,
    'size': size,
    'added': addedMs,
    'durationUs': durationUs,
    'width': width,
    'height': height,
    if (hdr) 'hdr': true,
  };

  factory VaultItem.fromJson(Map<String, Object?> j) => VaultItem(
    id: j['id'] as String,
    name: j['name'] as String,
    ext: j['ext'] as String? ?? 'mp4',
    audio: j['audio'] as bool? ?? false,
    size: (j['size'] as num?)?.toInt() ?? 0,
    addedMs: (j['added'] as num?)?.toInt() ?? 0,
    durationUs: (j['durationUs'] as num?)?.toInt() ?? 0,
    width: (j['width'] as num?)?.toInt() ?? 0,
    height: (j['height'] as num?)?.toInt() ?? 0,
    hdr: j['hdr'] as bool? ?? false,
  );
}

/// A file a secure project made for itself (a reversed copy, a voice-over,
/// an editing copy), kept encrypted while the project is closed.
class VaultFile {
  const VaultFile(this.blob, this.size, this.modifiedMs);

  /// Name of the encrypted copy (in the vault's "files" folder).
  final String blob;

  /// Size and change time of the plain file when it was last encrypted or
  /// decrypted: unchanged files aren't encrypted again.
  final int size;
  final int modifiedMs;

  Map<String, Object?> toJson() => {
    'blob': blob,
    'size': size,
    'modified': modifiedMs,
  };

  factory VaultFile.fromJson(Map<String, Object?> j) => VaultFile(
    j['blob'] as String,
    (j['size'] as num).toInt(),
    (j['modified'] as num).toInt(),
  );
}

/// A secure project as listed (the project itself is stored separately).
class SecureProjectInfo {
  const SecureProjectInfo({
    required this.id,
    required this.name,
    required this.modifiedMs,
    this.items = const {},
    this.files = const {},
  });

  final String id;
  final String name;
  final int modifiedMs;

  /// Library items it uses.
  final Set<String> items;

  /// Its own files, by path while open.
  final Map<String, VaultFile> files;

  SecureProjectInfo copyWith({
    String? name,
    int? modifiedMs,
    Set<String>? items,
    Map<String, VaultFile>? files,
  }) => SecureProjectInfo(
    id: id,
    name: name ?? this.name,
    modifiedMs: modifiedMs ?? this.modifiedMs,
    items: items ?? this.items,
    files: files ?? this.files,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'modified': modifiedMs,
    'items': items.toList(),
    'files': {for (final e in files.entries) e.key: e.value.toJson()},
  };

  factory SecureProjectInfo.fromJson(Map<String, Object?> j) =>
      SecureProjectInfo(
        id: j['id'] as String,
        name: j['name'] as String? ?? 'Secure project',
        modifiedMs: (j['modified'] as num?)?.toInt() ?? 0,
        items: {...(j['items'] as List? ?? const []).cast<String>()},
        files: {
          for (final e in ((j['files'] as Map?) ?? const {}).entries)
            e.key as String: VaultFile.fromJson(
              (e.value as Map).cast<String, Object?>(),
            ),
        },
      );
}

/// The secure library and secure projects: everything is kept encrypted
/// in the app's private folder ("vault"), with a key that only the
/// passcode unlocks. While a secure project is open, the files it uses are
/// decrypted into another private folder ("secure-work"), which only this
/// app can read, and removed again when it is closed.
class SecureVault {
  SecureVault(this.crypto, this.supportPath, {this.rounds = 600000});

  final VaultCrypto crypto;

  /// The app's private folder.
  final String supportPath;

  /// PBKDF2 rounds for new passcodes.
  final int rounds;

  /// The one vault of the running app (Android only), once [instanceFor]
  /// made it.
  static SecureVault? instance;

  String get root => '$supportPath/vault';
  String get workRoot => '$supportPath/secure-work';
  String get workMedia => '$workRoot/media';
  File get _keyFile => File('$root/key.json');
  File get _indexFile => File('$root/index.bin');
  File get _sessionFile => File('$workRoot/session.json');

  Uint8List? _key;
  List<VaultItem> _items = [];
  List<SecureProjectInfo> _projects = [];

  /// The secure project open in the editor, if any.
  String? openProjectId;

  /// Sizes and times of the open project's files right after they were
  /// decrypted (unchanged ones aren't encrypted again).
  final Map<String, VaultFile> _opened = {};

  bool get isSetUp => _keyFile.existsSync();
  bool get isUnlocked => _key != null;
  List<VaultItem> get items => List.unmodifiable(_items);
  List<SecureProjectInfo> get projects {
    final list = [..._projects]
      ..sort((a, b) => b.modifiedMs.compareTo(a.modifiedMs));
    return list;
  }

  VaultItem? item(String id) {
    for (final i in _items) {
      if (i.id == id) return i;
    }
    return null;
  }

  Uint8List get _k {
    final k = _key;
    if (k == null) throw StateError('The secure library is locked.');
    return k;
  }

  // ---------------------------------------------------------------------------
  // Passcode
  // ---------------------------------------------------------------------------

  Future<void> setUp(String passcode) async {
    if (isSetUp) throw StateError('Already set up');
    final master = crypto.random(32);
    await _writeKey(master, passcode);
    _key = master;
    _items = [];
    _projects = [];
    await _saveIndex();
  }

  Future<void> _writeKey(Uint8List master, String passcode) async {
    final salt = crypto.random(16);
    final wrapKey = await crypto.deriveKey(passcode, salt, rounds);
    final wrapped = await crypto.seal(wrapKey, master);
    await _writeAtomic(
      _keyFile,
      utf8.encode(
        jsonEncode({
          'version': 1,
          'kdf': 'PBKDF2-HMAC-SHA256',
          'rounds': rounds,
          'salt': base64Encode(salt),
          'key': base64Encode(wrapped),
        }),
      ),
    );
  }

  /// The vault's key, if [passcode] is right; null if not.
  Future<Uint8List?> _unwrap(String passcode) async {
    final j = jsonDecode(await _keyFile.readAsString()) as Map;
    final wrapKey = await crypto.deriveKey(
      passcode,
      base64Decode(j['salt'] as String),
      (j['rounds'] as num).toInt(),
    );
    try {
      return await crypto.open(wrapKey, base64Decode(j['key'] as String));
    } on WrongPasscode {
      return null;
    }
  }

  /// Unlocks with [passcode]; false if it's wrong.
  Future<bool> unlock(String passcode) async {
    final k = await _unwrap(passcode);
    if (k == null) return false;
    _key = k;
    await _loadIndex();
    return true;
  }

  /// Whether [passcode] is right (to carry on after the screen locked).
  Future<bool> checkPasscode(String passcode) async =>
      await _unwrap(passcode) != null;

  Future<bool> changePasscode(String oldPasscode, String newPasscode) async {
    final k = await _unwrap(oldPasscode);
    if (k == null) return false;
    await _writeKey(k, newPasscode);
    return true;
  }

  /// Forgets the key (the passcode is needed again).
  void lock() {
    _key = null;
    _items = [];
    _projects = [];
  }

  // ---------------------------------------------------------------------------
  // Index (the encrypted list of items and projects)
  // ---------------------------------------------------------------------------

  Future<void> _loadIndex() async {
    if (!await _indexFile.exists()) {
      _items = [];
      _projects = [];
      return;
    }
    final plain = await crypto.open(_k, await _indexFile.readAsBytes());
    final j = jsonDecode(utf8.decode(plain)) as Map;
    _items = [
      for (final m in (j['items'] as List? ?? const []))
        VaultItem.fromJson((m as Map).cast<String, Object?>()),
    ];
    _projects = [
      for (final m in (j['projects'] as List? ?? const []))
        SecureProjectInfo.fromJson((m as Map).cast<String, Object?>()),
    ];
  }

  Future<void> _saveIndex() => _serial(() async {
    final json = jsonEncode({
      'items': [for (final i in _items) i.toJson()],
      'projects': [for (final p in _projects) p.toJson()],
    });
    await _writeAtomic(_indexFile, await crypto.seal(_k, utf8.encode(json)));
  });

  Future<void> _chain = Future.value();

  /// Runs writes one after another.
  Future<T> _serial<T>(Future<T> Function() work) {
    final done = Completer<T>();
    _chain = _chain.then((_) async {
      try {
        done.complete(await work());
      } catch (e, s) {
        done.completeError(e, s);
      }
    });
    return done.future;
  }

  static Future<void> _writeAtomic(File f, List<int> bytes) async {
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(f.path);
  }

  static Future<void> _delete(String path) async {
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  int _counter = 0;
  String _newId(String prefix) =>
      '$prefix${DateTime.now().microsecondsSinceEpoch}'
      '${(_counter++).toRadixString(36)}';

  // ---------------------------------------------------------------------------
  // Library
  // ---------------------------------------------------------------------------

  String _mediaBlob(String id) => '$root/media/$id.bin';
  String _thumbBlob(String id) => '$root/thumbs/$id.bin';

  /// Where an item is decrypted while a secure project uses it.
  String workingPath(VaultItem i) => '$workMedia/${i.id}.${i.ext}';

  /// Adds a picked file to the library: an encrypted copy (checked by
  /// reading it back) and a small encrypted picture.
  Future<VaultItem> importMedia(
    MediaEngine engine,
    PickedMedia picked, {
    String? realName,
    void Function(String step, double fraction)? onProgress,
  }) async {
    final info = await engine.probe(picked.source);
    final fileName = realName ?? picked.displayName;
    final dot = fileName.lastIndexOf('.');
    var ext = dot > 0 ? fileName.substring(dot + 1).toLowerCase() : '';
    if (ext.isEmpty || ext.length > 5) ext = info.hasVideo ? 'mp4' : 'm4a';
    final name = dot > 0 ? fileName.substring(0, dot) : fileName;
    final id = _newId('m');
    final blob = _mediaBlob(id);
    final size = await crypto.encryptFile(
      _k,
      picked.source,
      blob,
      onProgress: (f) => onProgress?.call('Encrypting', f),
    );
    final item = VaultItem(
      id: id,
      name: name,
      ext: ext,
      audio: !info.hasVideo,
      size: size,
      addedMs: DateTime.now().millisecondsSinceEpoch,
      durationUs: info.durationUs,
      width: info.width,
      height: info.height,
      hdr: info.isHdr,
    );
    try {
      // Read it back once: proves the encrypted copy is whole before the
      // original may be deleted (and gives the working copy).
      await crypto.decryptFile(
        _k,
        blob,
        workingPath(item),
        onProgress: (f) => onProgress?.call('Checking', f),
      );
      if (info.hasVideo) await _makeThumb(engine, item, info);
      // Only kept readable while a secure project is open.
      if (openProjectId == null) await _delete(workingPath(item));
    } catch (e) {
      await _delete(blob);
      await _delete(workingPath(item));
      rethrow;
    }
    _items = [..._items, item];
    await _saveIndex();
    return item;
  }

  Future<void> _makeThumb(
    MediaEngine engine,
    VaultItem item,
    MediaInfo info,
  ) async {
    final source = workingPath(item);
    try {
      final t = info.durationUs > 2000000 ? 1000000 : 0;
      final files = await engine.thumbnails(
        source,
        info,
        [t],
        height: 240,
        exact: true,
      );
      final path = files.firstOrNull;
      if (path == null) return;
      final bytes = await File(path).readAsBytes();
      await _writeAtomic(
        File(_thumbBlob(item.id)),
        await crypto.seal(_k, bytes),
      );
    } catch (_) {
      // No picture: a symbol is shown instead.
    } finally {
      try {
        await engine.deleteThumbnails({source});
      } catch (_) {}
    }
  }

  /// The item's small picture (JPEG bytes), if it has one.
  Future<Uint8List?> thumbnail(String id) async {
    final f = File(_thumbBlob(id));
    if (!await f.exists()) return null;
    try {
      return await crypto.open(_k, await f.readAsBytes());
    } catch (_) {
      return null;
    }
  }

  /// The decrypted file of [item] for editing (made if needed).
  Future<String> workingCopy(
    VaultItem item, {
    void Function(double fraction)? onProgress,
  }) async {
    final path = workingPath(item);
    if (await File(path).exists()) return path;
    await crypto.decryptFile(
      _k,
      _mediaBlob(item.id),
      path,
      onProgress: onProgress,
    );
    return path;
  }

  /// The library item a working path belongs to.
  String? itemIdOf(String path) {
    if (!path.startsWith('$workMedia/')) return null;
    final name = path.substring(workMedia.length + 1);
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  Future<void> renameItem(String id, String name) async {
    _items = [for (final i in _items) i.id == id ? i.renamed(name) : i];
    await _saveIndex();
  }

  /// Secure projects that use [id].
  List<SecureProjectInfo> projectsUsing(String id) => [
    for (final p in _projects)
      if (p.items.contains(id)) p,
  ];

  Future<void> deleteItem(String id) async {
    final i = item(id);
    _items = [
      for (final x in _items)
        if (x.id != id) x,
    ];
    await _saveIndex();
    await _delete(_mediaBlob(id));
    await _delete(_thumbBlob(id));
    if (i != null && openProjectId == null) await _delete(workingPath(i));
  }

  Future<String> saveToPhone(VaultItem i) => crypto.saveToPhone(
    _k,
    _mediaBlob(i.id),
    '${i.name}.${i.ext}',
    audio: i.audio,
  );

  // ---------------------------------------------------------------------------
  // Projects
  // ---------------------------------------------------------------------------

  String _projectBlob(String id) => '$root/projects/$id.bin';
  String _fileBlob(String blob) => '$root/files/$blob.bin';

  SecureProjectInfo? projectInfo(String id) {
    for (final p in _projects) {
      if (p.id == id) return p;
    }
    return null;
  }

  Future<Project?> loadProject(String id) async {
    final f = File(_projectBlob(id));
    if (!await f.exists()) return null;
    final plain = await crypto.open(_k, await f.readAsBytes());
    return Project.fromJson(
      (jsonDecode(utf8.decode(plain)) as Map).cast<String, Object?>(),
    );
  }

  /// Library items a project uses.
  Set<String> _itemsOf(Project p) => {
    for (final s in ProjectFiles.sourcesOf(p)) ?itemIdOf(s),
  };

  /// Files the project made for itself (not library items).
  Set<String> ownFilesOf(Project p) => {
    for (final f in ProjectFiles.ownFilesOf(p, supportPath))
      if (itemIdOf(f) == null) f,
  };

  Future<void> saveProject(Project p) async {
    final json = jsonEncode(p.toJson());
    await _serial(() async {
      await _writeAtomic(
        File(_projectBlob(p.id)),
        await crypto.seal(_k, utf8.encode(json)),
      );
    });
    final old = projectInfo(p.id);
    final info =
        (old ?? SecureProjectInfo(id: p.id, name: p.name, modifiedMs: 0))
            .copyWith(
              name: p.name,
              modifiedMs: DateTime.now().millisecondsSinceEpoch,
              items: _itemsOf(p),
            );
    _projects = [
      for (final x in _projects)
        if (x.id != p.id) x,
      info,
    ];
    await _saveIndex();
    if (openProjectId == p.id) await _writeSession(p);
  }

  Future<void> renameProject(String id, String name) async {
    final p = await loadProject(id);
    if (p == null) return;
    await saveProject(p.copyWith(name: name));
  }

  Future<void> deleteProject(String id) async {
    final info = projectInfo(id);
    _projects = [
      for (final x in _projects)
        if (x.id != id) x,
    ];
    await _saveIndex();
    await _delete(_projectBlob(id));
    for (final f in info?.files.values ?? const <VaultFile>[]) {
      await _delete(_fileBlob(f.blob));
    }
  }

  // ---------------------------------------------------------------------------
  // Opening and closing a project (its working files)
  // ---------------------------------------------------------------------------

  /// Notes which project is open and which plain files it has, so they
  /// are never swept away, and are tidied up even after a crash.
  Future<void> _writeSession(Project p) async {
    await _writeAtomic(
      _sessionFile,
      utf8.encode(
        jsonEncode({
          'project': p.id,
          'files': [...ownFilesOf(p), ...ProjectFiles.sourcesOf(p)],
        }),
      ),
    );
  }

  /// Plain files of a secure project that was open when the app stopped
  /// (kept safe from the clean-up of unused files until they're tidied).
  Set<String> leftoverFiles() {
    try {
      final j = jsonDecode(_sessionFile.readAsStringSync()) as Map;
      return {...(j['files'] as List).cast<String>()};
    } catch (_) {
      return const {};
    }
  }

  /// Decrypts what [p] needs into the working folder.
  Future<void> openProject(
    Project p, {
    void Function(String text)? onStatus,
  }) async {
    openProjectId = p.id;
    _opened.clear();
    await _writeSession(p);
    await crypto.secureWindow(true);
    final need = _itemsOf(p);
    var n = 0;
    for (final id in need) {
      n++;
      final i = item(id);
      if (i == null) continue; // Deleted from the library: shown as missing.
      await workingCopy(
        i,
        onProgress: (f) => onStatus?.call(
          'Decrypting "${i.name}" ($n of ${need.length})… '
          '${(f * 100).floor()} %',
        ),
      );
    }
    final files = projectInfo(p.id)?.files ?? const {};
    for (final e in files.entries) {
      final path = e.key;
      if (!await File(path).exists()) {
        onStatus?.call('Decrypting the project\'s own files…');
        try {
          await crypto.decryptFile(_k, _fileBlob(e.value.blob), path);
        } catch (_) {
          continue; // Missing: e.g. a reversed copy is simply made again.
        }
      }
      final stat = await File(path).stat();
      _opened[path] = VaultFile(
        e.value.blob,
        stat.size,
        stat.modified.millisecondsSinceEpoch,
      );
    }
  }

  /// Encrypts [p]'s new or changed files, then deletes every plain copy
  /// and picture of it, so nothing readable is left.
  Future<void> closeProject(
    Project p,
    MediaEngine engine, {
    void Function(String text)? onStatus,
  }) async {
    await saveProject(p);
    final old = projectInfo(p.id)?.files ?? const <String, VaultFile>{};
    final files = <String, VaultFile>{};
    for (final path in ownFilesOf(p)) {
      final f = File(path);
      if (!await f.exists()) continue;
      final stat = await f.stat();
      final was = _opened[path] ?? old[path];
      if (was != null &&
          was.size == stat.size &&
          was.modifiedMs == stat.modified.millisecondsSinceEpoch &&
          await File(_fileBlob(was.blob)).exists()) {
        files[path] = was;
        continue;
      }
      onStatus?.call('Encrypting the project\'s own files…');
      final blob = _newId('f');
      await crypto.encryptFile(_k, path, _fileBlob(blob));
      files[path] = VaultFile(
        blob,
        stat.size,
        stat.modified.millisecondsSinceEpoch,
      );
    }
    // Encrypted copies it no longer uses.
    final keep = {for (final f in files.values) f.blob};
    for (final f in old.values) {
      if (!keep.contains(f.blob)) await _delete(_fileBlob(f.blob));
    }
    final info = projectInfo(p.id);
    if (info != null) {
      _projects = [
        for (final x in _projects)
          if (x.id != p.id) x,
        info.copyWith(files: files),
      ];
      await _saveIndex();
    }
    onStatus?.call('Removing readable copies…');
    await _wipe(p, engine);
    openProjectId = null;
    _opened.clear();
    await _delete(_sessionFile.path);
  }

  /// Deletes plain files and pictures a secure project left behind.
  Future<void> _wipe(Project p, MediaEngine engine) async {
    for (final path in ownFilesOf(p)) {
      await _delete(path);
      await _delete('$path.part.mp4');
    }
    final sources = ProjectFiles.sourcesOf(p);
    try {
      await engine.deleteThumbnails(sources);
    } catch (_) {}
    if (engine is AndroidMediaEngine) {
      try {
        await engine.deletePreviewCopiesFor(sources);
      } catch (_) {}
    }
    try {
      // Its transition preview clips and text pictures.
      await ProjectFiles(engine).deleteFilesOf(p, const []);
    } catch (_) {}
    final media = Directory(workMedia);
    if (await media.exists()) {
      try {
        await media.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// A secure project that was still open when the app stopped: its new
  /// files are encrypted and plain copies removed. Call after unlocking.
  /// False while an export from it is still running (try later).
  Future<bool> tidyLeftovers(MediaEngine engine) async {
    if (!await _sessionFile.exists()) {
      // No open project: any working copies are leftovers.
      final media = Directory(workMedia);
      if (openProjectId == null && await media.exists()) {
        try {
          await media.delete(recursive: true);
        } catch (_) {}
      }
      return true;
    }
    if (openProjectId != null) return true;
    try {
      if (await engine.runningExport() != null) return false;
    } catch (_) {}
    String? id;
    try {
      id =
          (jsonDecode(await _sessionFile.readAsString()) as Map)['project']
              as String?;
    } catch (_) {}
    final p = id == null ? null : await loadProject(id);
    if (p == null) {
      for (final f in leftoverFiles()) {
        if (!f.startsWith('$workRoot/')) continue;
        await _delete(f);
      }
      await _delete(_sessionFile.path);
      return true;
    }
    openProjectId = p.id;
    await closeProject(p, engine);
    return true;
  }

  /// Space used by the encrypted library and projects, in bytes.
  Future<int> bytesUsed() async {
    var total = 0;
    final d = Directory(root);
    if (!await d.exists()) return 0;
    await for (final e in d.list(recursive: true)) {
      if (e is File) total += await e.length();
    }
    return total;
  }
}
