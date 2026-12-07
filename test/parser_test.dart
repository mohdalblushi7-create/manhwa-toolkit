import 'package:flutter_test/flutter_test.dart';
import 'package:manhwa_toolkit/core/models.dart';
import 'package:manhwa_toolkit/core/parser.dart';
import 'package:manhwa_toolkit/core/text_utils.dart';

void main() {
  group('parseList basics', () {
    test('spec example', () {
      final r = parseList('mook-hyang dark lady: 16, 17, 22-25, 55 (gold), 60-62 (final arc)');
      expect(r.problems.where((p) => p.fatal), isEmpty);
      expect(r.manhwas, hasLength(1));
      final m = r.manhwas.single;
      expect(m.title, 'mook-hyang dark lady');
      expect(m.entries.map((e) => e.display), ['16', '17', '22-25', '55', '60-62']);
      expect(m.entries[2].kind, EntryKind.range);
      expect(m.entries[3].tags, {'gold'});
      expect(m.entries[4].tags, {'final arc'});
      expect(m.entries[4].notes, ['final arc']);
    });

    test('title with colons uses the last top-level colon', () {
      final r = parseList('Re:Zero: Starting Life: 5, 6');
      expect(r.manhwas.single.title, 'Re:Zero: Starting Life');
      expect(r.manhwas.single.entries.length, 2);
    });

    test('colon inside parentheses is not the split point', () {
      final r = parseList('Title: 5 (note: important)');
      expect(r.manhwas.single.title, 'Title');
      expect(r.manhwas.single.entries.single.notes, ['note: important']);
    });

    test('commas inside parentheses do not split entries; tags split', () {
      final r = parseList('A: 55 (gold, special), 56');
      final e = r.manhwas.single.entries;
      expect(e.length, 2);
      expect(e.first.tags, {'gold', 'special'});
    });

    test('multiple parenthesis groups', () {
      final r = parseList('A: 12 (gold) (Re-Read)');
      final e = r.manhwas.single.entries.single;
      expect(e.notes, ['gold', 'Re-Read']);
      expect(e.tags, {'gold', 're-read'});
    });

    test('decimal, side stories and labels', () {
      final r = parseList('A: 12.5, S2, Extra 3, prologue, Side Story 4');
      final e = r.manhwas.single.entries;
      expect(e[0].display, '12.5');
      expect(e[0].kind, EntryKind.single);
      expect(e[1].kind, EntryKind.label);
      expect(e[1].label, 's2');
      expect(e[2].label, 'extra 3');
      expect(e[3].label, 'prologue');
      expect(e[4].label, 'side story 4');
    });

    test('chapter prefixes and CJK suffixes', () {
      final r = parseList('A: Ch. 5, chapter 6, Ep 7, 8화, 第9話, #10');
      expect(r.manhwas.single.entries.map((e) => e.display), ['5', '6', '7', '8', '9', '10']);
    });
  });

  group('messy input', () {
    test('CRLF, CR, blank lines, extra whitespace', () {
      final r = parseList('\r\n  A :  1 ,  2  \r\r\nB:3\n\n\n');
      expect(r.manhwas.map((m) => m.title), ['A', 'B']);
      expect(r.manhwas.first.entries.length, 2);
    });

    test('full-width colon, comma and parentheses', () {
      final r = parseList('무협 레이디：16，17（gold）');
      final m = r.manhwas.single;
      expect(m.title, '무협 레이디');
      expect(m.entries.map((e) => e.display), ['16', '17']);
      expect(m.entries[1].tags, {'gold'});
    });

    test('en/em dash and tilde ranges', () {
      final r = parseList('A: 22–25, 30—31, 40~42');
      expect(r.manhwas.single.entries.map((e) => e.display), ['22-25', '30-31', '40-42']);
    });

    test('reversed range is normalized and reported (non-fatal)', () {
      final r = parseList('A: 25-22');
      expect(r.manhwas.single.entries.single.display, '22-25');
      expect(r.problems.single.fatal, isFalse);
    });

    test('equal-ended range becomes a single chapter', () {
      final r = parseList('A: 5-5');
      expect(r.manhwas.single.entries.single.kind, EntryKind.single);
    });

    test('huge range is kept as one unit', () {
      final r = parseList('A: 1-9999');
      final e = r.manhwas.single.entries.single;
      expect(e.size, 9999);
      expect(e.containsNumber(5000), isTrue);
      expect(e.containsNumber(10000), isFalse);
    });

    test('duplicate titles merge (case/punctuation-insensitive), chapters dedupe', () {
      final r = parseList('Solo Leveling: 1, 2 (gold)\nsolo-leveling: 2 (re), 3');
      expect(r.manhwas, hasLength(1));
      final e = r.manhwas.single.entries;
      expect(e.map((x) => x.display), ['1', '2', '3']);
      expect(e[1].tags, {'gold', 're'});
      expect(r.problems.any((p) => p.message.contains('duplicate')), isTrue);
    });

    test('lines with no colon or no chapters are reported with line numbers', () {
      final r = parseList('Good: 1\nno colon here\nEmpty:\nOnly notes: (gold)\nWords: hello world');
      expect(r.manhwas.map((m) => m.title), ['Good']);
      final fatal = r.problems.where((p) => p.fatal).map((p) => p.line).toList();
      expect(fatal, [2, 3, 4, 5]);
    });

    test('bad entry on a good line is skipped, rest kept', () {
      final r = parseList('A: 1, banana, 3');
      expect(r.manhwas.single.entries.map((e) => e.display), ['1', '3']);
      expect(r.problems.single.fatal, isFalse);
      expect(r.problems.single.line, 1);
    });

    test('unclosed parenthesis does not crash', () {
      final r = parseList('A: 1 (gold, 2');
      expect(r.manhwas.single.entries.single.display, '1');
      expect(r.manhwas.single.entries.single.tags, {'gold', '2'});
    });

    test('Hangul, kanji, Cyrillic and RTL titles', () {
      final r = parseList('나 혼자만 레벨업: 1\n転生したらスライムだった件: 2\nМанхва: 3\nمانهوا: 4');
      expect(r.manhwas.length, 4);
      for (final m in r.manhwas) {
        expect(m.key, isNotEmpty);
      }
    });

    test('empty input', () {
      final r = parseList('');
      expect(r.manhwas, isEmpty);
      expect(r.problems, isEmpty);
    });

    test('BOM and comment lines', () {
      final r = parseList('﻿A: 1\n// comment: 5\nB: 2');
      expect(r.manhwas.map((m) => m.title), ['A', 'B']);
    });

    test('giant list parses quickly', () {
      final b = StringBuffer();
      for (var i = 0; i < 5000; i++) {
        b.writeln('Series number $i: 1-20, 25 (gold), 30, 31.5, S2 (extra, fun)');
      }
      final sw = Stopwatch()..start();
      final r = parseList(b.toString());
      sw.stop();
      expect(r.manhwas.length, 5000);
      expect(sw.elapsedMilliseconds, lessThan(5000));
    });
  });

  group('round trip and merge', () {
    test('listToText round-trips', () {
      const src = 'A: 1, 2-4 (gold, x), S2 (y)\nB:C: 12.5';
      final a = parseList(src);
      final b = parseList(listToText(a.manhwas));
      expect(listToText(b.manhwas), listToText(a.manhwas));
    });

    test('mergeLists combines series', () {
      final a = parseList('A: 1\nB: 2').manhwas;
      final b = parseList('a: 3\nC: 4').manhwas;
      final m = mergeLists(a, b);
      expect(m.map((x) => x.title), ['A', 'B', 'C']);
      expect(m.first.entries.map((e) => e.display), ['1', '3']);
    });
  });

  group('parseChapterRef', () {
    test('variants', () {
      expect(parseChapterRef('Chapter 45')!.display, '45');
      expect(parseChapterRef('capítulo 12')!.display, '12');
      expect(parseChapterRef('Глава 7')!.display, '7');
      expect(parseChapterRef('45화')!.display, '45');
      expect(parseChapterRef('第45话')!.display, '45');
      expect(parseChapterRef('S2 12')!.kind, EntryKind.label);
      expect(parseChapterRef('banana'), isNull);
      expect(parseChapterRef(''), isNull);
    });
  });

  group('title keys', () {
    test('case, punctuation, width and articles are ignored', () {
      expect(titleKey('The Breaker: New Waves'), titleKey('breaker new waves'));
      expect(titleKey('ＳＯＬＯ　ＬＥＶＥＬＩＮＧ'), titleKey('Solo Leveling'));
      expect(titleKey('Pokémon'), titleKey('pokemon'));
    });
    test('loose key smooths romanization', () {
      expect(looseTitleKey('Mookhyang'), looseTitleKey('Mukhyang'));
    });
  });

  group('csv', () {
    test('parseCsv handles quotes and commas', () {
      final rows = parseCsv('title,chapters\n"A, B","1, 2 (gold, x)"\nC,3\n');
      expect(rows.length, 3);
      expect(rows[1], ['A, B', '1, 2 (gold, x)']);
    });
  });
}
