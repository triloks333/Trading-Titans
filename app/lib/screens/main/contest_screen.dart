import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/market_hours.dart';
import '../../core/theme.dart';
import '../../services/contest_markets.dart';
import '../../services/contest_service.dart';
import '../../widgets/contest_portfolio.dart';
import '../../widgets/contest_trade_sheet.dart';
import '../../widgets/error_state.dart';
import '../../widgets/price_freshness_note.dart';
import '../../widgets/skeleton.dart';
import '../../widgets/titan_avatar.dart';
import 'contest_market_screen.dart';
import 'user_profile_screen.dart';

/// The Titans Cup: header with countdown, join or your entry, then the
/// leaderboard, your trades and the rules. Pushed on its own, or drawn inside
/// the Compete tab with [embedded].
class ContestScreen extends StatefulWidget {
  const ContestScreen({super.key, this.api, this.embedded = false, this.quoteLoader, this.listLoader});
  final ContestApi? api;

  /// Replace the live price and instrument list sources in tests.
  final CupQuoteLoader? quoteLoader;
  final CupListLoader? listLoader;

  /// Drawn inside another screen (the Compete tab): no app bar of its own.
  final bool embedded;

  @override
  State<ContestScreen> createState() => _ContestScreenState();
}

enum _Tab { board, portfolio, rules }

class _ContestScreenState extends State<ContestScreen> {
  late final ContestApi _api = widget.api ?? ContestService();
  Map<String, dynamic>? _current;
  List<Map<String, dynamic>> _board = const [];
  Map<String, dynamic>? _portfolio;
  List<Map<String, dynamic>> _lastWinners = const [];
  Object? _error;
  bool _loading = true;
  bool _joining = false;
  _Tab _tab = _Tab.board;
  Timer? _tick;
  Timer? _reload;
  int _loads = 0;
  late final CupPrices _prices = CupPrices(loader: widget.quoteLoader)..addListener(_onPrices);

  Map<String, dynamic>? get _contest {
    final c = _current?['contest'];
    return c is Map && c['id'] != null ? Map<String, dynamic>.from(c) : null;
  }

  Map<String, dynamic>? get _entry {
    final e = _current?['entry'];
    return e is Map ? Map<String, dynamic>.from(e) : null;
  }

  @override
  void initState() {
    super.initState();
    _load();
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
    // Prices move between these; the server decides rank, fills and other players.
    _reload = Timer.periodic(const Duration(seconds: 30), (_) {
      final state = WidgetsBinding.instance.lifecycleState;
      final visible = ModalRoute.of(context)?.isCurrent ?? true;
      if (visible && (state == null || state == AppLifecycleState.resumed)) _load(silent: true);
    });
  }

  void _onPrices() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _tick?.cancel();
    _reload?.cancel();
    _prices.dispose();
    super.dispose();
  }

  /// [silent] refreshes in the background: no spinner, and a failure keeps what is
  /// already on screen.
  Future<void> _load({bool silent = false}) async {
    if (silent && _current == null) return;
    final load = ++_loads;
    if (!silent) {
      setState(() {
        _loading = _current == null;
        _error = null;
      });
    }
    try {
      final current = await _api.current();
      final hasLive = current['contest'] is Map && (current['contest'] as Map)['id'] != null;
      final last = current['last_finished'] is Map ? (current['last_finished'] as Map)['id'] as String? : null;
      final board = hasLive || last != null ? await _api.board(contestId: hasLive ? null : last, limit: 500) : <Map<String, dynamic>>[];
      final portfolio = current['entry'] != null ? await _api.portfolio() : null;
      final winners = silent ? _lastWinners : hasLive && last != null ? await _lastWeekWinners(last) : const <Map<String, dynamic>>[];
      if (!mounted || load != _loads) return;
      setState(() {
        _current = current;
        _error = null;
        _board = board;
        _portfolio = portfolio;
        _lastWinners = winners;
        _loading = false;
      });
      _prices.watch([
        for (final p in _positions) (symbol: p['symbol'] as String, market: p['market'] as String),
      ]);
    } catch (e) {
      if (!mounted || silent || load != _loads) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  /// Last week's podium, for the winners card. Empty when nobody was ranked,
  /// and never a reason to fail the whole screen.
  Future<List<Map<String, dynamic>>> _lastWeekWinners(String contestId) async {
    try {
      final rows = await _api.board(contestId: contestId, limit: 3);
      final podium = rows.where((r) => ((r['rank'] as num?)?.toInt() ?? 99) <= 3).toList()
        ..sort((a, b) => (a['rank'] as num).compareTo(b['rank'] as num));
      return podium;
    } catch (_) {
      return const [];
    }
  }

  Future<void> _join() async {
    final contest = _contest;
    if (contest == null || _joining) return;
    setState(() => _joining = true);
    try {
      await _api.join(contest['id'] as String);
      await _load();
      _snack('You are in. Your contest cash is ready.');
    } catch (e) {
      _snack(e.toString());
    } finally {
      if (mounted) setState(() => _joining = false);
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // ── My entry at live prices ───────────────────────────────────────────────

  static List<Map<String, dynamic>> _rows(Object? list) => [for (final x in (list as List? ?? const [])) Map<String, dynamic>.from(x as Map)];

  List<Map<String, dynamic>> get _positions => _rows(_portfolio?['positions']);
  List<Map<String, dynamic>> get _orders => _rows(_portfolio?['orders']);
  double get _cash => ((_portfolio?['cash'] ?? _entry?['cash']) as num?)?.toDouble() ?? 0;

  CupHolding _value(Map<String, dynamic> row) =>
      CupHolding(row, quote: _prices.of(row['symbol'] as String, row['market'] as String), usdInr: cupUsdInr(_contest!));

  /// Balance and return right now. The server's own figures until live prices are in.
  ({double equity, double pct}) _standing(Map<String, dynamic> entry) {
    final positions = _positions;
    final start = (_contest?['starting_cash'] as num?)?.toDouble() ?? 0;
    if (_portfolio == null || start <= 0 || positions.every((p) => _prices.of(p['symbol'] as String, p['market'] as String) == null)) {
      return (equity: (entry['equity'] as num?)?.toDouble() ?? 0, pct: (entry['return_pct'] as num?)?.toDouble() ?? 0);
    }
    final equity = positions.fold(_cash, (sum, p) => sum + _value(p).value);
    return (equity: equity, pct: (equity / start - 1) * 100);
  }

  // ── Trading ───────────────────────────────────────────────────────────────

  bool get _canTrade => _entry != null && _entry!['disqualified'] != true;

  Future<void> _browse() async {
    final contest = _contest;
    if (contest == null || !_canTrade) return;
    final traded = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => ContestMarketScreen(
        api: _api,
        contest: contest,
        portfolio: _portfolio ?? {'cash': _cash},
        listLoader: widget.listLoader,
        quoteLoader: widget.quoteLoader,
      ),
    ));
    if (traded == true) await _load();
  }

  Future<void> _trade(CupHolding h, {required bool sell}) async {
    final contest = _contest;
    if (contest == null || !_canTrade) return;
    final filled = await showContestTradeSheet(
      context,
      api: _api,
      contest: contest,
      cash: _cash,
      pair: (symbol: h.symbol, market: h.market),
      name: h.quote?.name,
      held: h.quantity,
      sell: sell,
      quoteLoader: widget.quoteLoader,
    );
    if (filled) await _load();
  }

  Future<void> _openHolding(Map<String, dynamic> row) async {
    final contest = _contest!;
    final side = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: AppColors.pureWhite,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      builder: (_) => CupHoldingSheet(
        prices: _prices,
        holding: () => _value(row),
        orders: _orders,
        cap: positionCap(contest),
        canBuy: _canTrade,
        canSell: _canTrade,
      ),
    );
    if (side != null && mounted) await _trade(_value(row), sell: side == 'sell');
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) return _body();
    return Scaffold(
      appBar: AppBar(title: const Text('Titans Cup')),
      body: SafeArea(child: _body()),
    );
  }

  bool get _isPreview => _entry == null && _current?['join_blocked_reason'] == 'excluded';

  Widget _body() {
    if (_loading) return const ListSkeleton();
    if (_error != null) {
      return ErrorState(message: "We couldn't load the contest. Please try again.", onRetry: _load, error: _error, screen: 'titans_cup');
    }
    final contest = _contest;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.only(bottom: AppSpacing.xxl), children: [
        if (contest == null) _noContest() else ...[
          _header(contest),
          if (_entry == null) _joinCard(contest) else _myCard(contest, _entry!),
          if (_lastWinners.isNotEmpty) _winnersCard(),
          _tabs(),
          ...switch (_tab) {
            _Tab.board => _boardRows(),
            _Tab.portfolio => _portfolioRows(),
            _Tab.rules => [_rules(contest)],
          },
        ],
      ]),
    );
  }

  Widget _card({Key? key, required Widget child, Color? color, Color? border}) => Container(
        key: key,
        margin: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.md, AppSpacing.lg, 0),
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          color: color ?? AppColors.pureWhite,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: border ?? AppColors.birch),
        ),
        child: child,
      );

  Widget _noContest() {
    final last = _current?['last_finished'];
    return Column(children: [
      _card(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('No contest is running', style: AppText.cardTitle),
          const SizedBox(height: AppSpacing.xs),
          Text('A new Titans Cup opens every Monday at midnight.', style: AppText.body),
        ]),
      ),
      if (last is Map) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.xl, AppSpacing.lg, AppSpacing.sm),
          child: Align(alignment: Alignment.centerLeft, child: Text('FINAL STANDINGS · ${last['title'] ?? ''}'.toUpperCase(), style: AppText.sectionLabel)),
        ),
        ..._boardRows(),
      ],
    ]);
  }

  Widget _header(Map<String, dynamic> c) {
    final ends = DateTime.tryParse(c['ends_at']?.toString() ?? '');
    final entrants = (_current?['entrants'] as num?)?.toInt() ?? 0;
    return _card(
      color: AppColors.titanGoldSoft,
      border: AppColors.titanGold,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.emoji_events_rounded, color: AppColors.titanGold),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: Text(c['title']?.toString() ?? 'Titans Cup', style: AppText.cardTitle)),
          if (_isPreview)
            Container(
              key: const Key('contest_preview'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: AppCard.badge(AppColors.pureWhite),
              child: Text('PREVIEW', style: AppText.badge.copyWith(color: AppColors.ink3)),
            ),
        ]),
        const SizedBox(height: AppSpacing.md),
        Row(children: [
          _stat('Ends in', ends == null ? '–' : contestCountdown(ends.toLocal())),
          _stat('Players', '$entrants'),
          _stat('Contest cash', cupMoney((c['starting_cash'] as num?) ?? 0)),
        ]),
        if (cupPrize(c) case final prize?) ...[
          const SizedBox(height: AppSpacing.md),
          Divider(height: 1, color: AppColors.titanGold.withValues(alpha: 0.4)),
          const SizedBox(height: AppSpacing.md),
          Text("WINNER'S PRIZE", style: AppText.sectionLabel),
          const SizedBox(height: 2),
          Text('Finish #1 and your Cup profit is added to your wallet as virtual cash.', key: const Key('contest_prize'), style: AppText.body),
          if ((prize.now ?? 0) > 0) ...[
            const SizedBox(height: AppSpacing.xs),
            Text('Worth ${cupMoney(prize.now!)} right now', key: const Key('contest_prize_now'), style: AppText.bodyBold),
          ],
        ],
      ]),
    );
  }

  Widget _stat(String label, String value) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label.toUpperCase(), style: AppText.sectionLabel),
          const SizedBox(height: 2),
          Text(value, style: AppFonts.mono(size: 15, weight: FontWeight.w600, color: AppColors.ink)),
        ]),
      );

  Widget _joinCard(Map<String, dynamic> c) {
    final canJoin = _current?['can_join'] == true;
    final blocked = joinBlockedText(_current?['join_blocked_reason'] as String?);
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Everyone starts with the same ${cupMoney((c['starting_cash'] as num?) ?? 0)}', style: AppText.bodyBold),
        const SizedBox(height: AppSpacing.xs),
        Text(
          cupPrize(c) == null
              ? 'Your main wallet is not touched. Highest balance on Sunday night wins a badge and XP.'
              : 'You cannot lose money from your main wallet. Highest balance on Sunday night wins the prize, a badge and XP.',
          style: AppText.body,
        ),
        if (((_current?['entrants'] as num?) ?? 0) > 0) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            '${_current!['entrants']} player${_current!['entrants'] == 1 ? ' has' : 's have'} joined this week.',
            key: const Key('contest_entrants_line'),
            style: AppText.bodyBold,
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        if (canJoin)
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const Key('contest_join'),
              onPressed: _joining ? null : _join,
              child: Text(_joining ? 'Joining…' : 'Join this week'),
            ),
          )
        else
          Text(blocked, key: const Key('contest_blocked'), style: AppText.body),
      ]),
    );
  }

  Widget _myCard(Map<String, dynamic> c, Map<String, dynamic> e) {
    final (equity: equity, pct: ret) = _standing(e);
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('YOUR CONTEST BALANCE', style: AppText.sectionLabel),
              const SizedBox(height: 2),
              Text(cupMoney(equity), key: const Key('contest_equity'), style: AppText.valueMed),
            ]),
          ),
          Text(contestPct(ret), style: AppFonts.mono(size: 16, weight: FontWeight.w600, color: ret >= 0 ? AppColors.bull : AppColors.bear)),
        ]),
        const SizedBox(height: AppSpacing.sm),
        Text(contestStandingText(e, minTrades: (c['min_trades'] as num?)?.toInt() ?? 3), key: const Key('contest_standing'), style: AppText.body),
        const SizedBox(height: AppSpacing.md),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            key: const Key('contest_trade'),
            onPressed: _canTrade ? _browse : null,
            icon: const Icon(Icons.swap_vert_rounded),
            label: const Text('Trade'),
          ),
        ),
      ]),
    );
  }

  Widget _winnersCard() {
    final last = _current?['last_finished'];
    final title = last is Map ? '${last['title'] ?? ''}' : '';
    final prize = last is Map ? last['prize'] as num? : null;
    return _card(
      key: const Key('contest_winners'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text("LAST WEEK'S WINNERS${title.isEmpty ? '' : ' · $title'}".toUpperCase(), style: AppText.sectionLabel),
        const SizedBox(height: AppSpacing.sm),
        for (final r in _lastWinners)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              Icon(Icons.emoji_events_rounded, size: 18, color: switch ((r['rank'] as num).toInt()) {
                1 => AppColors.titanGold,
                2 => AppColors.ink4,
                _ => AppColors.ink3,
              }),
              const SizedBox(width: AppSpacing.sm),
              SizedBox(width: 28, child: Text('#${r['rank']}', style: AppFonts.mono(size: 13, weight: FontWeight.w600, color: AppColors.ink))),
              TitanAvatar(userId: r['user_id'] as String?, name: r['name'] as String?, size: 28, onTap: _profileOf(r)),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${r['name'] ?? 'Titan'}${r['is_me'] == true ? ' (you)' : ''}', style: AppText.bodyBold, overflow: TextOverflow.ellipsis),
                  if (r['rank'] == 1 && prize != null)
                    Text('Won ${cupMoney(prize)} for their wallet', key: const Key('contest_winner_prize'), style: AppText.bodySmall),
                ]),
              ),
              Text(contestPct(r['return_pct'] as num?), style: AppFonts.mono(size: 13, weight: FontWeight.w600, color: ((r['return_pct'] as num?) ?? 0) >= 0 ? AppColors.bull : AppColors.bear)),
            ]),
          ),
      ]),
    );
  }

  Widget _tabs() => Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, AppSpacing.sm),
        child: SegmentedButton<_Tab>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: _Tab.board, label: Text('Leaderboard')),
            ButtonSegment(value: _Tab.portfolio, label: Text('My trades')),
            ButtonSegment(value: _Tab.rules, label: Text('Rules')),
          ],
          selected: {_tab},
          onSelectionChanged: (s) => setState(() => _tab = s.first),
        ),
      );

  List<Widget> _boardRows() {
    final ranked = _board.where((r) => r['rank'] != null).toList();
    final waiting = _board.where((r) => r['rank'] == null).toList();
    final need = (_contest?['min_trades'] as num?)?.toInt() ?? 3;
    return [
      if (ranked.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, AppSpacing.sm),
          child: Text(
            _contest == null ? 'Nobody was ranked this time.' : 'Nobody is ranked yet. Make $need trades to be the first.',
            textAlign: TextAlign.center,
            style: AppText.body,
          ),
        ),
      for (final r in ranked) _boardRow(r),
      if (waiting.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, AppSpacing.xs),
          child: Text(_contest == null ? 'NOT RANKED' : 'NOT RANKED YET · $need TRADES NEEDED', key: const Key('contest_waiting'), style: AppText.sectionLabel),
        ),
        for (final r in waiting) _boardRow(r),
      ],
    ];
  }

  /// Opens a player's profile. Null (not tappable) until the server sends who they are.
  VoidCallback? _profileOf(Map<String, dynamic> r) {
    final id = r['user_id'] as String?;
    return id == null ? null : () => openUserProfile(context, id);
  }

  Widget _boardRow(Map<String, dynamic> r) {
    final rank = (r['rank'] as num?)?.toInt();
    final isMe = r['is_me'] == true;
    // My row matches my card above; everyone else is as the server last valued them.
    final live = isMe && _entry != null ? _standing(_entry!) : null;
    final ret = live?.pct ?? (r['return_pct'] as num?)?.toDouble() ?? 0;
    final trades = (r['trades'] as num?)?.toInt() ?? 0;
    final tradesText = trades == 1 ? '1 trade' : '$trades trades';
    final badge = badgeLabel(r['badge'] as String?);
    return InkWell(
      onTap: _profileOf(r),
      child: Container(
      color: isMe ? AppColors.goldPale : null,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: 10),
      child: Row(children: [
        SizedBox(
          width: 36,
          child: Text(rank == null ? '–' : '#$rank', style: AppFonts.mono(size: 13, weight: FontWeight.w600, color: rank != null && rank <= 3 ? AppColors.titanGold : AppColors.ink3)),
        ),
        TitanAvatar(userId: r['user_id'] as String?, name: r['name'] as String?),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(isMe ? '${r['name'] ?? 'Titan'} (you)' : '${r['name'] ?? 'Titan'}', style: AppText.bodyBold, overflow: TextOverflow.ellipsis),
            Text(
              badge.isNotEmpty ? '$badge · $tradesText' : tradesText,
              style: AppText.bodySmall,
            ),
          ]),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(contestPct(ret), style: AppFonts.mono(size: 14, weight: FontWeight.w600, color: ret >= 0 ? AppColors.bull : AppColors.bear)),
          Text(cupMoney(live?.equity ?? (r['equity'] as num?) ?? 0), style: AppText.bodySmall),
        ]),
      ]),
      ),
    );
  }

  List<Widget> _portfolioRows() {
    final p = _portfolio;
    if (p == null) {
      return [Padding(padding: const EdgeInsets.all(AppSpacing.xl), child: Text('Join the contest to start trading.', textAlign: TextAlign.center, style: AppText.body))];
    }
    final rows = _positions, orders = _orders;
    final holdings = [for (final r in rows) _value(r)];
    Widget label(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, AppSpacing.xs),
          child: Text(text, style: AppText.sectionLabel),
        );
    return [
      CupSummaryCard(holdings: holdings, orders: orders, cash: _cash, startingCash: (_contest?['starting_cash'] as num?)?.toDouble() ?? 0),
      const Padding(padding: EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.sm, AppSpacing.lg, 0), child: PriceFreshnessNote()),
      label('HOLDINGS · ${holdings.length}'),
      if (holdings.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: Text('No holdings yet. Tap Trade to see every stock and coin you can buy.', style: AppText.body),
        ),
      for (final (i, h) in holdings.indexed)
        CupHoldingRow(
          holding: h,
          onOpen: () => _openHolding(rows[i]),
          onBuy: _canTrade ? () => _trade(h, sell: false) : null,
          onSell: _canTrade ? () => _trade(h, sell: true) : null,
        ),
      label('RECENT TRADES'),
      if (orders.isEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg), child: Text('No trades yet.', style: AppText.body)),
      for (final o in orders) CupTradeRow(order: o),
    ];
  }

  Widget _rules(Map<String, dynamic> c) {
    final cash = cupMoney((c['starting_cash'] as num?) ?? 0);
    final markets = cupMarkets(c);
    final names = [for (final m in markets) cupMarketName(m)];
    final joined = names.length < 2 ? names.join() : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
    final us = markets.contains(MarketHours.usStock);
    final usHours = MarketHours.isUsDst() ? '19:00 to 01:30' : '20:00 to 02:30';
    final minPrice = (c['min_price'] as num?) ?? 0;
    final prize = cupPrize(c) != null;
    final lines = [
      'Free to join. Entries close Thursday at 11:59 PM, and the contest ends Sunday at midnight.',
      'Everyone starts with the same $cash of contest cash. ${prize ? 'Losses in the Cup never touch your main wallet.' : 'Your main wallet is never touched.'}',
      'Trade $joined at live prices. Futures and options are not part of the Cup.',
      'Indian stocks trade 09:15 to 15:30 IST on market days.${us ? ' US stocks trade $usHours IST on US market days.' : ''} Crypto never closes.',
      if (us) 'US stocks are bought in rupees. The dollar rate is set once and stays the same all week, so only the share price moves your balance.',
      if (minPrice > 0) 'You can only buy at ₹${cupQuantity(minPrice)} or more${us ? ' (\$${cupQuantity(minPrice)} for US stocks)' : ''}, because very cheap coins jump too much.',
      'One holding can be at most ${c['max_position_pct'] ?? 25}% of your starting cash.',
      'Each trade costs a ${((c['fee_bps'] as num?) ?? 10) / 100}% fee, and you get up to ${c['max_trades'] ?? 200} trades a week.',
      'You need ${c['min_trades'] ?? 3} trades to be ranked. Everyone who joined is on the leaderboard, and the highest ranked balance wins.',
      if (prize) ...[
        'The winner gets the profit they made in the Cup added to their main wallet when the Cup ends. No profit, no prize.',
        'If balances are equal, the player with fewer trades wins, then whoever joined first.',
        'Everyone who is ranked gets a badge and XP.',
        'All of it is virtual cash. There is no real money and no entry fee, and the prize does not count as trading profit in the League.',
      ] else
        'Prizes are badges and XP only. There is no real money, entry fee or cash prize.',
      'New accounts can join 24 hours after sign-up. One entry per person.',
    ];
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final l in lines)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('•  ', style: AppText.body),
              Expanded(child: Text(l, style: AppText.body)),
            ]),
          ),
      ]),
    );
  }
}
