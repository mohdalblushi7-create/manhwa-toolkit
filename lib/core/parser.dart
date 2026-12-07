/// Robust parser for the user's list format:
///
///     Title: entry, entry, entry
///     mook-hyang dark lady: 16, 17, 22-25, 55 (gold), 60-62 (final arc)
///
/// Rules (see README for the full list):
/// * the title is everything before the LAST colon outside parentheses;
/// * entries are split on commas outside parentheses;
/// * an entry is a number, a decimal, a range or a side-story label, with any
///   number of `(notes)`; notes become lower-cased tags (split on commas);
/// * messy input (full-width punctuation, en/em dashes, CRLF, blank lines,
///   duplicates) is normalized; unusable lines are reported, never fatal.
library;

import 'models.dart';
import 'text_utils.dart';

/// Words accepted as chapter labels even without a digit.
const Set<String> _labelWords = {
  'prologue', 'epilogue', 'afterword', 'extra', 'extras', 'special',
  'specials', 'side story', 'side', 'bonus', 'oneshot', 'one shot',
  'one-shot', 'pilot', 'finale', 'notice', 'q&a', 'qna', 'interlude',
  'teaser', 'preview',
};

final RegExp _rangeRe = RegExp(r'^(\d+(?:\.\d+)?)\s*-\s*(\d+(?:\.\d+)?)$');
final RegExp _numRe = RegExp(r'^\d+(?:\.\d+)?$');
final RegExp _prefixRe = RegExp(
  r'^(?:chapters?|chap|ch|episodes?|ep|eps|#|no|cap[ií]tulo|cap|chapitre|kapitel|glava|глава|bab|chuong|chương|ตอนที่|ตอน)\s*\.?\s*(?=\d)',
  caseSensitive: false,
  unicode: true,
);
final RegExp _cjkWrapRe = RegExp(r'^第?\s*(\d+(?:\.\d+)?(?:\s*-\s*\d+(?:\.\d+)?)?)\s*(?:화|話|话|回|章|集|편)?$');
final RegExp _dashes = RegExp('[‐-―−~〜～]');

/// Result of reading a bare chapter reference (no notes).
class ChapterRef {
  final EntryKind kind;
  final double? start;
  final double? end;
  final String? label;
  final String display;
  final bool wasReversed;

  const ChapterRef(this.kind, this.display,
      {this.start, this.end, this.label, this.wasReversed = false});

  String get key {
    switch (kind) {
      case EntryKind.single:
        return 'n:${fmtNum(start!)}';
      case EntryKind.range:
        return 'r:${fmtNum(start!)}-${fmtNum(end!)}';
      case EntryKind.label:
        return 'l:$label';
    }
  }
}

/// Parses a chapter reference such as "16", "22-25", "25-22", "12.5",
/// "Ch. 45", "45화", "第45話", "S2", "Extra 3". Returns null when the text is
/// not a usable reference.
ChapterRef? parseChapterRef(String input) {
  var core = collapseWs(foldWidth(input)).replaceAll(_dashes, '-');
  if (core.isEmpty) return null;
  // Strip trailing punctuation like "16." or "16;"
  core = core.replaceFirst(RegExp(r'[.;:]+$'), '').trim();
  core = core.replaceFirst(_prefixRe, '').trim();
  final cjk = _cjkWrapRe.firstMatch(core);
  if (cjk != null) core = cjk.group(1)!.trim();

  final r = _rangeRe.firstMatch(core);
  if (r != null) {
    var a = double.parse(r.group(1)!);
    var b = double.parse(r.group(2)!);
    var reversed = false;
    if (a > b) {
      final t = a;
      a = b;
      b = t;
      reversed = true;
    }
    if (a == b) {
      return ChapterRef(EntryKind.single, fmtNum(a), start: a, end: a, wasReversed: reversed);
    }
    return ChapterRef(EntryKind.range, '${fmtNum(a)}-${fmtNum(b)}',
        start: a, end: b, wasReversed: reversed);
  }
  if (_numRe.hasMatch(core)) {
    final n = double.parse(core);
    return ChapterRef(EntryKind.single, fmtNum(n), start: n, end: n);
  }
  // Label: must contain a letter, and either a digit or a known label word.
  final lower = core.toLowerCase();
  final hasLetter = RegExp(r'\p{L}', unicode: true).hasMatch(core);
  final hasDigit = RegExp(r'\d').hasMatch(core);
  final known = _labelWords.any((w) => lower == w || lower.startsWith('$w ') || lower.startsWith(w));
  if (hasLetter && (hasDigit || known) && core.length <= 40) {
    // normalize "S 2" -> "s2", "Extra   3" -> "extra 3"
    var label = lower.replaceAll(RegExp(r'\s+'), ' ');
    label = label.replaceAllMapped(RegExp(r'^([a-z])\s+(\d)'), (m) => '${m[1]}${m[2]}');
    return ChapterRef(EntryKind.label, core, label: label);
  }
  return null;
}

/// Splits [s] on any char in [seps] that is outside parentheses.
List<String> _splitTopLevel(String s, Set<String> seps) {
  final out = <String>[];
  final cur = StringBuffer();
  var depth = 0;
  for (final r in s.runes) {
    final ch = String.fromCharCode(r);
    if (ch == '(') depth++;
    if (ch == ')' && depth > 0) depth--;
    if (depth == 0 && seps.contains(ch)) {
      out.add(cur.toString());
      cur.clear();
    } else {
      cur.write(ch);
    }
  }
  out.add(cur.toString());
  return out;
}

/// Index of the last ':' outside parentheses, or -1.
int _lastTopLevelColon(String s) {
  var depth = 0;
  var idx = -1;
  for (var i = 0; i < s.length; i++) {
    final ch = s[i];
    if (ch == '(') depth++;
    if (ch == ')' && depth > 0) depth--;
    if (ch == ':' && depth == 0) idx = i;
  }
  return idx;
}

class _EntryParse {
  final ChapterEntry? entry;
  final String? error;
  final String? warning;
  const _EntryParse({this.entry, this.error, this.warning});
}

/// Parses one entry such as `55 (gold)` or `60-62 (final arc) (re-read)`.
_EntryParse _parseEntry(String raw) {
  final text = raw.trim();
  final core = StringBuffer();
  final notes = <String>[];
  var depth = 0;
  final note = StringBuffer();
  String? warning;
  for (final r in text.runes) {
    final ch = String.fromCharCode(r);
    if (ch == '(') {
      if (depth > 0) note.write(ch);
      depth++;
      continue;
    }
    if (ch == ')') {
      if (depth == 0) {
        warning = 'stray ")" ignored';
        continue;
      }
      depth--;
      if (depth == 0) {
        final n = collapseWs(note.toString());
        if (n.isNotEmpty) notes.add(n);
        note.clear();
      } else {
        note.write(ch);
      }
      continue;
    }
    if (depth > 0) {
      note.write(ch);
    } else {
      core.write(ch);
    }
  }
  if (depth > 0) {
    final n = collapseWs(note.toString());
    if (n.isNotEmpty) notes.add(n);
    warning = 'unclosed "(" - treated the rest as a note';
  }
  final ref = parseChapterRef(core.toString());
  if (ref == null) {
    final c = core.toString().trim();
    return _EntryParse(error: c.isEmpty ? 'entry has notes but no chapter' : 'not a chapter: "$c"');
  }
  final tags = <String>{};
  for (final n in notes) {
    for (final t in n.split(',')) {
      final tag = collapseWs(t).toLowerCase();
      if (tag.isNotEmpty) tags.add(tag);
    }
  }
  if (ref.wasReversed) {
    warning = 'reversed range "${core.toString().trim()}" read as ${ref.display}';
  }
  return _EntryParse(
    entry: ChapterEntry(
      display: ref.display,
      kind: ref.kind,
      start: ref.start,
      end: ref.end,
      label: ref.label,
      notes: notes,
      tags: tags,
    ),
    warning: warning,
  );
}

/// Parses the whole list. Never throws on bad input.
ParseResult parseList(String input) {
  final text = foldWidth(input.replaceAll('\r\n', '\n').replaceAll('\r', '\n'))
      .replaceAll('﻿', '') // BOM
      .replaceAll('（', '(')
      .replaceAll('）', ')');
  final lines = text.split('\n');
  final problems = <ParseProblem>[];
  final byKey = <String, int>{};
  final titles = <String>[];
  final entryLists = <List<ChapterEntry>>[];

  for (var i = 0; i < lines.length; i++) {
    final lineNo = i + 1;
    final line = lines[i].trim();
    if (line.isEmpty) continue;
    if (line.startsWith('//')) continue; // comment
    final colon = _lastTopLevelColon(line);
    if (colon < 0) {
      problems.add(ParseProblem(lineNo, line, 'no colon - expected "Title: chapters"'));
      continue;
    }
    final title = collapseWs(line.substring(0, colon));
    final rest = line.substring(colon + 1).trim();
    if (title.isEmpty) {
      problems.add(ParseProblem(lineNo, line, 'missing title before the colon'));
      continue;
    }
    if (rest.isEmpty) {
      problems.add(ParseProblem(lineNo, line, 'no chapters after the colon'));
      continue;
    }
    final parts = _splitTopLevel(rest, {',', ';'});
    final entries = <ChapterEntry>[];
    for (final p in parts) {
      if (p.trim().isEmpty) continue;
      final r = _parseEntry(p);
      if (r.error != null) {
        problems.add(ParseProblem(lineNo, line, r.error!, fatal: false));
        continue;
      }
      if (r.warning != null) {
        problems.add(ParseProblem(lineNo, line, r.warning!, fatal: false));
      }
      entries.add(r.entry!);
    }
    if (entries.isEmpty) {
      problems.add(ParseProblem(lineNo, line, 'no usable chapters on this line'));
      continue;
    }
    final key = titleKey(title);
    if (key.isEmpty) {
      problems.add(ParseProblem(lineNo, line, 'title has no letters or digits'));
      continue;
    }
    final existing = byKey[key];
    if (existing != null) {
      entryLists[existing].addAll(entries);
      problems.add(ParseProblem(lineNo, line,
          'duplicate title merged into "${titles[existing]}"', fatal: false));
    } else {
      byKey[key] = titles.length;
      titles.add(title);
      entryLists.add(entries);
    }
  }

  final manhwas = <Manhwa>[];
  for (var i = 0; i < titles.length; i++) {
    manhwas.add(Manhwa(title: titles[i], entries: dedupeEntries(entryLists[i])));
  }
  return ParseResult(manhwas, problems);
}

/// Removes duplicate chapter references, merging their notes and tags.
/// Keeps first-seen order.
List<ChapterEntry> dedupeEntries(List<ChapterEntry> entries) {
  final order = <String>[];
  final map = <String, ChapterEntry>{};
  for (final e in entries) {
    final prev = map[e.key];
    if (prev == null) {
      map[e.key] = e;
      order.add(e.key);
    } else {
      final notes = [...prev.notes];
      for (final n in e.notes) {
        if (!notes.contains(n)) notes.add(n);
      }
      map[e.key] = prev.copyWith(notes: notes, tags: {...prev.tags, ...e.tags});
    }
  }
  return [for (final k in order) map[k]!];
}

/// Merges [incoming] into [base] (same-title series combine; entries dedupe).
List<Manhwa> mergeLists(List<Manhwa> base, List<Manhwa> incoming) {
  final out = [...base];
  final idx = <String, int>{for (var i = 0; i < out.length; i++) out[i].key: i};
  for (final m in incoming) {
    final i = idx[m.key];
    if (i == null) {
      idx[m.key] = out.length;
      out.add(m);
    } else {
      final cur = out[i];
      out[i] = cur.copyWith(
        entries: dedupeEntries([...cur.entries, ...m.entries]),
        aliases: {...cur.aliases, ...m.aliases}.toList(),
        favorite: cur.favorite || m.favorite,
      );
    }
  }
  return out;
}

/// Serializes a list back to the text format (round-trips through [parseList]).
String listToText(List<Manhwa> list) => list.map((m) => m.toLine()).join('\n');
