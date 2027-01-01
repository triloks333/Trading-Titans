// 1 January 2027 fixes: the first option chain after app start, the NIFTY lot
// size in the help text, and the rating ask in dark mode.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mobile/core/glossary.dart';
import 'package:mobile/models/order.dart';
import 'package:mobile/services/option_vol_service.dart';
import 'package:mobile/widgets/crown_logo.dart';
import 'package:mobile/widgets/order_feedback.dart';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  test('the first volatility load finishes, so the option chain stops loading', () async {
    // No database here, so the read fails; before the fix the future never
    // completed even then, because it waited on itself.
    await OptionVolService.ensure(['NIFTY']).timeout(const Duration(seconds: 10));
  });

  test('the help text gives 65 units for a NIFTY lot', () {
    final text = Glossary.terms.map((t) => '${t.definition} ${t.example}').join(' ');
    expect(text, contains('1 lot of NIFTY = 65 units'));
    expect(text, contains('NIFTY lot size is 65'));
    expect(text, isNot(contains('lot size 50')));
    expect(text, isNot(contains('NIFTY = 50 units')));
  });

  test('the new year logo replaces the Christmas one', () {
    expect(kFestiveLogoAsset, 'assets/logo/logo_newyear.png');
  });

  testWidgets('the rating ask title is readable in dark mode', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final navKey = GlobalKey<NavigatorState>();
    final dark = ThemeData(brightness: Brightness.dark, useMaterial3: true);
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      theme: dark,
      home: const Scaffold(body: SizedBox()),
    ));
    final order = Order(
      id: 'o1',
      symbol: 'NSE:RELIANCE',
      name: 'Reliance Industries',
      market: 'stock',
      side: 'sell',
      quantity: 10,
      price: 1300,
      total: 13000,
      realizedPnl: 500,
      status: 'executed',
    );
    // Not awaited: it waits for the dialog's answer.
    maybeAskForRating(navKey.currentState!, order);
    await tester.pumpAndSettle();

    final title = tester.widget<Text>(find.text('Nice profit! Enjoying Trading Titans?'));
    expect(title.style?.color, dark.colorScheme.onSurface);
  });
}
