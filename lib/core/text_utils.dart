/// Text helpers shared by the parser, the exclusion index and verification.
///
/// Everything here is pure Dart (no Flutter) so it can be unit-tested.
library;

final RegExp _ws = RegExp(r'\s+');
final RegExp _letterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// Converts full-width ASCII variants (U+FF01..U+FF5E) and the ideographic
/// space to their normal ASCII forms. Also maps a few CJK punctuation marks
/// that people use as separators.
String foldWidth(String s) {
  final b = StringBuffer();
  for (final r in s.runes) {
    if (r >= 0xFF01 && r <= 0xFF5E) {
      b.writeCharCode(r - 0xFEE0);
    } else if (r == 0x3000) {
      b.write(' ');
    } else if (r == 0x3001) {
      // ideographic comma
      b.write(',');
    } else if (r == 0xFE55 || r == 0xFE13) {
      b.write(':');
    } else {
      b.writeCharCode(r);
    }
  }
  return b.toString();
}

const Map<String, String> _diacritics = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a', 'ă': 'a', 'ą': 'a',
  'ç': 'c', 'ć': 'c', 'č': 'c',
  'ď': 'd', 'đ': 'd',
  'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ė': 'e', 'ę': 'e', 'ě': 'e',
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i',
  'ñ': 'n', 'ń': 'n', 'ň': 'n',
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', 'ō': 'o', 'ő': 'o', 'ơ': 'o',
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ū': 'u', 'ů': 'u', 'ű': 'u', 'ư': 'u',
  'ý': 'y', 'ÿ': 'y',
  'ś': 's', 'š': 's', 'ș': 's', 'ş': 's',
  'ť': 't', 'ț': 't',
  'ź': 'z', 'ż': 'z', 'ž': 'z',
  'ł': 'l', 'ß': 'ss',
  // Vietnamese tone-marked vowels (common subset)
  'ạ': 'a', 'ả': 'a', 'ấ': 'a', 'ầ': 'a', 'ẩ': 'a', 'ẫ': 'a', 'ậ': 'a', 'ắ': 'a', 'ằ': 'a', 'ẳ': 'a', 'ẵ': 'a', 'ặ': 'a',
  'ẹ': 'e', 'ẻ': 'e', 'ẽ': 'e', 'ế': 'e', 'ề': 'e', 'ể': 'e', 'ễ': 'e', 'ệ': 'e',
  'ỉ': 'i', 'ị': 'i', 'ĩ': 'i',
  'ọ': 'o', 'ỏ': 'o', 'ố': 'o', 'ồ': 'o', 'ổ': 'o', 'ỗ': 'o', 'ộ': 'o', 'ớ': 'o', 'ờ': 'o', 'ở': 'o', 'ỡ': 'o', 'ợ': 'o',
  'ụ': 'u', 'ủ': 'u', 'ũ': 'u', 'ứ': 'u', 'ừ': 'u', 'ử': 'u', 'ữ': 'u', 'ự': 'u',
  'ỳ': 'y', 'ỵ': 'y', 'ỷ': 'y', 'ỹ': 'y',
};

/// Removes common Latin diacritics (é -> e). Non-Latin scripts are untouched.
String stripDiacritics(String s) {
  final b = StringBuffer();
  for (final r in s.runes) {
    final ch = String.fromCharCode(r);
    b.write(_diacritics[ch] ?? ch);
  }
  return b.toString();
}

/// Collapses runs of whitespace to one space and trims.
String collapseWs(String s) => s.replaceAll(_ws, ' ').trim();

const Set<String> _stopWords = {'the', 'a', 'an', 'of'};

/// Canonical key for a title: case-, width-, punctuation- and
/// spacing-insensitive. Works for Hangul, kana, kanji, Cyrillic, Arabic etc.
/// because it keeps every Unicode letter and digit.
String titleKey(String title) {
  final s = stripDiacritics(foldWidth(title).toLowerCase());
  // Split into words on anything that is not a letter or digit.
  final words = <String>[];
  final cur = StringBuffer();
  for (final r in s.runes) {
    final ch = String.fromCharCode(r);
    if (_letterOrDigit.hasMatch(ch)) {
      cur.write(ch);
    } else if (cur.isNotEmpty) {
      words.add(cur.toString());
      cur.clear();
    }
  }
  if (cur.isNotEmpty) words.add(cur.toString());
  final kept = words.where((w) => !_stopWords.contains(w)).toList();
  final joined = (kept.isEmpty ? words : kept).join();
  return joined;
}

/// A looser key that also smooths over common Korean/Japanese romanization
/// differences (eo/o, eu/u, oo/u, double letters). Used as a second chance
/// when the strict key does not match.
String looseTitleKey(String title) {
  var k = titleKey(title);
  const pairs = [
    ['eo', 'o'], ['eu', 'u'], ['ou', 'u'], ['oo', 'u'], ['uu', 'u'],
    ['ae', 'e'], ['wh', 'w'], ['ch', 'c'], ['sh', 's'], ['kk', 'k'],
    ['tt', 't'], ['pp', 'p'], ['ss', 's'], ['jj', 'j'], ['yeo', 'yo'],
    ['ee', 'i'], ['ii', 'i'],
  ];
  for (final p in pairs) {
    k = k.replaceAll(p[0], p[1]);
  }
  // collapse any remaining doubled characters
  final b = StringBuffer();
  String? prev;
  for (final ch in k.split('')) {
    if (ch != prev) b.write(ch);
    prev = ch;
  }
  return b.toString();
}

/// Normalizes text for "does this quote appear on that page" checks.
String normalizeForSearch(String s) {
  var t = stripDiacritics(foldWidth(s).toLowerCase());
  // unify quotes and dashes
  t = t
      .replaceAll(RegExp('[‘’‚‛′`´]'), "'")
      .replaceAll(RegExp('[“”„‟″«»「」『』]'), '"')
      .replaceAll(RegExp('[‐-―−]'), '-')
      .replaceAll('…', '...');
  return collapseWs(t);
}

/// Small, stable, non-cryptographic hash (FNV-1a 32-bit) for cache keys.
String stableHash(String s) {
  var h = 0x811c9dc5;
  for (final unit in s.codeUnits) {
    h ^= unit;
    h = (h * 0x01000193) & 0xFFFFFFFF;
  }
  return h.toRadixString(16).padLeft(8, '0');
}

/// Escapes a field for CSV output.
String csvField(String s) {
  if (s.contains(',') || s.contains('"') || s.contains('\n') || s.contains('\r')) {
    return '"${s.replaceAll('"', '""')}"';
  }
  return s;
}

/// Parses CSV text (RFC 4180-ish, handles quoted fields with commas,
/// doubled quotes and newlines).
List<List<String>> parseCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var inQuotes = false;
  var i = 0;
  final t = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  while (i < t.length) {
    final c = t[i];
    if (inQuotes) {
      if (c == '"') {
        if (i + 1 < t.length && t[i + 1] == '"') {
          field.write('"');
          i += 2;
          continue;
        }
        inQuotes = false;
      } else {
        field.write(c);
      }
    } else {
      if (c == '"') {
        inQuotes = true;
      } else if (c == ',') {
        row.add(field.toString());
        field.clear();
      } else if (c == '\n') {
        row.add(field.toString());
        field.clear();
        rows.add(row);
        row = <String>[];
      } else {
        field.write(c);
      }
    }
    i++;
  }
  if (field.isNotEmpty || row.isNotEmpty) {
    row.add(field.toString());
    rows.add(row);
  }
  return rows.where((r) => !(r.length == 1 && r.first.trim().isEmpty)).toList();
}

/// Formats a DateTime as "2026-12-07 19:31".
String formatStamp(DateTime d) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}
