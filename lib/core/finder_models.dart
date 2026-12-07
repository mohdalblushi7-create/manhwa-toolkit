/// Finder result schema, JSON extraction/repair/validation and the local
/// post-filter that enforces the exclusion list.
library;

import 'dart:convert';

import 'exclusion.dart';
import 'parser.dart';
import 'text_utils.dart';

enum Confidence { high, medium, low }

enum Verification { verified, partly, unverified, notChecked }

String verificationLabel(Verification v) => switch (v) {
      Verification.verified => 'Verified',
      Verification.partly => 'Partly verified',
      Verification.unverified => 'Unverified',
      Verification.notChecked => 'Not checked',
    };

/// One chapter-level match.
class FinderResult {
  final String title;
  final List<String> altTitles;
  final String chapter;
  final String numberingNote;
  final String sceneSummary;
  final String themeMatched;
  final String? sourceUrl;
  final String sourceLanguage;
  final Confidence confidence;
  final String evidenceQuote;
  Verification verification;
  String verificationNote;

  FinderResult({
    required this.title,
    this.altTitles = const [],
    required this.chapter,
    this.numberingNote = '',
    this.sceneSummary = '',
    this.themeMatched = '',
    this.sourceUrl,
    this.sourceLanguage = '',
    this.confidence = Confidence.low,
    this.evidenceQuote = '',
    this.verification = Verification.notChecked,
    this.verificationNote = '',
  });

  /// Identity used for dedupe, "seen" and "not interested".
  String get key {
    final ref = parseChapterRef(chapter);
    return '${titleKey(title)}|${ref?.key ?? normalizeForSearch(chapter)}';
  }

  String get seriesKey => titleKey(title);

  Map<String, dynamic> toJson() => {
        'title': title,
        'alt_titles': altTitles,
        'chapter': chapter,
        'numbering_note': numberingNote,
        'scene_summary': sceneSummary,
        'theme_matched': themeMatched,
        'source_url': sourceUrl,
        'source_language': sourceLanguage,
        'confidence': confidence.name,
        'evidence_quote_short': evidenceQuote,
        'verification': verification.name,
        'verification_note': verificationNote,
      };

  factory FinderResult.fromJson(Map<String, dynamic> j) => FinderResult(
        title: j['title'] as String,
        altTitles: ((j['alt_titles'] as List?) ?? const []).map((e) => '$e').toList(),
        chapter: '${j['chapter']}',
        numberingNote: (j['numbering_note'] ?? '') as String,
        sceneSummary: (j['scene_summary'] ?? '') as String,
        themeMatched: (j['theme_matched'] ?? '') as String,
        sourceUrl: j['source_url'] as String?,
        sourceLanguage: (j['source_language'] ?? '') as String,
        confidence: _conf(j['confidence']),
        evidenceQuote: (j['evidence_quote_short'] ?? '') as String,
        verification: Verification.values.firstWhere((v) => v.name == j['verification'],
            orElse: () => Verification.notChecked),
        verificationNote: (j['verification_note'] ?? '') as String,
      );

  String get copyText {
    final b = StringBuffer('$title - chapter $chapter');
    if (sceneSummary.isNotEmpty) b.write('\n$sceneSummary');
    if (sourceUrl != null) b.write('\n$sourceUrl');
    return b.toString();
  }
}

/// A series that fits but whose chapter could not be verified (no number).
class UnconfirmedResult {
  final String title;
  final List<String> altTitles;
  final String whyItFits;
  final String? sourceUrl;
  final String themeMatched;
  const UnconfirmedResult({
    required this.title,
    this.altTitles = const [],
    this.whyItFits = '',
    this.sourceUrl,
    this.themeMatched = '',
  });

  Map<String, dynamic> toJson() => {
        'title': title,
        'alt_titles': altTitles,
        'why_it_fits': whyItFits,
        'source_url': sourceUrl,
        'theme_matched': themeMatched,
      };

  factory UnconfirmedResult.fromJson(Map<String, dynamic> j) => UnconfirmedResult(
        title: j['title'] as String,
        altTitles: ((j['alt_titles'] as List?) ?? const []).map((e) => '$e').toList(),
        whyItFits: (j['why_it_fits'] ?? '') as String,
        sourceUrl: j['source_url'] as String?,
        themeMatched: (j['theme_matched'] ?? '') as String,
      );
}

Confidence _conf(Object? v) {
  final s = '$v'.toLowerCase().trim();
  return Confidence.values.firstWhere((c) => c.name == s, orElse: () => Confidence.low);
}

/// The parsed AI answer.
class FinderAnswer {
  final String? inferredTheme;
  final List<FinderResult> results;
  final List<UnconfirmedResult> unconfirmed;
  final List<String> warnings;
  const FinderAnswer({
    this.inferredTheme,
    this.results = const [],
    this.unconfirmed = const [],
    this.warnings = const [],
  });
}

/// The JSON schema the AI must follow (also pasted into prompts).
const String kResultSchemaText = '''
{
  "inferred_theme": "string or null (only when asked to infer a theme)",
  "results": [
    {
      "title": "official or most common title (string, required)",
      "alt_titles": ["other names: original Korean/Japanese/Chinese title, English, romanized"],
      "chapter": "chapter number as printed by the source, e.g. \\"45\\" or \\"S2 12\\" (required)",
      "numbering_note": "numbering differences between sites (raw vs translated, seasons), or empty",
      "scene_summary": "one short, non-graphic sentence of what happens",
      "theme_matched": "which theme line this matches",
      "source_url": "https URL of the page that states the chapter (required)",
      "source_language": "language of the source, e.g. ko, ja, zh, en",
      "confidence": "high | medium | low",
      "evidence_quote_short": "a short phrase copied EXACTLY from the source page (max 25 words)"
    }
  ],
  "unconfirmed": [
    {
      "title": "string",
      "alt_titles": ["..."],
      "why_it_fits": "short reason; NO chapter number",
      "source_url": "https URL or null",
      "theme_matched": "string"
    }
  ]
}''';

class JsonExtractError implements Exception {
  final String message;
  JsonExtractError(this.message);
  @override
  String toString() => message;
}

/// Pulls the first JSON object out of model text: strips ``` fences,
/// finds the balanced {...}, and repairs common mistakes (smart quotes,
/// trailing commas, // comments, truncated output).
Map<String, dynamic> extractJsonObject(String text) {
  var t = text.trim();
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```', caseSensitive: false).firstMatch(t);
  if (fence != null) t = fence.group(1)!.trim();
  final start = t.indexOf('{');
  if (start < 0) throw JsonExtractError('no JSON object found');
  var depth = 0;
  var inStr = false;
  var esc = false;
  var end = -1;
  for (var i = start; i < t.length; i++) {
    final c = t[i];
    if (inStr) {
      if (esc) {
        esc = false;
      } else if (c == r'\') {
        esc = true;
      } else if (c == '"') {
        inStr = false;
      }
      continue;
    }
    if (c == '"') {
      inStr = true;
    } else if (c == '{') {
      depth++;
    } else if (c == '}') {
      depth--;
      if (depth == 0) {
        end = i;
        break;
      }
    }
  }
  var candidate = end > 0 ? t.substring(start, end + 1) : t.substring(start);
  Object? decoded;
  try {
    decoded = jsonDecode(candidate);
  } catch (_) {
    candidate = candidate
        .replaceAll(RegExp('[“”]'), '"')
        .replaceAll(RegExp(r'^\s*//.*$', multiLine: true), '')
        .replaceAllMapped(RegExp(r',\s*([}\]])'), (m) => m[1]!);
    if (end < 0) {
      // Truncated output: cut back to the last complete object and close
      // the remaining open brackets.
      var cut = candidate;
      for (var attempt = 0; attempt < 30; attempt++) {
        final closed = _closeBrackets(cut);
        try {
          decoded = jsonDecode(closed);
          break;
        } catch (_) {
          final lastBrace = cut.lastIndexOf('}', cut.length - 2);
          if (lastBrace <= 0) break;
          cut = cut.substring(0, lastBrace + 1);
        }
      }
      if (decoded != null) {
        if (decoded is! Map) throw JsonExtractError('top-level JSON is not an object');
        return decoded.cast<String, dynamic>();
      }
    }
    try {
      decoded = jsonDecode(candidate);
    } catch (e) {
      throw JsonExtractError('invalid JSON: $e');
    }
  }
  if (decoded is! Map) throw JsonExtractError('top-level JSON is not an object');
  return decoded.cast<String, dynamic>();
}

/// Appends the closing brackets/quotes needed to make [s] balanced.
String _closeBrackets(String s) {
  final opens = <String>[];
  var inStr = false, esc = false;
  for (final c in s.split('')) {
    if (inStr) {
      if (esc) {
        esc = false;
      } else if (c == r'\') {
        esc = true;
      } else if (c == '"') {
        inStr = false;
      }
      continue;
    }
    if (c == '"') inStr = true;
    if (c == '{' || c == '[') opens.add(c);
    if ((c == '}' || c == ']') && opens.isNotEmpty) opens.removeLast();
  }
  var out = s;
  if (inStr) out += '"';
  out = out.replaceFirst(RegExp(r',\s*$'), '');
  for (final o in opens.reversed) {
    out += o == '{' ? '}' : ']';
  }
  return out;
}

String _str(Object? v, {int max = 600}) {
  if (v == null) return '';
  var s = collapseWs('$v');
  if (s.length > max) s = '${s.substring(0, max)}...';
  return s;
}

String? _url(Object? v) {
  final s = _str(v, max: 2000);
  final u = Uri.tryParse(s);
  if (u == null || !(u.isScheme('http') || u.isScheme('https')) || u.host.isEmpty) return null;
  return s;
}

List<String> _strList(Object? v) => (v is List)
    ? v.map((e) => _str(e, max: 200)).where((e) => e.isNotEmpty).toList()
    : <String>[];

/// Validates the decoded JSON against the schema. Bad items are dropped or
/// moved to "unconfirmed" (never given an invented chapter). Throws
/// [JsonExtractError] if the shape is unusable so the caller can retry.
FinderAnswer validateAnswer(Map<String, dynamic> j) {
  final warnings = <String>[];
  final rawResults = j['results'];
  final rawUnconf = j['unconfirmed'];
  if (rawResults != null && rawResults is! List) {
    throw JsonExtractError('"results" must be a list');
  }
  if (rawResults == null && rawUnconf == null && j['inferred_theme'] == null) {
    throw JsonExtractError('missing "results"');
  }
  final results = <FinderResult>[];
  final unconfirmed = <UnconfirmedResult>[];
  for (final r in (rawResults as List?) ?? const []) {
    if (r is! Map) {
      warnings.add('skipped a result that was not an object');
      continue;
    }
    final title = _str(r['title'], max: 200);
    if (title.isEmpty) {
      warnings.add('skipped a result with no title');
      continue;
    }
    final alts = _strList(r['alt_titles']);
    final chapter = _str(r['chapter'], max: 40);
    final url = _url(r['source_url']);
    final ref = parseChapterRef(chapter);
    if (chapter.isEmpty || ref == null) {
      unconfirmed.add(UnconfirmedResult(
        title: title,
        altTitles: alts,
        whyItFits: _str(r['scene_summary']),
        sourceUrl: url,
        themeMatched: _str(r['theme_matched'], max: 300),
      ));
      warnings.add('"$title": chapter "$chapter" is not a usable number - moved to unconfirmed');
      continue;
    }
    results.add(FinderResult(
      title: title,
      altTitles: alts,
      chapter: chapter,
      numberingNote: _str(r['numbering_note'], max: 300),
      sceneSummary: _str(r['scene_summary'], max: 400),
      themeMatched: _str(r['theme_matched'], max: 300),
      sourceUrl: url,
      sourceLanguage: _str(r['source_language'], max: 20),
      confidence: _conf(r['confidence']),
      evidenceQuote: _str(r['evidence_quote_short'], max: 300),
    ));
    if (url == null) warnings.add('"$title" ch $chapter has no valid source URL');
  }
  for (final u in (rawUnconf is List) ? rawUnconf : const []) {
    if (u is! Map) continue;
    final title = _str(u['title'], max: 200);
    if (title.isEmpty) continue;
    unconfirmed.add(UnconfirmedResult(
      title: title,
      altTitles: _strList(u['alt_titles']),
      whyItFits: _str(u['why_it_fits'] ?? u['scene_summary']),
      sourceUrl: _url(u['source_url']),
      themeMatched: _str(u['theme_matched'], max: 300),
    ));
  }
  final theme = _str(j['inferred_theme'], max: 1000);
  return FinderAnswer(
    inferredTheme: theme.isEmpty || theme == 'null' ? null : theme,
    results: results,
    unconfirmed: unconfirmed,
    warnings: warnings,
  );
}

/// Convenience: text -> validated answer.
FinderAnswer parseAnswer(String modelText) => validateAnswer(extractJsonObject(modelText));

/// Outcome of the local post-filter.
class PostFilterReport {
  final List<FinderResult> kept;
  final List<UnconfirmedResult> unconfirmed;
  final List<(FinderResult, String)> removed; // result + reason
  const PostFilterReport(this.kept, this.unconfirmed, this.removed);

  int get removedOnList => removed.where((r) => r.$2.startsWith('on your list')).length;
}

/// Drops results that are on the list, dismissed, already shown, or
/// duplicates (including ones that differ only by punctuation/case).
PostFilterReport postFilter(
  List<FinderResult> results,
  List<UnconfirmedResult> unconfirmed,
  ExclusionIndex index, {
  Set<String> dismissed = const {},
  Set<String> alreadyShown = const {},
  Set<String> dismissedSeries = const {},
}) {
  final kept = <FinderResult>[];
  final removed = <(FinderResult, String)>[];
  final seen = <String>{};
  for (final r in results) {
    final names = [r.title, ...r.altTitles];
    final look = index.lookup(names, r.chapter);
    if (look.chapterInList) {
      removed.add((r, 'on your list (${look.series!.title} ${look.coveringEntry!.display})'));
      continue;
    }
    final k = r.key;
    if (dismissed.contains(k) || dismissedSeries.contains(r.seriesKey)) {
      removed.add((r, 'you marked it not interested'));
      continue;
    }
    if (alreadyShown.contains(k)) {
      removed.add((r, 'already shown in an earlier run'));
      continue;
    }
    final dedupeKey =
        look.series != null ? '${look.series!.key}|${parseChapterRef(r.chapter)?.key}' : k;
    if (!seen.add(dedupeKey)) {
      removed.add((r, 'duplicate'));
      continue;
    }
    kept.add(r);
  }
  final seenU = <String>{};
  final keptU = <UnconfirmedResult>[];
  for (final u in unconfirmed) {
    final k = titleKey(u.title);
    if (dismissedSeries.contains(k)) continue;
    if (kept.any((r) => r.seriesKey == k)) continue; // already has a confirmed chapter
    if (seenU.add(k)) keptU.add(u);
  }
  return PostFilterReport(kept, keptU, removed);
}
