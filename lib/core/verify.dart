/// Checks a fetched page against a claimed result, and extracts readable
/// text from HTML (a small "readability"-style cleaner).
library;

import 'dart:math';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import 'finder_models.dart';
import 'models.dart';
import 'parser.dart';
import 'text_utils.dart';

/// Extracts title + readable text from an HTML document. Scripts, styles,
/// navigation, forms and images are removed; images are never fetched.
(String title, String text) htmlToText(String html) {
  final doc = html_parser.parse(html);
  final title = collapseWs(doc.querySelector('title')?.text ?? '');
  for (final sel in [
    'script', 'style', 'noscript', 'svg', 'img', 'picture', 'video', 'audio',
    'iframe', 'form', 'nav', 'footer', 'header', 'aside', 'button', 'select',
    'template',
  ]) {
    for (final e in doc.querySelectorAll(sel)) {
      e.remove();
    }
  }
  dom.Element? root = doc.querySelector('article') ??
      doc.querySelector('main') ??
      doc.querySelector('#mw-content-text') ??
      doc.querySelector('#content') ??
      doc.body;
  // If the chosen root is tiny, fall back to body.
  if (root != null && root.text.trim().length < 400 && doc.body != null) root = doc.body;
  final b = StringBuffer();
  const blocks = {
    'p', 'div', 'br', 'li', 'tr', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
    'section', 'article', 'blockquote', 'pre', 'dd', 'dt', 'table', 'ul', 'ol',
  };
  void walk(dom.Node n) {
    if (n is dom.Text) {
      b.write(n.text);
      return;
    }
    if (n is dom.Element) {
      final isBlock = blocks.contains(n.localName);
      if (isBlock) b.write('\n');
      for (final c in n.nodes) {
        walk(c);
      }
      if (n.localName == 'td' || n.localName == 'th') b.write(' | ');
      if (isBlock) b.write('\n');
    }
  }

  if (root != null) walk(root);
  final lines = b
      .toString()
      .split('\n')
      .map((l) => l.replaceAll(RegExp('[ \t ]+'), ' ').trim())
      .where((l) => l.isNotEmpty)
      .toList();
  return (title, lines.join('\n'));
}

/// Words in many languages that introduce a chapter number.
const List<String> _chapterWords = [
  'chapter', 'chapters', 'ch', 'chap', 'episode', 'ep', 'eps', '#',
  'capitulo', 'cap', 'chapitre', 'kapitel', 'глава', 'гл',
  'chuong', 'bab', 'ตอนที่', 'ตอน', 'part', 'no',
];

/// True when [text] mentions chapter [chapter] (e.g. "chapter 45", "45화",
/// "第45話", "ep. 45", "capitulo 45").
bool mentionsChapter(String text, String chapter) {
  final ref = parseChapterRef(chapter);
  final t = normalizeForSearch(text);
  if (ref == null) return t.contains(normalizeForSearch(chapter));
  if (ref.kind == EntryKind.label) return t.contains(ref.label!);
  final nums = <String>{fmtNum(ref.start!)};
  if (ref.kind == EntryKind.range) nums.add(fmtNum(ref.end!));
  final words = _chapterWords.join('|');
  for (final n in nums) {
    final esc = n.replaceAll('.', r'\.');
    final patterns = [
      // "chapter 45", "ch.45", "ep 45", "capitulo 45"
      RegExp('(?:^|[^\\p{L}])(?:$words)\\s*\\.?\\s*$esc(?![\\d.])', unicode: true),
      // "45화", "45話", "45话", "45回", "45章", "45集"
      RegExp('(?<![\\d.])$esc\\s*(?:화|話|话|回|章|集|편)', unicode: true),
      // "第45"
      RegExp('第\\s*$esc(?![\\d.])', unicode: true),
    ];
    if (patterns.any((p) => p.hasMatch(t))) return true;
  }
  return false;
}

/// True when [quote] (or most of it) appears on the page.
bool quoteOnPage(String pageText, String quote) {
  final q = normalizeForSearch(quote).replaceAll(RegExp(r'^[."\s]+|[."\s]+$'), '');
  if (q.length < 4) return false;
  final t = normalizeForSearch(pageText);
  if (t.contains(q)) return true;
  // Allow small differences: 80% of the quote's words within one window.
  final words = q.split(' ').where((w) => w.length > 1).toList();
  if (words.length < 3) {
    // CJK quotes have no spaces: try a 70% prefix/suffix match.
    final cut = (q.length * 0.7).floor();
    return cut >= 4 && (t.contains(q.substring(0, cut)) || t.contains(q.substring(q.length - cut)));
  }
  final first = t.indexOf(words.first);
  final window = first >= 0 ? t.substring(first, min(first + q.length * 3, t.length)) : t;
  final hit = words.where(window.contains).length;
  return hit / words.length >= 0.8;
}

/// Keywords from a theme/scene summary used to check the page is about it.
List<String> keywordsFrom(String text) {
  const stop = {
    'the', 'and', 'with', 'that', 'this', 'from', 'into', 'when', 'where', 'they',
    'their', 'them', 'then', 'than', 'have', 'has', 'had', 'was', 'were', 'for',
    'his', 'her', 'she', 'him', 'are', 'but', 'not', 'who', 'what', 'scene',
    'chapter', 'happens', 'manhwa', 'after', 'before', 'about', 'over', 'very',
  };
  final words = normalizeForSearch(text)
      .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))
      .where((w) => w.length >= 4 && !stop.contains(w))
      .toSet()
      .toList();
  return words.take(12).toList();
}

/// Verdict for one result against the text of its cited page.
(Verification, String) verifyAgainstPage(FinderResult r, String pageText) {
  if (pageText.trim().isEmpty) return (Verification.unverified, 'page had no readable text');
  final names = [r.title, ...r.altTitles];
  final t = normalizeForSearch(pageText);
  final titleHit = names.any((n) {
    final nn = normalizeForSearch(n);
    return nn.length >= 2 && t.contains(nn);
  });
  final chapterHit = mentionsChapter(pageText, r.chapter);
  final quoteHit = r.evidenceQuote.isNotEmpty && quoteOnPage(pageText, r.evidenceQuote);
  final kws = keywordsFrom('${r.sceneSummary} ${r.themeMatched}');
  final kwHits = kws.where(t.contains).length;
  final parts = <String>[
    titleHit ? 'title found' : 'title not found',
    chapterHit ? 'chapter ${r.chapter} found' : 'chapter number not found',
    if (r.evidenceQuote.isNotEmpty) quoteHit ? 'quote found' : 'quote not found',
    if (kws.isNotEmpty) '$kwHits/${kws.length} scene words',
  ];
  final note = parts.join(', ');
  if (chapterHit && (quoteHit || (titleHit && kwHits >= 2))) {
    return (Verification.verified, note);
  }
  if (chapterHit || quoteHit || (titleHit && kwHits >= 1)) {
    return (Verification.partly, note);
  }
  return (Verification.unverified, note);
}

/// Picks the passages of [text] most relevant to [keywords] (for sending
/// to the model), up to [maxChars].
String relevantPassages(String text, List<String> keywords, {int maxChars = 6000}) {
  if (text.length <= maxChars) return text;
  final paras = text.split('\n');
  final kws = keywords.map(normalizeForSearch).where((k) => k.isNotEmpty).toList();
  final chapterRe = RegExp(r'(chapter|ch\.?|ep\.?|episode|화|話|话|第)\s*\d|\d+\s*(화|話|话)',
      caseSensitive: false);
  final scored = <(int, int)>[];
  for (var i = 0; i < paras.length; i++) {
    final p = normalizeForSearch(paras[i]);
    var s = 0;
    for (final k in kws) {
      if (p.contains(k)) s += 3;
    }
    if (chapterRe.hasMatch(p)) s += 2;
    if (s > 0) scored.add((i, s));
  }
  scored.sort((a, b) => b.$2.compareTo(a.$2));
  final chosen = <int>{};
  var len = 0;
  for (final (i, _) in scored) {
    for (final j in [i - 1, i, i + 1]) {
      if (j < 0 || j >= paras.length || chosen.contains(j)) continue;
      if (len + paras[j].length > maxChars) break;
      chosen.add(j);
      len += paras[j].length + 1;
    }
    if (len >= maxChars) break;
  }
  if (chosen.isEmpty) return text.substring(0, maxChars);
  final idx = chosen.toList()..sort();
  final out = StringBuffer();
  int? prev;
  for (final i in idx) {
    if (prev != null && i != prev + 1) out.writeln('...');
    out.writeln(paras[i]);
    prev = i;
  }
  return out.toString().trim();
}
