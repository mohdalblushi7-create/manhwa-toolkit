/// Free metadata lookups (no key): AniList GraphQL and the MangaUpdates API.
/// Used to learn alternate titles (Korean / Japanese / English / romanized)
/// for the alias map, and the known chapter count for sanity checks.
library;

import 'dart:convert';

import '../core/text_utils.dart';
import 'net.dart';

class SeriesMeta {
  final String source;
  final String mainTitle;
  final List<String> altTitles;
  final int? chapters; // null when unknown / ongoing
  const SeriesMeta(this.source, this.mainTitle, this.altTitles, this.chapters);

  Map<String, dynamic> toJson() => {
        'source': source,
        'title': mainTitle,
        'alts': altTitles,
        'chapters': chapters,
        'at': DateTime.now().toIso8601String(),
      };

  static SeriesMeta? fromJson(Map<String, dynamic>? j) {
    if (j == null || j['title'] == null) return null;
    return SeriesMeta('${j['source']}', '${j['title']}',
        ((j['alts'] as List?) ?? const []).map((e) => '$e').toList(), (j['chapters'] as num?)?.toInt());
  }
}

class MetadataClient {
  final CancelToken cancel;
  DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);
  MetadataClient(this.cancel);

  Future<void> _pace() async {
    final wait = const Duration(milliseconds: 1100) - DateTime.now().difference(_last);
    if (!wait.isNegative) await Future<void>.delayed(wait);
    _last = DateTime.now();
    cancel.check();
  }

  /// Best match for [title] from AniList, then MangaUpdates. Returns null
  /// when nothing matches confidently.
  Future<SeriesMeta?> lookup(String title) async {
    SeriesMeta? a;
    try {
      a = await _anilist(title);
    } catch (e) {
      if (e is CancelledException) rethrow;
    }
    if (a != null) return a;
    try {
      return await _mangaUpdates(title);
    } catch (e) {
      if (e is CancelledException) rethrow;
      return null;
    }
  }

  bool _matches(String query, Iterable<String> names) {
    final q = titleKey(query);
    final lq = looseTitleKey(query);
    return names.any((n) => titleKey(n) == q || (lq.length >= 5 && looseTitleKey(n) == lq));
  }

  Future<SeriesMeta?> _anilist(String title) async {
    await _pace();
    const query = r'''
query ($s: String) {
  Page(perPage: 5) {
    media(search: $s, type: MANGA) {
      title { romaji english native }
      synonyms
      chapters
    }
  }
}''';
    final client = cancel.newClient();
    final res = await client
        .post(Uri.parse('https://graphql.anilist.co'),
            headers: {'Content-Type': 'application/json', 'Accept': 'application/json', 'User-Agent': kUserAgent},
            body: jsonEncode({
              'query': query,
              'variables': {'s': title}
            }))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) return null;
    final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
    final media = ((((j['data'] as Map?)?['Page'] as Map?)?['media']) as List?) ?? const [];
    for (final m in media.whereType<Map>()) {
      final t = (m['title'] as Map?) ?? const {};
      final names = <String>[
        for (final k in ['english', 'romaji', 'native'])
          if (t[k] is String && (t[k] as String).isNotEmpty) t[k] as String,
        ...((m['synonyms'] as List?) ?? const []).map((e) => '$e'),
      ];
      if (names.isEmpty || !_matches(title, names)) continue;
      return SeriesMeta('AniList', names.first, names.toSet().toList(), (m['chapters'] as num?)?.toInt());
    }
    return null;
  }

  Future<SeriesMeta?> _mangaUpdates(String title) async {
    await _pace();
    final client = cancel.newClient();
    final res = await client
        .post(Uri.parse('https://api.mangaupdates.com/v1/series/search'),
            headers: {'Content-Type': 'application/json', 'User-Agent': kUserAgent},
            body: jsonEncode({'search': title, 'perpage': 5}))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) return null;
    final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
    for (final r in ((j['results'] as List?) ?? const []).whereType<Map>()) {
      final rec = (r['record'] as Map?) ?? const {};
      final id = rec['series_id'];
      final main = '${rec['title'] ?? ''}';
      if (id == null || main.isEmpty) continue;
      await _pace();
      final d = await client
          .get(Uri.parse('https://api.mangaupdates.com/v1/series/$id'), headers: {'User-Agent': kUserAgent})
          .timeout(const Duration(seconds: 20));
      if (d.statusCode != 200) continue;
      final dj = jsonDecode(utf8.decode(d.bodyBytes)) as Map;
      final names = <String>[
        main,
        ...((dj['associated'] as List?) ?? const []).whereType<Map>().map((a) => '${a['title'] ?? ''}'),
      ].where((n) => n.trim().isNotEmpty).toList();
      if (!_matches(title, names)) continue;
      final latest = (dj['latest_chapter'] as num?)?.toInt();
      return SeriesMeta('MangaUpdates', main, names.toSet().toList(), latest);
    }
    return null;
  }
}
