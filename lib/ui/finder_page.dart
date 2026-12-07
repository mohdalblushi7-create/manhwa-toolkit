/// Part B: the Finder.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/finder_models.dart';
import '../core/text_utils.dart';
import '../services/finder_engine.dart';
import '../services/settings.dart';
import '../state.dart';
import 'common.dart';

class FinderPage extends StatefulWidget {
  const FinderPage({super.key});

  @override
  State<FinderPage> createState() => FinderPageState();
}

class FinderPageState extends State<FinderPage> {
  final _theme = TextEditingController();
  final _inferred = TextEditingController();
  Timer? _ticker;
  bool _showLog = false;

  @override
  void dispose() {
    _theme.dispose();
    _inferred.dispose();
    _ticker?.cancel();
    super.dispose();
  }

  List<String> get _themes => _theme.text
      .split('\n')
      .map((t) => t.trim())
      .where((t) => t.isNotEmpty && t.toLowerCase() != 'auto')
      .toList();

  /// Starts a search (Ctrl+Enter).
  Future<void> search({bool more = false, bool refresh = false, List<String>? themesOverride}) async {
    final s = AppScope.read(context);
    if (s.finder?.running == true) return;
    final st = s.settings;
    final themes = themesOverride ?? _themes;
    if (themes.isEmpty && st.engine == AiEngine.none) {
      toast(context,
          'Type a theme or scene first. (Inferring a theme from your list needs Gemini or Ollama - see Settings.)');
      return;
    }
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
      if (s.finder?.running != true) _ticker?.cancel();
    });
    await s.runFinder(FinderRequest(
      themes: themes,
      count: st.resultCount,
      languages: st.languages,
      rawOnly: st.rawOnly,
      strict: st.strict,
      capturedEvidence: [for (final c in s.captured) 'URL: ${c.$1}\n${c.$2}'],
      forceRefresh: refresh || more,
    ));
    final inferred = s.finder?.outcome?.inferredTheme;
    if (inferred != null && mounted) setState(() => _inferred.text = inferred);
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final st = s.settings;
    final run = s.finder;
    final running = run?.running == true;
    final outcome = run?.outcome;
    return PageBody(children: [
      if (st.engine == AiEngine.none)
        Card(
          color: Theme.of(context).colorScheme.secondaryContainer,
          child: ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('No AI engine is set up'),
            subtitle: const Text(
                'The Finder will search the web and show leads (pages that mention your scene and chapter numbers) '
                'for you to check. For chapter-level answers, set up the free Gemini key or Ollama in Settings.'),
            trailing: TextButton(onPressed: () => s.goToTab(4), child: const Text('Settings')),
          ),
        ),
      TextField(
        controller: _theme,
        minLines: 2,
        maxLines: 8,
        textInputAction: TextInputAction.newline,
        decoration: const InputDecoration(
          labelText: 'Theme or scene (one per line for several)',
          hintText:
              'e.g. the heroine slaps the crown prince in front of the court\nLeave empty (or type "auto") to infer it from your list',
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        FilledButton.icon(
          onPressed: running ? null : () => search(),
          icon: const Icon(Icons.search),
          label: const Text('Search  (Ctrl+Enter)'),
        ),
        OutlinedButton.icon(
          onPressed: running || outcome == null ? null : () => search(more: true),
          icon: const Icon(Icons.playlist_add),
          label: const Text('Find more'),
        ),
        if (running)
          FilledButton.tonalIcon(onPressed: s.cancelFinder, icon: const Icon(Icons.stop), label: const Text('Cancel')),
        DropdownButton<int>(
          value: [3, 5, 8, 10, 15, 20, 30].contains(st.resultCount) ? st.resultCount : 8,
          items: [for (final n in [3, 5, 8, 10, 15, 20, 30]) DropdownMenuItem(value: n, child: Text('$n results'))],
          onChanged: (v) => s.updateSettings((x) => x.resultCount = v ?? x.resultCount),
        ),
        FilterChip(
          label: const Text('Strict (confirmed only)'),
          selected: st.strict,
          onSelected: (v) => s.updateSettings((x) => x.strict = v),
        ),
        FilterChip(
          label: const Text('Prefer raw sources'),
          selected: st.rawOnly,
          onSelected: (v) => s.updateSettings((x) => x.rawOnly = v),
        ),
        ActionChip(
          avatar: const Icon(Icons.translate, size: 18),
          label: Text(st.languages.isEmpty ? 'Languages: any' : 'Languages: ${st.languages.join(', ')}'),
          onPressed: () => _languages(context, s),
        ),
      ]),
      if (s.captured.isNotEmpty) ...[
        const SectionTitle('Captured pages (sent to the AI as extra evidence)'),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (var i = 0; i < s.captured.length; i++)
            InputChip(
              label: Text(Uri.tryParse(s.captured[i].$1)?.host ?? s.captured[i].$1),
              onDeleted: () => s.removeCapture(i),
            ),
        ]),
      ],
      if (run != null) _Progress(run: run, showLog: _showLog, onToggleLog: () => setState(() => _showLog = !_showLog)),
      if (outcome?.inferredTheme != null) ...[
        const SectionTitle('Inferred theme'),
        TextField(
          controller: _inferred,
          maxLines: 3,
          decoration: const InputDecoration(
              border: OutlineInputBorder(), helperText: 'Edit it and re-run if it is not quite right'),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: running
                ? null
                : () {
                    _theme.text = _inferred.text;
                    search(themesOverride: [_inferred.text]);
                  },
            icon: const Icon(Icons.replay),
            label: const Text('Re-run with this theme'),
          ),
        ),
      ],
      if (outcome != null) ..._results(context, s, outcome),
      SectionTitle('Saved searches (${s.data.searches.length})',
          trailing: s.data.searches.isEmpty
              ? null
              : TextButton(onPressed: () => _history(context, s), child: const Text('Open'))),
      for (final r in s.data.searches.take(3))
        ListTile(
          dense: true,
          leading: const Icon(Icons.history),
          title: Text(r.themes.join(' | '), maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text('${formatStamp(r.at)} - ${plural(r.results.length, 'result')} - ${r.engine}'),
          trailing: IconButton(
            tooltip: 'Run again',
            icon: const Icon(Icons.replay),
            onPressed: running
                ? null
                : () {
                    _theme.text = r.themes.join('\n');
                    search(themesOverride: r.themes);
                  },
          ),
        ),
    ]);
  }

  List<Widget> _results(BuildContext context, AppState s, FinderOutcome out) {
    return [
      SectionTitle('Results (${out.results.length})',
          trailing: PopupMenuButton<String>(
            tooltip: 'Export results',
            icon: const Icon(Icons.ios_share),
            onSelected: (fmt) async {
              if (fmt == 'copy') {
                await copyText(context, exportResults(out.results, out.unconfirmed, 'txt'));
                return;
              }
              try {
                final p = await saveTextFile('finder-results.$fmt', exportResults(out.results, out.unconfirmed, fmt));
                if (p != null && context.mounted) toast(context, 'Saved $p');
              } catch (e) {
                if (context.mounted) toast(context, 'Could not save: $e');
              }
            },
            itemBuilder: (c) => const [
              PopupMenuItem(value: 'copy', child: Text('Copy all')),
              PopupMenuItem(value: 'txt', child: Text('Export .txt')),
              PopupMenuItem(value: 'csv', child: Text('Export .csv')),
              PopupMenuItem(value: 'json', child: Text('Export .json')),
            ],
          )),
      if (out.removedOnList > 0)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text('${plural(out.removedOnList, 'result')} removed for being on your list.',
              style: TextStyle(color: Theme.of(context).colorScheme.primary)),
        ),
      for (final w in out.warnings.take(5)) Text('Note: $w', style: Theme.of(context).textTheme.bodySmall),
      if (out.results.isEmpty && out.leads.isEmpty)
        const Padding(
          padding: EdgeInsets.all(16),
          child: Text('No new confirmed chapters this time. Try "Find more", a looser setting, or different wording.'),
        ),
      for (final r in out.results)
        _ResultCard(
          state: s,
          r: r,
          onMore: () {
            final base = r.themeMatched.isEmpty ? _theme.text : r.themeMatched;
            _theme.text = '$base\nsimilar to: ${r.sceneSummary}';
            search();
          },
        ),
      if (out.unconfirmed.isNotEmpty) ...[
        SectionTitle('Unconfirmed (${out.unconfirmed.length}) - fits, but the chapter number could not be verified'),
        for (final u in out.unconfirmed)
          Card(
            child: ListTile(
              title: Text(u.title),
              subtitle: Text([u.whyItFits, if (u.altTitles.isNotEmpty) 'Also: ${u.altTitles.join(', ')}']
                  .where((x) => x.isNotEmpty)
                  .join('\n')),
              trailing: u.sourceUrl == null
                  ? null
                  : IconButton(
                      tooltip: 'Open source',
                      icon: const Icon(Icons.open_in_new),
                      onPressed: () => s.openInBrowser(u.sourceUrl!)),
            ),
          ),
      ],
      if (out.leads.isNotEmpty) ...[
        SectionTitle('Leads (${out.leads.length}) - pages to check yourself'),
        for (final l in out.leads)
          Card(
            child: ListTile(
              title: Text(l.title, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text([
                if (l.chapters.isNotEmpty) 'Chapters mentioned: ${l.chapters.join(', ')}',
                l.snippet.length > 300 ? '${l.snippet.substring(0, 300)}...' : l.snippet,
                l.url,
              ].join('\n')),
              isThreeLine: true,
              onTap: () => s.openInBrowser(l.url),
            ),
          ),
      ],
    ];
  }

  Future<void> _languages(BuildContext context, AppState s) async {
    const all = {
      'ko': 'Korean',
      'ja': 'Japanese',
      'zh': 'Chinese',
      'en': 'English',
      'th': 'Thai',
      'id': 'Indonesian',
      'es': 'Spanish',
      'pt': 'Portuguese',
      'ru': 'Russian',
      'vi': 'Vietnamese',
      'fr': 'French',
    };
    final sel = {...s.settings.languages};
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('Preferred source languages'),
          content: Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in all.entries)
              FilterChip(
                label: Text(e.value),
                selected: sel.contains(e.key),
                onSelected: (v) => set(() => v ? sel.add(e.key) : sel.remove(e.key)),
              ),
          ]),
          actions: [
            TextButton(onPressed: () => set(sel.clear), child: const Text('Any')),
            FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done')),
          ],
        ),
      ),
    );
    s.updateSettings((x) => x.languages = sel.toList());
  }

  void _history(BuildContext context, AppState s) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(title: const Text('Saved searches')),
        body: ListView.builder(
          itemCount: s.data.searches.length,
          itemBuilder: (c, i) {
            final r = s.data.searches[i];
            return ExpansionTile(
              title: Text(r.themes.join(' | '), maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text('${formatStamp(r.at)} - ${plural(r.results.length, 'result')} - ${r.engine}'),
              children: [
                for (final x in r.results)
                  ListTile(
                    dense: true,
                    title: Text('${x.title} - ch ${x.chapter}'),
                    subtitle: Text(x.sceneSummary),
                    trailing: x.sourceUrl == null
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.open_in_new),
                            onPressed: () {
                              Navigator.pop(c);
                              s.openInBrowser(x.sourceUrl!);
                            }),
                  ),
                OverflowBar(children: [
                  TextButton(
                    onPressed: () => copyText(c, exportResults(r.results, r.unconfirmed, 'txt')),
                    child: const Text('Copy'),
                  ),
                  TextButton(
                    onPressed: () {
                      Navigator.pop(c);
                      _theme.text = r.themes.join('\n');
                      search(themesOverride: r.themes);
                    },
                    child: const Text('Run again'),
                  ),
                ]),
              ],
            );
          },
        ),
      ),
    ));
  }
}

class _Progress extends StatelessWidget {
  final FinderRunState run;
  final bool showLog;
  final VoidCallback onToggleLog;
  const _Progress({required this.run, required this.showLog, required this.onToggleLog});

  @override
  Widget build(BuildContext context) {
    final p = run.progress;
    final theme = Theme.of(context);
    final last = run.log.isEmpty ? 'Starting...' : run.log.last;
    final status = run.error ?? (run.running ? (last.length > 9 ? last.substring(9) : last) : 'Finished');
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (run.running) const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(status, style: run.error != null ? TextStyle(color: theme.colorScheme.error) : null),
          const SizedBox(height: 4),
          Wrap(spacing: 16, children: [
            Text('Time: ${formatDuration(run.elapsed)}'),
            Text('AI requests: ${p?.requests ?? 0}'),
            Text('Tokens: ~${p?.tokens ?? 0}'),
            Text('Searches: ${p?.searches ?? 0}'),
            Text('Pages read: ${p?.pages ?? 0}'),
            const Text('Cost: free tier'),
          ]),
          TextButton.icon(
            onPressed: onToggleLog,
            icon: Icon(showLog ? Icons.expand_less : Icons.expand_more),
            label: Text(showLog ? 'Hide log' : 'Show log'),
          ),
          if (showLog)
            Container(
              height: 220,
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              color: theme.colorScheme.surfaceContainerHighest,
              child: ListView.builder(
                reverse: true,
                itemCount: run.log.length,
                itemBuilder: (c, i) => SelectableText(run.log[run.log.length - 1 - i],
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
              ),
            ),
        ]),
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  final AppState state;
  final FinderResult r;
  final VoidCallback onMore;
  const _ResultCard({required this.state, required this.r, required this.onMore});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (Color vColor, IconData vIcon) = switch (r.verification) {
      Verification.verified => (Colors.green.shade700, Icons.verified),
      Verification.partly => (Colors.orange.shade700, Icons.rule),
      Verification.unverified => (Colors.red.shade700, Icons.help_outline),
      Verification.notChecked => (theme.colorScheme.outline, Icons.remove_circle_outline),
    };
    final Color cColor = switch (r.confidence) {
      Confidence.high => Colors.green.shade700,
      Confidence.medium => Colors.orange.shade700,
      Confidence.low => Colors.red.shade700,
    };
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SelectableText(r.title, style: theme.textTheme.titleLarge),
                if (r.altTitles.isNotEmpty) Text(r.altTitles.join(' / '), style: theme.textTheme.bodySmall),
              ]),
            ),
            Text('Ch. ${r.chapter}',
                style: theme.textTheme.headlineSmall
                    ?.copyWith(color: theme.colorScheme.primary, fontWeight: FontWeight.bold)),
          ]),
          const SizedBox(height: 8),
          if (r.sceneSummary.isNotEmpty) Text(r.sceneSummary, style: theme.textTheme.bodyLarge),
          if (r.numberingNote.isNotEmpty) Text('Numbering: ${r.numberingNote}', style: theme.textTheme.bodySmall),
          if (r.themeMatched.isNotEmpty) Text('Theme: ${r.themeMatched}', style: theme.textTheme.bodySmall),
          if (r.evidenceQuote.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('"${r.evidenceQuote}"',
                  style: theme.textTheme.bodyMedium?.copyWith(fontStyle: FontStyle.italic)),
            ),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            Tooltip(
              message: r.verificationNote.isEmpty ? 'How the app checked the source page' : r.verificationNote,
              child: Chip(
                avatar: Icon(vIcon, color: vColor, size: 18),
                label: Text(verificationLabel(r.verification)),
              ),
            ),
            Chip(label: Text('Confidence: ${r.confidence.name}'), side: BorderSide(color: cColor)),
            if (r.sourceLanguage.isNotEmpty)
              Chip(avatar: const Icon(Icons.language, size: 18), label: Text(r.sourceLanguage)),
            if (r.sourceUrl != null) Chip(label: Text(Uri.tryParse(r.sourceUrl!)?.host ?? 'source')),
          ]),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (r.sourceUrl != null)
              FilledButton.tonalIcon(
                onPressed: () => state.openInBrowser(r.sourceUrl!),
                icon: const Icon(Icons.open_in_browser),
                label: const Text('Open source'),
              ),
            OutlinedButton.icon(
              onPressed: () async {
                final tag = await promptText(context, 'Add to my list', hint: 'Optional tag, e.g. gold', ok: 'Add');
                if (tag == null) return;
                state.addResultToList(r, tag);
                if (context.mounted) toast(context, 'Added "${r.title}" chapter ${r.chapter} to your list.');
              },
              icon: const Icon(Icons.playlist_add),
              label: const Text('Add to my list'),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                final whole = await showDialog<bool>(
                  context: context,
                  builder: (c) => SimpleDialog(title: const Text('Not interested'), children: [
                    SimpleDialogOption(
                        onPressed: () => Navigator.pop(c, false), child: const Text('Never show this chapter again')),
                    SimpleDialogOption(
                        onPressed: () => Navigator.pop(c, true), child: const Text('Never show this series again')),
                  ]),
                );
                if (whole != null) state.dismissResult(r, wholeSeries: whole);
              },
              icon: const Icon(Icons.thumb_down_alt_outlined),
              label: const Text('Not interested'),
            ),
            OutlinedButton.icon(
                onPressed: () => copyText(context, r.copyText), icon: const Icon(Icons.copy), label: const Text('Copy')),
            OutlinedButton.icon(
                onPressed: onMore, icon: const Icon(Icons.auto_awesome), label: const Text('Find more like this')),
          ]),
        ]),
      ),
    );
  }
}
