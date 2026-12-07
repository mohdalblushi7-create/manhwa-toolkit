/// The hard exclusion table: "is (title, chapter) already on my list?".
///
/// The app - not the AI - is the final authority. Every AI result is checked
/// here in code before it is shown.
library;

import 'models.dart';
import 'parser.dart';
import 'text_utils.dart';

/// Alias map: alternative title (display text) -> canonical series title.
class AliasMap {
  final Map<String, String> aliasToTitle;
  const AliasMap([this.aliasToTitle = const {}]);

  Map<String, dynamic> toJson() => aliasToTitle;
  factory AliasMap.fromJson(Map<String, dynamic> j) => AliasMap(j.cast<String, String>());

  AliasMap withAlias(String alias, String canonicalTitle) {
    if (titleKey(alias) == titleKey(canonicalTitle) || titleKey(alias).isEmpty) return this;
    return AliasMap({...aliasToTitle, alias: canonicalTitle});
  }

  AliasMap without(String alias) => AliasMap({...aliasToTitle}..remove(alias));
}

class LookupResult {
  final Manhwa? series; // matched series, if any
  final String? matchedVia; // which name matched
  final ChapterEntry? coveringEntry; // entry that contains the chapter
  final bool chapterUnparsed;
  const LookupResult({this.series, this.matchedVia, this.coveringEntry, this.chapterUnparsed = false});

  bool get seriesInList => series != null;
  bool get chapterInList => coveringEntry != null;

  String describe(String chapterText) {
    if (series == null) return 'Not in your list.';
    final via = (matchedVia != null && titleKey(matchedVia!) != series!.key)
        ? ' (matched as "$matchedVia")'
        : '';
    if (chapterText.trim().isEmpty) {
      return '"${series!.title}"$via is in your list with ${series!.entries.length} entries.';
    }
    if (chapterUnparsed) {
      return '"${series!.title}"$via is in your list, but "$chapterText" is not a chapter I can read.';
    }
    if (coveringEntry != null) {
      final inside = coveringEntry!.kind == EntryKind.range ? ' (inside ${coveringEntry!.display})' : '';
      return 'Yes - "${series!.title}" chapter $chapterText is in your list$inside$via.';
    }
    return 'No - "${series!.title}"$via is in your list, but chapter $chapterText is not.';
  }
}

class ExclusionIndex {
  final Map<String, Manhwa> _strict = {};
  final Map<String, Manhwa> _loose = {};

  ExclusionIndex(List<Manhwa> list, {AliasMap aliases = const AliasMap()}) {
    void add(String name, Manhwa m) {
      final k = titleKey(name);
      if (k.isEmpty) return;
      _strict.putIfAbsent(k, () => m);
      final lk = looseTitleKey(name);
      // Only use loose keys that are reasonably long to avoid collisions.
      if (lk.length >= 5) _loose.putIfAbsent(lk, () => m);
    }

    final byTitleKey = {for (final m in list) m.key: m};
    for (final m in list) {
      add(m.title, m);
      for (final a in m.aliases) {
        add(a, m);
      }
    }
    for (final e in aliases.aliasToTitle.entries) {
      final m = byTitleKey[titleKey(e.value)];
      if (m != null) add(e.key, m);
    }
  }

  /// Finds the series for any of [names] (title + alt titles).
  (Manhwa, String)? findSeries(Iterable<String> names) {
    for (final n in names) {
      final m = _strict[titleKey(n)];
      if (m != null) return (m, n);
    }
    for (final n in names) {
      final lk = looseTitleKey(n);
      if (lk.length < 5) continue;
      final m = _loose[lk];
      if (m != null) return (m, n);
    }
    return null;
  }

  /// Full lookup used by the "Is this in my list?" box and the post-filter.
  LookupResult lookup(Iterable<String> names, String chapterText) {
    final hit = findSeries(names);
    if (hit == null) return const LookupResult();
    final (m, via) = hit;
    if (chapterText.trim().isEmpty) return LookupResult(series: m, matchedVia: via);
    final ref = parseChapterRef(chapterText);
    if (ref == null) return LookupResult(series: m, matchedVia: via, chapterUnparsed: true);
    for (final e in m.entries) {
      if (ref.kind == EntryKind.label) {
        if (e.kind == EntryKind.label && e.label == ref.label) {
          return LookupResult(series: m, matchedVia: via, coveringEntry: e);
        }
        continue;
      }
      if (e.overlaps(ref.start!, ref.end!)) {
        return LookupResult(series: m, matchedVia: via, coveringEntry: e);
      }
    }
    return LookupResult(series: m, matchedVia: via);
  }

  /// True when (title/alt titles, chapter) is on the list.
  bool isExcluded(Iterable<String> names, String chapterText) =>
      lookup(names, chapterText).chapterInList;
}

/// Groups list series that look like the same work under two names
/// (same loose key, or one alias equals another title).
List<List<Manhwa>> findDuplicateSeries(List<Manhwa> list, {AliasMap aliases = const AliasMap()}) {
  final groups = <String, List<Manhwa>>{};
  for (final m in list) {
    final k = looseTitleKey(m.title);
    if (k.length < 4) continue;
    groups.putIfAbsent(k, () => []).add(m);
  }
  final out = groups.values.where((g) => g.length > 1).toList();
  final byKey = {for (final m in list) m.key: m};
  for (final e in aliases.aliasToTitle.entries) {
    final a = byKey[titleKey(e.key)];
    final b = byKey[titleKey(e.value)];
    if (a != null && b != null && !identical(a, b)) out.add([a, b]);
  }
  for (final m in list) {
    for (final al in m.aliases) {
      final other = byKey[titleKey(al)];
      if (other != null && !identical(other, m)) out.add([m, other]);
    }
  }
  return out;
}

/// Compresses the list for an AI prompt: merges consecutive whole numbers
/// into ranges and drops notes. Returns lines "Title: 1-5, 7, s2".
List<String> compressForPrompt(List<Manhwa> list) {
  final lines = <String>[];
  for (final m in list) {
    final nums = <int>{};
    final others = <String>[];
    for (final e in m.entries) {
      if (e.kind == EntryKind.label) {
        others.add(e.display);
      } else if (e.kind == EntryKind.range && e.size <= 5000 &&
          e.start == e.start!.roundToDouble() && e.end == e.end!.roundToDouble()) {
        for (var i = e.start!.toInt(); i <= e.end!.toInt(); i++) {
          nums.add(i);
        }
      } else if (e.kind == EntryKind.single && e.start == e.start!.roundToDouble()) {
        nums.add(e.start!.toInt());
      } else {
        others.add(e.display);
      }
    }
    final sorted = nums.toList()..sort();
    final parts = <String>[];
    var i = 0;
    while (i < sorted.length) {
      var j = i;
      while (j + 1 < sorted.length && sorted[j + 1] == sorted[j] + 1) {
        j++;
      }
      parts.add(i == j ? '${sorted[i]}' : '${sorted[i]}-${sorted[j]}');
      i = j + 1;
    }
    parts.addAll(others);
    lines.add('${m.title}: ${parts.join(', ')}');
  }
  return lines;
}

/// Builds the exclusion text for a prompt within [maxChars]:
/// full compressed list -> titles only -> truncated titles. Returns the text
/// and the mode actually used.
(String, String) exclusionTextForPrompt(List<Manhwa> list, int maxChars) {
  final full = compressForPrompt(list).join('\n');
  if (full.length <= maxChars) return (full, 'full');
  final titles = list.map((m) => m.title).join('\n');
  if (titles.length <= maxChars) return (titles, 'titles');
  final b = StringBuffer();
  for (final m in list) {
    if (b.length + m.title.length + 1 > maxChars) break;
    b.writeln(m.title);
  }
  return (b.toString().trimRight(), 'truncated');
}
