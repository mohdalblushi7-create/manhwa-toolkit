/// Built-in browser: tabs, address bar, back/forward/reload, find in page,
/// search, "Capture" (send page text to the Finder), clear browsing data.
/// Cookies and cache stay on this device.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../core/verify.dart';
import 'common.dart';

class _Tab {
  final String id = UniqueKey().toString();
  String url;
  String title = 'New tab';
  double progress = 0;
  InAppWebViewController? controller;
  _Tab(this.url);
}

class BrowserPage extends StatefulWidget {
  const BrowserPage({super.key});

  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends State<BrowserPage> with AutomaticKeepAliveClientMixin {
  final List<_Tab> _tabs = [];
  int _current = 0;
  final _address = TextEditingController();
  final _find = TextEditingController();
  bool _findOpen = false;
  StreamSubscription<String>? _sub;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _tabs.add(_Tab('https://duckduckgo.com/'));
    _address.text = _tabs.first.url;
    final s = AppScope.read(context);
    _sub = s.openUrlRequests.stream.listen(_openUrlInNewTab);
  }

  @override
  void dispose() {
    _sub?.cancel();
    _address.dispose();
    _find.dispose();
    super.dispose();
  }

  _Tab get _tab => _tabs[_current];

  void _openUrlInNewTab(String url) {
    if (!mounted) return;
    setState(() {
      _tabs.add(_Tab(url));
      _current = _tabs.length - 1;
      _address.text = url;
    });
  }

  String _normalize(String input) {
    final t = input.trim();
    if (t.isEmpty) return 'about:blank';
    final hasScheme = RegExp(r'^[a-z]+://', caseSensitive: false).hasMatch(t);
    final looksDomain = RegExp(r'^[^\s]+\.[a-z]{2,}(/.*)?$', caseSensitive: false).hasMatch(t) && !t.contains(' ');
    if (hasScheme) return t;
    if (looksDomain) return 'https://$t';
    final s = AppScope.read(context);
    return s.settings.browserSearch.replaceAll('%s', Uri.encodeQueryComponent(t));
  }

  Future<void> _go(String input) async {
    final url = _normalize(input);
    _address.text = url;
    final c = _tab.controller;
    if (c != null) {
      await c.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
    } else {
      setState(() => _tab.url = url);
    }
  }

  Future<void> _capture() async {
    final s = AppScope.read(context);
    final c = _tab.controller;
    if (c == null) return;
    try {
      final html = await c.evaluateJavascript(source: 'document.documentElement.outerHTML');
      final url = (await c.getUrl())?.toString() ?? _tab.url;
      final (title, text) = htmlToText('${html ?? ''}');
      if (text.trim().length < 50) {
        if (mounted) toast(context, 'This page has almost no readable text to capture.');
        return;
      }
      s.addCapture(url, title.isEmpty ? text : 'PAGE TITLE: $title\n$text');
      if (mounted) {
        toast(context, 'Captured "${title.isEmpty ? url : title}" for the Finder.',
            action: SnackBarAction(label: 'Go to Finder', onPressed: () => s.goToTab(2)));
      }
    } catch (e) {
      if (mounted) toast(context, 'Could not read this page: $e');
    }
  }

  Future<void> _findInPage(String text) async {
    final c = _tab.controller;
    if (c == null || text.isEmpty) return;
    final escaped = text.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    try {
      await c.evaluateJavascript(source: "window.find('$escaped', false, false, true)");
    } catch (_) {}
  }

  Future<void> _clearData() async {
    if (!await confirm(context, 'Clear browsing data?',
        'Deletes cookies and cache of the built-in browser on this device.')) {
      return;
    }
    try {
      await CookieManager.instance().deleteAllCookies();
    } catch (_) {}
    try {
      await InAppWebViewController.clearAllCache();
    } catch (_) {}
    try {
      await WebStorageManager.instance().deleteAllData();
    } catch (_) {}
    if (mounted) toast(context, 'Browsing data cleared.');
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final s = AppScope.of(context);
    final cs = Theme.of(context).colorScheme;
    return Column(children: [
      SizedBox(
        height: 44,
        child: Row(children: [
          Expanded(
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: _tabs.length,
              itemBuilder: (c, i) {
                final t = _tabs[i];
                return Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 0, 4),
                  child: InputChip(
                    selected: i == _current,
                    showCheckmark: false,
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 160),
                      child: Text(t.title, overflow: TextOverflow.ellipsis),
                    ),
                    onPressed: () => setState(() {
                      _current = i;
                      _address.text = t.url;
                    }),
                    onDeleted: _tabs.length == 1
                        ? null
                        : () => setState(() {
                              _tabs.removeAt(i);
                              if (_current >= _tabs.length) _current = _tabs.length - 1;
                              _address.text = _tab.url;
                            }),
                  ),
                );
              },
            ),
          ),
          IconButton(
              tooltip: 'New tab', icon: const Icon(Icons.add), onPressed: () => _openUrlInNewTab('https://duckduckgo.com/')),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(children: [
          IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back), onPressed: () => _tab.controller?.goBack()),
          IconButton(
              tooltip: 'Forward', icon: const Icon(Icons.arrow_forward), onPressed: () => _tab.controller?.goForward()),
          IconButton(tooltip: 'Reload', icon: const Icon(Icons.refresh), onPressed: () => _tab.controller?.reload()),
          Expanded(
            child: TextField(
              controller: _address,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
                hintText: 'Search or type an address',
                prefixIcon: Icon(Icons.public, size: 18),
              ),
              onSubmitted: _go,
            ),
          ),
          IconButton(
              tooltip: 'Find in page',
              icon: const Icon(Icons.find_in_page_outlined),
              onPressed: () => setState(() => _findOpen = !_findOpen)),
          IconButton(
            tooltip: 'Capture this page for the Finder',
            icon: const Icon(Icons.download_for_offline_outlined),
            onPressed: _capture,
          ),
          PopupMenuButton<String>(
            tooltip: 'Browser options',
            onSelected: (v) {
              if (v == 'clear') _clearData();
              if (v == 'copy') copyText(context, _tab.url, what: 'Address copied');
              if (v == 'capture') _capture();
            },
            itemBuilder: (c) => const [
              PopupMenuItem(value: 'capture', child: Text('Capture page for the Finder')),
              PopupMenuItem(value: 'copy', child: Text('Copy address')),
              PopupMenuItem(value: 'clear', child: Text('Clear browsing data')),
            ],
          ),
        ]),
      ),
      if (_findOpen)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
          child: TextField(
            controller: _find,
            autofocus: true,
            decoration: InputDecoration(
              isDense: true,
              hintText: 'Find in page (Enter = next)',
              border: const OutlineInputBorder(),
              suffixIcon:
                  IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _findOpen = false)),
            ),
            onSubmitted: _findInPage,
          ),
        ),
      if (_tab.progress > 0 && _tab.progress < 1) LinearProgressIndicator(value: _tab.progress),
      Expanded(
        child: IndexedStack(
          index: _current,
          children: [
            for (final t in _tabs)
              KeyedSubtree(
                key: ValueKey(t.id),
                child: InAppWebView(
                  initialUrlRequest: URLRequest(url: WebUri(t.url)),
                  initialSettings: InAppWebViewSettings(
                    javaScriptEnabled: true,
                    blockNetworkImage: s.settings.browserBlockImages,
                    supportZoom: true,
                    useWideViewPort: true,
                    mediaPlaybackRequiresUserGesture: true,
                  ),
                  onWebViewCreated: (c) => t.controller = c,
                  onLoadStart: (c, url) {
                    if (url != null) {
                      t.url = url.toString();
                      if (identical(t, _tab)) _address.text = t.url;
                    }
                  },
                  onLoadStop: (c, url) async {
                    final title = await c.getTitle();
                    if (!mounted) return;
                    setState(() {
                      if (url != null) t.url = url.toString();
                      if (title != null && title.isNotEmpty) t.title = title;
                      if (identical(t, _tab)) _address.text = t.url;
                    });
                  },
                  onProgressChanged: (c, p) {
                    if (mounted) setState(() => t.progress = p / 100);
                  },
                ),
              ),
          ],
        ),
      ),
      Container(
        color: cs.surfaceContainerLow,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        width: double.infinity,
        child: Text(
          'Captured for Finder: ${s.captured.length}. The app never downloads chapter images and does not bypass paywalls or logins.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
    ]);
  }
}
