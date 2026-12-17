import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';

import 'external_screen.dart';

/// The passcode was wrong (or the data was damaged).
class WrongPasscode implements Exception {
  const WrongPasscode();
  @override
  String toString() => 'Wrong passcode';
}

/// Encryption for secure projects. On Android it runs in Kotlin (Vault.kt),
/// where the phone's AES hardware makes it fast.
abstract class VaultCrypto {
  Future<Uint8List> deriveKey(String passcode, Uint8List salt, int rounds);
  Future<Uint8List> seal(Uint8List key, Uint8List data);

  /// Throws [WrongPasscode] when [key] doesn't fit or the data was changed.
  Future<Uint8List> open(Uint8List key, Uint8List sealed);

  /// Encrypts [source] (a picked file or a path) to [output]; its size.
  Future<int> encryptFile(
    Uint8List key,
    String source,
    String output, {
    void Function(double fraction)? onProgress,
  });

  Future<void> decryptFile(
    Uint8List key,
    String input,
    String output, {
    void Function(double fraction)? onProgress,
  });

  /// A normal copy of an encrypted file in the phone's Movies or Music
  /// folder; returns where it went.
  Future<String> saveToPhone(
    Uint8List key,
    String input,
    String fileName, {
    required bool audio,
  });

  /// Whether the phone's own copy of a picked file can be deleted from
  /// the app.
  Future<bool> canDeleteOriginal(String source);

  /// Deletes the phone's own copies (Android asks first); how many went.
  Future<int> deleteOriginals(List<String> sources);

  /// No screenshots and a blank picture in the recent-apps list.
  Future<void> secureWindow(bool on);

  Uint8List random(int length) {
    final r = Random.secure();
    return Uint8List.fromList([
      for (var i = 0; i < length; i++) r.nextInt(256),
    ]);
  }
}

class AndroidVaultCrypto extends VaultCrypto {
  static const _channel = MethodChannel('ve/engine');

  @override
  Future<Uint8List> deriveKey(
    String passcode,
    Uint8List salt,
    int rounds,
  ) async => (await _channel.invokeMethod<Uint8List>('vaultDeriveKey', {
    'passcode': passcode,
    'salt': salt,
    'rounds': rounds,
  }))!;

  @override
  Future<Uint8List> seal(Uint8List key, Uint8List data) async => (await _channel
      .invokeMethod<Uint8List>('vaultSeal', {'key': key, 'data': data}))!;

  @override
  Future<Uint8List> open(Uint8List key, Uint8List sealed) async {
    try {
      return (await _channel.invokeMethod<Uint8List>('vaultOpen', {
        'key': key,
        'data': sealed,
      }))!;
    } on PlatformException catch (e) {
      if (e.code == 'wrongKey') throw const WrongPasscode();
      rethrow;
    }
  }

  Future<T> _withProgress<T>(
    Future<T> Function() work,
    void Function(double)? onProgress,
  ) async {
    final timer = onProgress == null
        ? null
        : Timer.periodic(const Duration(milliseconds: 250), (_) async {
            final p = await _channel.invokeMethod<double>('vaultProgress');
            if (p != null) onProgress(p);
          });
    try {
      return await work();
    } on PlatformException catch (e) {
      if (e.message?.contains('Wrong passcode') ?? false) {
        throw const WrongPasscode();
      }
      throw Exception(e.message ?? e.code);
    } finally {
      timer?.cancel();
    }
  }

  @override
  Future<int> encryptFile(
    Uint8List key,
    String source,
    String output, {
    void Function(double fraction)? onProgress,
  }) => _withProgress(
    () async =>
        (await _channel.invokeMethod<int>('vaultEncryptFile', {
          'key': key,
          'source': source,
          'output': output,
        })) ??
        0,
    onProgress,
  );

  @override
  Future<void> decryptFile(
    Uint8List key,
    String input,
    String output, {
    void Function(double fraction)? onProgress,
  }) => _withProgress(
    () => _channel.invokeMethod<void>('vaultDecryptFile', {
      'key': key,
      'input': input,
      'output': output,
    }),
    onProgress,
  );

  @override
  Future<String> saveToPhone(
    Uint8List key,
    String input,
    String fileName, {
    required bool audio,
  }) => _withProgress(
    () async => (await _channel.invokeMethod<String>('vaultSaveToPhone', {
      'key': key,
      'input': input,
      'name': fileName,
      'audio': audio,
    }))!,
    null,
  );

  @override
  Future<bool> canDeleteOriginal(String source) async =>
      await _channel.invokeMethod<bool>('canDeleteOriginal', {
        'source': source,
      }) ??
      false;

  @override
  Future<int> deleteOriginals(List<String> sources) => ExternalScreen.run(
    () async =>
        await _channel.invokeMethod<int>('deleteOriginals', {
          'sources': sources,
        }) ??
        0,
  );

  @override
  Future<void> secureWindow(bool on) =>
      _channel.invokeMethod<void>('secureWindow', {'on': on});
}
