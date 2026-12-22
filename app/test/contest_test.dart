// Titans Cup (weekly contests): pure helpers, and the contest screen against a
// fake ContestApi so no network is touched.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:mobile/core/theme.dart';
import 'package:mobile/screens/main/compete_screen.dart';
import 'package:mobile/screens/main/contest_screen.dart';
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
  FakeContestApi({this.joined = false, this.canJoin = true, this.blocked, this.orderError, this.lastWeek});
  bool joined;

  /// Last week's ranked rows; null means there was no finished contest.
  final List<Map<String, dynamic>>? lastWeek;
  final bool canJoin;
  final String? blocked;
  final String? orderError;
  final orders = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> current() async => {
        'contest': _contest(),
        'entrants': 42,
        'can_join': !joined && canJoin,
        'join_blocked_reason': joined ? null : blocked,
        'entry': joined
            ? {'id': 'e1', 'cash': 900000, 'equity': 1019400, 'return_pct': 1.94, 'trades': 4, 'rank': 1, 'ranked_count': 3, 'qualified': true, 'disqualified': false}
            : null,
        'last_finished': lastWeek == null ? null : {'id': 'c0', 'slug': '2026-W50', 'title': 'Titans Cup · Week 50'},
      };

  @override
  Future<void> join(String contestId) async => joined = true;

  @override
  Future<List<Map<String, dynamic>>> board({String? contestId, int limit = 100}) async => contestId == 'c0' ? lastWeek ?? const [] : [
        {'rank': 1, 'name': 'Bilal', 'equity': 1019400, 'return_pct': 1.94, 'trades': 4, 'qualified': true, 'is_me': joined, 'badge': null},
        {'rank': 2, 'name': 'Asha', 'equity': 999500, 'return_pct': -0.05, 'trades': 3, 'qualified': true, 'is_me': false, 'badge': null},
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
    testWidgets('not joined: header, join, then entry card', (tester) async {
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
      await tester.pumpWidget(_app(ContestScreen(api: FakeContestApi(joined: true))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('My trades'));
      await tester.pumpAndSettle();
      expect(find.text('SOL'), findsOneWidget);
      await tester.scrollUntilVisible(find.textContaining('Bought 15'), 200);
      expect(find.textContaining('Bought 15'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('Rules'), -200);
      await tester.tap(find.text('Rules'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.textContaining('no real money'), 200);
      expect(find.textContaining('no real money'), findsOneWidget);
    });

    testWidgets('sell from a holding shows the server refusal', (tester) async {
      final api = FakeContestApi(joined: true, orderError: 'You only hold 15 SOL');
      await tester.pumpWidget(_app(ContestScreen(api: api)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('My trades'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('SOL'));
      await tester.pumpAndSettle();
      expect(find.text('Contest trade'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('contest_qty')), '20');
      await tester.pump();
      await tester.tap(find.byKey(const Key('contest_submit')));
      await tester.pumpAndSettle();
      expect(find.text('You only hold 15 SOL'), findsOneWidget);
      expect(api.orders, isEmpty);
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
