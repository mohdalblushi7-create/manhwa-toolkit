/// App shell: theme, responsive navigation, keyboard shortcuts, first-run
/// wizard, clipboard watcher.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/parser.dart';
import '../services/secrets.dart';
import '../services/settings.dart';
import '../state.dart';
import 'browser_page.dart';
import 'common.dart';
import 'finder_page.dart';
import 'list_page.dart';
import 'randomizer_page.dart';
import 'settings_page.dart';

class ManhwaToolkitApp extends StatelessWidget {
  final AppState state;
  const ManhwaToolkitApp({super.key, required this.state});

  ThemeData _theme(Brightness b, bool contrast) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF6750A4),
      brightness: b,
      contrastLevel: contrast ? 1.0 : 0.0,
    );
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      cardTheme: const CardThemeData(clipBehavior: Clip.antiAlias),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: state,
      child: Builder(builder: (context) {
        final st = AppScope.of(context).settings;
        return MaterialApp(
          title: 'Manhwa Toolkit',
          debugShowCheckedModeBanner: false,
          theme: _theme(Brightness.light, st.highContrast),
          darkTheme: _theme(Brightness.dark, st.highContrast),
          themeMode: switch (st.theme) {
            ThemePref.system => ThemeMode.system,
            ThemePref.light => ThemeMode.light,
            ThemePref.dark => ThemeMode.dark,
          },
          builder: (context, child) {
            final mq = MediaQuery.of(context);
            return MediaQuery(
              data: mq.copyWith(textScaler: TextScaler.linear(st.fontScale)),
              child: child!,
            );
          },
          home: const HomeShell(),
        );
      }),
    );
  }
}

class _Dest {
  final String label;
  final IconData icon;
  final IconData selected;
  const _Dest(this.label, this.icon, this.selected);
}

const _dests = [
  _Dest('Randomizer', Icons.casino_outlined, Icons.casino),
  _Dest('My list', Icons.list_alt_outlined, Icons.list_alt),
  _Dest('Finder', Icons.manage_search_outlined, Icons.manage_search),
  _Dest('Browser', Icons.public_outlined, Icons.public),
  _Dest('Settings', Icons.settings_outlined, Icons.settings),
];

class PickIntent extends Intent {
  const PickIntent();
}

class SearchIntent extends Intent {
  const SearchIntent();
}

class TabIntent extends Intent {
  final int index;
  const TabIntent(this.index);
}

class UndoIntent extends Intent {
  const UndoIntent();
}

class RedoIntent extends Intent {
  const RedoIntent();
}

/// An action that reports itself disabled when [enabled] returns false, so
/// the key press falls through (e.g. Space while typing in a text field).
class _GuardedAction<T extends Intent> extends Action<T> {
  final bool Function() enabled;
  final void Function(T intent) run;
  _GuardedAction(this.enabled, this.run);

  @override
  bool isEnabled(T intent) => enabled();

  @override
  Object? invoke(T intent) {
    run(intent);
    return null;
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  late int _tab;
  final _finderKey = GlobalKey<FinderPageState>();
  StreamSubscription<int>? _tabSub;
  String? _lastClipboard;
  bool _browserBuilt = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final s = AppScope.read(context);
    _tab = s.settings.lastTab.clamp(0, _dests.length - 1);
    if (_tab == 3) _browserBuilt = true;
    _tabSub = s.switchTabRequests.stream.listen(_setTab);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!s.settings.firstRunDone) _firstRun();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tabSub?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final s = AppScope.read(context);
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      s.store.flush();
    }
    if (state == AppLifecycleState.resumed && s.settings.clipboardWatcher) _checkClipboard();
  }

  Future<void> _checkClipboard() async {
    try {
      final d = await Clipboard.getData(Clipboard.kTextPlain);
      final text = d?.text ?? '';
      if (text.isEmpty || text == _lastClipboard) return;
      _lastClipboard = text;
      final r = parseList(text);
      if (r.manhwas.length < 2 || !mounted) return;
      final s = AppScope.read(context);
      toast(context, 'Your clipboard looks like a list of ${r.manhwas.length} manhwa.',
          action: SnackBarAction(
              label: 'Import',
              onPressed: () {
                final res = s.importText(text, replace: false);
                if (mounted) toast(context, 'Merged ${res.manhwas.length} manhwa into your list.');
              }));
    } catch (_) {}
  }

  void _setTab(int i) {
    if (!mounted) return;
    setState(() {
      _tab = i;
      if (i == 3) _browserBuilt = true;
    });
    AppScope.read(context).updateSettings((s) => s.lastTab = i);
  }

  bool _typing() {
    final f = FocusManager.instance.primaryFocus;
    final ctx = f?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  Future<void> _firstRun() async {
    final s = AppScope.read(context);
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => const _FirstRunDialog(),
    );
    s.updateSettings((x) => x.firstRunDone = true);
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final pages = <Widget>[
      const RandomizerPage(),
      const ListPage(),
      FinderPage(key: _finderKey),
      _browserBuilt ? const BrowserPage() : const SizedBox.shrink(),
      const SettingsPage(),
    ];
    final body = IndexedStack(index: _tab, children: pages);
    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.space): PickIntent(),
        SingleActivator(LogicalKeyboardKey.enter, control: true): SearchIntent(),
        SingleActivator(LogicalKeyboardKey.digit1, control: true): TabIntent(0),
        SingleActivator(LogicalKeyboardKey.digit2, control: true): TabIntent(1),
        SingleActivator(LogicalKeyboardKey.digit3, control: true): TabIntent(2),
        SingleActivator(LogicalKeyboardKey.digit4, control: true): TabIntent(3),
        SingleActivator(LogicalKeyboardKey.digit5, control: true): TabIntent(4),
        SingleActivator(LogicalKeyboardKey.keyZ, control: true): UndoIntent(),
        SingleActivator(LogicalKeyboardKey.keyY, control: true): RedoIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          PickIntent: _GuardedAction<PickIntent>(() => _tab == 0 && !_typing(), (_) {
            if (!s.pick()) toast(context, 'Nothing matches your filters.');
          }),
          SearchIntent: _GuardedAction<SearchIntent>(() => true, (_) {
            if (_tab != 2) _setTab(2);
            _finderKey.currentState?.search();
          }),
          TabIntent: _GuardedAction<TabIntent>(() => true, (i) => _setTab(i.index)),
          UndoIntent: _GuardedAction<UndoIntent>(() => !_typing(), (_) => s.undo()),
          RedoIntent: _GuardedAction<RedoIntent>(() => !_typing(), (_) => s.redo()),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            appBar: AppBar(
              title: Text(_dests[_tab].label),
              actions: [
                if (s.finder?.running == true)
                  const Padding(
                    padding: EdgeInsets.only(right: 16),
                    child: Tooltip(
                        message: 'Finder is searching',
                        child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
                  ),
              ],
            ),
            body: SafeArea(
              child: wide
                  ? Row(children: [
                      NavigationRail(
                        selectedIndex: _tab,
                        labelType: NavigationRailLabelType.all,
                        onDestinationSelected: _setTab,
                        destinations: [
                          for (final d in _dests)
                            NavigationRailDestination(
                                icon: Icon(d.icon), selectedIcon: Icon(d.selected), label: Text(d.label)),
                        ],
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(child: body),
                    ])
                  : body,
            ),
            bottomNavigationBar: wide
                ? null
                : NavigationBar(
                    selectedIndex: _tab,
                    onDestinationSelected: _setTab,
                    destinations: [
                      for (final d in _dests)
                        NavigationDestination(icon: Icon(d.icon), selectedIcon: Icon(d.selected), label: d.label),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _FirstRunDialog extends StatefulWidget {
  const _FirstRunDialog();

  @override
  State<_FirstRunDialog> createState() => _FirstRunDialogState();
}

class _FirstRunDialogState extends State<_FirstRunDialog> {
  int _step = 0;
  final _key = TextEditingController();

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final st = s.settings;
    final steps = <Widget>[
      const SingleChildScrollView(child: Text('Welcome to Manhwa Toolkit!\n\n$kPrivacyText')),
      SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text(
              'The Randomizer works fully offline. For the Finder, choose a free AI engine (you can change this later in Settings):'),
          RadioGroup<AiEngine>(
            groupValue: st.engine,
            onChanged: (v) => s.updateSettings((x) => x.engine = v ?? x.engine),
            child: const Column(children: [
              RadioListTile<AiEngine>(
                  value: AiEngine.none, title: Text('No AI for now'), subtitle: Text('Finder shows search leads')),
              RadioListTile<AiEngine>(value: AiEngine.gemini, title: Text('Google Gemini (free key)')),
              RadioListTile<AiEngine>(value: AiEngine.ollama, title: Text('Ollama on my PC')),
            ]),
          ),
          if (st.engine == AiEngine.gemini)
            TextField(
              controller: _key,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Gemini API key',
                helperText: 'Get one free at aistudio.google.com > Get API key. Test it in Settings.',
              ),
              onChanged: (v) => s.secrets.write(kGeminiKey, v.trim()),
            ),
          if (st.engine == AiEngine.ollama)
            const Text('Set the Ollama address and model in Settings, then press "Test connection".'),
        ]),
      ),
      Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Choose a look (you can change it any time):'),
        const SizedBox(height: 8),
        SegmentedButton<ThemePref>(
          segments: const [
            ButtonSegment(value: ThemePref.system, label: Text('System')),
            ButtonSegment(value: ThemePref.light, label: Text('Light')),
            ButtonSegment(value: ThemePref.dark, label: Text('Dark')),
          ],
          selected: {st.theme},
          onSelectionChanged: (v) => s.updateSettings((x) => x.theme = v.first),
        ),
        const SizedBox(height: 16),
        const Text('Next: paste your list on the "My list" tab.'),
      ]),
    ];
    const titles = ['Your data', 'Finder engine', 'Appearance'];
    return AlertDialog(
      title: Text(titles[_step]),
      content: SizedBox(width: 560, child: steps[_step]),
      actions: [
        if (_step > 0) TextButton(onPressed: () => setState(() => _step--), child: const Text('Back')),
        FilledButton(
          onPressed: () {
            if (_step < steps.length - 1) {
              setState(() => _step++);
            } else {
              Navigator.pop(context);
              s.goToTab(1);
            }
          },
          child: Text(_step == 0
              ? 'I understand'
              : _step < steps.length - 1
                  ? 'Next'
                  : 'Start'),
        ),
      ],
    );
  }
}
