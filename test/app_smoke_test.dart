import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart' hide FinderResult;
import 'package:manhwa_toolkit/services/secrets.dart';
import 'package:manhwa_toolkit/services/store.dart';
import 'package:manhwa_toolkit/state.dart';
import 'package:manhwa_toolkit/ui/app.dart';

void main() {
  testWidgets('app starts, first-run wizard, import, pick, pages render', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final dir = Directory.systemTemp.createTempSync('mt_test');
    final store = Store(dir);
    final state = AppState(store, Secrets(dir), AppData());

    await tester.pumpWidget(ManhwaToolkitApp(state: state));
    await tester.pump();

    // First-run wizard: privacy notice -> engine -> appearance.
    expect(find.text('Your data'), findsOneWidget);
    await tester.tap(find.text('I understand'));
    await tester.pumpAndSettle();
    expect(find.text('Finder engine'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(state.settings.firstRunDone, isTrue);

    // Lands on "My list".
    expect(find.text('Paste list'), findsOneWidget);
    final r = state.importText('Solo Leveling: 1-3, 45 (gold)\nTower of God: 7\nbad line', replace: true);
    expect(r.manhwas, hasLength(2));
    await tester.pumpAndSettle();
    expect(find.text('Solo Leveling'), findsOneWidget);
    expect(find.textContaining('could not be read'), findsOneWidget);

    // Randomizer: button and Space shortcut.
    state.goToTab(0);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pick random'));
    await tester.pumpAndSettle();
    expect(state.lastPicks, hasLength(1));
    expect(find.text('All entries for this manhwa'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(state.data.history.length, 2);

    // Tag filter chip cycles include -> exclude -> clear.
    await tester.tap(find.textContaining('gold ('));
    await tester.pumpAndSettle();
    expect(state.data.filter.included, {'gold'});
    expect(state.matchCounts().$1, 1);

    // Finder and Settings render.
    state.goToTab(2);
    await tester.pumpAndSettle();
    expect(find.textContaining('No AI engine is set up'), findsOneWidget);
    state.goToTab(4);
    await tester.pumpAndSettle();
    expect(find.text('Appearance'), findsOneWidget);

    // Let the autosave timer run.
    await tester.pump(const Duration(seconds: 2));
  });
}
