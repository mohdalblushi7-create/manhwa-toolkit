/// API keys live in the OS keychain (Android Keystore / Windows Credential
/// Manager) via flutter_secure_storage. If that fails, an obfuscated file
/// fallback is used. Keys are never logged and never written in plain text.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'log.dart';

class Secrets {
  final Directory dir;
  final FlutterSecureStorage _secure = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  bool _secureBroken = false;

  Secrets(this.dir);

  File get _fallback => File('${dir.path}${Platform.pathSeparator}vault.bin');

  // Per-install random pad stored next to the vault; obfuscation only.
  File get _padFile => File('${dir.path}${Platform.pathSeparator}vault.pad');

  Future<String?> read(String name) async {
    if (!_secureBroken) {
      try {
        return await _secure.read(key: name);
      } catch (e) {
        _secureBroken = true;
        appLog.warn('secure storage unavailable, using obfuscated fallback (${e.runtimeType})');
      }
    }
    final all = await _readFallback();
    return all[name];
  }

  Future<void> write(String name, String? value) async {
    if (!_secureBroken) {
      try {
        if (value == null || value.isEmpty) {
          await _secure.delete(key: name);
        } else {
          await _secure.write(key: name, value: value);
        }
        return;
      } catch (e) {
        _secureBroken = true;
        appLog.warn('secure storage unavailable, using obfuscated fallback (${e.runtimeType})');
      }
    }
    final all = await _readFallback();
    if (value == null || value.isEmpty) {
      all.remove(name);
    } else {
      all[name] = value;
    }
    await _writeFallback(all);
  }

  Future<List<int>> _pad() async {
    if (await _padFile.exists()) return _padFile.readAsBytes();
    final r = Random.secure();
    final p = List<int>.generate(64, (_) => r.nextInt(256));
    await _padFile.writeAsBytes(p, flush: true);
    return p;
  }

  Future<Map<String, String>> _readFallback() async {
    try {
      if (!await _fallback.exists()) return {};
      final pad = await _pad();
      final bytes = base64Decode(await _fallback.readAsString());
      final plain = [for (var i = 0; i < bytes.length; i++) bytes[i] ^ pad[i % pad.length]];
      return (jsonDecode(utf8.decode(plain)) as Map).cast<String, String>();
    } catch (_) {
      return {};
    }
  }

  Future<void> _writeFallback(Map<String, String> all) async {
    final pad = await _pad();
    final bytes = utf8.encode(jsonEncode(all));
    final x = [for (var i = 0; i < bytes.length; i++) bytes[i] ^ pad[i % pad.length]];
    final tmp = File('${_fallback.path}.tmp');
    await tmp.writeAsString(base64Encode(x), flush: true);
    await tmp.rename(_fallback.path);
  }
}

const String kGeminiKey = 'gemini_api_key';
const String kOllamaKey = 'ollama_api_key';
