/// Tri-state tag filters, the randomizer and list statistics.
library;

import 'dart:math';

import 'models.dart';

/// Special tag for entries that have no tags.
const String kNothingTag = '(nothing)';

enum TagState { include, exclude }

/// Tri-state tag filter.
///
/// * any included tag -> an entry needs at least one included tag;
/// * any excluded tag present on an entry -> the entry is removed;
/// * untagged entries carry the virtual tag [kNothingTag].
class TagFilter {
  final Map<String, TagState> states;
  const TagFilter([this.states = const {}]);

  bool get isEmpty => states.isEmpty;
  Set<String> get included =>
      {for (final e in states.entries) if (e.value == TagState.include) e.key};
  Set<String> get excluded =>
      {for (final e in states.entries) if (e.value == TagState.exclude) e.key};

  /// Cycles a chip: none -> include -> exclude -> none.
  TagFilter cycle(String tag) {
    final next = Map<String, TagState>.from(states);
    switch (states[tag]) {
      case null:
        next[tag] = TagState.include;
      case TagState.include:
        next[tag] = TagState.exclude;
      case TagState.exclude:
        next.remove(tag);
    }
    return TagFilter(next);
  }

  static Set<String> tagsOf(ChapterEntry e) => e.tags.isEmpty ? const {kNothingTag} : e.tags;

  bool matches(ChapterEntry e) {
    if (states.isEmpty) return true;
    final tags = tagsOf(e);
    final exc = excluded;
    if (tags.any(exc.contains)) return false;
    final inc = included;
    if (inc.isEmpty) return true;
    return tags.any(inc.contains);
  }

  Map<String, String> toJson() =>
      {for (final e in states.entries) e.key: e.value == TagState.include ? 'in' : 'out'};

  factory TagFilter.fromJson(Map<String, dynamic> j) => TagFilter({
        for (final e in j.entries) e.key: e.value == 'in' ? TagState.include : TagState.exclude,
      });
}

/// Counts of each tag (including [kNothingTag]) across all entries.
Map<String, int> tagCounts(List<Manhwa> list) {
  final counts = <String, int>{};
  for (final m in list) {
    for (final e in m.entries) {
      for (final t in TagFilter.tagsOf(e)) {
        counts[t] = (counts[t] ?? 0) + 1;
      }
    }
  }
  return counts;
}

enum Weighting { perManhwa, perChapter }

/// Stable key for a (series, entry) pair used by history/done/skip sets.
String pickKey(Manhwa m, ChapterEntry e) => '${m.key}|${e.key}';

class PickOptions {
  final TagFilter filter;
  final Weighting weighting;
  final bool noRepeat;
  final Set<String> history; // pick keys already picked
  final Set<String> done; // pick keys marked read
  final Set<String> skipped; // pick keys skipped until reset
  final bool excludeDone;
  final bool favoritesOnly;
  final Set<String> favoriteKeys; // series keys
  final String? onlySeriesKey; // reroll within same manhwa
  final String? searchText; // optional title substring

  const PickOptions({
    this.filter = const TagFilter(),
    this.weighting = Weighting.perManhwa,
    this.noRepeat = false,
    this.history = const {},
    this.done = const {},
    this.skipped = const {},
    this.excludeDone = true,
    this.favoritesOnly = false,
    this.favoriteKeys = const {},
    this.onlySeriesKey,
    this.searchText,
  });
}

class Pick {
  final Manhwa manhwa;
  final ChapterEntry entry;
  const Pick(this.manhwa, this.entry);
  String get key => pickKey(manhwa, entry);
  String get clipboardText {
    final notes = entry.notes.isEmpty ? '' : ' ${entry.notes.map((n) => '($n)').join(' ')}';
    return '${manhwa.title} - chapter ${entry.display}$notes';
  }
}

/// Eligibility: returns, for every series, the entries that may be picked.
Map<Manhwa, List<ChapterEntry>> eligible(List<Manhwa> list, PickOptions o) {
  final out = <Manhwa, List<ChapterEntry>>{};
  final q = o.searchText?.trim().toLowerCase();
  for (final m in list) {
    if (o.onlySeriesKey != null && m.key != o.onlySeriesKey) continue;
    if (o.favoritesOnly && !(m.favorite || o.favoriteKeys.contains(m.key))) continue;
    if (q != null && q.isNotEmpty && !m.title.toLowerCase().contains(q)) continue;
    final es = <ChapterEntry>[];
    for (final e in m.entries) {
      if (!o.filter.matches(e)) continue;
      final k = pickKey(m, e);
      if (o.skipped.contains(k)) continue;
      if (o.excludeDone && o.done.contains(k)) continue;
      if (o.noRepeat && o.history.contains(k)) continue;
      es.add(e);
    }
    if (es.isNotEmpty) out[m] = es;
  }
  return out;
}

/// Picks one (series, entry) pair, or null when nothing is eligible.
Pick? pickRandom(List<Manhwa> list, PickOptions o, Random rng) {
  final pool = eligible(list, o);
  if (pool.isEmpty) return null;
  if (o.weighting == Weighting.perManhwa) {
    final series = pool.keys.toList();
    final m = series[rng.nextInt(series.length)];
    final es = pool[m]!;
    return Pick(m, es[rng.nextInt(es.length)]);
  }
  final total = pool.values.fold<int>(0, (a, es) => a + es.length);
  var r = rng.nextInt(total);
  for (final e in pool.entries) {
    if (r < e.value.length) return Pick(e.key, e.value[r]);
    r -= e.value.length;
  }
  return null; // unreachable
}

/// Picks up to [n] distinct pairs (no duplicates within the batch).
List<Pick> pickMany(List<Manhwa> list, PickOptions o, Random rng, int n) {
  final picks = <Pick>[];
  final taken = <String>{...o.skipped};
  for (var i = 0; i < n; i++) {
    final p = pickRandom(
      list,
      PickOptions(
        filter: o.filter,
        weighting: o.weighting,
        noRepeat: o.noRepeat,
        history: o.history,
        done: o.done,
        skipped: taken,
        excludeDone: o.excludeDone,
        favoritesOnly: o.favoritesOnly,
        favoriteKeys: o.favoriteKeys,
        onlySeriesKey: o.onlySeriesKey,
        searchText: o.searchText,
      ),
      rng,
    );
    if (p == null) break;
    picks.add(p);
    taken.add(p.key);
  }
  return picks;
}

/// Simple statistics for the stats panel.
class ListStats {
  final int series;
  final int entries;
  final int chapters;
  final int ranges;
  final int labels;
  final Map<String, int> tags;
  final List<Manhwa> longest;
  const ListStats(this.series, this.entries, this.chapters, this.ranges, this.labels,
      this.tags, this.longest);
}

ListStats computeStats(List<Manhwa> list) {
  var entries = 0, chapters = 0, ranges = 0, labels = 0;
  for (final m in list) {
    entries += m.entries.length;
    chapters += m.chapterCount;
    for (final e in m.entries) {
      if (e.kind == EntryKind.range) ranges++;
      if (e.kind == EntryKind.label) labels++;
    }
  }
  final sorted = [...list]..sort((a, b) => b.chapterCount.compareTo(a.chapterCount));
  return ListStats(list.length, entries, chapters, ranges, labels, tagCounts(list),
      sorted.take(10).toList());
}
