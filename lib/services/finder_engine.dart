/// The Finder pipeline. Three modes:
///
/// 1. Gemini with Google Search: the model searches and answers in JSON.
/// 2. "App searches, AI reads" (Ollama, or Gemini without search): the app
///    makes multilingual queries, searches a free backend, fetches pages
///    politely, and the model extracts chapters from those excerpts only.
/// 3. No AI: the app searches and shows leads (pages + chapter mentions);
///    nothing is presented as a confirmed match.
///
/// In every mode the app re-checks every result against the exclusion list
/// in code, verifies sources when possible, and never shows a listed pair.
library;

import 'dart:convert';
import 'dart:math';

import '../core/exclusion.dart';
import '../core/finder_models.dart';
import '../core/models.dart';
import '../core/prompts.dart';
import '../core/text_utils.dart';
import '../core/verify.dart';
import 'ai.dart';
import 'log.dart';
import 'metadata.dart';
import 'net.dart';
import 'settings.dart';

class FinderRequest {
  final List<String> themes; // empty = infer from list
  final int count;
  final List<String> languages;
  final bool rawOnly;
  final bool strict;
  final List<String> capturedEvidence; // text captured in the browser
  final bool forceRefresh;
  const FinderRequest({
    required this.themes,
    required this.count,
    this.languages = const [],
    this.rawOnly = false,
    this.strict = true,
    this.capturedEvidence = const [],
    this.forceRefresh = false,
  });

  bool get inferTheme => themes.isEmpty;
}

/// A lead from no-AI mode: a page that mentions the theme and chapter numbers.
class Lead {
  final String title;
  final String url;
  final String snippet;
  final List<String> chapters;
  const Lead(this.title, this.url, this.snippet, this.chapters);
}

enum FinderPhase { starting, inferring, searching, reading, asking, verifying, done, failed, cancelled }

class FinderProgress {
  final FinderPhase phase;
  final String status;
  final int requests;
  final int tokens;
  final int searches;
  final int pages;
  const FinderProgress(this.phase, this.status, this.requests, this.tokens, this.searches, this.pages);
}

class FinderOutcome {
  final List<String> themesUsed;
  final String? inferredTheme;
  final List<FinderResult> results;
  final List<UnconfirmedResult> unconfirmed;
  final List<Lead> leads;
  final int removedOnList;
  final List<(FinderResult, String)> removed;
  final List<String> warnings;
  final Map<String, String> learnedAliases; // alias -> list title
  final bool fromCache;
  const FinderOutcome({
    required this.themesUsed,
    this.inferredTheme,
    this.results = const [],
    this.unconfirmed = const [],
    this.leads = const [],
    this.removedOnList = 0,
    this.removed = const [],
    this.warnings = const [],
    this.learnedAliases = const {},
    this.fromCache = false,
  });
}

class BudgetExceeded implements Exception {
  final String message;
  BudgetExceeded(this.message);
  @override
  String toString() => message;
}

/// Inputs the engine needs from the app (kept explicit for testability).
class FinderContext {
  final List<Manhwa> list;
  final AliasMap aliases;
  final Settings settings;
  final LlmProvider? provider; // null = no AI
  final SearchBackendClient search;
  final Set<String> dismissed;
  final Set<String> dismissedSeries;
  final Set<String> alreadyShown; // for this theme set
  final List<FinderResult> sceneLibrary;
  final Map<String, String> aiCache;
  final Map<String, Map<String, dynamic>> metadataCache;
  const FinderContext({
    required this.list,
    required this.aliases,
    required this.settings,
    required this.provider,
    required this.search,
    required this.dismissed,
    required this.dismissedSeries,
    required this.alreadyShown,
    required this.sceneLibrary,
    required this.aiCache,
    required this.metadataCache,
  });
}

class FinderEngine {
  final FinderContext ctx;
  final CancelToken cancel;
  final void Function(String line) onLog;
  final void Function(FinderProgress p) onProgress;

  int _requests = 0;
  int _tokens = 0;
  int _searches = 0;
  int _pages = 0;
  FinderPhase _phase = FinderPhase.starting;
  final List<String> _warnings = [];
  bool _forceRefresh = false;

  FinderEngine(this.ctx, this.cancel, {required this.onLog, required this.onProgress});

  void _status(FinderPhase phase, String s) {
    _phase = phase;
    onLog(s);
    onProgress(FinderProgress(phase, s, _requests, _tokens, _searches, _pages));
  }

  void _tick() => onProgress(FinderProgress(_phase, '', _requests, _tokens, _searches, _pages));

  /// Cache key for a prompt + model.
  String _cacheKey(String system, String user, bool web) =>
      stableHash('${ctx.provider?.name}|$web|$system|$user');

  Future<String> _ask(String system, String user, {bool web = false, bool jsonOnly = true}) async {
    final p = ctx.provider!;
    final key = _cacheKey(system, user, web);
    final cached = ctx.aiCache[key];
    if (cached != null && !_forceRefresh) {
      onLog('Using cached AI answer (no new request).');
      return cached;
    }
    if (_requests >= ctx.settings.maxRequestsPerRun) {
      throw BudgetExceeded(
          'Stopped: reached the limit of ${ctx.settings.maxRequestsPerRun} AI requests for one run (Settings).');
    }
    if (_tokens >= ctx.settings.maxTokensPerRun) {
      throw BudgetExceeded('Stopped: reached the token limit of ${ctx.settings.maxTokensPerRun} for one run (Settings).');
    }
    final r = await withRetry(
      () {
        _requests++;
        _tick();
        return p.complete(system: system, user: user, cancel: cancel, webSearch: web, jsonOnly: jsonOnly);
      },
      retryable: isRetryableLlm,
      cancel: cancel,
      onRetry: onLog,
    );
    _tokens += r.inputTokens + r.outputTokens;
    _tick();
    for (final u in r.sourceUrls.take(10)) {
      onLog('  source: $u');
    }
    ctx.aiCache[key] = r.text;
    while (ctx.aiCache.length > 200) {
      ctx.aiCache.remove(ctx.aiCache.keys.first);
    }
    return r.text;
  }

  /// Asks for JSON; on malformed output, asks once more to repair it.
  Future<FinderAnswer> _askAnswer(String system, String user, {bool web = false}) async {
    final text = await _ask(system, user, web: web);
    try {
      return parseAnswer(text);
    } on JsonExtractError catch (e) {
      onLog('The AI reply was not valid JSON ($e). Asking it to repair the format...');
      final fixed = await _ask(
        'You convert text to strict JSON. Reply with ONE JSON object only.',
        'Convert this answer into JSON matching this schema. Do not add any result that is not in the text; '
            'do not invent chapter numbers.\nSCHEMA:\n$kResultSchemaText\n\nTEXT:\n${untrusted('previous answer', text)}',
      );
      return parseAnswer(fixed);
    }
  }

  Future<FinderOutcome> run(FinderRequest req) async {
    _forceRefresh = req.forceRefresh;
    _status(FinderPhase.starting, 'Starting (${ctx.provider?.name ?? 'no AI'}, search: ${ctx.search.name}).');
    var themes = req.themes.map((t) => t.trim()).where((t) => t.isNotEmpty).toList();
    String? inferred;

    if (themes.isEmpty) {
      if (ctx.provider == null) {
        throw LlmError(
            'Inferring a theme from your list needs an AI engine. Type a theme, or set up Gemini or Ollama in Settings.');
      }
      if (ctx.list.isEmpty) {
        throw LlmError('Your list is empty, so there is nothing to infer a theme from. Type a theme instead.');
      }
      _status(FinderPhase.inferring, 'Inferring the common theme from a sample of your list...');
      final sample = sampleForInference(ctx.list, 40, Random());
      final tags = <String, int>{};
      for (final m in ctx.list) {
        for (final e in m.entries) {
          for (final t in e.tags) {
            tags[t] = (tags[t] ?? 0) + 1;
          }
        }
      }
      final top = Map.fromEntries((tags.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).take(15));
      final ans = await _askAnswer(kSystemPrompt, buildInferThemePrompt(sample, top),
          web: ctx.provider!.canSearchWeb && ctx.settings.geminiGoogleSearch);
      inferred = ans.inferredTheme;
      if (inferred == null || inferred.isEmpty) throw LlmError('The AI could not infer a theme. Please type one.');
      onLog('Inferred theme: $inferred');
      themes = [inferred];
    }
    if (themes.join(' ').length > 4000) {
      onLog('Theme text is very long; using the first 4000 characters.');
      themes = [themes.join('\n').substring(0, 4000)];
    }

    final index = ExclusionIndex(ctx.list, aliases: ctx.aliases);

    // Scene library: confirmed finds from earlier runs that match the theme.
    final library = _fromLibrary(themes);
    if (library.isNotEmpty) onLog('Scene library: ${library.length} earlier find(s) match these words.');

    FinderOutcome outcome;
    if (ctx.provider == null) {
      outcome = await _noAi(themes, req, index);
    } else if (ctx.provider!.canSearchWeb && ctx.settings.geminiGoogleSearch) {
      outcome = await _modelSearches(themes, req, index, inferred, library);
    } else {
      outcome = await _appSearches(themes, req, index, inferred, library);
    }
    _status(FinderPhase.done,
        'Done: ${outcome.results.length} result(s), ${outcome.unconfirmed.length} unconfirmed, ${outcome.removedOnList} removed for being on your list.');
    return outcome;
  }

  List<FinderResult> _fromLibrary(List<String> themes) {
    final kws = keywordsFrom(themes.join(' '));
    if (kws.isEmpty) return const [];
    return ctx.sceneLibrary.where((r) {
      final text = normalizeForSearch('${r.sceneSummary} ${r.themeMatched}');
      return kws.where(text.contains).length >= max(1, (kws.length / 2).ceil());
    }).toList();
  }

  (String, String) _exclusionForPrompt(int budget) {
    if (!ctx.settings.sendListToAi) {
      return ('(not shared for privacy - the app removes listed chapters locally)', 'local');
    }
    return exclusionTextForPrompt(ctx.list, budget);
  }

  List<String> _alreadyFoundLines() {
    // "titlekey|n:12" keys turned into readable "titlekey ch 12" lines.
    return {...ctx.alreadyShown, ...ctx.dismissed}
        .map((k) => k.replaceFirst('|', ' ch ').replaceFirst(RegExp(r'[nrl]:'), ''))
        .toList();
  }

  Future<FinderOutcome> _modelSearches(List<String> themes, FinderRequest req, ExclusionIndex index,
      String? inferred, List<FinderResult> library) async {
    final (excl, mode) = _exclusionForPrompt(60000);
    final ask = ctx.settings.sendListToAi ? req.count : req.count * 2; // over-ask when filtering locally
    _status(FinderPhase.searching, 'Gemini is searching the web (Google Search) in several languages...');
    final prompt = buildSearchingPrompt(
      themes: themes,
      count: ask,
      languages: req.languages,
      rawOnly: req.rawOnly,
      strict: req.strict,
      exclusionText: excl,
      exclusionMode: mode,
      alreadyFound: _alreadyFoundLines(),
      capturedEvidence: req.capturedEvidence,
    );
    final ans = await _askAnswer(kSystemPrompt, prompt, web: true);
    _warnings.addAll(ans.warnings);
    return _finish(themes, req, index, inferred, [...ans.results, ...library], ans.unconfirmed, const {});
  }

  Future<List<(String, String)>> _queries(List<String> themes, FinderRequest req) async {
    final maxQ = ctx.settings.maxSearches;
    if (ctx.provider != null) {
      try {
        final text = await _ask('Reply with JSON only.', buildQueryPrompt(themes, req.languages, maxQ));
        final j = extractJsonObject(text);
        final qs = ((j['queries'] as List?) ?? const [])
            .whereType<Map>()
            .map((q) => ('${q['q'] ?? ''}'.trim(), '${q['lang'] ?? ''}'))
            .where((q) => q.$1.isNotEmpty && q.$1.length < 200)
            .toList();
        if (qs.isNotEmpty) return qs.take(maxQ).toList();
      } catch (e) {
        if (e is CancelledException || e is BudgetExceeded) rethrow;
        onLog('Could not get AI queries ($e); using built-in templates.');
      }
    }
    final out = <(String, String)>[];
    for (final t in themes) {
      out.addAll(templateQueries(t.length > 120 ? t.substring(0, 120) : t, req.languages));
    }
    return out.take(maxQ).toList();
  }

  Future<List<SearchHit>> _runSearches(List<(String, String)> queries) async {
    final hits = <SearchHit>[];
    final seen = <String>{};
    var failures = 0;
    for (final (q, lang) in queries) {
      cancel.check();
      _status(FinderPhase.searching, 'Searching ($lang): $q');
      try {
        final r = await ctx.search.search(q, cancel, max: 8);
        _searches++;
        _tick();
        for (final h in r) {
          final norm = h.url.replaceFirst(RegExp(r'#.*$'), '');
          if (seen.add(norm)) hits.add(h);
        }
        onLog('  ${r.length} hit(s)');
      } catch (e) {
        if (e is CancelledException) rethrow;
        failures++;
        onLog('  search failed: $e');
        if (failures >= 3 && hits.isEmpty) {
          throw NetError(
              'Web search keeps failing ($e). Check your connection or pick another search backend in Settings.');
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 900)); // be gentle
    }
    return hits;
  }

  /// Ranks hits: prefers ones whose title/snippet mention chapters/episodes
  /// and theme words; skips image/archive links.
  List<SearchHit> _rank(List<SearchHit> hits, List<String> themes) {
    final kws = keywordsFrom(themes.join(' '));
    final chapterish = RegExp(r'(chapter|ch\.?\s*\d|episode|화|話|话|第\s*\d|wiki|summary|recap|reddit|namu)');
    int score(SearchHit h) {
      final t = normalizeForSearch('${h.title} ${h.snippet} ${h.url}');
      var s = 0;
      for (final k in kws) {
        if (t.contains(k)) s += 2;
      }
      if (chapterish.hasMatch(t)) s += 3;
      return s;
    }

    final ok = hits.where((h) {
      final u = h.url.toLowerCase();
      return !RegExp(r'\.(jpg|jpeg|png|gif|webp|pdf|zip)(\?|$)').hasMatch(u);
    }).toList();
    ok.sort((a, b) => score(b).compareTo(score(a)));
    return ok;
  }

  Future<List<PageText>> _readPages(List<SearchHit> hits, PoliteFetcher fetcher) async {
    final pages = <PageText>[];
    for (final h in hits) {
      if (pages.length >= ctx.settings.maxPagesToRead) break;
      cancel.check();
      _status(FinderPhase.reading, 'Reading ${Uri.tryParse(h.url)?.host ?? h.url}');
      try {
        final p = await fetcher.fetch(h.url);
        if (p.text.trim().length < 200) {
          onLog('  too little text, skipped');
          continue;
        }
        pages.add(p);
        _pages++;
        _tick();
      } catch (e) {
        if (e is CancelledException) rethrow;
        onLog('  skipped: $e');
      }
    }
    return pages;
  }

  Future<FinderOutcome> _appSearches(List<String> themes, FinderRequest req, ExclusionIndex index,
      String? inferred, List<FinderResult> library) async {
    final fetcher = PoliteFetcher(cancel);
    _status(FinderPhase.searching, 'Writing multilingual search queries...');
    final queries = await _queries(themes, req);
    final hits = _rank(await _runSearches(queries), themes);
    onLog('${hits.length} unique page(s) found.');
    final pages = await _readPages(hits, fetcher);
    for (var i = 0; i < req.capturedEvidence.length; i++) {
      pages.add(PageText('captured:${i + 1}', 'Captured page ${i + 1}', req.capturedEvidence[i]));
    }
    if (pages.isEmpty) {
      _warnings.add('No readable pages were found for this theme.');
      return _finish(themes, req, index, inferred, library, const [], const {});
    }
    final kws = [...keywordsFrom(themes.join(' ')), 'chapter', '화', '話', '话'];
    final budget = ctx.provider!.contextChars - 12000;
    final (excl, _) = _exclusionForPrompt(min(20000, budget ~/ 3));
    final perPage = max(2500, (budget - excl.length) ~/ max(1, min(pages.length, 6)));
    final results = <FinderResult>[];
    final unconfirmed = <UnconfirmedResult>[];
    final pageTexts = <String, String>{for (final p in pages) p.url: p.text};
    // Batch pages so each prompt fits the model's context.
    var batch = <(String, String)>[];
    var batchLen = 0;
    Future<void> flushBatch() async {
      if (batch.isEmpty) return;
      _status(FinderPhase.asking, 'AI is reading ${batch.length} page excerpt(s)...');
      final ans = await _askAnswer(
        kSystemPrompt,
        buildExtractionPrompt(
          themes: themes,
          count: req.count,
          strict: req.strict,
          exclusionText: excl,
          alreadyFound: _alreadyFoundLines(),
          pages: batch,
        ),
      );
      _warnings.addAll(ans.warnings);
      results.addAll(ans.results);
      unconfirmed.addAll(ans.unconfirmed);
      batch = [];
      batchLen = 0;
    }

    for (final p in pages) {
      final excerpt = relevantPassages(p.text, kws, maxChars: perPage);
      final labelled = p.title.isEmpty ? excerpt : 'PAGE TITLE: ${p.title}\n$excerpt';
      if (batchLen + labelled.length > budget - excl.length && batch.isNotEmpty) await flushBatch();
      batch.add((p.url, labelled));
      batchLen += labelled.length;
      if (results.length >= req.count * 2) break;
    }
    await flushBatch();
    return _finish(themes, req, index, inferred, [...results, ...library], unconfirmed, pageTexts,
        fetcher: fetcher);
  }

  Future<FinderOutcome> _noAi(List<String> themes, FinderRequest req, ExclusionIndex index) async {
    final fetcher = PoliteFetcher(cancel);
    final queries = await _queries(themes, req);
    final hits = _rank(await _runSearches(queries), themes);
    final pages = await _readPages(hits, fetcher);
    final kws = keywordsFrom(themes.join(' '));
    final leads = <Lead>[];
    final chapterRe = RegExp(
        r'(?:chapter|ch\.?|episode|ep\.?|capitulo|chapitre|глава)\s*(\d+(?:\.\d+)?)|(\d+(?:\.\d+)?)\s*(?:화|話|话)|第\s*(\d+)',
        caseSensitive: false,
        unicode: true);
    for (final p in pages) {
      final text = normalizeForSearch(p.text);
      final hitsKw = kws.where(text.contains).length;
      if (kws.isNotEmpty && hitsKw == 0) continue;
      final snippet = relevantPassages(p.text, kws, maxChars: 500);
      final nums = <String>{};
      for (final m in chapterRe.allMatches(normalizeForSearch(snippet))) {
        final n = m.group(1) ?? m.group(2) ?? m.group(3);
        if (n != null) nums.add(n);
      }
      leads.add(Lead(p.title.isEmpty ? p.url : p.title, p.url, snippet, nums.take(8).toList()));
    }
    for (final h in hits.skip(pages.length).take(10)) {
      leads.add(Lead(h.title, h.url, h.snippet, const []));
    }
    onLog('No AI engine: showing ${leads.length} lead(s) for you to check. '
        'Set up Gemini or Ollama for chapter-level answers.');
    return FinderOutcome(themesUsed: themes, leads: leads, warnings: _warnings);
  }

  /// Fetches a source page for verification; on failure marks [r] and
  /// returns null.
  Future<String?> _fetchText(PoliteFetcher f, String url, FinderResult r) async {
    try {
      // Google grounding links are redirects; robots.txt of the redirector
      // does not describe the real page.
      return (await f.fetch(url, checkRobots: !url.contains('grounding-api-redirect'))).text;
    } catch (e) {
      if (e is CancelledException) rethrow;
      r.verification = Verification.notChecked;
      r.verificationNote = 'could not open source: $e';
      return null;
    }
  }

  /// Post-filter, verification, metadata sanity check, alias learning.
  Future<FinderOutcome> _finish(
    List<String> themes,
    FinderRequest req,
    ExclusionIndex index,
    String? inferred,
    List<FinderResult> results,
    List<UnconfirmedResult> unconfirmed,
    Map<String, String> pageTexts, {
    PoliteFetcher? fetcher,
  }) async {
    // Learn aliases: a result whose alt title matches a list series under a
    // different main title.
    final learned = <String, String>{};
    for (final r in results) {
      final hit = index.findSeries([r.title, ...r.altTitles]);
      if (hit != null && titleKey(r.title) != hit.$1.key) learned[r.title] = hit.$1.title;
    }
    if (learned.isNotEmpty) onLog('Learned ${learned.length} alternate title(s) for your list.');

    final report = postFilter(results, unconfirmed, index,
        dismissed: ctx.dismissed, alreadyShown: ctx.alreadyShown, dismissedSeries: ctx.dismissedSeries);
    for (final (r, why) in report.removed) {
      onLog('Removed "${r.title}" ch ${r.chapter}: $why');
    }
    var kept = report.kept;

    if (ctx.settings.verifySources && kept.isNotEmpty) {
      final f = fetcher ?? PoliteFetcher(cancel);
      final verified = <FinderResult>[];
      for (final r in kept) {
        cancel.check();
        final url = r.sourceUrl;
        if (url == null) {
          r.verification = Verification.unverified;
          r.verificationNote = 'no source link';
          verified.add(r);
          continue;
        }
        _status(FinderPhase.verifying, 'Checking source for "${r.title}" ch ${r.chapter}');
        final text = pageTexts[url] ?? await _fetchText(f, url, r);
        if (text == null) {
          verified.add(r);
          continue;
        }
        final (v, note) = verifyAgainstPage(r, text);
        r.verification = v;
        r.verificationNote = note;
        if (ctx.settings.strictQuoteCheck &&
            r.evidenceQuote.isNotEmpty &&
            !quoteOnPage(text, r.evidenceQuote) &&
            !mentionsChapter(text, r.chapter)) {
          onLog('Dropped "${r.title}" ch ${r.chapter}: neither its quote nor its chapter number is on the cited page.');
          continue;
        }
        verified.add(r);
      }
      kept = verified;
    }

    if (ctx.settings.useMetadataCheck && kept.isNotEmpty) {
      final meta = MetadataClient(cancel);
      for (final r in kept.take(12)) {
        cancel.check();
        final key = r.seriesKey;
        SeriesMeta? m = SeriesMeta.fromJson(ctx.metadataCache[key]);
        if (m == null) {
          try {
            m = await meta.lookup(r.title);
            if (m != null) ctx.metadataCache[key] = m.toJson();
          } catch (e) {
            if (e is CancelledException) rethrow;
          }
        }
        final n = double.tryParse(RegExp(r'\d+(\.\d+)?').firstMatch(r.chapter)?.group(0) ?? '');
        final total = m?.chapters;
        if (total != null && n != null && n > total * 1.1 + 5) {
          r.verification = Verification.unverified;
          r.verificationNote =
              '${r.verificationNote}; chapter $n is beyond the $total chapters listed on ${m!.source}'.trim();
        }
      }
    }

    // Order: verified first, then confidence.
    int rank(FinderResult r) =>
        (r.verification == Verification.verified
            ? 0
            : r.verification == Verification.partly
                ? 10
                : 20) +
        r.confidence.index;
    kept.sort((a, b) => rank(a).compareTo(rank(b)));
    if (kept.length > req.count) kept = kept.take(req.count).toList();

    return FinderOutcome(
      themesUsed: themes,
      inferredTheme: inferred,
      results: kept,
      unconfirmed: report.unconfirmed,
      removedOnList: report.removedOnList,
      removed: report.removed,
      warnings: _warnings,
      learnedAliases: learned,
    );
  }
}

/// Stable key for a set of themes (for "find more" memory).
String themeSetKey(List<String> themes) =>
    stableHash((themes.map((t) => normalizeForSearch(t)).toList()..sort()).join('\n'));

/// Exports results as text / CSV / JSON.
String exportResults(List<FinderResult> results, List<UnconfirmedResult> unconfirmed, String format) {
  switch (format) {
    case 'csv':
      final b = StringBuffer('title,chapter,scene,theme,source_url,language,confidence,verification\n');
      for (final r in results) {
        b.writeln([
          r.title,
          r.chapter,
          r.sceneSummary,
          r.themeMatched,
          r.sourceUrl ?? '',
          r.sourceLanguage,
          r.confidence.name,
          r.verification.name,
        ].map(csvField).join(','));
      }
      for (final u in unconfirmed) {
        b.writeln(
            [u.title, '', u.whyItFits, u.themeMatched, u.sourceUrl ?? '', '', 'unconfirmed', ''].map(csvField).join(','));
      }
      return b.toString();
    case 'json':
      return const JsonEncoder.withIndent('  ').convert({
        'results': results.map((r) => r.toJson()).toList(),
        'unconfirmed': unconfirmed.map((u) => u.toJson()).toList(),
      });
    default:
      final b = StringBuffer();
      for (final r in results) {
        b.writeln('${r.title}: ${r.chapter}  [${verificationLabel(r.verification)}, ${r.confidence.name}]');
        if (r.sceneSummary.isNotEmpty) b.writeln('  ${r.sceneSummary}');
        if (r.sourceUrl != null) b.writeln('  ${r.sourceUrl}');
      }
      if (unconfirmed.isNotEmpty) {
        b.writeln('\nUnconfirmed (chapter not verified):');
        for (final u in unconfirmed) {
          b.writeln('- ${u.title}${u.whyItFits.isEmpty ? '' : ': ${u.whyItFits}'}');
        }
      }
      return b.toString();
  }
}

/// Logs an exception with context (used by UI callers).
void logFinderError(Object e, StackTrace st) => appLog.error('finder run failed', e, st);
