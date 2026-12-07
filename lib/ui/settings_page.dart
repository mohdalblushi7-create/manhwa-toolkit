/// Settings, AI engine setup, privacy, data and diagnostics.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../services/ai.dart';
import '../services/log.dart';
import '../services/metadata.dart';
import '../services/net.dart';
import '../services/secrets.dart';
import '../services/settings.dart';
import '../services/store.dart';
import '../state.dart';
import 'common.dart';

const String kPrivacyText = '''
How your data is handled

- Your list, tags, history and settings are stored only on this device (in the app's data folder). Nothing is uploaded by the Randomizer.
- The Finder sends data out only when you press Search:
  - to your chosen AI engine: the theme text, and (if "Send my list to the AI" is on) a compact copy of your list - titles and chapter numbers only, never your tags or notes. When inferring a theme, a small sample of entries with their tags is sent.
  - Gemini's free tier may use what you send to improve Google's products. Ollama runs on your own PC, so nothing leaves your network except web searches.
  - to the search backend (DuckDuckGo, Ollama web search or your SearXNG): only the search queries, never your list.
  - to the websites it reads: normal page requests (polite, rate-limited, robots.txt respected).
- Turn off "Send my list to the AI" to keep your list completely local: the app then filters results itself after the AI answers.
- API keys are kept in the system keychain, never in plain text, and are removed from logs.''';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _geminiKey = TextEditingController();
  final _ollamaKey = TextEditingController();
  bool _keysLoaded = false;
  String _testResult = '';
  bool _testing = false;
  List<String> _models = [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_keysLoaded) {
      _keysLoaded = true;
      final s = AppScope.read(context);
      s.secrets.read(kGeminiKey).then((v) {
        if (mounted) _geminiKey.text = v ?? '';
      });
      s.secrets.read(kOllamaKey).then((v) {
        if (mounted) _ollamaKey.text = v ?? '';
      });
    }
  }

  @override
  void dispose() {
    _geminiKey.dispose();
    _ollamaKey.dispose();
    super.dispose();
  }

  Future<void> _test(AppState s) async {
    setState(() {
      _testing = true;
      _testResult = 'Testing...';
    });
    await s.secrets.write(kGeminiKey, _geminiKey.text.trim());
    await s.secrets.write(kOllamaKey, _ollamaKey.text.trim());
    final cancel = CancelToken();
    try {
      final p = await s.makeProvider();
      if (p == null) {
        _testResult = 'No AI engine selected. The Finder will show search leads only.';
      } else {
        _testResult = await p.test(cancel);
        if (p is GeminiProvider) {
          try {
            _models = (await p.listModels(cancel)).where((m) => m.startsWith('gemini')).toList()..sort();
          } catch (_) {}
        } else if (p is OllamaProvider) {
          try {
            _models = await p.listModels(cancel);
          } catch (_) {}
        }
      }
    } catch (e) {
      _testResult = 'Failed: $e';
    }
    if (mounted) setState(() => _testing = false);
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final st = s.settings;
    return PageBody(children: [
      const SectionTitle('Appearance'),
      SegmentedButton<ThemePref>(
        segments: const [
          ButtonSegment(value: ThemePref.system, label: Text('System'), icon: Icon(Icons.brightness_auto)),
          ButtonSegment(value: ThemePref.light, label: Text('Light'), icon: Icon(Icons.light_mode)),
          ButtonSegment(value: ThemePref.dark, label: Text('Dark'), icon: Icon(Icons.dark_mode)),
        ],
        selected: {st.theme},
        onSelectionChanged: (v) => s.updateSettings((x) => x.theme = v.first),
      ),
      ListTile(
        title: const Text('Text size'),
        subtitle: Slider(
          value: st.fontScale,
          min: 0.8,
          max: 1.8,
          divisions: 10,
          label: '${(st.fontScale * 100).round()}%',
          onChanged: (v) => s.updateSettings((x) => x.fontScale = v),
        ),
        trailing: Text('${(st.fontScale * 100).round()}%'),
      ),
      SwitchListTile(
        title: const Text('High contrast'),
        value: st.highContrast,
        onChanged: (v) => s.updateSettings((x) => x.highContrast = v),
      ),
      const SectionTitle('AI engine for the Finder (all free)'),
      RadioGroup<AiEngine>(
        groupValue: st.engine,
        onChanged: (v) => s.updateSettings((x) => x.engine = v ?? x.engine),
        child: const Column(children: [
          RadioListTile<AiEngine>(
              value: AiEngine.none, title: Text('No AI'), subtitle: Text('The app searches and shows leads; you judge them.')),
          RadioListTile<AiEngine>(
              value: AiEngine.gemini,
              title: Text('Google Gemini (free API key)'),
              subtitle: Text('Free key from aistudio.google.com. Free tier has daily limits and Google may use what is sent.')),
          RadioListTile<AiEngine>(
              value: AiEngine.ollama,
              title: Text('Ollama on my PC (local, private)'),
              subtitle: Text('Install Ollama, run "ollama pull qwen3:8b". From the phone, use the PC\'s Wi-Fi address.')),
        ]),
      ),
      if (st.engine == AiEngine.gemini) ...[
        TextField(
          controller: _geminiKey,
          obscureText: true,
          decoration: const InputDecoration(
              labelText: 'Gemini API key', helperText: 'Stored in the system keychain', border: OutlineInputBorder()),
          onChanged: (v) => s.secrets.write(kGeminiKey, v.trim()),
        ),
        const SizedBox(height: 8),
        _ModelField(
          label: 'Gemini model',
          value: st.geminiModel,
          options: _models,
          onChanged: (v) => s.updateSettings((x) => x.geminiModel = v),
        ),
        SwitchListTile(
          title: const Text('Gemini searches the web itself (Google Search)'),
          subtitle: const Text(
              'Best results, but the free tier allows very few searches. Off = the app searches and Gemini only reads pages.'),
          value: st.geminiGoogleSearch,
          onChanged: (v) => s.updateSettings((x) => x.geminiGoogleSearch = v),
        ),
      ],
      if (st.engine == AiEngine.ollama) ...[
        TextFormField(
          initialValue: st.ollamaUrl,
          decoration: const InputDecoration(
              labelText: 'Ollama address',
              helperText: 'PC: http://localhost:11434   Phone: http://<PC Wi-Fi IP>:11434',
              border: OutlineInputBorder()),
          onChanged: (v) => s.updateSettings((x) => x.ollamaUrl = v.trim()),
        ),
        const SizedBox(height: 8),
        _ModelField(
          label: 'Ollama model',
          value: st.ollamaModel,
          options: _models,
          onChanged: (v) => s.updateSettings((x) => x.ollamaModel = v),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 4),
          child: Text('Suggested: qwen3:4b (8 GB RAM), qwen3:8b (16 GB RAM or 8 GB GPU), qwen3:14b (12 GB+ GPU). '
              'Qwen reads Korean, Japanese and Chinese well.'),
        ),
      ],
      Row(children: [
        FilledButton.icon(
          onPressed: _testing ? null : () => _test(s),
          icon: const Icon(Icons.network_check),
          label: const Text('Test connection'),
        ),
        const SizedBox(width: 12),
        Expanded(child: Text(_testResult)),
      ]),
      const SectionTitle('Web search backend (used when the app searches)'),
      RadioGroup<SearchBackend>(
        groupValue: st.searchBackend,
        onChanged: (v) => s.updateSettings((x) => x.searchBackend = v ?? x.searchBackend),
        child: const Column(children: [
          RadioListTile<SearchBackend>(
              value: SearchBackend.duckduckgo,
              title: Text('DuckDuckGo (no key)'),
              subtitle: Text('May ask for a bot check if used heavily.')),
          RadioListTile<SearchBackend>(
              value: SearchBackend.ollamaWeb, title: Text('Ollama web search (free account key)')),
          RadioListTile<SearchBackend>(
              value: SearchBackend.searxng, title: Text('SearXNG (your own or a public instance)')),
        ]),
      ),
      if (st.searchBackend == SearchBackend.ollamaWeb)
        TextField(
          controller: _ollamaKey,
          obscureText: true,
          decoration: const InputDecoration(
              labelText: 'Ollama API key (ollama.com/settings/keys)', border: OutlineInputBorder()),
          onChanged: (v) => s.secrets.write(kOllamaKey, v.trim()),
        ),
      if (st.searchBackend == SearchBackend.searxng)
        TextFormField(
          initialValue: st.searxngUrl,
          decoration: const InputDecoration(
              labelText: 'SearXNG address', hintText: 'https://searx.example.org', border: OutlineInputBorder()),
          onChanged: (v) => s.updateSettings((x) => x.searxngUrl = v.trim()),
        ),
      const SectionTitle('Limits per Finder run (hard stop)'),
      _NumberTile(
          label: 'Max web searches',
          value: st.maxSearches,
          min: 1,
          max: 40,
          onChanged: (v) => s.updateSettings((x) => x.maxSearches = v)),
      _NumberTile(
          label: 'Max pages to read',
          value: st.maxPagesToRead,
          min: 1,
          max: 30,
          onChanged: (v) => s.updateSettings((x) => x.maxPagesToRead = v)),
      _NumberTile(
          label: 'Max AI requests',
          value: st.maxRequestsPerRun,
          min: 1,
          max: 100,
          onChanged: (v) => s.updateSettings((x) => x.maxRequestsPerRun = v)),
      _NumberTile(
          label: 'Max tokens (thousands)',
          value: st.maxTokensPerRun ~/ 1000,
          min: 10,
          max: 5000,
          step: 10,
          onChanged: (v) => s.updateSettings((x) => x.maxTokensPerRun = v * 1000)),
      const SectionTitle('Checking results'),
      SwitchListTile(
        title: const Text('Open each source page and verify it'),
        subtitle: const Text('Marks results Verified / Partly verified / Unverified'),
        value: st.verifySources,
        onChanged: (v) => s.updateSettings((x) => x.verifySources = v),
      ),
      SwitchListTile(
        title: const Text('Strict quote check'),
        subtitle: const Text('Drop a result when neither its quote nor its chapter number is on the cited page'),
        value: st.strictQuoteCheck,
        onChanged: (v) => s.updateSettings((x) => x.strictQuoteCheck = v),
      ),
      SwitchListTile(
        title: const Text('Check chapter numbers against AniList / MangaUpdates'),
        subtitle: const Text('Flags chapters beyond the known length of a series'),
        value: st.useMetadataCheck,
        onChanged: (v) => s.updateSettings((x) => x.useMetadataCheck = v),
      ),
      const SectionTitle('Privacy'),
      SwitchListTile(
        title: const Text('Send my list to the AI'),
        subtitle: const Text(
            'Titles and chapter numbers only (no tags or notes). Off = never sent; the app filters results locally.'),
        value: st.sendListToAi,
        onChanged: (v) => s.updateSettings((x) => x.sendListToAi = v),
      ),
      ListTile(
        leading: const Icon(Icons.privacy_tip_outlined),
        title: const Text('How my data is handled'),
        onTap: () => showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
            content: const SingleChildScrollView(child: Text(kPrivacyText)),
            actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
          ),
        ),
      ),
      const SectionTitle('Browser'),
      DropdownButtonFormField<String>(
        initialValue: _searchEngines.containsKey(st.browserSearch) ? st.browserSearch : _searchEngines.keys.first,
        decoration: const InputDecoration(labelText: 'Search engine for the address bar', border: OutlineInputBorder()),
        items: [
          for (final e in _searchEngines.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
        ],
        onChanged: (v) => s.updateSettings((x) => x.browserSearch = v ?? x.browserSearch),
      ),
      SwitchListTile(
        title: const Text('Block images in the built-in browser'),
        subtitle: const Text('Saves data; applies to newly opened tabs (Android)'),
        value: st.browserBlockImages,
        onChanged: (v) => s.updateSettings((x) => x.browserBlockImages = v),
      ),
      const SectionTitle('Convenience'),
      SwitchListTile(
        title: const Text('Show a pick of the day'),
        value: st.dailyPick,
        onChanged: (v) => s.updateSettings((x) => x.dailyPick = v),
      ),
      SwitchListTile(
        title: const Text('Watch the clipboard for lists'),
        subtitle: const Text('When you come back to the app with a copied list, offer to import it'),
        value: st.clipboardWatcher,
        onChanged: (v) => s.updateSettings((x) => x.clipboardWatcher = v),
      ),
      const SectionTitle('Finder memory'),
      ListTile(
        title: Text(
            'Remembered results per theme: ${s.data.shownByTheme.values.fold<int>(0, (a, v) => a + v.length)}'),
        subtitle: const Text('"Find more" skips these. Clear to see them again.'),
        trailing: TextButton(onPressed: s.forgetThemeMemory, child: const Text('Clear')),
      ),
      ListTile(
        title: Text('Not interested: ${s.data.dismissed.length} chapters, ${s.data.dismissedSeries.length} series'),
        trailing: TextButton(
          onPressed: () {
            s.data.dismissed.clear();
            s.data.dismissedSeries.clear();
            s.updateSettings((_) {});
          },
          child: const Text('Clear'),
        ),
      ),
      ListTile(
        title: Text('Cached AI answers: ${s.data.aiCache.length}'),
        subtitle: const Text('Repeated identical searches reuse these instead of asking again'),
        trailing: TextButton(onPressed: s.clearAiCache, child: const Text('Clear')),
      ),
      ListTile(
        title: Text('Scene library: ${s.data.scenes.length} confirmed finds'),
        trailing: TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const _SceneLibrary())),
          child: const Text('Open'),
        ),
      ),
      ListTile(
        title: const Text('Fetch alternate titles for my list'),
        subtitle: const Text(
            'Looks up Korean/Japanese/English names on AniList and MangaUpdates (free) to improve exclusion'),
        trailing: TextButton(onPressed: () => _fetchAliases(context, s), child: const Text('Run')),
      ),
      const SectionTitle('Data'),
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton.icon(
          onPressed: () async {
            final p = await s.store.backupNow(s.data);
            if (context.mounted) toast(context, 'Backup written: $p');
          },
          icon: const Icon(Icons.backup_outlined),
          label: const Text('Backup now'),
        ),
        OutlinedButton.icon(
          onPressed: () async {
            try {
              final p = await saveTextFile('manhwa-toolkit-backup.json', jsonEncode(s.data.toJson()));
              if (p != null && context.mounted) toast(context, 'Saved $p');
            } catch (e) {
              if (context.mounted) toast(context, 'Could not save: $e');
            }
          },
          icon: const Icon(Icons.save_alt),
          label: const Text('Export everything'),
        ),
        OutlinedButton.icon(
          onPressed: () async {
            final f = await pickTextFile(['json']);
            if (f == null || !context.mounted) return;
            if (!await confirm(context, 'Restore backup?', 'This replaces all data in the app with "${f.$1}".',
                ok: 'Restore')) {
              return;
            }
            try {
              final d = AppData.fromJson((jsonDecode(f.$2) as Map).cast<String, dynamic>());
              s.replaceData(d);
              if (context.mounted) toast(context, 'Restored.');
            } catch (e) {
              if (context.mounted) toast(context, 'Not a valid backup: $e');
            }
          },
          icon: const Icon(Icons.restore),
          label: const Text('Restore backup'),
        ),
        OutlinedButton.icon(
          onPressed: () => copyText(
              context,
              appLog.diagnostics(extra: {
                'data folder': s.store.dir.path,
                'list size': '${s.data.list.length}',
                'engine': st.engine.name,
                'search': st.searchBackend.name,
              }),
              what: 'Diagnostics copied (keys removed)'),
          icon: const Icon(Icons.bug_report_outlined),
          label: const Text('Copy diagnostics'),
        ),
      ]),
      const SizedBox(height: 8),
      Text('Data folder: ${s.store.dir.path}', style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(height: 8),
      const Text(
          'Shortcuts: Space = pick, Ctrl+Enter = search, Ctrl+1..5 = switch tab, Ctrl+Z / Ctrl+Y = undo / redo list edits.'),
    ]);
  }

  static const Map<String, String> _searchEngines = {
    'https://duckduckgo.com/?q=%s': 'DuckDuckGo',
    'https://www.google.com/search?q=%s': 'Google',
    'https://www.bing.com/search?q=%s': 'Bing',
    'https://search.naver.com/search.naver?query=%s': 'Naver (Korean)',
    'https://www.baidu.com/s?wd=%s': 'Baidu (Chinese)',
  };

  Future<void> _fetchAliases(BuildContext context, AppState s) async {
    final cancel = CancelToken();
    final client = MetadataClient(cancel);
    var done = 0;
    final found = <String, String>{};
    final total = s.data.list.length;
    final ctrl = StreamController<String>();
    final dialog = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: const Text('Fetching alternate titles'),
        content: StreamBuilder<String>(stream: ctrl.stream, builder: (c, snap) => Text(snap.data ?? 'Starting...')),
        actions: [
          TextButton(
              onPressed: () {
                cancel.cancel();
                Navigator.pop(c);
              },
              child: const Text('Stop')),
        ],
      ),
    );
    for (final m in List.of(s.data.list)) {
      if (cancel.isCancelled) break;
      ctrl.add('$done / $total: ${m.title}');
      try {
        var meta = SeriesMeta.fromJson(s.data.metadata[m.key]);
        meta ??= await client.lookup(m.title);
        if (meta != null) {
          s.data.metadata[m.key] = meta.toJson();
          for (final a in meta.altTitles) {
            if (a.trim().isNotEmpty && !s.data.aliases.aliasToTitle.containsKey(a)) found[a] = m.title;
          }
        }
      } catch (e) {
        if (e is CancelledException) break;
      }
      done++;
    }
    final before = s.data.aliases.aliasToTitle.length;
    s.learnAliases(found);
    final learned = s.data.aliases.aliasToTitle.length - before;
    if (!cancel.isCancelled && context.mounted) Navigator.of(context, rootNavigator: true).pop();
    await dialog;
    await ctrl.close();
    if (context.mounted) toast(context, 'Checked $done series, learned $learned new alternate titles.');
  }
}

class _ModelField extends StatelessWidget {
  final String label;
  final String value;
  final List<String> options;
  final ValueChanged<String> onChanged;
  const _ModelField({required this.label, required this.value, required this.options, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      Expanded(
        child: TextFormField(
          key: ValueKey('$label:${options.length}'),
          initialValue: value,
          decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
          onChanged: (v) => onChanged(v.trim()),
        ),
      ),
      if (options.isNotEmpty)
        PopupMenuButton<String>(
          tooltip: 'Pick from available models',
          icon: const Icon(Icons.arrow_drop_down_circle_outlined),
          onSelected: onChanged,
          itemBuilder: (c) => [for (final o in options) PopupMenuItem(value: o, child: Text(o))],
        ),
    ]);
  }
}

class _NumberTile extends StatelessWidget {
  final String label;
  final int value;
  final int min;
  final int max;
  final int step;
  final ValueChanged<int> onChanged;
  const _NumberTile(
      {required this.label, required this.value, required this.min, required this.max, this.step = 1, required this.onChanged});

  @override
  Widget build(BuildContext context) => ListTile(
        title: Text(label),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
              tooltip: 'Less', onPressed: value - step < min ? null : () => onChanged(value - step), icon: const Icon(Icons.remove)),
          SizedBox(width: 48, child: Text('$value', textAlign: TextAlign.center)),
          IconButton(
              tooltip: 'More', onPressed: value + step > max ? null : () => onChanged(value + step), icon: const Icon(Icons.add)),
        ]),
      );
}

class _SceneLibrary extends StatelessWidget {
  const _SceneLibrary();

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final items = s.data.scenes.reversed.toList();
    return Scaffold(
      appBar: AppBar(title: Text('Scene library (${items.length})')),
      body: items.isEmpty
          ? const Center(child: Text('Confirmed finds from the Finder are kept here.'))
          : ListView.builder(
              itemCount: items.length,
              itemBuilder: (c, i) {
                final r = items[i];
                return ListTile(
                  title: Text('${r.title} - ch ${r.chapter}'),
                  subtitle: Text([r.sceneSummary, r.themeMatched].where((x) => x.isNotEmpty).join('\n')),
                  trailing: r.sourceUrl == null
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.open_in_new),
                          onPressed: () {
                            Navigator.pop(c);
                            s.openInBrowser(r.sourceUrl!);
                          }),
                );
              },
            ),
    );
  }
}
