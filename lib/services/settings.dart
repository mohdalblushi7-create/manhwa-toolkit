/// User settings (persisted inside the main data file).
library;

import '../core/filter.dart';

enum AiEngine { none, gemini, ollama }

enum SearchBackend { duckduckgo, ollamaWeb, searxng }

enum ThemePref { system, light, dark }

class Settings {
  // appearance
  ThemePref theme;
  double fontScale;
  bool highContrast;

  // randomizer
  Weighting weighting;
  bool noRepeat;
  bool excludeDone;
  bool sameSeriesReroll;
  bool favoritesOnly;
  int pickCount;

  // finder / AI
  AiEngine engine;
  String geminiModel;
  bool geminiGoogleSearch;
  String ollamaUrl;
  String ollamaModel;
  SearchBackend searchBackend;
  String searxngUrl;
  int maxSearches;
  int maxPagesToRead;
  int maxRequestsPerRun;
  int maxTokensPerRun;
  int resultCount;
  bool strict;
  bool rawOnly;
  bool strictQuoteCheck;
  bool verifySources;
  bool useMetadataCheck;
  List<String> languages;

  /// false = never send the list; the app filters results locally.
  bool sendListToAi;

  // browser
  String browserSearch; // url template with %s
  bool browserBlockImages;

  // misc
  bool clipboardWatcher;
  bool dailyPick;
  bool firstRunDone;
  int lastTab;

  Settings({
    this.theme = ThemePref.system,
    this.fontScale = 1.0,
    this.highContrast = false,
    this.weighting = Weighting.perManhwa,
    this.noRepeat = false,
    this.excludeDone = true,
    this.sameSeriesReroll = false,
    this.favoritesOnly = false,
    this.pickCount = 1,
    this.engine = AiEngine.none,
    this.geminiModel = 'gemini-2.5-flash',
    this.geminiGoogleSearch = true,
    this.ollamaUrl = 'http://localhost:11434',
    this.ollamaModel = 'qwen3:8b',
    this.searchBackend = SearchBackend.duckduckgo,
    this.searxngUrl = '',
    this.maxSearches = 8,
    this.maxPagesToRead = 8,
    this.maxRequestsPerRun = 12,
    this.maxTokensPerRun = 400000,
    this.resultCount = 8,
    this.strict = true,
    this.rawOnly = false,
    this.strictQuoteCheck = true,
    this.verifySources = true,
    this.useMetadataCheck = true,
    List<String>? languages,
    this.sendListToAi = true,
    this.browserSearch = 'https://duckduckgo.com/?q=%s',
    this.browserBlockImages = false,
    this.clipboardWatcher = false,
    this.dailyPick = true,
    this.firstRunDone = false,
    this.lastTab = 0,
  }) : languages = languages ?? <String>[];

  Map<String, dynamic> toJson() => {
        'theme': theme.name,
        'fontScale': fontScale,
        'highContrast': highContrast,
        'weighting': weighting.name,
        'noRepeat': noRepeat,
        'excludeDone': excludeDone,
        'sameSeriesReroll': sameSeriesReroll,
        'favoritesOnly': favoritesOnly,
        'pickCount': pickCount,
        'engine': engine.name,
        'geminiModel': geminiModel,
        'geminiGoogleSearch': geminiGoogleSearch,
        'ollamaUrl': ollamaUrl,
        'ollamaModel': ollamaModel,
        'searchBackend': searchBackend.name,
        'searxngUrl': searxngUrl,
        'maxSearches': maxSearches,
        'maxPagesToRead': maxPagesToRead,
        'maxRequestsPerRun': maxRequestsPerRun,
        'maxTokensPerRun': maxTokensPerRun,
        'resultCount': resultCount,
        'strict': strict,
        'rawOnly': rawOnly,
        'strictQuoteCheck': strictQuoteCheck,
        'verifySources': verifySources,
        'useMetadataCheck': useMetadataCheck,
        'languages': languages,
        'sendListToAi': sendListToAi,
        'browserSearch': browserSearch,
        'browserBlockImages': browserBlockImages,
        'clipboardWatcher': clipboardWatcher,
        'dailyPick': dailyPick,
        'firstRunDone': firstRunDone,
        'lastTab': lastTab,
      };

  static T _enum<T extends Enum>(List<T> values, Object? name, T fallback) =>
      values.firstWhere((v) => v.name == name, orElse: () => fallback);

  factory Settings.fromJson(Map<String, dynamic> j) {
    final d = Settings();
    T g<T>(String k, T fallback) {
      final v = j[k];
      if (v is T) return v;
      if (fallback is double && v is num) return v.toDouble() as T;
      if (fallback is int && v is num) return v.toInt() as T;
      return fallback;
    }

    return Settings(
      theme: _enum(ThemePref.values, j['theme'], d.theme),
      fontScale: g('fontScale', d.fontScale).clamp(0.8, 1.8).toDouble(),
      highContrast: g('highContrast', d.highContrast),
      weighting: _enum(Weighting.values, j['weighting'], d.weighting),
      noRepeat: g('noRepeat', d.noRepeat),
      excludeDone: g('excludeDone', d.excludeDone),
      sameSeriesReroll: g('sameSeriesReroll', d.sameSeriesReroll),
      favoritesOnly: g('favoritesOnly', d.favoritesOnly),
      pickCount: g('pickCount', d.pickCount).clamp(1, 20).toInt(),
      engine: _enum(AiEngine.values, j['engine'], d.engine),
      geminiModel: g('geminiModel', d.geminiModel),
      geminiGoogleSearch: g('geminiGoogleSearch', d.geminiGoogleSearch),
      ollamaUrl: g('ollamaUrl', d.ollamaUrl),
      ollamaModel: g('ollamaModel', d.ollamaModel),
      searchBackend: _enum(SearchBackend.values, j['searchBackend'], d.searchBackend),
      searxngUrl: g('searxngUrl', d.searxngUrl),
      maxSearches: g('maxSearches', d.maxSearches).clamp(1, 40).toInt(),
      maxPagesToRead: g('maxPagesToRead', d.maxPagesToRead).clamp(1, 30).toInt(),
      maxRequestsPerRun: g('maxRequestsPerRun', d.maxRequestsPerRun).clamp(1, 100).toInt(),
      maxTokensPerRun: g('maxTokensPerRun', d.maxTokensPerRun).clamp(10000, 5000000).toInt(),
      resultCount: g('resultCount', d.resultCount).clamp(1, 50).toInt(),
      strict: g('strict', d.strict),
      rawOnly: g('rawOnly', d.rawOnly),
      strictQuoteCheck: g('strictQuoteCheck', d.strictQuoteCheck),
      verifySources: g('verifySources', d.verifySources),
      useMetadataCheck: g('useMetadataCheck', d.useMetadataCheck),
      languages: (j['languages'] is List ? j['languages'] as List : const []).map((e) => '$e').toList(),
      sendListToAi: g('sendListToAi', d.sendListToAi),
      browserSearch: g('browserSearch', d.browserSearch),
      browserBlockImages: g('browserBlockImages', d.browserBlockImages),
      clipboardWatcher: g('clipboardWatcher', d.clipboardWatcher),
      dailyPick: g('dailyPick', d.dailyPick),
      firstRunDone: g('firstRunDone', d.firstRunDone),
      lastTab: g('lastTab', d.lastTab),
    );
  }
}
