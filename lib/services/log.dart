/// Diagnostics log with secret redaction. Writes to diagnostics.log in the
/// app data folder (rotated at ~1 MB) and keeps the last lines in memory.
library;

import 'dart:io';

class AppLog {
  AppLog._();
  static final AppLog instance = AppLog._();

  File? _file;
  final List<String> _recent = [];

  Future<void> init(Directory dir) async {
    try {
      final f = File('${dir.path}${Platform.pathSeparator}diagnostics.log');
      if (await f.exists() && await f.length() > 1024 * 1024) {
        final old = File('${f.path}.1');
        if (await old.exists()) await old.delete();
        await f.rename(old.path);
      }
      _file = File('${dir.path}${Platform.pathSeparator}diagnostics.log');
    } catch (_) {
      _file = null;
    }
  }

  /// Removes anything that looks like a key or token.
  static String redact(String s) {
    return s
        .replaceAll(RegExp(r'AIza[0-9A-Za-z_\-]{20,}'), 'AIza***')
        .replaceAll(RegExp(r'(Bearer\s+)[A-Za-z0-9._\-]+', caseSensitive: false), 'Bearer ***')
        .replaceAll(RegExp(r'(key=)[^&\s]+'), 'key=***')
        .replaceAll(RegExp(r'(x-goog-api-key["\x27:\s]+)[^"\x27\s,}]+', caseSensitive: false), 'x-goog-api-key: ***')
        .replaceAll(RegExp(r'sk-[A-Za-z0-9_\-]{16,}'), 'sk-***');
  }

  void log(String level, String msg) {
    final line = '${DateTime.now().toIso8601String()} [$level] ${redact(msg)}';
    _recent.add(line);
    if (_recent.length > 500) _recent.removeRange(0, _recent.length - 500);
    final f = _file;
    if (f != null) {
      try {
        f.writeAsStringSync('$line\n', mode: FileMode.append, flush: false);
      } catch (_) {}
    }
  }

  void info(String m) => log('INFO', m);
  void warn(String m) => log('WARN', m);
  void error(String m, [Object? e, StackTrace? st]) =>
      log('ERROR', '$m${e != null ? ': $e' : ''}${st != null ? '\n$st' : ''}');

  /// Text for the "Copy diagnostics" button (already redacted).
  String diagnostics({Map<String, String> extra = const {}}) {
    final b = StringBuffer('Manhwa Toolkit diagnostics\n');
    b.writeln('OS: ${Platform.operatingSystem} ${Platform.operatingSystemVersion}');
    b.writeln('Dart: ${Platform.version.split(' ').first}');
    for (final e in extra.entries) {
      b.writeln('${e.key}: ${redact(e.value)}');
    }
    b.writeln('--- recent log ---');
    for (final l in _recent.skip(_recent.length > 200 ? _recent.length - 200 : 0)) {
      b.writeln(l);
    }
    return b.toString();
  }
}

final appLog = AppLog.instance;
