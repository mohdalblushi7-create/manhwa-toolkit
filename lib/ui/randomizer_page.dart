/// Part A: the randomizer with tri-state tag filters, presets, history.
library;

import 'package:flutter/material.dart';

import '../core/filter.dart';
import '../core/models.dart';
import '../core/text_utils.dart';
import '../state.dart';
import 'common.dart';

class RandomizerPage extends StatelessWidget {
  const RandomizerPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    if (s.data.list.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.casino_outlined, size: 64),
            const SizedBox(height: 12),
            Text('Your list is empty', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            const Text('Paste or import your list on the "My list" tab, then come back to pick.',
                textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => s.goToTab(1),
              icon: const Icon(Icons.list_alt),
              label: const Text('Go to My list'),
            ),
          ]),
        ),
      );
    }
    final (n, total) = s.matchCounts();
    return PageBody(children: [
      if (s.settings.dailyPick) _DailyPick(state: s),
      _PickBar(state: s, matching: n),
      const SizedBox(height: 12),
      if (s.lastPicks.isEmpty)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Press "Pick random" (or Space) to get a manhwa and a chapter.',
                style: Theme.of(context).textTheme.bodyLarge, textAlign: TextAlign.center),
          ),
        )
      else
        for (final p in s.lastPicks) _ResultCard(state: s, pick: p),
      SectionTitle('Filters', trailing: Text('$n of $total entries match')),
      _TagFilters(state: s),
      _Presets(state: s),
      const SectionTitle('Options'),
      _Options(state: s),
      SectionTitle('History',
          trailing: TextButton(onPressed: () => _showHistory(context, s), child: const Text('Open'))),
      _HistoryPreview(state: s),
    ]);
  }

  static void _showHistory(BuildContext context, AppState s) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (c, ctrl) => _HistorySheet(state: s, controller: ctrl),
      ),
    );
  }
}

class _DailyPick extends StatelessWidget {
  final AppState state;
  const _DailyPick({required this.state});

  @override
  Widget build(BuildContext context) {
    final p = state.dailyPick();
    if (p == null) return const SizedBox.shrink();
    return Card(
      color: Theme.of(context).colorScheme.tertiaryContainer,
      child: ListTile(
        leading: const Icon(Icons.wb_sunny_outlined),
        title: Text('Pick of the day: ${p.manhwa.title}'),
        subtitle: Text('Chapter ${p.entry.display}${p.entry.notes.isEmpty ? '' : '  (${p.entry.notes.join(', ')})'}'),
        trailing: IconButton(
          tooltip: 'Copy',
          icon: const Icon(Icons.copy),
          onPressed: () => copyText(context, p.clipboardText),
        ),
      ),
    );
  }
}

class _PickBar extends StatelessWidget {
  final AppState state;
  final int matching;
  const _PickBar({required this.state, required this.matching});

  @override
  Widget build(BuildContext context) {
    void doPick({bool same = false}) {
      if (!state.pick(sameSeries: same)) {
        toast(
            context,
            matching == 0
                ? 'Nothing matches your filters. Clear some filters or reset history/skips.'
                : 'Nothing left to pick with these options.');
      }
    }

    return Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      FilledButton.icon(
        style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 18)),
        onPressed: matching == 0 ? null : () => doPick(),
        icon: const Icon(Icons.casino),
        label: Text(state.settings.pickCount > 1 ? 'Pick ${state.settings.pickCount}' : 'Pick random',
            style: const TextStyle(fontSize: 18)),
      ),
      OutlinedButton.icon(
        onPressed: state.lastPicks.isEmpty ? null : () => doPick(),
        icon: const Icon(Icons.refresh),
        label: const Text('Re-roll'),
      ),
      OutlinedButton.icon(
        onPressed: state.lastPicks.isEmpty ? null : () => doPick(same: true),
        icon: const Icon(Icons.repeat_one),
        label: const Text('Re-roll same manhwa'),
      ),
      Text('Space = pick', style: Theme.of(context).textTheme.bodySmall),
    ]);
  }
}

class _ResultCard extends StatelessWidget {
  final AppState state;
  final Pick pick;
  const _ResultCard({required this.state, required this.pick});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final m = pick.manhwa;
    final done = state.data.done.contains(pick.key);
    return Card(
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: SelectableText(m.title,
                  style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
            ),
            IconButton(
              tooltip: m.favorite ? 'Unpin favorite' : 'Pin as favorite',
              icon: Icon(m.favorite ? Icons.star : Icons.star_border),
              onPressed: () => state.toggleFavorite(m),
            ),
          ]),
          const SizedBox(height: 8),
          Semantics(
            label: 'Chapter ${pick.entry.display}',
            child: Text(pick.entry.kind == EntryKind.label ? pick.entry.display : 'Ch. ${pick.entry.display}',
                style: theme.textTheme.displayMedium
                    ?.copyWith(fontWeight: FontWeight.bold, color: theme.colorScheme.primary)),
          ),
          if (pick.entry.notes.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final n in pick.entry.notes)
                Chip(avatar: const Icon(Icons.sell_outlined, size: 16), label: Text(n)),
            ]),
          ],
          const SizedBox(height: 16),
          Text('All entries for this manhwa', style: theme.textTheme.labelLarge),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in m.entries)
              _EntryChip(
                entry: e,
                selected: e.key == pick.entry.key,
                done: state.data.done.contains(pickKey(m, e)),
              ),
          ]),
          const SizedBox(height: 16),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.tonalIcon(
              onPressed: () => state.markDone(pick, !done),
              icon: Icon(done ? Icons.check_circle : Icons.check_circle_outline),
              label: Text(done ? 'Marked read' : 'Mark as read'),
            ),
            OutlinedButton.icon(
              onPressed: () {
                state.skip(pick);
                toast(context, 'Skipped until you reset skips.');
              },
              icon: const Icon(Icons.block),
              label: const Text('Skip this one'),
            ),
            OutlinedButton.icon(
              onPressed: () => copyText(context, pick.clipboardText),
              icon: const Icon(Icons.copy),
              label: const Text('Copy'),
            ),
            OutlinedButton.icon(
              onPressed: () => state.openInBrowser(state.settings.browserSearch
                  .replaceAll('%s', Uri.encodeQueryComponent('${m.title} chapter ${pick.entry.display}'))),
              icon: const Icon(Icons.travel_explore),
              label: const Text('Look it up'),
            ),
          ]),
        ]),
      ),
    );
  }
}

class _EntryChip extends StatelessWidget {
  final ChapterEntry entry;
  final bool selected;
  final bool done;
  const _EntryChip({required this.entry, required this.selected, required this.done});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: entry.notes.isEmpty ? entry.display : '${entry.display} (${entry.notes.join(', ')})',
      child: Chip(
        label: Text(entry.display),
        avatar: done ? const Icon(Icons.check, size: 16) : null,
        backgroundColor: selected ? cs.primary : null,
        labelStyle: selected ? TextStyle(color: cs.onPrimary, fontWeight: FontWeight.bold) : null,
        side: entry.tags.isNotEmpty ? BorderSide(color: cs.tertiary) : null,
      ),
    );
  }
}

class _TagFilters extends StatelessWidget {
  final AppState state;
  const _TagFilters({required this.state});

  @override
  Widget build(BuildContext context) {
    final counts = tagCounts(state.data.list);
    final tags = counts.keys.toList()
      ..sort((a, b) {
        if (a == kNothingTag) return 1;
        if (b == kNothingTag) return -1;
        return counts[b]!.compareTo(counts[a]!);
      });
    final f = state.data.filter;
    final green = Colors.green.shade600;
    final red = Colors.red.shade600;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Tap a tag: once = include (green), twice = exclude (red), third time = clear.',
          style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(height: 8),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final t in tags)
          Builder(builder: (context) {
            final st = f.states[t];
            final color = st == TagState.include
                ? green
                : st == TagState.exclude
                    ? red
                    : null;
            final stateText = st == null
                ? 'not filtered'
                : st == TagState.include
                    ? 'included'
                    : 'excluded';
            return Semantics(
              button: true,
              label: '$t, ${counts[t]} entries, $stateText',
              child: FilterChip(
                selected: st != null,
                showCheckmark: false,
                avatar: st == null
                    ? null
                    : Icon(st == TagState.include ? Icons.add_circle : Icons.remove_circle,
                        color: Colors.white, size: 18),
                selectedColor: color,
                labelStyle: st != null ? const TextStyle(color: Colors.white, fontWeight: FontWeight.w600) : null,
                label: Text('$t (${counts[t]})'),
                onSelected: (_) => state.cycleTag(t),
              ),
            );
          }),
      ]),
      if (!f.isEmpty)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
              onPressed: state.clearFilter, icon: const Icon(Icons.clear_all), label: const Text('Clear filters')),
        ),
    ]);
  }
}

class _Presets extends StatelessWidget {
  final AppState state;
  const _Presets({required this.state});

  @override
  Widget build(BuildContext context) {
    final names = state.data.presets.keys.toList()..sort();
    return Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
      Text('Presets:', style: Theme.of(context).textTheme.labelLarge),
      for (final n in names)
        InputChip(
          label: Text(n),
          onPressed: () => state.loadPreset(n),
          onDeleted: () => state.deletePreset(n),
          deleteButtonTooltipMessage: 'Delete preset',
        ),
      ActionChip(
        avatar: const Icon(Icons.save_outlined, size: 18),
        label: const Text('Save current filters'),
        onPressed: state.data.filter.isEmpty
            ? null
            : () async {
                final name = await promptText(context, 'Preset name', hint: 'e.g. gold only');
                if (name != null && name.trim().isNotEmpty) state.savePreset(name.trim());
              },
      ),
    ]);
  }
}

class _Options extends StatelessWidget {
  final AppState state;
  const _Options({required this.state});

  @override
  Widget build(BuildContext context) {
    final st = state.settings;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SegmentedButton<Weighting>(
        segments: const [
          ButtonSegment(value: Weighting.perManhwa, label: Text('Equal per manhwa'), icon: Icon(Icons.balance)),
          ButtonSegment(
              value: Weighting.perChapter, label: Text('Equal per chapter'), icon: Icon(Icons.format_list_numbered)),
        ],
        selected: {st.weighting},
        onSelectionChanged: (v) => state.updateSettings((s) => s.weighting = v.first),
      ),
      SwitchListTile(
        title: const Text("Don't repeat picks"),
        subtitle: const Text('Skips anything already in the history until you reset it'),
        value: st.noRepeat,
        onChanged: (v) => state.updateSettings((s) => s.noRepeat = v),
      ),
      SwitchListTile(
        title: const Text('Exclude chapters marked as read'),
        value: st.excludeDone,
        onChanged: (v) => state.updateSettings((s) => s.excludeDone = v),
      ),
      SwitchListTile(
        title: const Text('Favorites only'),
        value: st.favoritesOnly,
        onChanged: (v) => state.updateSettings((s) => s.favoritesOnly = v),
      ),
      ListTile(
        title: const Text('How many to pick at once'),
        subtitle: Slider(
          value: st.pickCount.toDouble(),
          min: 1,
          max: 10,
          divisions: 9,
          label: '${st.pickCount}',
          onChanged: (v) => state.updateSettings((s) => s.pickCount = v.round()),
        ),
        trailing: Text('${st.pickCount}'),
      ),
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton(
          onPressed: () async {
            if (await confirm(context, 'Reset skips?', 'Skipped chapters become pickable again.')) state.resetSkips();
          },
          child: Text('Reset skips (${state.data.skipped.length})'),
        ),
        OutlinedButton(
          onPressed: () async {
            if (await confirm(context, 'Reset "read" marks?', 'All chapters become unread again.')) state.resetDone();
          },
          child: Text('Reset read marks (${state.data.done.length})'),
        ),
      ]),
    ]);
  }
}

class _HistoryPreview extends StatelessWidget {
  final AppState state;
  const _HistoryPreview({required this.state});

  @override
  Widget build(BuildContext context) {
    final h = state.data.history.take(5).toList();
    if (h.isEmpty) return const Text('No picks yet.');
    return Column(children: [
      for (final x in h)
        ListTile(
          dense: true,
          leading: const Icon(Icons.history),
          title: Text('${x.title} - ${x.chapter}'),
          trailing: Text(formatStamp(x.at)),
        ),
    ]);
  }
}

class _HistorySheet extends StatelessWidget {
  final AppState state;
  final ScrollController controller;
  const _HistorySheet({required this.state, required this.controller});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final h = state.data.history;
        return Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(children: [
              Expanded(child: Text('Pick history (${h.length})', style: Theme.of(context).textTheme.titleMedium)),
              TextButton.icon(
                onPressed: h.isEmpty
                    ? null
                    : () async {
                        if (await confirm(context, 'Reset history?',
                            'With "Don\'t repeat picks" on, everything becomes pickable again.')) {
                          state.resetHistory();
                        }
                      },
                icon: const Icon(Icons.delete_sweep_outlined),
                label: const Text('Reset'),
              ),
            ]),
          ),
          Expanded(
            child: ListView.builder(
              controller: controller,
              itemCount: h.length,
              itemBuilder: (c, i) => ListTile(
                title: Text('${h[i].title} - ${h[i].chapter}'),
                subtitle: Text(formatStamp(h[i].at)),
                trailing: state.data.done.contains(h[i].key) ? const Icon(Icons.check) : null,
              ),
            ),
          ),
        ]);
      },
    );
  }
}
