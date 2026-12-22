// The hard update gate. Pinned here: release notes parse the same with or
// without bullet glyphs, the version chip shows what is known, and a store that
// fails to open keeps the gate up with an error.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mobile/widgets/update_dialogs.dart';

const _notes = '''
• New: Commodities! Trade gold, silver, crude oil
• Buy commodities by amount, so you can start small

- Charts now follow light and dark mode
''';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  group('parseReleaseNotes', () {
    test('drops blank lines and leading bullets of any style', () {
      expect(parseReleaseNotes(_notes), [
        'New: Commodities! Trade gold, silver, crude oil',
        'Buy commodities by amount, so you can start small',
        'Charts now follow light and dark mode',
      ]);
    });

    test('empty notes give no lines', () {
      expect(parseReleaseNotes(''), isEmpty);
      expect(parseReleaseNotes('  \n \n'), isEmpty);
    });
  });

  testWidgets('a store that cannot open keeps the hard gate up and says so', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: HardUpdateGate(updateUrl: '', releaseNotes: _notes, latestVersion: '2.0.5', currentVersion: '2.0.4'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('v2.0.4'), findsOneWidget);
    expect(find.text('NEW'), findsOneWidget); // "New:" lifted into a tag
    await tester.ensureVisible(find.text('Update now'));
    await tester.tap(find.text('Update now'));
    await tester.pumpAndSettle();
    expect(find.text('Couldn\'t open the store. Please try again.'), findsOneWidget);
    expect(find.text('Update now'), findsOneWidget); // spinner cleared
  });

  testWidgets('HardUpdateGate renders without overflow on a small phone', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(
      home: HardUpdateGate(
        updateUrl: 'x',
        releaseNotes: _notes,
        latestVersion: '2.0.5',
        currentVersion: '1.2.10',
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Update to keep trading'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
