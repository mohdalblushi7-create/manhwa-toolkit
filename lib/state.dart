/// App-wide state: the stored data plus actions. Widgets listen to it.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'core/exclusion.dart';
import 'core/filter.dart';
import 'core/finder_models.dart';
import 'core/models.dart';
import 'core/parser.dart';
import 'core/text_utils.dart';
import 'services/ai.dart';
import 'services/finder_engine.dart';
import 'services/log.dart';
import 'services/net.dart';
import 'services/secrets.dart';
import 'services/settings.dart';
import 'services/store.dart';

class AppState extends ChangeNotifier {
  final Store store;
  final Secrets secrets;
  AppData data;
  final Random rng = Random();

  /// Problems from the most recent import/parse.
  List<ParseProblem> problems = [];

  /// Last pick(s) shown on the randomizer.
  List<Pick> lastPicks = [];

  // Undo / redo for list edits (snapshots of the list + aliases).
  final List<(List<Manhwa>, AliasMap)> _undo = [];
  final List<(List<Manhwa>, AliasMap)> _redo = [];

  /// Page text captured from the built-in browser for the Finder.
  final List<(String, String)> captured = [];

  /// Finder run state.
  FinderRunState? finder;

  /// Requests from other pages to open a URL in the browser tab / switch tab.
  final StreamController<String> openUrlRequests = StreamController<String>.broadcast();
  final StreamController<int> switchTabRequests = StreamController<int>.broadcast();

  ExclusionIndex? _indexCache;

  AppState(this.store, this.secrets, this.data) {
    store.attach(() => data);
  }

  Settings get settings => data.settings;

  void _changed({bool save = true, bool listChanged = false}) {
    if (listChanged) _indexCache = null;
    if (save) store.markDirty();
    notifyListeners();
  }

  /// Replaces all data (restore from backup).
  void replaceData(AppData d) {
    data = d;
    lastPicks = [];
    _undo.clear();
    _redo.clear();
    _changed(listChanged: true);
  }

  void updateSettings(void Function(Settings s) f) {
    f(data.settings);
    _changed();
  }

  ExclusionIndex get index => _indexCache ??= ExclusionIndex(data.list, aliases: data.aliases);

  // ---------------------------------------------------------------- list

  void _snapshot() {
    _undo.add((List.of(data.list), data.aliases));
    if (_undo.length > 60) _undo.removeAt(0);
    _redo.clear();
  }

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  void undo() {
    if (_undo.isEmpty) return;
    _redo.add((List.of(data.list), data.aliases));
    final (l, a) = _undo.removeLast();
    data.list = l;
    data.aliases = a;
    _changed(listChanged: true);
  }

  void redo() {
    if (_redo.isEmpty) return;
    _undo.add((List.of(data.list), data.aliases));
    final (l, a) = _redo.removeLast();
    data.list = l;
    data.aliases = a;
    _changed(listChanged: true);
  }

  /// Imports list text. [replace] = replace the whole list, else merge.
  ParseResult importText(String text, {required bool replace}) {
    final r = parseList(text);
    problems = r.problems;
    _snapshot();
    data.list = replace ? r.manhwas : mergeLists(data.list, r.manhwas);
    _changed(listChanged: true);
    appLog.info('imported ${r.manhwas.length} series (${replace ? 'replace' : 'merge'}), ${r.problems.length} problems');
    return r;
  }

  /// Imports CSV with columns title,chapters[,aliases].
  ParseResult importCsv(String csv, {required bool replace}) {
    final rows = parseCsv(csv);
    if (rows.isEmpty) return importText('', replace: replace);
    var start = 0;
    final head = rows.first.map((c) => c.trim().toLowerCase()).toList();
    if (head.isNotEmpty && head.first == 'title') start = 1;
    final lines = <String>[];
    final aliasRows = <String, List<String>>{};
    for (final r in rows.skip(start)) {
      if (r.isEmpty || r.first.trim().isEmpty) continue;
      final title = r.first.trim();
      final chapters = r.length > 1 ? r[1] : '';
      lines.add('$title: $chapters');
      if (r.length > 2 && r[2].trim().isNotEmpty) {
        aliasRows[title] = r[2].split('|').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
      }
    }
    final res = importText(lines.join('\n'), replace: replace);
    if (aliasRows.isNotEmpty) {
      var a = data.aliases;
      for (final e in aliasRows.entries) {
        for (final al in e.value) {
          a = a.withAlias(al, e.key);
        }
      }
      data.aliases = a;
      _changed(listChanged: true);
    }
    return res;
  }

  void upsertSeries(Manhwa m, {Manhwa? replacing}) {
    _snapshot();
    final list = List.of(data.list);
    if (replacing != null) {
      final i = list.indexOf(replacing);
      if (i >= 0) {
        list[i] = m;
      } else {
        list.add(m);
      }
    } else {
      final existing = list.indexWhere((x) => x.key == m.key);
      if (existing >= 0) {
        list[existing] = list[existing].copyWith(entries: dedupeEntries([...list[existing].entries, ...m.entries]));
      } else {
        list.add(m);
      }
    }
    data.list = list;
    _changed(listChanged: true);
  }

  void deleteSeries(Manhwa m) {
    _snapshot();
    data.list = List.of(data.list)..remove(m);
    _changed(listChanged: true);
  }

  void toggleFavorite(Manhwa m) {
    final i = data.list.indexOf(m);
    if (i < 0) return;
    final list = List.of(data.list);
    list[i] = m.copyWith(favorite: !m.favorite);
    data.list = list;
    // keep current picks pointing at the new object
    lastPicks = [
      for (final p in lastPicks) identical(p.manhwa, m) ? Pick(list[i], p.entry) : p,
    ];
    _changed(listChanged: true);
  }

  /// Adds a Finder result to the list (with an optional tag).
  void addResultToList(FinderResult r, String? tag) {
    final hit = index.findSeries([r.title, ...r.altTitles]);
    final ref = parseChapterRef(r.chapter);
    if (ref == null) return;
    final t = tag?.trim() ?? '';
    final entry = ChapterEntry(
      display: ref.display,
      kind: ref.kind,
      start: ref.start,
      end: ref.end,
      label: ref.label,
      notes: t.isEmpty ? const [] : [t],
      tags: t.isEmpty ? const {} : {t.toLowerCase()},
    );
    if (hit != null) {
      upsertSeries(hit.$1.copyWith(entries: dedupeEntries([...hit.$1.entries, entry])), replacing: hit.$1);
    } else {
      upsertSeries(Manhwa(title: r.title, entries: [entry], aliases: r.altTitles));
    }
  }

  void setAlias(String alias, String title) {
    _snapshot();
    data.aliases = data.aliases.withAlias(alias, title);
    _changed(listChanged: true);
  }

  void removeAlias(String alias) {
    _snapshot();
    data.aliases = data.aliases.without(alias);
    _changed(listChanged: true);
  }

  void learnAliases(Map<String, String> learned) {
    if (learned.isEmpty) return;
    var a = data.aliases;
    for (final e in learned.entries) {
      a = a.withAlias(e.key, e.value);
    }
    data.aliases = a;
    _changed(listChanged: true);
  }

  // ----------------------------------------------------------- randomizer

  PickOptions pickOptions({String? onlySeriesKey}) => PickOptions(
        filter: data.filter,
        weighting: settings.weighting,
        noRepeat: settings.noRepeat,
        history: {for (final h in data.history) h.key},
        done: data.done,
        skipped: data.skipped,
        excludeDone: settings.excludeDone,
        favoritesOnly: settings.favoritesOnly,
        onlySeriesKey: onlySeriesKey,
      );

  /// Picks [Settings.pickCount] entries. Returns false if nothing matched.
  bool pick({bool sameSeries = false}) {
    final only = sameSeries && lastPicks.isNotEmpty ? lastPicks.first.manhwa.key : null;
    final n = sameSeries ? 1 : settings.pickCount;
    final picks = pickMany(data.list, pickOptions(onlySeriesKey: only), rng, n);
    if (picks.isEmpty) {
      notifyListeners();
      return false;
    }
    lastPicks = picks;
    final now = DateTime.now();
    for (final p in picks) {
      data.history.insert(0, HistoryItem(p.key, p.manhwa.title, p.entry.display, now));
    }
    if (data.history.length > 2000) data.history = data.history.sublist(0, 2000);
    _changed();
    return true;
  }

  (int, int) matchCounts() {
    final total = data.list.fold<int>(0, (a, m) => a + m.entries.length);
    final pool = eligible(data.list, pickOptions());
    final n = pool.values.fold<int>(0, (a, es) => a + es.length);
    return (n, total);
  }

  void cycleTag(String tag) {
    data.filter = data.filter.cycle(tag);
    _changed();
  }

  void clearFilter() {
    data.filter = const TagFilter();
    _changed();
  }

  void savePreset(String name) {
    data.presets[name] = data.filter;
    _changed();
  }

  void loadPreset(String name) {
    final p = data.presets[name];
    if (p != null) {
      data.filter = p;
      _changed();
    }
  }

  void deletePreset(String name) {
    data.presets.remove(name);
    _changed();
  }

  void markDone(Pick p, bool done) {
    done ? data.done.add(p.key) : data.done.remove(p.key);
    _changed();
  }

  void skip(Pick p) {
    data.skipped.add(p.key);
    _changed();
  }

  void resetHistory() {
    data.history = [];
    _changed();
  }

  void resetSkips() {
    data.skipped = {};
    _changed();
  }

  void resetDone() {
    data.done = {};
    _changed();
  }

  /// The pick of the day (same all day; new one tomorrow).
  Pick? dailyPick() {
    if (data.list.isEmpty) return null;
    final today = DateTime.now().toIso8601String().substring(0, 10);
    if (data.dailyPickDate == today && data.dailyPickKey != null) {
      for (final m in data.list) {
        for (final e in m.entries) {
          if (pickKey(m, e) == data.dailyPickKey) return Pick(m, e);
        }
      }
    }
    final p = pickRandom(data.list, pickOptions(), Random(today.hashCode));
    if (p != null) {
      data.dailyPickDate = today;
      data.dailyPickKey = p.key;
      store.markDirty();
    }
    return p;
  }

  // --------------------------------------------------------------- finder

  Future<LlmProvider?> makeProvider() async {
    switch (settings.engine) {
      case AiEngine.none:
        return null;
      case AiEngine.gemini:
        final key = await secrets.read(kGeminiKey) ?? '';
        return GeminiProvider(key, settings.geminiModel, allowSearch: settings.geminiGoogleSearch);
      case AiEngine.ollama:
        return OllamaProvider(settings.ollamaUrl, settings.ollamaModel);
    }
  }

  Future<SearchBackendClient> makeSearch() async {
    switch (settings.searchBackend) {
      case SearchBackend.duckduckgo:
        return DuckDuckGoSearch();
      case SearchBackend.ollamaWeb:
        return OllamaWebSearch(await secrets.read(kOllamaKey) ?? '');
      case SearchBackend.searxng:
        return SearxngSearch(settings.searxngUrl);
    }
  }

  Future<void> runFinder(FinderRequest req) async {
    if (finder?.running == true) return;
    final run = FinderRunState(req);
    finder = run;
    notifyListeners();
    final themeKey = themeSetKey(req.themes.isEmpty ? ['(auto)'] : req.themes);
    try {
      final provider = await makeProvider();
      final search = await makeSearch();
      final engine = FinderEngine(
        FinderContext(
          list: data.list,
          aliases: data.aliases,
          settings: settings,
          provider: provider,
          search: search,
          dismissed: data.dismissed,
          dismissedSeries: data.dismissedSeries,
          alreadyShown: data.shownByTheme[themeKey] ?? const {},
          sceneLibrary: data.scenes,
          aiCache: data.aiCache,
          metadataCache: data.metadata,
        ),
        run.cancel,
        onLog: (l) {
          run.log.add('${_clock()} $l');
          if (run.log.length > 1000) run.log.removeAt(0);
          notifyListeners();
        },
        onProgress: (p) {
          run.progress = p;
          notifyListeners();
        },
      );
      final out = await engine.run(req);
      run.outcome = out;
      learnAliases(out.learnedAliases);
      // Remember what was shown for this theme (and for the inferred one).
      data.shownByTheme.putIfAbsent(themeKey, () => <String>{}).addAll(out.results.map((r) => r.key));
      if (out.inferredTheme != null) {
        data.shownByTheme
            .putIfAbsent(themeSetKey([out.inferredTheme!]), () => <String>{})
            .addAll(out.results.map((r) => r.key));
      }
      // Scene library keeps verified / partly verified finds.
      for (final r in out.results) {
        if (r.verification == Verification.verified || r.verification == Verification.partly) {
          if (!data.scenes.any((s) => s.key == r.key)) data.scenes.add(r);
        }
      }
      if (data.scenes.length > 2000) data.scenes = data.scenes.sublist(data.scenes.length - 2000);
      data.searches.insert(
        0,
        SearchRecord(
          id: DateTime.now().millisecondsSinceEpoch.toString(),
          themes: out.themesUsed,
          engine: provider?.name ?? 'No AI',
          at: DateTime.now(),
          results: out.results,
          unconfirmed: out.unconfirmed,
          removedOnList: out.removedOnList,
          inferredTheme: out.inferredTheme,
        ),
      );
      if (data.searches.length > 200) data.searches = data.searches.sublist(0, 200);
    } on CancelledException {
      run.error = 'Cancelled.';
      run.log.add('${_clock()} Cancelled by you.');
    } catch (e, st) {
      logFinderError(e, st);
      run.error = e is LlmError || e is NetError || e is BudgetExceeded ? e.toString() : 'Something went wrong: $e';
      run.log.add('${_clock()} Error: ${run.error}');
    } finally {
      run.running = false;
      run.finishedAt = DateTime.now();
      _changed();
    }
  }

  void cancelFinder() {
    finder?.cancel.cancel();
    notifyListeners();
  }

  void dismissResult(FinderResult r, {bool wholeSeries = false}) {
    data.dismissed.add(r.key);
    if (wholeSeries) data.dismissedSeries.add(r.seriesKey);
    final out = finder?.outcome;
    if (out != null) {
      finder!.outcome = FinderOutcome(
        themesUsed: out.themesUsed,
        inferredTheme: out.inferredTheme,
        results: out.results.where((x) => x.key != r.key && !(wholeSeries && x.seriesKey == r.seriesKey)).toList(),
        unconfirmed: out.unconfirmed,
        leads: out.leads,
        removedOnList: out.removedOnList,
        removed: out.removed,
        warnings: out.warnings,
      );
    }
    _changed();
  }

  void forgetThemeMemory() {
    data.shownByTheme.clear();
    _changed();
  }

  void clearAiCache() {
    data.aiCache.clear();
    _changed();
  }

  void addCapture(String url, String text) {
    captured.add((url, text.length > 30000 ? text.substring(0, 30000) : text));
    notifyListeners();
  }

  void removeCapture(int i) {
    if (i >= 0 && i < captured.length) captured.removeAt(i);
    notifyListeners();
  }

  void openInBrowser(String url) {
    switchTabRequests.add(3);
    openUrlRequests.add(url);
  }

  void goToTab(int i) => switchTabRequests.add(i);

  static String _clock() {
    final d = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
  }

  @override
  void dispose() {
    openUrlRequests.close();
    switchTabRequests.close();
    super.dispose();
  }
}

class FinderRunState {
  final FinderRequest request;
  final CancelToken cancel = CancelToken();
  final DateTime startedAt = DateTime.now();
  DateTime? finishedAt;
  bool running = true;
  FinderProgress? progress;
  final List<String> log = [];
  FinderOutcome? outcome;
  String? error;
  FinderRunState(this.request);

  Duration get elapsed => (finishedAt ?? DateTime.now()).difference(startedAt);
}
