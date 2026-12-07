import 'dart:convert';

import 'package:flutter_test/flutter_test.dart' hide FinderResult;
import 'package:manhwa_toolkit/core/filter.dart';
import 'package:manhwa_toolkit/core/finder_models.dart';
import 'package:manhwa_toolkit/core/parser.dart';
import 'package:manhwa_toolkit/services/finder_engine.dart';
import 'package:manhwa_toolkit/services/log.dart';
import 'package:manhwa_toolkit/services/net.dart';
import 'package:manhwa_toolkit/services/settings.dart';
import 'package:manhwa_toolkit/services/store.dart';

void main() {
  group('settings', () {
    test('round trip and defaults for unknown values', () {
      final s = Settings(engine: AiEngine.ollama, resultCount: 12, languages: ['ko']);
      final back = Settings.fromJson(jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>);
      expect(back.engine, AiEngine.ollama);
      expect(back.resultCount, 12);
      expect(back.languages, ['ko']);
      final weird = Settings.fromJson({'engine': 'martian', 'resultCount': 'x', 'fontScale': 99});
      expect(weird.engine, AiEngine.none);
      expect(weird.resultCount, Settings().resultCount);
      expect(weird.fontScale, 1.8);
    });
    test('default engine is no AI', () {
      expect(Settings().engine, AiEngine.none);
    });
  });

  group('stored data', () {
    test('AppData round trip', () {
      final d = AppData();
      d.list = parseList('A: 1, 2-4 (gold)\nB: S2').manhwas;
      d.done = {'a|n:1'};
      d.filter = const TagFilter().cycle('gold');
      d.presets['g'] = d.filter;
      d.history = [HistoryItem('a|n:1', 'A', '1', DateTime(2026, 1, 2))];
      d.searches = [
        SearchRecord(
          id: '1',
          themes: ['x'],
          engine: 'No AI',
          at: DateTime(2026),
          results: [FinderResult(title: 'T', chapter: '3', sourceUrl: 'https://a.b')],
          unconfirmed: const [UnconfirmedResult(title: 'U')],
        ),
      ];
      final back = AppData.fromJson(jsonDecode(jsonEncode(d.toJson())) as Map<String, dynamic>);
      expect(listToText(back.list), listToText(d.list));
      expect(back.done, {'a|n:1'});
      expect(back.filter.included, {'gold'});
      expect(back.presets['g']!.included, {'gold'});
      expect(back.history.single.title, 'A');
      expect(back.searches.single.results.single.chapter, '3');
      expect(back.schemaVersion, kSchemaVersion);
    });
    test('v1 migration moves favorites onto series', () {
      final v1 = <String, dynamic>{
        'schemaVersion': 1,
        'list': [
          {'title': 'A', 'entries': []},
          {'title': 'B', 'entries': []},
        ],
        'favorites': ['B'],
      };
      final d = AppData.fromJson(v1);
      expect(d.list.firstWhere((m) => m.title == 'B').favorite, isTrue);
      expect(d.list.firstWhere((m) => m.title == 'A').favorite, isFalse);
    });
    test('garbage fields do not crash loading', () {
      final d = AppData.fromJson(<String, dynamic>{'list': 'nope', 'history': [1, 2], 'settings': null});
      expect(d.list, isEmpty);
      expect(d.history, isEmpty);
    });
  });

  group('search parsing', () {
    test('DuckDuckGo HTML results, redirect links decoded, ads skipped', () {
      const html = '''
<div class="result"><a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fnamu.wiki%2Fw%2FX&amp;rut=1">X <b>chapter</b> 45</a>
<a class="result__snippet" href="#">The rooftop scene in <b>45화</b></a></div>
<div class="result"><a class="result__a" href="https://duckduckgo.com/y.js?ad=1">Ad</a><a class="result__snippet">ad</a></div>
<div class="result"><a class="result__a" href="https://reddit.com/r/manhwa/1">Which chapter?</a><a class="result__snippet">It is ch 12</a></div>''';
      final hits = parseDuckDuckGoHtml(html, 10);
      expect(hits.map((h) => h.url), ['https://namu.wiki/w/X', 'https://reddit.com/r/manhwa/1']);
      expect(hits.first.title, 'X chapter 45');
      expect(hits.first.snippet, contains('45화'));
    });
  });

  group('engine helpers', () {
    test('theme set key ignores order, case and spacing', () {
      expect(themeSetKey(['Rooftop  confession', 'Slap']), themeSetKey(['slap', 'rooftop confession']));
      expect(themeSetKey(['a']), isNot(themeSetKey(['b'])));
    });
    test('export formats', () {
      final r = [FinderResult(title: 'A, B', chapter: '3', sceneSummary: 'x "y"', sourceUrl: 'https://s.t')];
      final u = [const UnconfirmedResult(title: 'C', whyItFits: 'fits')];
      expect(exportResults(r, u, 'csv'), contains('"A, B",3,"x ""y"""'));
      expect((jsonDecode(exportResults(r, u, 'json')) as Map)['results'], hasLength(1));
      expect(exportResults(r, u, 'txt'), contains('Unconfirmed'));
    });
  });

  group('safety', () {
    test('log redacts keys and tokens', () {
      final s = AppLog.redact(
          'key=AIzaSyABCDEFGHIJKLMNOPQRSTUVWX123 Authorization: Bearer abc.def-123 x-goog-api-key: AIzaQQQQQQQQQQQQQQQQQQQQQQQQ');
      expect(s, isNot(contains('AIzaSyABCDEFGHIJKLMNOPQRSTUVWX123')));
      expect(s, isNot(contains('abc.def-123')));
      expect(s, isNot(contains('QQQQQQQQ')));
    });
    test('cancel token stops work', () {
      final c = CancelToken();
      c.cancel();
      expect(c.check, throwsA(isA<CancelledException>()));
    });
    test('network errors are human readable', () {
      expect(describeNetError(Exception('SocketException: Failed host lookup')), contains('No internet'));
    });
  });
}
