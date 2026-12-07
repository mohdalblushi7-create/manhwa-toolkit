/// Data model for the user's list.
library;

import 'text_utils.dart';

/// What kind of chapter reference an entry is.
enum EntryKind { single, range, label }

/// One pickable unit from the list: a chapter, a range or a side-story label.
class ChapterEntry {
  /// Display text, e.g. "16", "22-25", "12.5", "S2", "Extra 3".
  final String display;
  final EntryKind kind;

  /// For [EntryKind.single] start == end. For ranges start <= end.
  /// Null for labels.
  final double? start;
  final double? end;

  /// Normalized label for [EntryKind.label], e.g. "s2", "extra 3".
  final String? label;

  /// Raw text of each parenthesized note, e.g. ["gold", "final arc"].
  final List<String> notes;

  /// Lower-cased, trimmed tags taken from the notes (split on commas).
  final Set<String> tags;

  const ChapterEntry({
    required this.display,
    required this.kind,
    this.start,
    this.end,
    this.label,
    this.notes = const [],
    this.tags = const {},
  });

  /// Identity of the chapter reference, ignoring notes. Used for dedupe,
  /// history and "done"/"skip" bookkeeping.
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

  /// Number of whole chapters this unit covers (labels and singles count 1).
  int get size {
    if (kind != EntryKind.range) return 1;
    final s = start!.ceil();
    final e = end!.floor();
    return e >= s ? e - s + 1 : 1;
  }

  /// True if [n] falls inside this entry (inclusive for ranges).
  bool containsNumber(double n) {
    if (kind == EntryKind.label) return false;
    return n >= start! - 1e-9 && n <= end! + 1e-9;
  }

  /// True if this entry overlaps the numeric interval [a]..[b].
  bool overlaps(double a, double b) {
    if (kind == EntryKind.label) return false;
    return start! <= b + 1e-9 && a <= end! + 1e-9;
  }

  ChapterEntry copyWith({List<String>? notes, Set<String>? tags}) => ChapterEntry(
        display: display,
        kind: kind,
        start: start,
        end: end,
        label: label,
        notes: notes ?? this.notes,
        tags: tags ?? this.tags,
      );

  /// Text form as it appears in a list line: `22-25 (gold, special)`.
  String toLineText() {
    if (notes.isEmpty) return display;
    return '$display ${notes.map((n) => '($n)').join(' ')}';
  }

  Map<String, dynamic> toJson() => {
        'd': display,
        'k': kind.index,
        if (start != null) 's': start,
        if (end != null) 'e': end,
        if (label != null) 'l': label,
        if (notes.isNotEmpty) 'n': notes,
        if (tags.isNotEmpty) 't': tags.toList(),
      };

  factory ChapterEntry.fromJson(Map<String, dynamic> j) => ChapterEntry(
        display: j['d'] as String,
        kind: EntryKind.values[(j['k'] as num).toInt()],
        start: (j['s'] as num?)?.toDouble(),
        end: (j['e'] as num?)?.toDouble(),
        label: j['l'] as String?,
        notes: ((j['n'] as List?) ?? const []).cast<String>().toList(),
        tags: ((j['t'] as List?) ?? const []).cast<String>().toSet(),
      );

  @override
  String toString() => toLineText();
}

/// Formats 16.0 as "16" and 12.5 as "12.5".
String fmtNum(double n) {
  if (n == n.roundToDouble()) return n.toInt().toString();
  var s = n.toString();
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '');
    if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  }
  return s;
}

/// One series in the list.
class Manhwa {
  final String title;
  final List<ChapterEntry> entries;

  /// Free-form alternative names the user (or the app) attached.
  final List<String> aliases;
  final bool favorite;

  const Manhwa({
    required this.title,
    required this.entries,
    this.aliases = const [],
    this.favorite = false,
  });

  String get key => titleKey(title);

  Set<String> get allTags => {for (final e in entries) ...e.tags};

  int get chapterCount => entries.fold(0, (a, e) => a + e.size);

  Manhwa copyWith({
    String? title,
    List<ChapterEntry>? entries,
    List<String>? aliases,
    bool? favorite,
  }) =>
      Manhwa(
        title: title ?? this.title,
        entries: entries ?? this.entries,
        aliases: aliases ?? this.aliases,
        favorite: favorite ?? this.favorite,
      );

  /// One list line: `Title: 1, 2-5 (gold)`.
  String toLine() => '$title: ${entries.map((e) => e.toLineText()).join(', ')}';

  Map<String, dynamic> toJson() => {
        'title': title,
        'entries': entries.map((e) => e.toJson()).toList(),
        if (aliases.isNotEmpty) 'aliases': aliases,
        if (favorite) 'fav': true,
      };

  factory Manhwa.fromJson(Map<String, dynamic> j) => Manhwa(
        title: j['title'] as String,
        entries: ((j['entries'] as List?) ?? const [])
            .map((e) => ChapterEntry.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        aliases: ((j['aliases'] as List?) ?? const []).cast<String>().toList(),
        favorite: j['fav'] == true,
      );
}

/// A line the parser could not use (or used with a caveat).
class ParseProblem {
  final int line; // 1-based
  final String text;
  final String message;
  final bool fatal; // true = line skipped entirely

  const ParseProblem(this.line, this.text, this.message, {this.fatal = true});

  @override
  String toString() => 'Line $line: $message';
}

class ParseResult {
  final List<Manhwa> manhwas;
  final List<ParseProblem> problems;
  const ParseResult(this.manhwas, this.problems);

  int get entryCount => manhwas.fold(0, (a, m) => a + m.entries.length);
}
