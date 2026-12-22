// Open trades: the 24-hour S to F grade and the paper totals in Analytics.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:mobile/core/market_hours.dart';
import 'package:mobile/core/money.dart';
import 'package:mobile/core/open_trades.dart';
import 'package:mobile/core/option_pricing.dart';
import 'package:mobile/core/theme.dart';
import 'package:mobile/models/order.dart';
import 'package:mobile/models/portfolio.dart';
import 'package:mobile/models/position_model.dart';
import 'package:mobile/screens/main/analytics_screen.dart';
import 'package:mobile/screens/main/autopsy_screen.dart';

/// IST wall clock in December 2026, as UTC.
DateTime ist(int day, int hour, [int minute = 0]) => DateTime.utc(
  2026,
  12,
  day,
  hour,
  minute,
).subtract(const Duration(hours: 5, minutes: 30));

(int, double) pt(DateTime t, double v) => (t.millisecondsSinceEpoch, v);

OpenTrade share({
  String symbol = 'X',
  String market = 'stock',
  double qty = 10,
  double avg = 100,
  double? nativeAvg,
}) => OpenTrade.fromHolding(
  Holding(
    symbol: symbol,
    name: symbol,
    market: market,
    quantity: qty,
    avgPrice: avg,
    currentPrice: 0,
    previousClose: 0,
    invested: 0,
    current: 0,
    pnl: 0,
    pnlPct: 0,
    dayPnl: 0,
    dayPnlPct: 0,
    nativeAvgPrice: nativeAvg,
  ),
);

OpenTrade fo(
  String symbol,
  String type, {
  String option = '',
  double strike = 0,
  int lots = 1,
  int lot = 100,
  double avg = 10,
  double margin = 0,
  DateTime? expiry,
  DateTime? opened,
}) => OpenTrade.fromFo(
  FoPosition(
    id: symbol,
    userId: 'u',
    symbol: symbol,
    instrumentType: type,
    optionType: option,
    strikePrice: strike,
    expiry: expiry ?? DateTime(2026, 12, 29),
    netQty: lots,
    lotSize: lot,
    avgEntryPrice: avg,
    marginBlocked: margin,
    createdAt: opened,
  ),
);

Order fill(
  String side,
  double qty,
  double price,
  DateTime at, {
  String symbol = 'X',
}) => Order(
  id: '$side$at',
  symbol: symbol,
  name: symbol,
  market: 'stock',
  side: side,
  quantity: qty,
  price: price,
  total: qty * price,
  executedAt: at,
);

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:9',
      anonKey: 'open-trades-test-key',
    );
  });

  // Tuesday 22 Dec 2026, 11:00, with the market open.
  final now = ist(22, 11);
  final history = [
    pt(ist(21, 9, 15), 90),
    pt(ist(21, 11), 100),
    pt(ist(21, 15, 15), 104),
    pt(ist(22, 10, 45), 102),
  ];

  test('grade bands on both scales', () {
    String g(double p, {bool fo = false}) => OpenGrade.of(p, fo: fo).letter;
    expect(
      [
        3.0,
        2.99,
        1.5,
        0.5,
        0.49,
        0.0,
        -0.49,
        -0.5,
        -1.99,
        -2.0,
        -9.0,
      ].map(g).join(),
      'SAABCCCDDFF',
    );
    expect(
      [15.0, 7.5, 2.5, 0.0, -2.5, -10.0].map((p) => g(p, fo: true)).join(),
      'SABCDF',
    );
  });

  test(
    'measures from the price 24 hours ago, not from entry or the last close',
    () {
      final t = share(avg: 50)
        ..value(spot: 102, previousClose: 104, history: history, now: now);
      expect(t.day!.basis, DayBasis.past24h);
      expect(t.day!.from, 100);
      expect(t.day!.pct, closeTo(2, 1e-9));
      expect(t.day!.pnl, closeTo(20, 1e-9));
      expect(t.day!.grade, OpenGrade.a);
      expect(t.pnl, 520, reason: 'the total since entry is separate');
    },
  );

  test('a short gains when the price falls', () {
    final t = share(qty: -10, avg: 120)
      ..value(
        spot: 96,
        history: [pt(ist(21, 11), 100), pt(ist(22, 10, 45), 96)],
        now: now,
      );
    expect(t.day!.pct, closeTo(4, 1e-9));
    expect(t.day!.grade, OpenGrade.s);
    expect(t.pnl, 240);
  });

  test('opened inside the window: graded from the price paid', () {
    final t = share(avg: 103)
      ..value(
        spot: 102,
        history: history,
        orders: [fill('buy', 10, 103, ist(22, 10))],
        now: now,
      );
    expect(t.day!.basis, DayBasis.sinceOpened);
    expect(t.day!.at, ist(22, 10));
    expect(t.day!.pct, closeTo(-1 / 103 * 100, 1e-9));
  });

  test(
    'added to today: old units from 24 hours ago, new ones from their price',
    () {
      final t = share(qty: 10, avg: 80)
        ..value(
          spot: 102,
          history: history,
          now: now,
          orders: [
            fill('buy', 5, 104, ist(22, 10)),
            fill('buy', 5, 60, ist(18, 10)), // before the window
            fill(
              'sell',
              5,
              200,
              ist(22, 10),
            ), // not an opening order for a long
            fill('buy', 5, 1, ist(22, 10), symbol: 'Y'),
          ],
        );
      expect(t.day!.pnl, closeTo(5 * 2 + 5 * -2, 1e-9));
      expect(t.day!.basis, DayBasis.past24h);
    },
  );

  group('market shut', () {
    final friday = [
      pt(ist(17, 9, 15), 70),
      pt(ist(17, 15, 15), 100),
      pt(ist(18, 9, 15), 101),
      pt(ist(18, 15, 15), 103),
    ];

    test('weekend grades the last trading day', () {
      final t = share()
        ..value(
          spot: 103,
          previousClose: 100,
          history: friday,
          now: ist(20, 12),
        );
      expect(t.day!.basis, DayBasis.lastSession);
      expect(t.day!.pct, closeTo(3, 1e-9));
      expect(t.day!.at.isAtSameMomentAs(ist(18, 15, 15)), isTrue);
    });

    test('Monday morning compares with Friday, over the weekend', () {
      final t = share()
        ..value(spot: 104.03, history: friday, now: ist(21, 9, 20));
      expect(t.day!.from, 103);
      expect(t.day!.basis, DayBasis.past24h);
    });

    test('an exchange holiday grades the day before it', () {
      // Other test files replace this list, and all files can share one process.
      final holidays = MarketHours.indianHolidays;
      addTearDown(() => MarketHours.indianHolidays = holidays);
      MarketHours.indianHolidays = {'2026-12-25'};
      expect(MarketHours.isOpen('stock', at: ist(25, 12)), isFalse);
      final t = share()
        ..value(
          spot: 99,
          history: [pt(ist(23, 15, 15), 100), pt(ist(24, 15, 15), 99)],
          now: ist(25, 12),
        );
      expect(t.day!.pct, closeTo(-1, 1e-9));
      expect(t.day!.basis, DayBasis.lastSession);
    });

    test(
      'bought on Friday, seen on Sunday without history: from the price paid',
      () {
        final t = share(avg: 101)
          ..value(
            spot: 103,
            previousClose: 90,
            orders: [fill('buy', 10, 101, ist(18, 11))],
            now: ist(20, 12),
          );
        expect(t.day!.basis, DayBasis.sinceOpened);
        expect(t.day!.pct, closeTo(2 / 101 * 100, 1e-9));
      },
    );

    test('an option does not decay over the weekend', () {
      final t = fo('X-2026-12-29-100-CE', 'OPTION', option: 'CE', strike: 100);
      t.value(spot: 103, history: friday, now: ist(19, 12));
      final saturday = (t.price, t.day!.pct);
      t.value(spot: 103, history: friday, now: ist(20, 20));
      expect((t.price, t.day!.pct), saturday);
    });
  });

  test('crypto is graded through the weekend', () {
    final t = share(symbol: 'BTC', market: 'crypto')
      ..value(
        spot: 98,
        history: [pt(ist(19, 12), 100), pt(ist(20, 11, 45), 98)],
        now: ist(20, 12),
      );
    expect(t.day!.basis, DayBasis.past24h);
    expect(t.day!.grade, OpenGrade.f);
  });

  test(
    'history that is missing, old or for another price falls back to the last close',
    () {
      for (final h in [
        <(int, double)>[],
        [pt(ist(1, 11), 100), pt(ist(2, 11), 102)],
        [pt(ist(21, 11), 500), pt(ist(22, 10, 45), 510)],
      ]) {
        final t = share()
          ..value(spot: 102, previousClose: 101, history: h, now: now);
        expect(t.day!.basis, DayBasis.previousClose);
        expect(t.day!.from, 101);
      }
      expect(
        (share()..value(spot: 102, now: now)).day,
        isNull,
        reason: 'nothing to compare with',
      );
      final none = share()..value(spot: null, previousClose: 100, now: now);
      expect((none.price, none.pnl, none.day), (null, null, null));
    },
  );

  group('F&O', () {
    test(
      'every contract spelling is priced on the share, never on its own premium',
      () {
        // The ₹4 lakh bug: TATASTEEL26DEC150PE bought at 0.08 looked worth ₹149.93.
        for (final s in [
          'TATASTEEL26DEC150PE',
          'TATASTEEL-2026-12-29-150-PE',
        ]) {
          final t = fo(
            s,
            'OPTION',
            option: 'PE',
            strike: 150,
            lot: 5500,
            avg: 0.08,
          );
          expect(t.underlying, 'TATASTEEL');
          t.value(
            spot: 172,
            history: [pt(ist(21, 11), 171), pt(ist(22, 10, 45), 172)],
            now: now,
          );
          expect(t.price, lessThan(0.5));
          expect(t.pnl!.abs(), lessThan(2500));
        }
        expect(fo('BAJAJ-AUTO26DECFUT', 'FUTURE').underlying, 'BAJAJ-AUTO');
      },
    );

    test(
      'a bought option matches the shared pricer at both ends of the window',
      () {
        final t = fo('X26DEC100CE', 'OPTION', option: 'CE', strike: 100, avg: 5)
          ..value(spot: 102, history: history, now: now);
        double mark(double spot, DateTime at) => OptionPricing.positionMark(
          instrumentType: 'OPTION',
          optionType: 'CE',
          strike: 100,
          spot: spot,
          entryPrice: 5,
          underlying: 'X',
          expiry: t.expiry,
          daysToExpiry: MarketHours.daysToExpiry(t.expiry, at: at),
        );
        final then = mark(100, ist(21, 11)), latest = mark(102, now);
        expect(t.price, latest);
        expect(t.day!.from, then);
        expect(t.day!.pct, closeTo((latest - then) / then * 100, 1e-9));
        expect(t.capital, 500);
      },
    );

    test(
      'a sold option and a future are measured on margin, with the right sign',
      () {
        final sold = fo(
          'X26DEC100CE',
          'OPTION',
          option: 'CE',
          strike: 100,
          lots: -1,
          avg: 5,
          margin: 75,
        )..value(spot: 102, history: history, now: now);
        expect(
          sold.day!.pnl,
          lessThan(0),
          reason: 'the call it sold got dearer',
        );
        expect(sold.day!.pct, closeTo(sold.day!.pnl / 75 * 100, 1e-9));

        // A 2% rise in the share is about 13% on margin: A on the F&O scale, as 2% is for a share.
        final future = fo('X 29 Dec 26 FUT', 'FUTURE', avg: 101, margin: 1500)
          ..value(spot: 102, history: history, now: now);
        expect(future.day!.pnl, closeTo(200, 5));
        expect(future.day!.pct, closeTo(future.day!.pnl / 15, 1e-9));
        expect(future.day!.grade, OpenGrade.a);
      },
    );

    test('opened today with no order on file uses the position itself', () {
      final t = fo(
        'X26DEC100CE',
        'OPTION',
        option: 'CE',
        strike: 100,
        avg: 4,
        opened: ist(22, 10),
      )..value(spot: 102, history: history, now: now);
      expect(t.day!.basis, DayBasis.sinceOpened);
      expect(t.day!.from, 4);
    });

    test('an expired contract gets no grade', () {
      final t = fo(
        'X26DEC100CE',
        'OPTION',
        option: 'CE',
        strike: 100,
        expiry: DateTime(2026, 12, 18),
      )..value(spot: 102, history: history, now: now);
      expect(t.day, isNull);
    });
  });

  test('foreign trades compare dollars with dollars and report rupees', () {
    final fx = Money.inrValueOf(1, market: 'us_stock');
    final t = share(
      symbol: 'AAPL',
      market: 'us_stock',
      qty: 2,
      avg: 200 * fx,
      nativeAvg: 200,
    )..value(spot: 210, previousClose: 205, now: ist(22, 21));
    expect(t.pnl, closeTo(20 * fx, 1e-6));
    expect(t.day!.pct, closeTo(5 / 205 * 100, 1e-9));
    // One old Pakistan row has no native price: its rupee average is converted.
    final pk = Money.inrValueOf(1, market: 'pakistan_stock');
    expect(
      share(market: 'pakistan_stock', avg: 100 * pk).entry,
      closeTo(100, 1e-9),
    );
  });

  List<OpenTrade> sample() => [
    share(symbol: 'LOSER')..value(spot: 95, previousClose: 100, now: now),
    share(symbol: 'WINNER')..value(spot: 104, previousClose: 100, now: now),
    share(symbol: 'NOPRICE')..value(spot: null, now: now),
  ];

  test('ranking and totals', () {
    expect(rankOpenTrades(sample()).map((t) => t.symbol), [
      'WINNER',
      'LOSER',
      'NOPRICE',
    ]);
    final s = OpenStats(sample());
    expect((s.trades, s.unpriced, s.inProfit, s.total), (3, 1, 1, -10));
    expect(s.pct, closeTo(-0.5, 1e-9));
    expect(s.byMarket, {'India': -10});
  });

  Future<void> show(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(360, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(theme: AppTheme.darkTheme, home: screen),
    );
    await tester.pumpAndSettle();
  }

  const noLessons = {
    'summary': 'No realized trades yet.',
    'insights': <dynamic>[],
  };

  testWidgets('Autopsy opens on ranked open trades and shows details on tap', (
    tester,
  ) async {
    await show(
      tester,
      AutopsyScreen(data: noLessons, orders: const [], open: sample()),
    );
    expect(find.text('Open trades · 3'), findsOneWidget);
    expect(find.text('Outstanding day'), findsOneWidget);
    expect(find.text('No grade yet: price not available'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('WINNER')).dy,
      lessThan(tester.getTopLeft(find.text('LOSER')).dy),
    );
    await tester.tap(find.text('WINNER'));
    await tester.pump();
    expect(find.text('Total so far, not booked'), findsOneWidget);
    await tester.tap(find.text('Closed trades'));
    await tester.pump();
    expect(find.text('No closed trades yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Autopsy with nothing at all offers a first trade', (
    tester,
  ) async {
    await show(
      tester,
      const AutopsyScreen(data: noLessons, orders: [], open: []),
    );
    expect(find.text('Find a trade'), findsOneWidget);
  });

  testWidgets('Analytics with only open trades shows them, not zeros', (
    tester,
  ) async {
    await show(tester, AnalyticsScreen(orders: const [], open: sample()));
    expect(find.text('OPEN TRADES · NOT BOOKED YET'), findsOneWidget);
    expect(find.text('−₹10.00'), findsOneWidget);
    expect(find.text('1 of 2'), findsOneWidget);
    expect(find.text('Win rate'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Analytics keeps booked and open figures apart', (tester) async {
    final booked = Order(
      id: '1',
      symbol: 'Z',
      name: 'Z',
      market: 'stock',
      side: 'sell',
      quantity: 1,
      price: 1,
      total: 1,
      realizedPnl: 50,
      executedAt: DateTime.now().subtract(const Duration(days: 1)),
    );
    await show(tester, AnalyticsScreen(orders: [booked], open: sample()));
    expect(find.text('CLOSED TRADES · BOOKED'), findsOneWidget);
    expect(
      find.text('100%'),
      findsOneWidget,
      reason: 'open trades do not touch the win rate',
    );
    expect(find.text('−₹10.00'), findsOneWidget);
  });

  testWidgets('Analytics with no trades at all shows a helpful screen', (
    tester,
  ) async {
    await show(tester, const AnalyticsScreen(orders: [], open: []));
    expect(find.text('Your stats start with your first trade'), findsOneWidget);
    expect(find.text('Win rate'), findsNothing);
  });
}
