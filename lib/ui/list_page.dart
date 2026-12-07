/// "My list": paste/import, editable list, search, lookup, problems,
/// duplicates, aliases, stats, export.
library;

import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/exclusion.dart';
import '../core/filter.dart';
import '../core/models.dart';
import '../core/parser.dart';
import '../core/text_utils.dart';
import '../state.dart';
import 'common.dart';

class ListPage extends StatefulWidget {
  const ListPage({super.key});

  @override
  State<ListPage> createState() => _ListPageState();
}

class _ListPageState extends State<ListPage> {
  final _search = TextEditingController();
  String _q = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final q = _q.trim().toLowerCase();
    final qKey = titleKey(_q);
    final items = q.isEmpty
        ? s.data.list
        : s.data.list
            .where((m) =>
                m.title.toLowerCase().contains(q) ||
                (qKey.isNotEmpty && m.key.contains(qKey)) ||
                m.aliases.any((a) => a.toLowerCase().contains(q)) ||
                m.allTags.any((t) => t.contains(q)))
            .toList();
    return Column(children: [
      Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            FilledButton.icon(
                onPressed: () => _pasteDialog(context, s), icon: const Icon(Icons.content_paste), label: const Text('Paste list')),
            OutlinedButton.icon(
                onPressed: () => _import(context, s), icon: const Icon(Icons.file_open_outlined), label: const Text('Import file')),
            OutlinedButton.icon(
                onPressed: () => _export(context, s), icon: const Icon(Icons.ios_share), label: const Text('Export')),
            OutlinedButton.icon(
                onPressed: () => _editDialog(context, s, null), icon: const Icon(Icons.add), label: const Text('Add')),
            IconButton(tooltip: 'Undo (Ctrl+Z)', onPressed: s.canUndo ? s.undo : null, icon: const Icon(Icons.undo)),
            IconButton(tooltip: 'Redo (Ctrl+Y)', onPressed: s.canRedo ? s.redo : null, icon: const Icon(Icons.redo)),
            PopupMenuButton<String>(
              tooltip: 'More tools',
              icon: const Icon(Icons.more_horiz),
              onSelected: (v) {
                switch (v) {
                  case 'lookup':
                    _lookupDialog(context, s);
                  case 'problems':
                    _problemsDialog(context, s);
                  case 'dupes':
                    _dupesDialog(context, s);
                  case 'aliases':
                    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AliasPage()));
                  case 'stats':
                    _statsDialog(context, s);
                }
              },
              itemBuilder: (c) => [
                const PopupMenuItem(value: 'lookup', child: Text('Is this in my list?')),
                PopupMenuItem(value: 'problems', child: Text('Problems from last import (${s.problems.length})')),
                const PopupMenuItem(value: 'dupes', child: Text('Find duplicate series')),
                const PopupMenuItem(value: 'aliases', child: Text('Alias manager')),
                const PopupMenuItem(value: 'stats', child: Text('Statistics')),
              ],
            ),
          ]),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: TextField(
          controller: _search,
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: 'Search ${s.data.list.length} manhwa (title, alias or tag)',
            border: const OutlineInputBorder(),
            isDense: true,
            suffixIcon: _q.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear',
                    icon: const Icon(Icons.clear),
                    onPressed: () => setState(() {
                      _search.clear();
                      _q = '';
                    }),
                  ),
          ),
          onChanged: (v) => setState(() => _q = v),
        ),
      ),
      if (s.problems.any((p) => p.fatal))
        MaterialBanner(
          content: Text('${s.problems.where((p) => p.fatal).length} line(s) could not be read in the last import.'),
          leading: const Icon(Icons.warning_amber),
          actions: [TextButton(onPressed: () => _problemsDialog(context, s), child: const Text('Show'))],
        ),
      Expanded(
        child: items.isEmpty
            ? Center(child: Text(s.data.list.isEmpty ? 'No manhwa yet. Paste or import your list.' : 'No matches.'))
            : ListView.builder(
                padding: const EdgeInsets.only(bottom: 96),
                itemCount: items.length,
                itemBuilder: (c, i) =>
                    _SeriesTile(state: s, m: items[i], onEdit: () => _editDialog(context, s, items[i])),
              ),
      ),
    ]);
  }

  Future<void> _pasteDialog(BuildContext context, AppState s) async {
    final ctrl = TextEditingController();
    var replace = s.data.list.isEmpty;
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('Paste your list'),
          content: SizedBox(
            width: 640,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('One manhwa per line:  Title: 16, 17, 22-25, 55 (gold), 60-62 (final arc)'),
              const SizedBox(height: 8),
              TextField(
                controller: ctrl,
                autofocus: true,
                maxLines: 14,
                minLines: 8,
                style: const TextStyle(fontFamily: 'monospace'),
                decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'Paste here...'),
              ),
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Merge into my list')),
                  ButtonSegment(value: true, label: Text('Replace my list')),
                ],
                selected: {replace},
                onSelectionChanged: (v) => set(() => replace = v.first),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final r = s.importText(ctrl.text, replace: replace);
                Navigator.pop(c);
                _reportImport(context, s, r);
              },
              child: const Text('Import'),
            ),
          ],
        ),
      ),
    );
  }

  void _reportImport(BuildContext context, AppState s, ParseResult r) {
    final bad = r.problems.where((p) => p.fatal).length;
    toast(
        context,
        'Read ${plural(r.manhwas.length, 'manhwa')}, ${plural(r.entryCount, 'entry')}'
        '${bad > 0 ? ', $bad line(s) skipped' : ''}.',
        action: r.problems.isEmpty
            ? SnackBarAction(label: 'Undo', onPressed: s.undo)
            : SnackBarAction(label: 'Details', onPressed: () => _problemsDialog(context, s)));
  }

  Future<void> _import(BuildContext context, AppState s) async {
    try {
      final f = await pickTextFile(['txt', 'csv', 'json']);
      if (f == null || !context.mounted) return;
      final (name, text) = f;
      final replace = s.data.list.isEmpty ||
          await confirm(context, 'Replace your list?',
              'Choose Replace to replace your current list with "$name", or Cancel to merge it in.',
              ok: 'Replace');
      ParseResult r;
      if (name.toLowerCase().endsWith('.csv')) {
        r = s.importCsv(text, replace: replace);
      } else if (name.toLowerCase().endsWith('.json')) {
        final j = jsonDecode(text);
        final items = (j is Map ? j['list'] : j) as List;
        final lines =
            items.whereType<Map>().map((m) => Manhwa.fromJson(m.cast<String, dynamic>()).toLine()).join('\n');
        r = s.importText(lines, replace: replace);
      } else {
        r = s.importText(text, replace: replace);
      }
      if (context.mounted) _reportImport(context, s, r);
    } catch (e) {
      if (context.mounted) toast(context, 'Could not import: $e');
    }
  }

  Future<void> _export(BuildContext context, AppState s) async {
    final fmt = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(title: const Text('Export list as'), children: [
        SimpleDialogOption(
            onPressed: () => Navigator.pop(c, 'txt'), child: const Text('Text (.txt) - same format you paste')),
        SimpleDialogOption(onPressed: () => Navigator.pop(c, 'csv'), child: const Text('Spreadsheet (.csv)')),
        SimpleDialogOption(onPressed: () => Navigator.pop(c, 'json'), child: const Text('JSON (.json)')),
        SimpleDialogOption(onPressed: () => Navigator.pop(c, 'copy'), child: const Text('Copy as text')),
      ]),
    );
    if (fmt == null || !context.mounted) return;
    String text;
    switch (fmt) {
      case 'csv':
        final b = StringBuffer('title,chapters,aliases\n');
        for (final m in s.data.list) {
          b.writeln(
              [m.title, m.entries.map((e) => e.toLineText()).join(', '), m.aliases.join('|')].map(csvField).join(','));
        }
        text = b.toString();
      case 'json':
        text = const JsonEncoder.withIndent('  ').convert({
          'list': s.data.list.map((m) => m.toJson()).toList(),
          'aliases': s.data.aliases.toJson(),
        });
      default:
        text = listToText(s.data.list);
    }
    if (fmt == 'copy') {
      await copyText(context, text, what: 'List copied');
      return;
    }
    try {
      final path = await saveTextFile('manhwa-list.$fmt', text);
      if (path != null && context.mounted) toast(context, 'Saved $path');
    } catch (e) {
      if (context.mounted) toast(context, 'Could not save: $e');
    }
  }

  Future<void> _editDialog(BuildContext context, AppState s, Manhwa? m) async {
    final title = TextEditingController(text: m?.title ?? '');
    final chapters = TextEditingController(text: m == null ? '' : m.entries.map((e) => e.toLineText()).join(', '));
    final aliases = TextEditingController(text: m?.aliases.join('\n') ?? '');
    String? error;
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(m == null ? 'Add manhwa' : 'Edit manhwa'),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(controller: title, decoration: const InputDecoration(labelText: 'Title')),
                const SizedBox(height: 8),
                TextField(
                  controller: chapters,
                  maxLines: 4,
                  decoration: const InputDecoration(
                      labelText: 'Chapters',
                      hintText: '16, 17, 22-25, 55 (gold), S2',
                      helperText: 'Ranges, decimals, side stories and (tags) are fine'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: aliases,
                  maxLines: 3,
                  decoration: const InputDecoration(
                      labelText: 'Other names (one per line)', hintText: 'Korean / Japanese / English titles'),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(error!, style: TextStyle(color: Theme.of(c).colorScheme.error)),
                  ),
              ]),
            ),
          ),
          actions: [
            if (m != null)
              TextButton(
                onPressed: () {
                  s.deleteSeries(m);
                  Navigator.pop(c);
                  toast(context, 'Deleted "${m.title}"', action: SnackBarAction(label: 'Undo', onPressed: s.undo));
                },
                child: const Text('Delete'),
              ),
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final t = collapseWs(title.text);
                if (titleKey(t).isEmpty) {
                  set(() => error = 'Please enter a title.');
                  return;
                }
                final r = parseList('x: ${chapters.text}');
                if (r.manhwas.isEmpty) {
                  set(() => error = 'No readable chapters. ${r.problems.map((p) => p.message).join('; ')}');
                  return;
                }
                final al = aliases.text.split('\n').map(collapseWs).where((a) => a.isNotEmpty).toList();
                s.upsertSeries(
                  Manhwa(title: t, entries: r.manhwas.first.entries, aliases: al, favorite: m?.favorite ?? false),
                  replacing: m,
                );
                Navigator.pop(c);
                final skipped = r.problems.where((p) => !p.message.startsWith('reversed')).length;
                if (skipped > 0) toast(context, '$skipped chapter text(s) could not be read and were left out.');
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _lookupDialog(BuildContext context, AppState s) async {
    final t = TextEditingController();
    final c2 = TextEditingController();
    var answer = '';
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, set) {
        void check() => set(() => answer =
            t.text.trim().isEmpty ? '' : s.index.lookup([t.text], c2.text).describe(c2.text.trim()));
        return AlertDialog(
          title: const Text('Is this in my list?'),
          content: SizedBox(
            width: 480,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                  controller: t,
                  autofocus: true,
                  decoration: const InputDecoration(labelText: 'Title (any name you use)'),
                  onChanged: (_) => check()),
              TextField(
                  controller: c2,
                  decoration: const InputDecoration(labelText: 'Chapter (optional)', hintText: '45, 22-25, S2'),
                  onChanged: (_) => check()),
              const SizedBox(height: 12),
              Text(answer, style: Theme.of(c).textTheme.titleMedium),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
        );
      }),
    );
  }

  void _problemsDialog(BuildContext context, AppState s) {
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Problems (${s.problems.length})'),
        content: SizedBox(
          width: 640,
          height: 420,
          child: s.problems.isEmpty
              ? const Center(child: Text('No problems in the last import.'))
              : ListView.builder(
                  itemCount: s.problems.length,
                  itemBuilder: (c, i) {
                    final p = s.problems[i];
                    return ListTile(
                      leading: Icon(p.fatal ? Icons.error_outline : Icons.info_outline,
                          color: p.fatal ? Theme.of(c).colorScheme.error : null),
                      title: Text('Line ${p.line}: ${p.message}'),
                      subtitle: Text(p.text, maxLines: 2, overflow: TextOverflow.ellipsis),
                    );
                  },
                ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
      ),
    );
  }

  void _dupesDialog(BuildContext context, AppState s) {
    final groups = findDuplicateSeries(s.data.list, aliases: s.data.aliases);
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Possible duplicates (${groups.length})'),
        content: SizedBox(
          width: 600,
          height: 400,
          child: groups.isEmpty
              ? const Center(child: Text('No series look like duplicates.'))
              : ListView(children: [
                  for (final g in groups)
                    Card(
                      child: ListTile(
                        title: Text(g.map((m) => m.title).join('  /  ')),
                        subtitle: const Text('Merge keeps the first title and adds the others as aliases.'),
                        trailing: TextButton(
                          onPressed: () {
                            final keep = g.first;
                            var merged = keep;
                            for (final other in g.skip(1)) {
                              merged = merged.copyWith(
                                entries: dedupeEntries([...merged.entries, ...other.entries]),
                                aliases: {...merged.aliases, other.title, ...other.aliases}.toList(),
                              );
                              s.deleteSeries(other);
                            }
                            s.upsertSeries(merged, replacing: keep);
                            Navigator.pop(c);
                            toast(context, 'Merged into "${keep.title}"');
                          },
                          child: const Text('Merge'),
                        ),
                      ),
                    ),
                ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
      ),
    );
  }

  void _statsDialog(BuildContext context, AppState s) {
    final st = computeStats(s.data.list);
    final tags = st.tags.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Statistics'),
        content: SizedBox(
          width: 560,
          height: 460,
          child: ListView(children: [
            ListTile(title: const Text('Manhwa'), trailing: Text('${st.series}')),
            ListTile(title: const Text('Entries (pickable units)'), trailing: Text('${st.entries}')),
            ListTile(title: const Text('Chapters (ranges expanded)'), trailing: Text('${st.chapters}')),
            ListTile(title: const Text('Ranges / side stories'), trailing: Text('${st.ranges} / ${st.labels}')),
            ListTile(title: const Text('Picks in history'), trailing: Text('${s.data.history.length}')),
            ListTile(
                title: const Text('Marked read / skipped'),
                trailing: Text('${s.data.done.length} / ${s.data.skipped.length}')),
            const SectionTitle('Tags'),
            for (final t in tags) ListTile(dense: true, title: Text(t.key), trailing: Text('${t.value}')),
            const SectionTitle('Longest lists'),
            for (final m in st.longest)
              ListTile(dense: true, title: Text(m.title), trailing: Text('${m.chapterCount} ch')),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
      ),
    );
  }
}

class _SeriesTile extends StatelessWidget {
  final AppState state;
  final Manhwa m;
  final VoidCallback onEdit;
  const _SeriesTile({required this.state, required this.m, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final entries = m.entries.map((e) => e.toLineText()).join(', ');
    return ListTile(
      leading: IconButton(
        tooltip: m.favorite ? 'Unpin favorite' : 'Pin as favorite',
        icon: Icon(m.favorite ? Icons.star : Icons.star_border),
        onPressed: () => state.toggleFavorite(m),
      ),
      title: Text(m.title),
      subtitle: Text(entries, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: Text('${m.entries.length}', semanticsLabel: '${m.entries.length} entries'),
      onTap: onEdit,
    );
  }
}

/// Alias manager: view, add and remove alternate titles used for exclusion.
class AliasPage extends StatelessWidget {
  const AliasPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final aliases = s.data.aliases.aliasToTitle.entries.toList()..sort((a, b) => a.value.compareTo(b.value));
    final perSeries = <(String, String)>[
      for (final m in s.data.list)
        for (final a in m.aliases) (a, m.title)
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Alias manager')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final alias = await promptText(context, 'Alternate title', hint: 'e.g. 나 혼자만 레벨업');
          if (alias == null || alias.trim().isEmpty || !context.mounted) return;
          final target = await showDialog<String>(
            context: context,
            builder: (c) => SimpleDialog(
              title: const Text('It is another name for...'),
              children: [
                SizedBox(
                  width: 420,
                  height: 400,
                  child: ListView(children: [
                    for (final m in s.data.list)
                      SimpleDialogOption(onPressed: () => Navigator.pop(c, m.title), child: Text(m.title)),
                  ]),
                ),
              ],
            ),
          );
          if (target != null) s.setAlias(alias.trim(), target);
        },
        icon: const Icon(Icons.add),
        label: const Text('Add alias'),
      ),
      body: PageBody(children: [
        const Text('Aliases make exclusion work when a site uses another name (Korean, Japanese, English, '
            'romanized). The Finder learns them automatically; you can also add or remove them here.'),
        SectionTitle('Learned and added aliases (${aliases.length})'),
        if (aliases.isEmpty) const Text('None yet.'),
        for (final e in aliases)
          ListTile(
            title: Text(e.key),
            subtitle: Text('= ${e.value}'),
            trailing: IconButton(
                tooltip: 'Remove', icon: const Icon(Icons.delete_outline), onPressed: () => s.removeAlias(e.key)),
          ),
        SectionTitle('Other names stored on series (${perSeries.length})'),
        for (final p in perSeries) ListTile(dense: true, title: Text(p.$1), subtitle: Text('= ${p.$2}')),
      ]),
    );
  }
}
