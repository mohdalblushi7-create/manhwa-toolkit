/// Local persistence: one JSON document in the app data folder, written
/// atomically (temp file + rename), with rotating backups and schema
/// migrations. Nothing here touches the network.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/exclusion.dart';
import '../core/filter.dart';
import '../core/finder_models.dart';
import '../core/models.dart';
import 'log.dart';
import 'settings.dart';

const int kSchemaVersion = 2;

class HistoryItem {
  final String key;
  final String title;
  final String chapter;
  final DateTime at;
  const HistoryItem(this.key, this.title, this.chapter, this.at);
  Map<String, dynamic> toJson() => {'k': key, 't': title, 'c': chapter, 'at': at.toIso8601String()};
  factory HistoryItem.fromJson(Map<String, dynamic> j) => HistoryItem(
      j['k'] as String, j['t'] as String, j['c'] as String, DateTime.tryParse('${j['at']}') ?? DateTime.now());
}

/// One saved Finder run.
class SearchRecord {
  final String id;
  final List<String> themes;
  final String engine;
  final DateTime at;
  final List<FinderResult> results;
  final List<UnconfirmedResult> unconfirmed;
  final int removedOnList;
  final String? inferredTheme;
  const SearchRecord({
    required this.id,
    required this.themes,
    required this.engine,
    required this.at,
    required this.results,
    required this.unconfirmed,
    this.removedOnList = 0,
    this.inferredTheme,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'themes': themes,
        'engine': engine,
        'at': at.toIso8601String(),
        'results': results.map((r) => r.toJson()).toList(),
        'unconfirmed': unconfirmed.map((u) => u.toJson()).toList(),
        'removedOnList': removedOnList,
        if (inferredTheme != null) 'inferredTheme': inferredTheme,
      };

  factory SearchRecord.fromJson(Map<String, dynamic> j) => SearchRecord(
        id: '${j['id']}',
        themes: ((j['themes'] as List?) ?? const []).map((e) => '$e').toList(),
        engine: '${j['engine'] ?? ''}',
        at: DateTime.tryParse('${j['at']}') ?? DateTime.now(),
        results: ((j['results'] as List?) ?? const [])
            .map((e) => FinderResult.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        unconfirmed: ((j['unconfirmed'] as List?) ?? const [])
            .map((e) => UnconfirmedResult.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        removedOnList: (j['removedOnList'] as num?)?.toInt() ?? 0,
        inferredTheme: j['inferredTheme'] as String?,
      );
}

/// Everything the app stores.
class AppData {
  int schemaVersion = kSchemaVersion;
  List<Manhwa> list = [];
  AliasMap aliases = const AliasMap();
  List<HistoryItem> history = [];
  Set<String> done = {};
  Set<String> skipped = {};
  TagFilter filter = const TagFilter();
  Map<String, TagFilter> presets = {};
  Settings settings = Settings();

  /// theme key -> result keys already shown for that theme ("find more").
  Map<String, Set<String>> shownByTheme = {};
  Set<String> dismissed = {};
  Set<String> dismissedSeries = {};
  List<SearchRecord> searches = [];

  /// prompt hash -> raw model answer (bounded, oldest dropped first).
  Map<String, String> aiCache = {};

  /// Confirmed finds (verified / partly verified) - the scene library.
  List<FinderResult> scenes = [];

  /// series key -> cached metadata (alt titles + chapter count).
  Map<String, Map<String, dynamic>> metadata = {};

  String? dailyPickDate;
  String? dailyPickKey;

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'list': list.map((m) => m.toJson()).toList(),
        'aliases': aliases.toJson(),
        'history': history.map((h) => h.toJson()).toList(),
        'done': done.toList(),
        'skipped': skipped.toList(),
        'filter': filter.toJson(),
        'presets': presets.map((k, v) => MapEntry(k, v.toJson())),
        'settings': settings.toJson(),
        'shownByTheme': shownByTheme.map((k, v) => MapEntry(k, v.toList())),
        'dismissed': dismissed.toList(),
        'dismissedSeries': dismissedSeries.toList(),
        'searches': searches.map((s) => s.toJson()).toList(),
        'aiCache': aiCache,
        'scenes': scenes.map((s) => s.toJson()).toList(),
        'metadata': metadata,
        'dailyPickDate': dailyPickDate,
        'dailyPickKey': dailyPickKey,
      };

  static AppData fromJson(Map<String, dynamic> raw) {
    final j = migrate(raw);
    final d = AppData();
    List<dynamic> rawList(String k) => j[k] is List ? j[k] as List : const [];
    Map<dynamic, dynamic> rawMap(String k) => j[k] is Map ? j[k] as Map : const {};
    List<T> listOf<T>(String k, T Function(Map<String, dynamic>) f) {
      final out = <T>[];
      for (final e in rawList(k).whereType<Map>()) {
        try {
          out.add(f(e.cast<String, dynamic>()));
        } catch (_) {
          // skip a corrupt item rather than losing everything
        }
      }
      return out;
    }

    Set<String> setOf(String k) => rawList(k).map((e) => '$e').toSet();
    Map<String, dynamic> mapOf(String k) => rawMap(k).map((k2, v) => MapEntry('$k2', v));

    d.list = listOf('list', Manhwa.fromJson);
    d.aliases = AliasMap(mapOf('aliases').map((k, v) => MapEntry(k, '$v')));
    d.history = listOf('history', HistoryItem.fromJson);
    d.done = setOf('done');
    d.skipped = setOf('skipped');
    d.filter = TagFilter.fromJson(mapOf('filter'));
    d.presets = mapOf('presets')
        .map((k, v) => MapEntry(k, TagFilter.fromJson(v is Map ? v.cast<String, dynamic>() : {})));
    d.settings = Settings.fromJson(mapOf('settings'));
    d.shownByTheme =
        mapOf('shownByTheme').map((k, v) => MapEntry(k, (v is List ? v : const []).map((e) => '$e').toSet()));
    d.dismissed = setOf('dismissed');
    d.dismissedSeries = setOf('dismissedSeries');
    d.searches = listOf('searches', SearchRecord.fromJson);
    d.aiCache = mapOf('aiCache').map((k, v) => MapEntry(k, '$v'));
    d.scenes = listOf('scenes', FinderResult.fromJson);
    d.metadata = mapOf('metadata')
        .map((k, v) => MapEntry(k, v is Map ? v.cast<String, dynamic>() : <String, dynamic>{}));
    d.dailyPickDate = j['dailyPickDate'] is String ? j['dailyPickDate'] as String : null;
    d.dailyPickKey = j['dailyPickKey'] is String ? j['dailyPickKey'] as String : null;
    return d;
  }

  /// Upgrades older documents step by step. Never throws on unknown keys.
  static Map<String, dynamic> migrate(Map<String, dynamic> j) {
    var v = j['schemaVersion'] is num ? (j['schemaVersion'] as num).toInt() : 1;
    final out = Map<String, dynamic>.from(j);
    if (v < 2) {
      // v1 stored favorites as a separate list of titles.
      final favs = (out['favorites'] is List ? out['favorites'] as List : const []).map((e) => '$e').toSet();
      if (favs.isNotEmpty && out['list'] is List) {
        out['list'] = (out['list'] as List).map((m) {
          if (m is! Map) return m;
          final mm = Map<String, dynamic>.from(m);
          if (favs.contains(mm['title'])) mm['fav'] = true;
          return mm;
        }).toList();
      }
      out.remove('favorites');
      v = 2;
    }
    out['schemaVersion'] = v;
    return out;
  }
}

/// Reads and writes [AppData]. Debounced autosave; atomic writes; backups.
class Store {
  final Directory dir;
  Timer? _debounce;
  bool _dirty = false;
  AppData Function()? _source;

  Store(this.dir);

  File get _file => File('${dir.path}${Platform.pathSeparator}data.json');

  /// Finds the data folder. Portable mode: if a file named "portable.txt"
  /// sits next to the Windows .exe, data is kept in a "data" folder there.
  static Future<Directory> resolveDir() async {
    try {
      if (Platform.isWindows) {
        final exeDir = File(Platform.resolvedExecutable).parent;
        if (File('${exeDir.path}${Platform.pathSeparator}portable.txt').existsSync()) {
          final d = Directory('${exeDir.path}${Platform.pathSeparator}data');
          await d.create(recursive: true);
          return d;
        }
      }
    } catch (_) {}
    final base = await getApplicationSupportDirectory();
    await base.create(recursive: true);
    return base;
  }

  Future<AppData> load() async {
    final f = _file;
    for (final candidate in [f, ..._backupFiles()]) {
      try {
        if (!await candidate.exists()) continue;
        final text = await candidate.readAsString();
        final data = AppData.fromJson((jsonDecode(text) as Map).cast<String, dynamic>());
        if (candidate != f) appLog.warn('main data file unreadable; restored from ${candidate.path}');
        return data;
      } catch (e, st) {
        appLog.error('failed to read ${candidate.path}', e, st);
      }
    }
    return AppData();
  }

  List<File> _backupFiles() {
    try {
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('data.backup-') && f.path.endsWith('.json'))
          .toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      return files;
    } catch (_) {
      return const [];
    }
  }

  /// Registers where to get the current data from, for autosave.
  void attach(AppData Function() source) => _source = source;

  void markDirty() {
    _dirty = true;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), flush);
  }

  Future<void> flush() async {
    _debounce?.cancel();
    final src = _source;
    if (!_dirty || src == null) return;
    _dirty = false;
    await save(src());
  }

  Future<void> save(AppData data) async {
    try {
      final text = jsonEncode(data.toJson());
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      if (await _file.exists()) {
        await _maybeBackup();
      }
      await tmp.rename(_file.path);
    } catch (e, st) {
      appLog.error('save failed', e, st);
      _dirty = true;
    }
  }

  /// Keeps one backup per day, last 7 days.
  Future<void> _maybeBackup() async {
    final d = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final name = 'data.backup-${d.year}${two(d.month)}${two(d.day)}.json';
    final b = File('${dir.path}${Platform.pathSeparator}$name');
    if (!await b.exists()) {
      await _file.copy(b.path);
      final all = _backupFiles().where((f) => !f.path.contains('manual')).toList();
      for (final old in all.skip(7)) {
        try {
          await old.delete();
        } catch (_) {}
      }
    }
  }

  /// Writes a manual backup and returns its path.
  Future<String> backupNow(AppData data) async {
    final f = File(
        '${dir.path}${Platform.pathSeparator}data.backup-manual-${DateTime.now().millisecondsSinceEpoch}.json');
    await f.writeAsString(jsonEncode(data.toJson()));
    return f.path;
  }
}
