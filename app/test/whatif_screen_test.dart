// What-If screen: every market, both plans, free limit, search, and each failure message.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:mobile/core/theme.dart';
import 'package:mobile/core/whatif_math.dart';
import 'package:mobile/screens/main/stock_detail_screen.dart';
import 'package:mobile/screens/main/whatif_screen.dart';
import 'package:mobile/services/whatif_service.dart';
import 'package:mobile/widgets/upgrade_sheet.dart';
import 'package:mobile/widgets/whatif_chart.dart';

final _today = whatIfDay(DateTime.now());

/// Twelve years of daily prices that double exactly five years ago to today.
Map<String, Object?> _history(String symbol, {int days = 4383, bool fromStart = false, String currency = 'INR', List<Object> drops = const []}) => {
      'symbol': symbol, 'name': symbol, 'currency': currency, 'from_start': fromStart, 'thin': false, 'drops': drops,
      'days': [for (var d = _today - days; d <= _today; d++) d],
      'close': [for (var d = _today - days; d <= _today; d++) d == _today ? 200 : 100],
      if (currency != 'INR') 'fx': [for (var d = _today - days; d <= _today; d++) 80],
    };

void main() {
  late List<Map<String, dynamic>> asked;
  late Future<http.Response> Function(Map<String, dynamic>) answer;

  http.Response json(Object body, [int status = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'http://127.0.0.1:9', anonKey: 'whatif-test-key');
  });

  setUp(() {
    asked = [];
    answer = (b) async => json(b['action'] == 'search'
        ? [{'symbol': 'BMW.DE', 'name': 'BMW', 'market': 'europe', 'place': 'Germany'}]
        : _history(b['symbol'] as String, currency: b['market'] == 'us_stock' ? 'USD' : 'INR'));
  });

  Future<void> open(WidgetTester tester, {WhatIfMeter? meter}) async {
    tester.view.physicalSize = const Size(390, 2400); // tall, so nothing is built lazily
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final service = WhatIfService(client: MockClient((r) {
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      asked.add(body);
      return answer(body);
    }));
    await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: WhatIfScreen(service: service, meter: meter ?? (_) async => true)));
    await tester.pumpAndSettle();
  }

  String value(WidgetTester t) => t.widget<Text>(find.byKey(const Key('whatif_value'))).data!;
  List<String> stocks() => [for (final a in asked) if (a['action'] == 'series') '${a['market']}:${a['symbol']}'];
  Future<void> tap(WidgetTester t, String text) async {
    await t.ensureVisible(find.text(text).first);
    await t.pumpAndSettle();
    await t.tap(find.text(text).first);
    await t.pumpAndSettle();
  }

  testWidgets('opens on an example; amount, period and plan answer without another request', (tester) async {
    await open(tester);
    expect(stocks(), ['stock:RELIANCE', 'stock:NIFTY']);
    expect(asked.first['home'], 'INR');
    expect(value(tester), '₹20,000');
    expect(find.textContaining('+14.9% a year'), findsOneWidget);
    expect(find.text('Fixed deposit at 7%'), findsOneWidget);
    expect(find.byType(WhatIfChart), findsOneWidget);
    final before = asked.length;

    await tester.enterText(find.byType(TextField), '50000');
    await tester.pumpAndSettle();
    expect(value(tester), '₹1,00,000');
    await tap(tester, '10Y');
    expect(find.textContaining('+7.2% a year'), findsOneWidget);
    await tap(tester, 'Every month');
    expect(find.textContaining('120 payments').evaluate().isNotEmpty || find.textContaining('121 payments').evaluate().isNotEmpty, isTrue);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(find.text('Enter an amount to see the result.'), findsOneWidget);
    expect(asked.length, before);
  });

  testWidgets('every market opens and is measured against its own index', (tester) async {
    await open(tester);
    asked.clear();
    for (final tab in ['US', 'Europe', 'Pakistan', 'Crypto', 'Gold & more']) {
      await tap(tester, tab);
      expect(find.byKey(const Key('whatif_value')), findsOneWidget, reason: tab);
    }
    expect(stocks(), [
      'us_stock:AAPL', 'us_stock:^GSPC', 'europe:ASML.AS', 'europe:^STOXX',
      'pakistan_stock:LUCK.KA', 'crypto:BTC', 'commodity:GC=F', // Nifty is already here
    ]);
  });

  testWidgets('a foreign stock shows what the currency did', (tester) async {
    await open(tester);
    await tap(tester, 'US');
    expect(find.text('Price in USD'), findsOneWidget);
    expect(find.text('USD against INR'), findsOneWidget);
    expect(find.textContaining('Price then \$100.00, now \$200.00'), findsOneWidget);
  });

  testWidgets('the example is free, a pick counts once per stock, and a failed one never counts', (tester) async {
    final used = <String>[];
    await open(tester, meter: (ref) async {
      used.add(ref.substring(11));
      return used.length < 2;
    });
    await tap(tester, '3Y');
    expect(used, isEmpty);
    await tap(tester, 'TCS');
    await tap(tester, '10Y');
    await tap(tester, 'Every month');
    expect(used, ['stock:TCS']);

    final fine = answer;
    answer = (_) async => json({'error': 'There is no price history for INFY.', 'code': 'no_history'}, 404);
    await tap(tester, 'Infosys');
    expect(used, ['stock:TCS']);

    answer = fine;
    await tap(tester, 'HDFC Bank');
    expect(find.byType(LockedFeatureCard), findsOneWidget);
    expect(find.byKey(const Key('whatif_value')), findsNothing);
    await tap(tester, 'Reliance');
    expect(find.byKey(const Key('whatif_value')), findsOneWidget);
  });

  testWidgets('offline and missing history say different things', (tester) async {
    final fine = answer;
    answer = (_) async => throw http.ClientException('no route');
    await open(tester);
    expect(find.textContaining('Check your connection'), findsOneWidget);
    answer = fine;
    await tap(tester, 'Try again');
    expect(find.byKey(const Key('whatif_value')), findsOneWidget);

    answer = (_) async => json({'error': 'There is no price history for TCS.', 'code': 'no_history'}, 404);
    await tap(tester, 'TCS');
    expect(find.text('There is no price history for TCS.'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('says when the stock is younger than the period, and when it split', (tester) async {
    answer = (b) async => json(b['symbol'] == 'RELIANCE'
        ? _history('RELIANCE', days: 500, fromStart: true, drops: [{'d': _today - 100, 'pct': 40}])
        : _history(b['symbol'] as String));
    await open(tester);
    expect(find.textContaining('has prices only since'), findsOneWidget);
    expect(find.textContaining('fell 40% in one day'), findsOneWidget);
  });

  testWidgets('search picks a stock from the chosen market', (tester) async {
    await open(tester);
    await tap(tester, 'Europe');
    await tap(tester, 'Search');
    expect(find.text('BMW.DE'), findsNothing);
    expect(find.text('BMW · Germany'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'bmw');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(asked.last, {'action': 'search', 'q': 'bmw', 'market': 'europe'});
    await tap(tester, 'BMW · Germany');
    expect(stocks().last, 'europe:BMW.DE');
    // The app trades only Milan in Europe.
    expect(find.textContaining('Practise trading'), findsNothing);
    await tap(tester, 'Ferrari');
    expect(find.text('Practise trading Ferrari'), findsOneWidget);
  });

  testWidgets('dragging the chart reads a past day', (tester) async {
    await open(tester);
    expect(find.text('Drag to look back'), findsOneWidget);
    final box = tester.getRect(find.descendant(of: find.byType(WhatIfChart), matching: find.byType(CustomPaint)).first);
    final g = await tester.startGesture(box.centerLeft + const Offset(20, 0));
    await g.moveBy(const Offset(60, 0));
    await tester.pump();
    expect(find.text('Drag to look back'), findsNothing);
    await g.up();
    await tester.pump();
    expect(find.text('Drag to look back'), findsOneWidget);
  });

  testWidgets('copy and practise', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') copied = (c.arguments as Map)['text'] as String;
      return null;
    });
    await open(tester);
    await tester.tap(find.byTooltip('Copy result'));
    await tester.pumpAndSettle();
    expect(copied, contains('would be ₹20,000 today (+100%)'));
    await tester.tap(find.text('Practise trading Reliance'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.byType(StockDetailScreen), findsOneWidget);
  });
}
