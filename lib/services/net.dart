/// Networking for the Finder: cancellation, polite page fetching (robots.txt,
/// rate limits, timeouts, size caps, text only) and free web search backends.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/verify.dart';
import 'log.dart';

const String kUserAgent =
    'ManhwaToolkit/1.0 (personal research app; polite fetcher; respects robots.txt)';

class CancelledException implements Exception {
  @override
  String toString() => 'Cancelled';
}

/// Cooperative cancellation shared by everything in one Finder run.
class CancelToken {
  bool _cancelled = false;
  final List<http.Client> _clients = [];
  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
    for (final c in _clients) {
      c.close();
    }
  }

  http.Client newClient() {
    final c = http.Client();
    _clients.add(c);
    if (_cancelled) c.close();
    return c;
  }

  void check() {
    if (_cancelled) throw CancelledException();
  }
}

/// Human-readable network error.
class NetError implements Exception {
  final String message;
  NetError(this.message);
  @override
  String toString() => message;
}

String describeNetError(Object e) {
  final s = e.toString();
  if (e is CancelledException) return 'Cancelled.';
  if (e is TimeoutException) return 'The request timed out.';
  if (s.contains('SocketException') || s.contains('Failed host lookup') || s.contains('Network is unreachable')) {
    return 'No internet connection (or the server could not be reached).';
  }
  if (s.contains('HandshakeException') || s.contains('CERTIFICATE')) {
    return 'Secure connection failed (certificate problem).';
  }
  return s.length > 300 ? '${s.substring(0, 300)}...' : s;
}

class PageText {
  final String url;
  final String title;
  final String text;
  const PageText(this.url, this.title, this.text);
}

/// Fetches pages politely: one request per host every [minGap], robots.txt
/// respected, 20 s timeout, 3 MB cap, HTML/text only. Never downloads images
/// and never sends cookies or logins.
class PoliteFetcher {
  final CancelToken cancel;
  final Duration minGap;
  final Map<String, DateTime> _lastHit = {};
  final Map<String, _Robots> _robots = {};
  final Map<String, PageText> _cache = {};

  PoliteFetcher(this.cancel, {this.minGap = const Duration(milliseconds: 1500)});

  Future<void> _waitTurn(String host) async {
    final last = _lastHit[host];
    if (last != null) {
      final wait = minGap - DateTime.now().difference(last);
      if (!wait.isNegative) await Future<void>.delayed(wait);
    }
    _lastHit[host] = DateTime.now();
    cancel.check();
  }

  Future<bool> allowed(Uri u) async {
    final key = '${u.scheme}://${u.host}${u.hasPort ? ':${u.port}' : ''}';
    var r = _robots[key];
    if (r == null) {
      var parsed = _Robots.allowAll();
      try {
        final client = cancel.newClient();
        final res = await client
            .get(Uri.parse('$key/robots.txt'), headers: {'User-Agent': kUserAgent})
            .timeout(const Duration(seconds: 10));
        if (res.statusCode == 200) parsed = _Robots.parse(res.body);
      } catch (_) {}
      _robots[key] = parsed;
      r = parsed;
    }
    return r.allows(u.path.isEmpty ? '/' : u.path);
  }

  /// Returns readable text of [url], or throws [NetError].
  Future<PageText> fetch(String url, {bool checkRobots = true}) async {
    final cached = _cache[url];
    if (cached != null) return cached;
    cancel.check();
    final u = Uri.tryParse(url);
    if (u == null || !(u.isScheme('http') || u.isScheme('https'))) throw NetError('not a web address');
    if (checkRobots && !await allowed(u)) throw NetError('robots.txt asks apps not to read this page');
    await _waitTurn(u.host);
    final client = cancel.newClient();
    final req = http.Request('GET', u)
      ..followRedirects = true
      ..maxRedirects = 6
      ..headers.addAll({
        'User-Agent': kUserAgent,
        'Accept': 'text/html,application/xhtml+xml,text/plain;q=0.9',
        'Accept-Language': 'en,ko;q=0.9,ja;q=0.8,zh;q=0.7,*;q=0.5',
      });
    http.StreamedResponse res;
    try {
      res = await client.send(req).timeout(const Duration(seconds: 20));
    } catch (e) {
      if (cancel.isCancelled) throw CancelledException();
      throw NetError(describeNetError(e));
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw NetError('the site refused the request (${res.statusCode}) - it may need a login or block apps');
    }
    if (res.statusCode == 429) throw NetError('the site is rate-limiting requests (429)');
    if (res.statusCode >= 400) throw NetError('the page returned HTTP ${res.statusCode}');
    final type = res.headers['content-type'] ?? '';
    if (type.isNotEmpty && !(type.contains('html') || type.contains('text') || type.contains('xml'))) {
      throw NetError('not a text page ($type)');
    }
    final bytes = <int>[];
    try {
      await for (final chunk in res.stream.timeout(const Duration(seconds: 25))) {
        bytes.addAll(chunk);
        if (bytes.length > 3 * 1024 * 1024) break;
        cancel.check();
      }
    } on CancelledException {
      rethrow;
    } catch (e) {
      if (cancel.isCancelled) throw CancelledException();
      if (bytes.isEmpty) throw NetError(describeNetError(e));
    }
    final body = _decode(bytes, type);
    final looksHtml = type.contains('html') || body.trimLeft().startsWith('<');
    final (title, text) = looksHtml ? htmlToText(body) : ('', body);
    final finalUrl = res.request?.url.toString() ?? url;
    final page = PageText(finalUrl, title, text);
    _cache[url] = page;
    return page;
  }

  String _decode(List<int> bytes, String contentType) {
    final cs = RegExp(r'charset=([\w\-]+)', caseSensitive: false).firstMatch(contentType)?.group(1)?.toLowerCase();
    if (cs == 'iso-8859-1' || cs == 'latin1' || cs == 'windows-1252') return latin1.decode(bytes, allowInvalid: true);
    return utf8.decode(bytes, allowMalformed: true);
  }
}

class _Robots {
  final List<String> disallow;
  final List<String> allow;
  _Robots(this.disallow, this.allow);
  factory _Robots.allowAll() => _Robots(const [], const []);

  /// Minimal robots.txt reader: uses the group for "*" (or our name).
  factory _Robots.parse(String text) {
    final dis = <String>[];
    final al = <String>[];
    var applies = false;
    var sawRuleInGroup = false;
    for (var raw in const LineSplitter().convert(text)) {
      final hash = raw.indexOf('#');
      if (hash >= 0) raw = raw.substring(0, hash);
      final line = raw.trim();
      if (line.isEmpty) continue;
      final i = line.indexOf(':');
      if (i < 0) continue;
      final field = line.substring(0, i).trim().toLowerCase();
      final value = line.substring(i + 1).trim();
      if (field == 'user-agent') {
        if (sawRuleInGroup) {
          applies = false;
          sawRuleInGroup = false;
        }
        final v = value.toLowerCase();
        if (v == '*' || v.contains('manhwatoolkit')) applies = true;
      } else if (field == 'disallow' || field == 'allow') {
        sawRuleInGroup = true;
        if (!applies || value.isEmpty) continue;
        (field == 'disallow' ? dis : al).add(value);
      }
    }
    return _Robots(dis, al);
  }

  bool allows(String path) {
    var best = '';
    var allowed = true;
    for (final d in disallow) {
      if (_match(path, d) && d.length > best.length) {
        best = d;
        allowed = false;
      }
    }
    for (final a in allow) {
      if (_match(path, a) && a.length >= best.length) {
        best = a;
        allowed = true;
      }
    }
    return allowed;
  }

  static bool _match(String path, String rule) {
    if (!rule.contains('*') && !rule.endsWith(r'$')) return path.startsWith(rule);
    final pattern = RegExp('^${rule.split('*').map(RegExp.escape).join('.*').replaceAll(r'\$', r'$')}');
    return pattern.hasMatch(path);
  }
}

class SearchHit {
  final String title;
  final String url;
  final String snippet;
  const SearchHit(this.title, this.url, this.snippet);
}

/// A free web search backend.
abstract class SearchBackendClient {
  String get name;
  Future<List<SearchHit>> search(String query, CancelToken cancel, {int max = 8});
}

/// DuckDuckGo's HTML endpoint (no key). May show a bot check when used too
/// much; then it returns an error and the app suggests another backend.
class DuckDuckGoSearch implements SearchBackendClient {
  @override
  String get name => 'DuckDuckGo';

  @override
  Future<List<SearchHit>> search(String query, CancelToken cancel, {int max = 8}) async {
    cancel.check();
    final client = cancel.newClient();
    http.Response res;
    try {
      res = await client.post(
        Uri.parse('https://html.duckduckgo.com/html/'),
        headers: {
          'User-Agent': 'Mozilla/5.0 (compatible; $kUserAgent)',
          'Content-Type': 'application/x-www-form-urlencoded',
        },
        body: {'q': query},
      ).timeout(const Duration(seconds: 20));
    } catch (e) {
      if (cancel.isCancelled) throw CancelledException();
      throw NetError('DuckDuckGo: ${describeNetError(e)}');
    }
    if (res.statusCode != 200) throw NetError('DuckDuckGo returned HTTP ${res.statusCode}');
    final body = res.body;
    if (body.contains('anomaly-modal') || body.contains('bots use DuckDuckGo')) {
      throw NetError('DuckDuckGo asked for a bot check. Wait a while, or switch the search backend in Settings.');
    }
    return parseDuckDuckGoHtml(body, max);
  }
}

/// Parses DuckDuckGo HTML results (exposed for tests).
List<SearchHit> parseDuckDuckGoHtml(String body, int max) {
  final hits = <SearchHit>[];
  final linkRe = RegExp(r'<a[^>]+class="[^"]*result__a[^"]*"[^>]+href="([^"]+)"[^>]*>([\s\S]*?)</a>');
  final snipRe = RegExp(r'class="[^"]*result__snippet[^"]*"[^>]*>([\s\S]*?)</(?:a|div|td)>');
  final links = linkRe.allMatches(body).toList();
  final snips = snipRe.allMatches(body).toList();
  for (var i = 0; i < links.length && hits.length < max; i++) {
    var href = _unescape(links[i].group(1)!);
    final uddg = RegExp(r'[?&]uddg=([^&]+)').firstMatch(href);
    if (uddg != null) href = Uri.decodeComponent(uddg.group(1)!);
    if (href.startsWith('//')) href = 'https:$href';
    if (!href.startsWith('http')) continue;
    if (href.contains('duckduckgo.com/y.js')) continue; // ads
    final title = _stripTags(links[i].group(2)!);
    final snippet = i < snips.length ? _stripTags(snips[i].group(1)!) : '';
    hits.add(SearchHit(title, href, snippet));
  }
  return hits;
}

String _stripTags(String s) =>
    _unescape(s.replaceAll(RegExp(r'<[^>]+>'), '')).replaceAll(RegExp(r'\s+'), ' ').trim();

String _unescape(String s) => s
    .replaceAll('&amp;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#x27;', "'")
    .replaceAll('&#39;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&nbsp;', ' ');

/// Ollama's hosted web search API (free tier with a free Ollama account key).
class OllamaWebSearch implements SearchBackendClient {
  final String apiKey;
  OllamaWebSearch(this.apiKey);

  @override
  String get name => 'Ollama web search';

  @override
  Future<List<SearchHit>> search(String query, CancelToken cancel, {int max = 8}) async {
    if (apiKey.isEmpty) throw NetError('Ollama web search needs a free Ollama API key (Settings).');
    cancel.check();
    final client = cancel.newClient();
    http.Response res;
    try {
      res = await client
          .post(Uri.parse('https://ollama.com/api/web_search'),
              headers: {'Authorization': 'Bearer $apiKey', 'Content-Type': 'application/json'},
              body: jsonEncode({'query': query, 'max_results': max.clamp(1, 10)}))
          .timeout(const Duration(seconds: 30));
    } catch (e) {
      if (cancel.isCancelled) throw CancelledException();
      throw NetError('Ollama web search: ${describeNetError(e)}');
    }
    if (res.statusCode == 401) throw NetError('Ollama web search: the API key was rejected.');
    if (res.statusCode == 429) throw NetError('Ollama web search: free limit reached, try later.');
    if (res.statusCode != 200) throw NetError('Ollama web search returned HTTP ${res.statusCode}');
    final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
    return ((j['results'] as List?) ?? const [])
        .whereType<Map>()
        .map((r) => SearchHit('${r['title'] ?? ''}', '${r['url'] ?? ''}', '${r['content'] ?? ''}'))
        .where((h) => h.url.startsWith('http'))
        .toList();
  }
}

/// Any SearXNG instance with the JSON format enabled (self-hosted or public).
class SearxngSearch implements SearchBackendClient {
  final String baseUrl;
  SearxngSearch(this.baseUrl);

  @override
  String get name => 'SearXNG';

  @override
  Future<List<SearchHit>> search(String query, CancelToken cancel, {int max = 8}) async {
    if (baseUrl.trim().isEmpty) throw NetError('Set your SearXNG address in Settings.');
    cancel.check();
    final base = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final client = cancel.newClient();
    http.Response res;
    try {
      res = await client.get(Uri.parse('$base/search?format=json&q=${Uri.encodeQueryComponent(query)}'),
          headers: {'User-Agent': kUserAgent}).timeout(const Duration(seconds: 25));
    } catch (e) {
      if (cancel.isCancelled) throw CancelledException();
      throw NetError('SearXNG: ${describeNetError(e)}');
    }
    if (res.statusCode == 403) throw NetError('SearXNG: JSON output is disabled on this instance.');
    if (res.statusCode != 200) throw NetError('SearXNG returned HTTP ${res.statusCode}');
    final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
    return ((j['results'] as List?) ?? const [])
        .whereType<Map>()
        .take(max)
        .map((r) => SearchHit('${r['title'] ?? ''}', '${r['url'] ?? ''}', '${r['content'] ?? ''}'))
        .where((h) => h.url.startsWith('http'))
        .toList();
  }
}

/// Retries [fn] with exponential backoff for retryable failures.
Future<T> withRetry<T>(Future<T> Function() fn,
    {required bool Function(Object) retryable,
    int attempts = 4,
    CancelToken? cancel,
    void Function(String)? onRetry}) async {
  var delay = const Duration(seconds: 2);
  for (var i = 1;; i++) {
    try {
      return await fn();
    } catch (e) {
      if (e is CancelledException || i >= attempts || !retryable(e)) rethrow;
      onRetry?.call('retrying in ${delay.inSeconds}s (${e.toString().split('\n').first})');
      appLog.warn('retry $i: $e');
      await Future<void>.delayed(delay);
      cancel?.check();
      delay *= 2;
    }
  }
}
