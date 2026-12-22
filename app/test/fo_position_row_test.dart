// A user could not tell what they had bought: the contract was cut to "WI…" and the
// average price was missing (22 Dec 2026).

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:mobile/core/fo_symbol.dart';
import 'package:mobile/core/theme.dart';
import 'package:mobile/models/position_model.dart';
import 'package:mobile/widgets/fo_position_row.dart';

FoPosition _pos({String symbol = 'WIPRO-2026-12-29-205-CE', double strike = 205, String option = 'CE', int lots = 3, double avg = 4.95}) =>
    FoPosition(
        id: '1', userId: 'u', symbol: symbol, instrumentType: option.isEmpty ? 'FUTURE' : 'OPTION', optionType: option,
        strikePrice: strike, expiry: DateTime(2026, 12, 29), netQty: lots, lotSize: 3000, avgEntryPrice: avg, marginBlocked: 9000);

Future<void> _pump(WidgetTester tester, FoPosition p, {double width = 358, double text = 1, VoidCallback? onExit}) =>
    tester.pumpWidget(MaterialApp(
      theme: AppTheme.darkTheme,
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(text)),
        child: Scaffold(
          body: SingleChildScrollView(
            child: Center(
              child: SizedBox(
                width: width,
                child: FoPositionRow(position: p, price: 0.17, value: 1530, onTap: () {}, onExit: onExit ?? () {}),
              ),
            ),
          ),
        ),
      ),
    ));

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  test('contracts are named the way a person says them', () {
    final now = DateTime(2026, 12, 22), dec = DateTime(2026, 12, 29);
    String name(String u, {double? k, String? t, DateTime? e}) => contractName(underlying: u, expiry: e ?? dec, strike: k, optionType: t, now: now);
    expect(name('WIPRO', k: 205, t: 'CE'), 'WIPRO 29 Dec 205 CE');
    expect(name('WIPRO', k: 177.5, t: 'PE'), 'WIPRO 29 Dec 177.5 PE');
    expect(name('^NSEI', k: 25500, t: 'PE'), 'NIFTY 29 Dec 25500 PE');
    expect(name('RELIANCE'), 'RELIANCE 29 Dec FUT');
    expect(name('TCS', k: 3000, t: 'CE', e: DateTime(2027, 1, 28)), 'TCS 28 Jan 2027 3000 CE');
  });

  for (final (width, text) in [(358.0, 1.0), (320.0, 1.0), (320.0, 1.6)]) {
    testWidgets('contract, lots and average price are never cut ($width dp, text ×$text)', (tester) async {
      await _pump(tester, _pos(), width: width, text: text);
      expect(tester.takeException(), isNull);
      for (final t in ['205 CE', '3 lots × 3000', 'Avg. ₹4.95', 'LTP ₹0.17', 'LONG']) {
        final f = find.textContaining(t, findRichText: true);
        expect(f, findsWidgets, reason: t);
        final r = tester.renderObject<RenderParagraph>(find.descendant(of: f.first, matching: find.byType(RichText), matchRoot: true).first);
        expect(r.didExceedMaxLines, isFalse, reason: t);
      }
    });
  }

  testWidgets('a short, a single lot, and Exit', (tester) async {
    var exits = 0;
    await _pump(tester, _pos(lots: -1), onExit: () => exits++);
    expect(find.text('SHORT'), findsOneWidget);
    expect(find.text('1 lot × 3000'), findsOneWidget);
    await tester.tap(find.text('Exit'));
    expect(exits, 1);
  });
}
