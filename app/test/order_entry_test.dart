// Order ticket: side toggle, order types, quantity stepper and the exit lock.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide User;

import 'package:mobile/core/theme.dart';
import 'package:mobile/models/quote.dart';
import 'package:mobile/models/user.dart';
import 'package:mobile/screens/main/order_entry_screen.dart';
import 'package:mobile/services/app_flags_service.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:mobile/services/currency_service.dart';
import 'package:mobile/services/plan_service.dart';
import 'package:mobile/services/theme_service.dart';

Future<void> _loadFonts() async {
  final sans = File('C:/Windows/Fonts/arial.ttf'), mono = File('C:/Windows/Fonts/consola.ttf');
  if (!sans.existsSync() || !mono.existsSync()) return;
  final variants = ['regular', 'italic', for (final w in [100, 200, 300, 500, 600, 700, 800, 900]) ...['$w', '${w}italic']];
  for (final (family, file) in [('IBMPlexSans', sans), ('IBMPlexMono', mono)]) {
    for (final v in variants) {
      await (FontLoader('${family}_$v')..addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())))).load();
    }
  }
}

Quote _reliance() => Quote(
      symbol: 'RELIANCE', yfSymbol: 'RELIANCE.NS', name: 'Reliance Industries', price: 2948.30,
      previousClose: 2915.65, change: 32.65, changePct: 1.12, currency: 'INR', market: 'stock',
    );

Quote _gold() => Quote(
      symbol: 'GC=F', yfSymbol: 'GC=F', name: 'Gold (1g)', price: 130,
      previousClose: 129, change: 1, changePct: 0.8, currency: 'USD', market: 'commodity',
    );

class _Wallet extends AuthService {
  _Wallet(this.cash);
  final double cash;
  @override
  User? get user => User(
        id: 'u', name: 'T', email: 't@example.com', walletBalance: cash, subscriptionActive: false,
        createdAt: DateTime(2026), totalRealizedPnl: 0, referralCode: '', isAdmin: false,
      );
}

Future<void> _pump(WidgetTester tester,
    {bool isBuy = true, bool exit = false, double? held, Quote? quote, double? cash}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<AuthService>(create: (_) => cash == null ? AuthService() : _Wallet(cash)),
      ChangeNotifierProvider.value(value: ThemeService()),
      ChangeNotifierProvider.value(value: AppFlagsService.instance),
      ChangeNotifierProvider.value(value: CurrencyService.instance),
      ChangeNotifierProvider.value(value: PlanService.instance),
    ],
    child: MaterialApp(
      theme: AppTheme.darkTheme,
      home: OrderEntryScreen(quote: quote ?? _reliance(), isBuy: isBuy, isExitOrder: exit, prefilledQuantity: held ?? (exit ? 5 : null)),
    ),
  ));
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await _loadFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'http://127.0.0.1:9', anonKey: 'order-test-key');
  });

  void selected(WidgetTester t, String label, bool on) =>
      expect(t.getSemantics(find.bySemanticsLabel(label)), containsSemantics(isSelected: on), reason: label);

  testWidgets('Buy/Sell toggle switches side', (tester) async {
    await _pump(tester);
    selected(tester, 'Buy', true);
    await tester.tap(find.bySemanticsLabel('Sell'));
    await tester.pump();
    selected(tester, 'Sell', true);
    selected(tester, 'Buy', false);
    // No signed-in wallet in tests, so the ticket asks for a top-up instead of a swipe.
    expect(find.text('Insufficient balance'), findsOneWidget);
  });

  testWidgets('stop-loss stays hidden until the server supports it', (tester) async {
    await _pump(tester);
    expect(find.text('Limit'), findsOneWidget);
    expect(find.text('SL'), findsNothing);
    expect(find.text('SL-M'), findsNothing);
  });

  testWidgets('order types: Market greys the price, SL adds a trigger field', (tester) async {
    AppFlagsService.instance.debugSetFlag('stop_loss_enabled', true);
    addTearDown(() => AppFlagsService.instance.debugSetFlag('stop_loss_enabled', false));
    await _pump(tester);
    for (final t in ['Market', 'Limit', 'SL', 'SL-M']) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    expect(find.text('At market'), findsOneWidget, reason: 'opens on Market');
    expect(find.text('Stoploss trigger'), findsNothing);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 300));
    await tester.pump();

    await tester.tap(find.text('Limit'));
    await tester.pump();
    expect(find.text('At market'), findsNothing);

    await tester.tap(find.text('SL'));
    await tester.pump();
    await tester.scrollUntilVisible(find.text('Stoploss trigger'), 50, scrollable: find.byType(Scrollable).first);
    expect(find.text('Stoploss trigger'), findsOneWidget);

    await tester.tap(find.text('SL-M'));
    await tester.pump();
    expect(find.text('Stoploss trigger'), findsOneWidget);
    expect(find.text('At market'), findsOneWidget);
  });

  testWidgets('+ steps the quantity by one share', (tester) async {
    await _pump(tester);
    await tester.scrollUntilVisible(find.byIcon(Icons.add_rounded), 100, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.byIcon(Icons.add_rounded));
    await tester.pump();
    final qty = find.byType(TextField).first;
    expect(tester.widget<TextField>(qty).controller!.text, '1');
    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pump();
    expect(tester.widget<TextField>(qty).controller!.text, '2');
  });

  testWidgets('no validity choice: an order waits until it fills or is cancelled', (tester) async {
    await _pump(tester);
    for (final t in ['Delivery', 'Intraday']) {
      expect(find.text(t), findsWidgets, reason: t);
    }
    await tester.scrollUntilVisible(find.textContaining('waits until it fills or you cancel it'), 100,
        scrollable: find.byType(Scrollable).first);
    for (final t in ['Day', 'IOC', 'Minutes']) {
      expect(find.text(t), findsNothing, reason: t);
    }
  });

  testWidgets('quick amounts buy part of a share the wallet could not afford whole', (tester) async {
    await _pump(tester, cash: 1100);
    expect(find.text('Insufficient balance'), findsOneWidget, reason: 'one share costs 2,948');
    final scroll = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.text('Max'), 100, scrollable: scroll);
    for (final (chip, typed) in [('₹500', '500'), ('₹1,000', '1000'), ('Max', '1100')]) {
      await tester.tap(find.text(chip));
      await tester.pump();
      expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, typed);
      expect(find.text('Insufficient balance'), findsNothing, reason: chip);
      expect(find.text('Swipe to buy'), findsOneWidget, reason: chip);
    }
    expect(find.textContaining('About 0.37'), findsOneWidget);
  });

  testWidgets('quick amounts are for buying only', (tester) async {
    await _pump(tester, isBuy: false);
    expect(find.text('Max'), findsNothing);
    expect(find.text('Amount (₹)'), findsNothing);
  });

  testWidgets('a commodity amount is compared with the wallet in rupees', (tester) async {
    await _pump(tester, quote: _gold(), cash: 1100);
    await tester.scrollUntilVisible(find.text('₹500'), 100, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('₹500'));
    await tester.pump();
    expect(find.text('Insufficient balance'), findsNothing);
  });

  testWidgets('exiting part of a share keeps the decimals', (tester) async {
    await _pump(tester, isBuy: false, exit: true, held: 0.384615);
    expect(find.text('0.384615'), findsOneWidget);
    expect(find.text('Swipe to sell'), findsOneWidget);
  });

  testWidgets('an exit keeps its side: the toggle does nothing', (tester) async {
    await _pump(tester, isBuy: false, exit: true);
    expect(find.text('Swipe to sell'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Buy'));
    await tester.pump();
    expect(find.text('Swipe to sell'), findsOneWidget);
    expect(find.textContaining('Closing existing position'), findsOneWidget);
  });
}
