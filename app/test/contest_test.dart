// Titans Cup (weekly contests): pure helpers, and the contest screen against a
// fake ContestApi so no network is touched.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:mobile/core/theme.dart';
import 'package:mobile/screens/main/compete_screen.dart';
import 'package:mobile/models/quote.dart';
import 'package:mobile/screens/main/contest_market_screen.dart';
import 'package:mobile/screens/main/contest_screen.dart';
import 'package:mobile/services/contest_markets.dart';
import 'package:mobile/services/contest_service.dart';
import 'package:mobile/widgets/home_cup_card.dart';

Map<String, dynamic> _contest() => {
      'id': 'c1',
      'slug': '2026-W51',
      'title': 'Titans Cup · Week 51',
      'starts_at': '2026-12-13T18:30:00Z',
      'ends_at': DateTime.now().toUtc().add(const Duration(days: 2, hours: 3)).toIso8601String(),
      'join_closes_at': '2026-12-17T18:29:59Z',
      'starting_cash': 1000000,
      'markets': ['stock', 'crypto'],
      'fee_bps': 10,
      'max_position_pct': 25,
      'min_trades': 3,
      'max_trades': 200,
      'status': 'open',
    };

class FakeContestApi implements ContestApi {
  FakeContestApi({this.joined = false, this.canJoin = true, this.blocked, this.orderError, this.lastWeek, this.prizeNow, this.lastPrize});
  bool joined;

  /// Last week's ranked rows; null means there was no finished contest.
  final List<Map<String, dynamic>>? lastWeek;
  /// Null means a week without the winner's prize (an older server).
  final num? prizeNow;
  final num? lastPrize;
  final bool canJoin;
  final String? blocked;
  final String? orderError;
  final orders = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> current() async => {
        'contest': {..._contest(), if (prizeNow != null) 'winner_prize': true, if (prizeNow != null) 'prize_now': prizeNow},
        'entrants': 42,
        'can_join': !joined && canJoin,
        'join_blocked_reason': joined ? null : blocked,
        'entry': joined
            ? {'id': 'e1', 'cash': 900000, 'equity': 1019400, 'return_pct': 1.94, 'trades': 4, 'rank': 1, 'ranked_count': 3, 'qualified': true, 'disqualified': false}
            : null,
        'last_finished': lastWeek == null ? null : {'id': 'c0', 'slug': '2026-W50', 'title': 'Titans Cup · Week 50', 'prize': lastPrize},
      };

  @override
  Future<void> join(String contestId) async => joined = true;

  @override
  Future<List<Map<String, dynamic>>> board({String? contestId, int limit = 100}) async => contestId == 'c0' ? lastWeek ?? const [] : [
        {'rank': 1, 'name': 'Bilal', 'equity': 1019400, 'return_pct': 1.94, 'trades': 4, 'qualified': true, 'is_me': joined, 'badge': null},
        {'rank': 2, 'name': 'Asha', 'equity': 999500, 'return_pct': -0.05, 'trades': 3, 'qualified': true, 'is_me': false, 'badge': null},
        {'rank': null, 'name': 'Farah', 'equity': 1000000, 'return_pct': 0, 'trades': 0, 'qualified': false, 'is_me': false, 'badge': null},
        if (!joined) {'rank': null, 'name': 'Dev', 'equity': 1000000, 'return_pct': 0, 'trades': 1, 'qualified': false, 'is_me': true, 'badge': null},
      ];

  @override
  Future<Map<String, dynamic>?> portfolio({String? contestId}) async => joined
      ? {
          'cash': 900000,
          'equity': 1019400,
          'positions': [
            {'symbol': 'SOL', 'market': 'crypto', 'quantity': 15, 'avg_price': 10000, 'last_price': 10500, 'value': 157500, 'pnl': 7500},
          ],
          'orders': [
            {'side': 'buy', 'symbol': 'SOL', 'market': 'crypto', 'quantity': 15, 'total': 150000},
          ],
        }
      : null;

  @override
  Future<List<Map<String, dynamic>>> myBadges() async => const [];

  @override
  Future<Map<String, dynamic>> order({required String symbol, required String market, required String side, required num quantity}) async {
    if (orderError != null) throw ContestException(orderError!);
    orders.add({'symbol': symbol, 'market': market, 'side': side, 'quantity': quantity});
    return {'ok': true};
  }
}

class _FailingContestApi extends FakeContestApi {
  @override
  Future<Map<String, dynamic>> current() async => throw ContestException('offline');
}

/// Live prices without a network. Change [_live] and wait for the next check.
final _live = <String, double>{};
Future<Map<String, Quote>> _quotes(List<CupPair> pairs) async => {
      for (final p in pairs)
        if (_live[p.symbol] case final price?)
          '${p.symbol}\x1F${p.market}': Quote(
            symbol: p.symbol, yfSymbol: p.symbol, name: p.symbol, price: price, previousClose: price / 1.05,
            change: price - price / 1.05, changePct: 5, currency: p.market == 'us_stock' ? 'USD' : 'INR', market: p.market),
    };

Widget _app(Widget home) => MaterialApp(theme: AppTheme.lightTheme, home: home);

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'http://127.0.0.1:9', anonKey: 'contest-test-key');
  });

  group('helpers', () {
    test('countdown', () {
      final now = DateTime.utc(2026, 12, 14, 10);
      expect(contestCountdown(now.add(const Duration(days: 2, hours: 14, minutes: 8)), now), '2d 14h 08m');
      expect(contestCountdown(now.subtract(const Duration(minutes: 1)), now), 'Ended');
    });

    test('percent keeps its sign', () {
      expect(contestPct(1.938), '+1.94%');
      expect(contestPct(-0.284), '−0.28%');
      expect(contestPct(null), '+0.00%');
    });

    test('standing explains what is missing', () {
      expect(contestStandingText(null), 'Join to get ranked');
      expect(contestStandingText({'trades': 1, 'rank': null}), 'Make 2 more trades to get ranked');
      expect(contestStandingText({'trades': 2, 'rank': null}), 'Make 1 more trade to get ranked');
      expect(contestStandingText({'trades': 4, 'rank': 1, 'ranked_count': 3}), 'Top of the board');
      expect(contestStandingText({'trades': 4, 'rank': 7, 'ranked_count': 120}), 'Rank 7 of 120 · top 6%');
      expect(contestStandingText({'disqualified': true}), 'This entry was disqualified');
    });

    test('blocked reasons and badge labels', () {
      expect(joinBlockedText('closed'), contains('Thursday'));
      expect(joinBlockedText('too_new'), contains('24 hours'));
      expect(joinBlockedText(null), '');
      expect(badgeLabel('champion'), 'Champion');
      expect(badgeLabel('top10pct'), 'Top 10%');
    });

    test('home countdown: entries first, then the contest end', () {
      final c = {'join_closes_at': '2026-12-17T18:29:59Z', 'ends_at': '2026-12-20T18:29:59Z'};
      final wed = DateTime.utc(2026, 12, 16, 18, 29, 59);
      expect(cupCountdownLine(c, now: wed), 'Entries close in 1d 00h 00m');
      expect(cupCountdownLine(c, joined: true, now: wed), 'Ends in 4d 00h 00m');
      expect(cupCountdownLine(c, now: DateTime.utc(2026, 12, 18, 18, 29, 59)), 'Ends in 2d 00h 00m');
      expect(cupCountdownLine(c, now: DateTime.utc(2026, 12, 21)), 'Ended');
      expect(joinBlockedText('excluded'), contains('preview'));
    });

    test('new week lasts 36 hours from the start', () {
      final c = {'starts_at': '2026-12-20T18:30:00Z'};
      expect(cupIsNewWeek(c, now: DateTime.utc(2026, 12, 20, 18, 0)), isFalse);
      expect(cupIsNewWeek(c, now: DateTime.utc(2026, 12, 21, 9)), isTrue);
      expect(cupIsNewWeek(c, now: DateTime.utc(2026, 12, 22, 6, 31)), isFalse);
    });

    test('money rules match the database', () {
      expect(positionCap(_contest()), 250000);
      expect(buyCost(10000, 15), closeTo(150150, 0.001));
    });

    test('money has separators', () {
      expect(cupMoney(1000000), '₹10,00,000');
      expect(cupMoney(999), '₹999');
      expect(cupMoney(12345678.5, decimals: 2), '₹1,23,45,678.50');
      expect(cupMoney(-1234.5, decimals: 2, signed: true), '−₹1,234.50');
      expect(cupMoney(-0.001, decimals: 2, signed: true), '+₹0.00');
      expect(groupDigits('1234567', indian: false), '1,234,567');
    });

    test('search puts the exact ticker first', () {
      const all = [
        (symbol: 'SBILIFE', name: 'Life'),
        (symbol: 'UTISBI', name: 'x'),
        (symbol: 'SBI', name: 'y'),
        (symbol: 'ABC', name: 'Sbi Cards'),
      ];
      expect([for (final i in searchInstruments(all, 'sbi')) i.symbol], ['SBI', 'SBILIFE', 'UTISBI', 'ABC']);
    });

    test('Max respects cash, the cap and what is held', () {
      expect(cupMaxBuy(price: 1000, cash: 1000000, cap: 250000, held: 50, feeBps: 10, fractional: false), 200);
      expect(cupMaxBuy(price: 1000, cash: 10000, cap: 250000, held: 0, feeBps: 10, fractional: false), 9);
      expect(cupMaxBuy(price: 1000, cash: 1000000, cap: 250000, held: 300, feeBps: 10, fractional: false), 0);
    });

    test("today's profit counts shares bought today from their cost", () {
      // Tuesday 22 Dec 2026, 12:00 IST. Held 10 overnight, bought 5 today at 105.
      final now = DateTime.utc(2026, 12, 22, 6, 30);
      final q = Quote(symbol: 'X', yfSymbol: 'X', name: 'X', price: 110, previousClose: 100, change: 10, changePct: 10, currency: 'INR', market: 'stock');
      final h = CupHolding(const {'symbol': 'X', 'market': 'stock', 'quantity': 15, 'avg_price': 90}, quote: q, usdInr: 90);
      final orders = [
        {'symbol': 'X', 'market': 'stock', 'side': 'buy', 'quantity': 5, 'total': 525, 'created_at': '2026-12-22T05:00:00Z'},
        {'symbol': 'X', 'market': 'stock', 'side': 'buy', 'quantity': 10, 'total': 800, 'created_at': '2026-12-21T05:00:00Z'},
      ];
      expect(h.dayPnl(orders, now: now), closeTo(10 * 10 + 5 * 5, 0.001));
    });

    test('a US holding is valued in rupees at the contest rate', () {
      final q = Quote(symbol: 'AAPL', yfSymbol: 'AAPL', name: 'Apple', price: 330, previousClose: 300, change: 30, changePct: 10, currency: 'USD', market: 'us_stock');
      final h = CupHolding(const {'symbol': 'AAPL', 'market': 'us_stock', 'quantity': 5, 'avg_price': 27000}, quote: q, usdInr: 90);
      expect(h.value, 148500);
      expect(h.pnlPct, closeTo(10, 1e-9));
      expect(h.dayPnl(const []), closeTo(13500, 1e-6));
    });

    test('server error text is unwrapped', () {
      expect(serverErrorMessage({'error': 'Indian stocks trade only while the market is open'}), 'Indian stocks trade only while the market is open');
      expect(serverErrorMessage('{"error":"Not enough contest cash"}'), 'Not enough contest cash');
      expect(serverErrorMessage(null), 'Order failed. Please try again.');
    });
  });

  group('home card', () {
    Widget home(ContestApi api) => _app(Scaffold(
          body: ListView(children: [HomeCupCard(api: api, now: () => DateTime.utc(2026, 12, 16, 18, 29, 59))]),
        ));

    testWidgets('countdown and one-tap join right on the card', (tester) async {
      final api = FakeContestApi();
      await tester.pumpWidget(home(api));
      await tester.pumpAndSettle();
      expect(find.text('Titans Cup · Week 51'), findsOneWidget);
      expect(find.text('Entries close in 1d 00h 00m'), findsOneWidget);
      expect(find.textContaining('42 players'), findsOneWidget);

      await tester.tap(find.byKey(const Key('home_cup_join')));
      await tester.pumpAndSettle();
      expect(api.joined, isTrue);
      expect(find.byKey(const Key('home_cup_join')), findsNothing);
      expect(find.text('Top of the board'), findsOneWidget);
      expect(find.text("You're in. Your contest cash is ready."), findsOneWidget);
    });

    testWidgets('blocked accounts get the reason in words', (tester) async {
      await tester.pumpWidget(home(FakeContestApi(canJoin: false, blocked: 'closed')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home_cup_join')), findsNothing);
      expect(find.textContaining('Thursday'), findsOneWidget);
    });

    testWidgets('team accounts see a preview tag', (tester) async {
      await tester.pumpWidget(home(FakeContestApi(canJoin: false, blocked: 'excluded')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home_cup_preview')), findsOneWidget);
      expect(find.byKey(const Key('home_cup_blocked')), findsOneWidget);
    });

    testWidgets('flags a new week until the player joins', (tester) async {
      // A key per API, so the second pump builds a fresh card instead of
      // reusing the first card's state (which already loaded "not joined").
      Widget at(ContestApi api) => _app(Scaffold(
            body: ListView(children: [HomeCupCard(key: ObjectKey(api), api: api, now: () => DateTime.utc(2026, 12, 14, 10))]),
          ));
      await tester.pumpWidget(at(FakeContestApi()));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home_cup_new_week')), findsOneWidget);

      await tester.pumpWidget(at(FakeContestApi(joined: true)));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home_cup_new_week')), findsNothing);
    });

    testWidgets('hides itself when the contest cannot load', (tester) async {
      await tester.pumpWidget(home(_FailingContestApi()));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home_cup_card')), findsNothing);
    });

    testWidgets('tapping the card opens the Cup', (tester) async {
      await tester.pumpWidget(home(FakeContestApi(joined: true)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('home_cup_standing')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('contest_trade')), findsOneWidget);
    });
  });

  group('prompt after first trade', () {
    Widget launcher(ContestApi api) => _app(Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => maybeShowCupPromptAfterFirstTrade(context, api: api),
              child: const Text('traded'),
            ),
          ),
        ));

    testWidgets('offers the Cup once and joins in one tap', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = FakeContestApi();
      await tester.pumpWidget(launcher(api));
      await tester.tap(find.text('traded'));
      await tester.pumpAndSettle();
      expect(find.text('Nice first trade. Try the Titans Cup next?'), findsOneWidget);
      expect(find.textContaining('42 players are in'), findsOneWidget);

      await tester.tap(find.byKey(const Key('cup_prompt_join')));
      await tester.pumpAndSettle();
      expect(api.joined, isTrue);
      expect(find.byKey(const Key('cup_prompt_join')), findsNothing);

      // Shown once per install.
      await tester.tap(find.text('traded'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cup_prompt_join')), findsNothing);
    });

    testWidgets('stays quiet when the player cannot join', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(launcher(FakeContestApi(canJoin: false, blocked: 'too_new')));
      await tester.tap(find.text('traded'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cup_prompt_join')), findsNothing);
    });
  });

  group('screen', () {
    /// A phone-width page tall enough to show every section without scrolling.
    void tall(WidgetTester tester) {
      tester.view.physicalSize = const Size(430, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('not joined: header, join, then entry card', (tester) async {
      tall(tester);
      final api = FakeContestApi();
      await tester.pumpWidget(_app(ContestScreen(api: api)));
      await tester.pumpAndSettle();

      expect(find.text('Titans Cup · Week 51'), findsOneWidget);
      expect(find.text('42'), findsOneWidget);
      expect(find.text('42 players have joined this week.'), findsOneWidget);
      expect(find.byKey(const Key('contest_join')), findsOneWidget);
      // Unranked caller is still shown to themselves.
      expect(find.text('Dev (you)'), findsOneWidget);

      await tester.tap(find.byKey(const Key('contest_join')));
      await tester.pumpAndSettle();
      expect(api.joined, isTrue);
      expect(find.byKey(const Key('contest_trade')), findsOneWidget);
      expect(find.text('Top of the board'), findsOneWidget);
      expect(find.text('Bilal (you)'), findsOneWidget);
    });

    testWidgets('blocked join shows the reason instead of a button', (tester) async {
      await tester.pumpWidget(_app(ContestScreen(api: FakeContestApi(canJoin: false, blocked: 'closed'))));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('contest_join')), findsNothing);
      expect(find.byKey(const Key('contest_blocked')), findsOneWidget);
    });

    testWidgets('portfolio and rules tabs', (tester) async {
      tall(tester);
      await tester.pumpWidget(_app(ContestScreen(api: FakeContestApi(joined: true))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('My trades'));
      await tester.pumpAndSettle();
      expect(find.text('SOL'), findsOneWidget);
      expect(find.textContaining('Bought 15'), findsOneWidget);

      await tester.tap(find.text('Rules'));
      await tester.pumpAndSettle();
      expect(find.textContaining('no real money'), findsOneWidget);
    });

    /// Opens My trades with one SOL holding, bought at 10,000.
    Future<void> openMyTrades(WidgetTester tester, ContestApi api) async {
      tall(tester);
      _live['SOL'] = 10500;
      await tester.pumpWidget(_app(ContestScreen(api: api, quoteLoader: _quotes)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('My trades'));
      await tester.pumpAndSettle();
    }

    testWidgets('sell from a holding shows the server refusal', (tester) async {
      final api = FakeContestApi(joined: true, orderError: 'You only hold 15 SOL');
      await openMyTrades(tester, api);
      await tester.tap(find.byKey(const Key('cup_sell_SOL')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('contest_qty')), '20');
      await tester.pump();
      await tester.tap(find.byKey(const Key('contest_submit')));
      await tester.pumpAndSettle();
      expect(find.text('You only hold 15 SOL'), findsOneWidget);
      expect(api.orders, isEmpty);
    });

    testWidgets('part of a holding can be sold with one chip', (tester) async {
      final api = FakeContestApi(joined: true);
      await openMyTrades(tester, api);
      await tester.tap(find.byKey(const Key('cup_sell_SOL')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('50%'));
      await tester.pump();
      await tester.tap(find.byKey(const Key('contest_submit')));
      await tester.pumpAndSettle();
      expect(api.orders.single, {'symbol': 'SOL', 'market': 'crypto', 'side': 'sell', 'quantity': 7.5});
      expect(find.text('Sold 7.5 SOL'), findsOneWidget);
    });

    testWidgets('My trades and the balance follow the price without a refresh', (tester) async {
      await openMyTrades(tester, FakeContestApi(joined: true));
      String pnl() => tester.widget<Text>(find.byKey(const Key('cup_total_pnl'))).data!;
      String balance() => tester.widget<Text>(find.byKey(const Key('contest_equity'))).data!;
      expect(pnl(), '+₹7,500.00');
      expect(balance(), '₹10,57,500');

      _live['SOL'] = 11000;
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(pnl(), '+₹15,000.00');
      expect(balance(), '₹10,65,000');
    });

    testWidgets('tapping a holding opens its details', (tester) async {
      await openMyTrades(tester, FakeContestApi(joined: true));
      await tester.tap(find.text('SOL'));
      await tester.pumpAndSettle();
      expect(find.text('Average price'), findsOneWidget);
      expect(find.text('YOUR SOL TRADES'), findsOneWidget);
    });

    testWidgets('everyone who joined is on the leaderboard', (tester) async {
      tall(tester);
      await tester.pumpWidget(_app(ContestScreen(api: FakeContestApi(joined: true), quoteLoader: _quotes)));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('contest_waiting')), findsOneWidget);
      expect(find.text('0 trades'), findsOneWidget);
      expect(tester.getTopLeft(find.text('Asha')).dy, lessThan(tester.getTopLeft(find.text('Farah')).dy));
    });

    group('market list', () {
      Future<List<CupInstrument>> list(String market) async => switch (market) {
            'us_stock' => kCupUsStocks,
            'crypto' => const [(symbol: 'BTC', name: 'Bitcoin'), (symbol: 'SOL', name: 'Solana')],
            _ => [
                (symbol: 'RELIANCE', name: 'Reliance Industries'),
                for (var i = 0; i < 2000; i++) (symbol: 'ZZ${i.toString().padLeft(4, '0')}', name: 'Company $i'),
              ],
          };
      Widget screen(ContestApi api, {Map<String, dynamic> extra = const {}, CupQuoteLoader quotes = _quotes}) => _app(ContestMarketScreen(
            api: api,
            contest: {..._contest(), ...extra},
            portfolio: const {
              'cash': 900000,
              'positions': [
                {'symbol': 'SOL', 'market': 'crypto', 'quantity': 15, 'avg_price': 10000},
              ],
            },
            listLoader: list,
            quoteLoader: quotes,
            search: (q, m) async => [
              {'symbol': 'ZTS', 'name': 'Zoetis'},
            ],
          ));
      Future<void> settle(WidgetTester tester) async {
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
      }

      testWidgets('lists everything and prices only the rows on screen', (tester) async {
        final asked = <String>{};
        await tester.pumpWidget(screen(FakeContestApi(joined: true), quotes: (p) {
          asked.addAll([for (final x in p) x.symbol]);
          return _quotes(p);
        }));
        await settle(tester);
        expect(find.textContaining('ALL STOCKS, A TO Z · 2,001'), findsOneWidget);
        expect(find.text('Contest cash ₹9,00,000'), findsOneWidget);
        expect(asked, contains('RELIANCE'));
        expect(asked.length, lessThan(30));
      });

      testWidgets('buys a coin from the list and marks what is held', (tester) async {
        _live['SOL'] = 10500;
        final api = FakeContestApi(joined: true);
        await tester.pumpWidget(screen(api));
        await settle(tester);
        await tester.tap(find.text('Crypto'));
        await settle(tester);
        expect(find.text('HELD 15'), findsWidgets);
        await tester.tap(find.text('Solana').first);
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('contest_qty')), '2');
        await tester.pump();
        await tester.tap(find.byKey(const Key('contest_submit')));
        await tester.pumpAndSettle();
        expect(api.orders.single, {'symbol': 'SOL', 'market': 'crypto', 'side': 'buy', 'quantity': 2.0});
      });

      testWidgets('US stocks are priced in rupees at the contest rate, and search reaches the rest', (tester) async {
        _live['AAPL'] = 300;
        await tester.pumpWidget(screen(FakeContestApi(joined: true), extra: {'us_stocks': true, 'usd_inr': 90}));
        await settle(tester);
        await tester.tap(find.text('US Stocks'));
        await settle(tester);
        expect(find.text('₹27,000.00'), findsWidgets);
        await tester.enterText(find.byKey(const Key('contest_search')), 'zoetis');
        await settle(tester);
        expect(find.text('ZTS'), findsOneWidget);
      });

      testWidgets('a week that began without US stocks says when they start', (tester) async {
        await tester.pumpWidget(screen(FakeContestApi(joined: true), extra: {'us_stocks': false}));
        await settle(tester);
        await tester.tap(find.text('US Stocks'));
        await settle(tester);
        expect(find.text('US stocks start next week'), findsOneWidget);
      });

      testWidgets('no US tab until the server supports them', (tester) async {
        await tester.pumpWidget(screen(FakeContestApi(joined: true)));
        await settle(tester);
        expect(find.text('US Stocks'), findsNothing);
      });
    });

    testWidgets("last week's winners show above the board", (tester) async {
      await tester.pumpWidget(_app(ContestScreen(
        api: FakeContestApi(lastWeek: [
          {'rank': 2, 'name': 'Meera', 'return_pct': 3.1, 'is_me': false},
          {'rank': 1, 'name': 'Kabir', 'return_pct': 5.42, 'is_me': false},
          {'rank': null, 'name': 'Ravi', 'return_pct': 0, 'is_me': false},
        ]),
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('contest_winners')), findsOneWidget);
      expect(find.textContaining('WEEK 50'), findsOneWidget);
      expect(find.text('Kabir'), findsOneWidget);
      expect(find.text('+5.42%'), findsOneWidget);
      expect(find.text('Ravi'), findsNothing);
      // Podium order, whatever order the server sent.
      expect(tester.getTopLeft(find.text('Kabir')).dy, lessThan(tester.getTopLeft(find.text('Meera')).dy));
    });

    testWidgets("the winner's prize shows in the header, the rules and last week's result", (tester) async {
      tall(tester);
      await tester.pumpWidget(_app(ContestScreen(
        api: FakeContestApi(joined: true, prizeNow: 19400, lastPrize: 54200, lastWeek: [
          {'rank': 1, 'name': 'Kabir', 'return_pct': 5.42, 'is_me': false},
          {'rank': 2, 'name': 'Meera', 'return_pct': 3.1, 'is_me': false},
        ]),
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('contest_prize')), findsOneWidget);
      expect(find.text('Worth ₹19,400 right now'), findsOneWidget);
      expect(find.text('Won ₹54,200 for their wallet'), findsOneWidget);

      await tester.tap(find.text('Rules'));
      await tester.pumpAndSettle();
      expect(find.textContaining('No profit, no prize'), findsOneWidget);
      expect(find.textContaining('badges and XP only'), findsNothing);
    });

    testWidgets('no amount while the leader has no profit', (tester) async {
      await tester.pumpWidget(_app(ContestScreen(api: FakeContestApi(prizeNow: 0))));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('contest_prize')), findsOneWidget);
      expect(find.byKey(const Key('contest_prize_now')), findsNothing);
    });

    testWidgets('a week without the prize does not mention one', (tester) async {
      tall(tester);
      await tester.pumpWidget(_app(ContestScreen(api: FakeContestApi(lastWeek: [
        {'rank': 1, 'name': 'Kabir', 'return_pct': 5.42, 'is_me': false},
      ]))));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('contest_prize')), findsNothing);
      expect(find.byKey(const Key('contest_winner_prize')), findsNothing);
      await tester.tap(find.text('Rules'));
      await tester.pumpAndSettle();
      expect(find.textContaining('badges and XP only'), findsOneWidget);
    });

    testWidgets('no winners card after a week nobody was ranked in', (tester) async {
      await tester.pumpWidget(_app(ContestScreen(api: FakeContestApi(lastWeek: const []))));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('contest_winners')), findsNothing);
      expect(find.byKey(const Key('contest_join')), findsOneWidget);
    });

    testWidgets('team accounts see the Cup as a preview', (tester) async {
      await tester.pumpWidget(_app(ContestScreen(api: FakeContestApi(canJoin: false, blocked: 'excluded'))));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('contest_preview')), findsOneWidget);
      expect(find.byKey(const Key('contest_join')), findsNothing);
      expect(find.textContaining('preview'), findsOneWidget);
    });

    testWidgets('Compete tab opens on the Cup and switches to the League', (tester) async {
      final scopes = <String>[];
      await tester.pumpWidget(_app(CompeteScreen(
        contestApi: FakeContestApi(),
        loader: (s) async {
          scopes.add(s);
          return const [];
        },
      )));
      await tester.pumpAndSettle();
      expect(find.text('Titans Cup · Week 51'), findsOneWidget);
      expect(find.byKey(const Key('contest_join')), findsOneWidget);
      // The league board is not fetched until it is opened.
      expect(scopes, isEmpty);

      await tester.tap(find.byKey(const Key('compete_view_league')));
      await tester.pumpAndSettle();
      expect(scopes, ['week']);
      expect(find.byKey(const Key('contest_join')), findsNothing);
      expect(find.textContaining('ranked by realised P&L %'), findsOneWidget);

      await tester.tap(find.byKey(const Key('compete_view_cup')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('contest_join')), findsOneWidget);
    });
  });
}
