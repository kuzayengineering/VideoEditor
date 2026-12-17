import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_editor/engine/media_engine.dart';
import 'package:video_editor/model/project.dart';
import 'package:video_editor/secure/vault.dart';
import 'package:video_editor/secure/vault_crypto.dart';

/// Stand-in for the phone's encryption (the real one is tested in Kotlin):
/// mixes bytes with the key and checks the key on the way back.
class _FakeCrypto extends VaultCrypto {
  int encrypted = 0;

  @override
  Future<Uint8List> deriveKey(String p, Uint8List salt, int rounds) async =>
      Uint8List.fromList([
        for (var i = 0; i < 32; i++)
          (p.codeUnits.fold<int>(7, (a, c) => a * 31 + c) * (i + 3) +
                  salt[i % salt.length]) &
              255,
      ]);

  int _check(Uint8List key) =>
      key.fold<int>(1, (a, b) => (a * 33 + b) & 0xffffff);

  @override
  Future<Uint8List> seal(Uint8List key, Uint8List data) async {
    final c = _check(key);
    return Uint8List.fromList([
      c >> 16,
      (c >> 8) & 255,
      c & 255,
      for (var i = 0; i < data.length; i++) data[i] ^ key[i % 32],
    ]);
  }

  @override
  Future<Uint8List> open(Uint8List key, Uint8List sealed) async {
    final c = _check(key);
    if (sealed.length < 3 ||
        sealed[0] != c >> 16 ||
        sealed[1] != (c >> 8) & 255 ||
        sealed[2] != c & 255) {
      throw const WrongPasscode();
    }
    return Uint8List.fromList([
      for (var i = 3; i < sealed.length; i++) sealed[i] ^ key[(i - 3) % 32],
    ]);
  }

  @override
  Future<int> encryptFile(
    Uint8List key,
    String source,
    String output, {
    void Function(double fraction)? onProgress,
  }) async {
    encrypted++;
    final sealed = await seal(key, await File(source).readAsBytes());
    await File(output).parent.create(recursive: true);
    await File(output).writeAsBytes(sealed);
    return sealed.length;
  }

  @override
  Future<void> decryptFile(
    Uint8List key,
    String input,
    String output, {
    void Function(double fraction)? onProgress,
  }) async {
    final plain = await open(key, await File(input).readAsBytes());
    await File(output).parent.create(recursive: true);
    await File(output).writeAsBytes(plain);
  }

  @override
  Future<String> saveToPhone(
    Uint8List key,
    String input,
    String fileName, {
    required bool audio,
  }) async => fileName;

  @override
  Future<bool> canDeleteOriginal(String source) async => false;

  @override
  Future<int> deleteOriginals(List<String> sources) async => 0;

  @override
  Future<void> secureWindow(bool on) async {}
}

class _FakeEngine extends NoMediaEngine {
  const _FakeEngine();

  @override
  Future<MediaInfo> probe(String source) async =>
      const MediaInfo(durationUs: 5000000, width: 1920, height: 1080);
}

void main() {
  late Directory dir;
  late _FakeCrypto crypto;
  const engine = _FakeEngine();

  SecureVault make() => SecureVault(crypto, dir.path, rounds: 10);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vault_test');
    crypto = _FakeCrypto();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<File> original(String name, String text) async {
    final f = File('${dir.path}/phone/$name');
    await f.parent.create(recursive: true);
    await f.writeAsString(text);
    return f;
  }

  test(
    'passcode: set up, wrong one refused, right one unlocks, change',
    () async {
      final v = make();
      expect(v.isSetUp, isFalse);
      await v.setUp('123456');
      expect(v.isUnlocked, isTrue);
      v.lock();
      expect(v.isUnlocked, isFalse);
      expect(await make().unlock('654321'), isFalse);
      final again = make();
      expect(await again.unlock('123456'), isTrue);
      expect(await again.changePasscode('000000', '111111'), isFalse);
      expect(await again.changePasscode('123456', '111111'), isTrue);
      expect(await make().unlock('123456'), isFalse);
      expect(await make().unlock('111111'), isTrue);
    },
  );

  test(
    'importing keeps only an encrypted copy (none readable afterwards)',
    () async {
      final v = make();
      await v.setUp('123456');
      final f = await original('PXL_1.mp4', 'secret video');
      final item = await v.importMedia(
        engine,
        PickedMedia(f.path, 'PXL_1.mp4'),
      );
      expect(item.name, 'PXL_1');
      expect(item.ext, 'mp4');
      expect(File(v.workingPath(item)).existsSync(), isFalse);
      // Nothing in the vault folder holds the plain text.
      for (final e in Directory(v.root).listSync(recursive: true)) {
        if (e is File) {
          expect(
            e.readAsStringSync(encoding: latin1),
            isNot(contains('secret')),
          );
        }
      }
      // The list survives (encrypted) for the next unlock.
      final again = make();
      await again.unlock('123456');
      expect(again.items.map((i) => i.name), ['PXL_1']);
      await again.renameItem(item.id, 'Trip');
      await again.deleteItem(item.id);
      expect(again.items, isEmpty);
    },
  );

  test('a secure project: opened readable, closed back to encrypted', () async {
    final v = make();
    await v.setUp('123456');
    final f = await original('a.mp4', 'secret video');
    final item = await v.importMedia(engine, PickedMedia(f.path, 'a.mp4'));
    const media = MediaInfo(durationUs: 5000000, width: 1920, height: 1080);
    Clip clip(String path, ClipKind kind) => Clip(
      id: 0,
      kind: kind,
      name: 'x',
      sourcePath: path,
      media: media,
      sourceDurationUs: 5000000,
      sourceInUs: 0,
      sourceOutUs: 5000000,
      colorValue: 0,
    );
    final voice = '${dir.path}/voiceovers/v1.m4a';
    var p = Project.empty(
      id: 's1',
      name: 'Secret',
    ).insertMedia([clip(v.workingPath(item), ClipKind.video)]);
    p = p.addAudio(clip(voice, ClipKind.audio));
    await v.saveProject(p);
    expect(v.projects.single.items, {item.id});

    await v.openProject(p);
    expect(File(v.workingPath(item)).readAsStringSync(), 'secret video');
    // A voice-over recorded while it was open.
    await File(voice).parent.create(recursive: true);
    await File(voice).writeAsString('secret voice');
    await v.saveProject(p);
    expect(v.leftoverFiles(), contains(voice));

    await v.closeProject(p, engine);
    expect(File(v.workingPath(item)).existsSync(), isFalse);
    expect(File(voice).existsSync(), isFalse);
    expect(v.leftoverFiles(), isEmpty);
    expect(v.openProjectId, isNull);

    // Opened again: both come back.
    final before = crypto.encrypted;
    await v.openProject((await v.loadProject('s1'))!);
    expect(File(voice).readAsStringSync(), 'secret voice');
    expect(File(v.workingPath(item)).readAsStringSync(), 'secret video');
    await v.closeProject(p, engine);
    expect(crypto.encrypted, before, reason: 'unchanged files not redone');

    await v.deleteProject('s1');
    expect(v.projects, isEmpty);
  });

  test('a project left open by a crash is tidied after unlocking', () async {
    final v = make();
    await v.setUp('123456');
    final f = await original('a.mp4', 'secret video');
    final item = await v.importMedia(engine, PickedMedia(f.path, 'a.mp4'));
    final voice = '${dir.path}/voiceovers/v2.m4a';
    const media = MediaInfo(durationUs: 5000000, width: 1920, height: 1080);
    final p = Project.empty(id: 's2', name: 'Secret')
        .insertMedia([
          Clip(
            id: 0,
            kind: ClipKind.video,
            name: 'x',
            sourcePath: v.workingPath(item),
            media: media,
            sourceDurationUs: 5000000,
            sourceInUs: 0,
            sourceOutUs: 5000000,
            colorValue: 0,
          ),
        ])
        .addAudio(
          Clip(
            id: 0,
            kind: ClipKind.audio,
            name: 'v',
            sourcePath: voice,
            media: media,
            sourceDurationUs: 5000000,
            sourceInUs: 0,
            sourceOutUs: 5000000,
            colorValue: 0,
          ),
        );
    await v.saveProject(p);
    await v.openProject(p);
    await File(voice).create(recursive: true);
    await File(voice).writeAsString('secret voice');
    await v.saveProject(p);
    // The app stops here. Next time:
    final next = make();
    expect(next.leftoverFiles(), containsAll([voice, next.workingPath(item)]));
    await next.unlock('123456');
    expect(await next.tidyLeftovers(engine), isTrue);
    expect(File(voice).existsSync(), isFalse);
    expect(File(next.workingPath(item)).existsSync(), isFalse);
    expect(next.leftoverFiles(), isEmpty);
    await next.openProject((await next.loadProject('s2'))!);
    expect(File(voice).readAsStringSync(), 'secret voice');
  });
}
