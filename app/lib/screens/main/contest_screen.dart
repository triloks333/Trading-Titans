import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/money.dart';
import '../../core/theme.dart';
import '../../services/contest_service.dart';
import '../../services/market_service.dart';
import '../../widgets/error_state.dart';
import '../../widgets/skeleton.dart';

/// The Titans Cup: header with countdown, join or your entry, then the
/// leaderboard, your trades and the rules. Pushed on its own, or drawn inside
/// the Compete tab with [embedded].
class ContestScreen extends StatefulWidget {
  const ContestScreen({super.key, this.api, this.embedded = false});
  final ContestApi? api;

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
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _current == null;
      _error = null;
    });
    try {
      final current = await _api.current();
      final hasLive = current['contest'] is Map && (current['contest'] as Map)['id'] != null;
      final last = current['last_finished'] is Map ? (current['last_finished'] as Map)['id'] as String? : null;
      final board = hasLive || last != null ? await _api.board(contestId: hasLive ? null : last) : <Map<String, dynamic>>[];
      final portfolio = current['entry'] != null ? await _api.portfolio() : null;
      final winners = hasLive && last != null ? await _lastWeekWinners(last) : const <Map<String, dynamic>>[];
      if (!mounted) return;
      setState(() {
        _current = current;
        _board = board;
        _portfolio = portfolio;
        _lastWinners = winners;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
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

  Future<void> _openTrade({Map<String, dynamic>? position}) async {
    final contest = _contest;
    final entry = _entry;
    if (contest == null || entry == null) return;
    final done = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.pureWhite,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      builder: (_) => ContestTradeSheet(
        api: _api,
        contest: contest,
        cash: (_portfolio?['cash'] as num?)?.toDouble() ?? (entry['cash'] as num?)?.toDouble() ?? 0,
        position: position,
      ),
    );
    if (done == true) await _load();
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
          _stat('Contest cash', Money.wallet((c['starting_cash'] as num?) ?? 0)),
        ]),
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
        Text('Everyone starts with the same ${Money.wallet((c['starting_cash'] as num?) ?? 0)}', style: AppText.bodyBold),
        const SizedBox(height: AppSpacing.xs),
        Text('Your main wallet is not touched. Highest balance on Sunday night wins a badge and XP.', style: AppText.body),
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
    final ret = (e['return_pct'] as num?)?.toDouble() ?? 0;
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('YOUR CONTEST BALANCE', style: AppText.sectionLabel),
              const SizedBox(height: 2),
              Text(Money.wallet((e['equity'] as num?) ?? 0), style: AppText.valueMed),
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
            onPressed: e['disqualified'] == true ? null : () => _openTrade(),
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
              Expanded(child: Text('${r['name'] ?? 'Titan'}${r['is_me'] == true ? ' (you)' : ''}', style: AppText.bodyBold, overflow: TextOverflow.ellipsis)),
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
    final me = _board.where((r) => r['is_me'] == true && r['rank'] == null).firstOrNull;
    if (ranked.isEmpty && me == null) {
      return [
        Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Text('Nobody is ranked yet. Players appear here after their third trade.', textAlign: TextAlign.center, style: AppText.body),
        ),
      ];
    }
    return [for (final r in ranked) _boardRow(r), if (me != null) _boardRow(me)];
  }

  Widget _boardRow(Map<String, dynamic> r) {
    final rank = (r['rank'] as num?)?.toInt();
    final ret = (r['return_pct'] as num?)?.toDouble() ?? 0;
    final isMe = r['is_me'] == true;
    final badge = badgeLabel(r['badge'] as String?);
    return Container(
      color: isMe ? AppColors.goldPale : null,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: 10),
      child: Row(children: [
        SizedBox(
          width: 36,
          child: Text(rank == null ? '–' : '#$rank', style: AppFonts.mono(size: 13, weight: FontWeight.w600, color: rank != null && rank <= 3 ? AppColors.titanGold : AppColors.ink3)),
        ),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(isMe ? '${r['name'] ?? 'Titan'} (you)' : '${r['name'] ?? 'Titan'}', style: AppText.bodyBold, overflow: TextOverflow.ellipsis),
            Text(
              rank == null ? 'Not ranked yet · ${r['trades'] ?? 0} trades' : badge.isNotEmpty ? '$badge · ${r['trades']} trades' : '${r['trades']} trades',
              style: AppText.bodySmall,
            ),
          ]),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(contestPct(ret), style: AppFonts.mono(size: 14, weight: FontWeight.w600, color: ret >= 0 ? AppColors.bull : AppColors.bear)),
          Text(Money.wallet((r['equity'] as num?) ?? 0), style: AppText.bodySmall),
        ]),
      ]),
    );
  }

  List<Widget> _portfolioRows() {
    final p = _portfolio;
    if (p == null) {
      return [Padding(padding: const EdgeInsets.all(AppSpacing.xl), child: Text('Join the contest to start trading.', textAlign: TextAlign.center, style: AppText.body))];
    }
    final positions = [for (final x in (p['positions'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
    final orders = [for (final x in (p['orders'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
    return [
      _card(
        child: Row(children: [
          _stat('Cash', Money.wallet((p['cash'] as num?) ?? 0)),
          _stat('Holdings', Money.wallet(((p['equity'] as num?) ?? 0) - ((p['cash'] as num?) ?? 0))),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, AppSpacing.xs),
        child: Text('HOLDINGS', style: AppText.sectionLabel),
      ),
      if (positions.isEmpty)
        Padding(padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg), child: Text('No holdings yet. Tap Trade to buy your first stock or coin.', style: AppText.body)),
      for (final pos in positions)
        ListTile(
          title: Text('${pos['symbol']}', style: AppText.bodyBold),
          subtitle: Text('${Money.quantity((pos['quantity'] as num?) ?? 0, market: pos['market'] as String?)} @ ${Money.wallet((pos['avg_price'] as num?) ?? 0, decimals: 2)}', style: AppText.bodySmall),
          trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(Money.wallet((pos['value'] as num?) ?? 0), style: AppText.bodyBold),
            Text(Money.signedWallet((pos['pnl'] as num?) ?? 0), style: AppFonts.mono(size: 12, color: ((pos['pnl'] as num?) ?? 0) >= 0 ? AppColors.bull : AppColors.bear)),
          ]),
          onTap: _entry?['disqualified'] == true ? null : () => _openTrade(position: pos),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, AppSpacing.xs),
        child: Text('RECENT TRADES', style: AppText.sectionLabel),
      ),
      if (orders.isEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg), child: Text('No trades yet.', style: AppText.body)),
      for (final o in orders)
        ListTile(
          dense: true,
          title: Text('${o['side'] == 'buy' ? 'Bought' : 'Sold'} ${Money.quantity((o['quantity'] as num?) ?? 0, market: o['market'] as String?)} ${o['symbol']}', style: AppText.body),
          trailing: Text(Money.wallet((o['total'] as num?) ?? 0), style: AppText.bodySmall),
        ),
    ];
  }

  Widget _rules(Map<String, dynamic> c) {
    final cash = Money.wallet((c['starting_cash'] as num?) ?? 0);
    final markets = ((c['markets'] as List?) ?? const ['stock', 'crypto']).map((m) => m == 'stock' ? 'Indian stocks' : m == 'crypto' ? 'crypto' : '$m').join(' and ');
    final lines = [
      'Free to join. Entries close Thursday at 11:59 PM, and the contest ends Sunday at midnight.',
      'Everyone starts with the same $cash of contest cash. Your main wallet is never touched.',
      'Trade $markets at live prices. Indian stocks trade only while the market is open.',
      'One holding can be at most ${c['max_position_pct'] ?? 25}% of your starting cash.',
      'Each trade costs a ${((c['fee_bps'] as num?) ?? 10) / 100}% fee, and you get up to ${c['max_trades'] ?? 200} trades a week.',
      'You need ${c['min_trades'] ?? 3} trades to be ranked. Highest balance wins.',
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

/// Buy or sell one symbol with contest cash.
class ContestTradeSheet extends StatefulWidget {
  const ContestTradeSheet({super.key, required this.api, required this.contest, required this.cash, this.position});
  final ContestApi api;
  final Map<String, dynamic> contest;
  final double cash;
  final Map<String, dynamic>? position;

  @override
  State<ContestTradeSheet> createState() => _ContestTradeSheetState();
}

class _ContestTradeSheetState extends State<ContestTradeSheet> {
  late String _market = widget.position?['market'] as String? ?? 'stock';
  late String _side = widget.position == null ? 'buy' : 'sell';
  String? _symbol;
  String? _name;
  double? _price;
  bool _busy = false;
  String? _error;
  List<Map<String, dynamic>> _results = const [];
  final _query = TextEditingController();
  final _qty = TextEditingController();
  Timer? _debounce;

  List<String> get _markets => [for (final m in (widget.contest['markets'] as List? ?? const ['stock', 'crypto'])) '$m'];
  int get _feeBps => (widget.contest['fee_bps'] as num?)?.toInt() ?? 10;

  @override
  void initState() {
    super.initState();
    final pos = widget.position;
    if (pos != null) _pick(pos['symbol'] as String, pos['symbol'] as String);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    _qty.dispose();
    super.dispose();
  }

  void _search(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      if (q.trim().length < 2) return setState(() => _results = const []);
      final r = await MarketService.search(q.trim(), _market);
      if (mounted) setState(() => _results = r.take(8).toList());
    });
  }

  Future<void> _pick(String symbol, String name) async {
    setState(() {
      _symbol = symbol;
      _name = name;
      _price = null;
      _results = const [];
      _error = null;
    });
    final q = await MarketService.quote(symbol, _market);
    if (mounted) setState(() => _price = q?.price);
  }

  double? get _quantity => double.tryParse(_qty.text.trim());

  Future<void> _submit() async {
    final qty = _quantity;
    if (_symbol == null || qty == null || qty <= 0) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.order(symbol: _symbol!, market: _market, side: _side, quantity: qty);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qty = _quantity;
    final price = _price;
    final cost = price != null && qty != null ? buyCost(price, qty, feeBps: _feeBps) : null;
    final held = (widget.position?['quantity'] as num?)?.toDouble();
    return Padding(
      padding: EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, MediaQuery.of(context).viewInsets.bottom + AppSpacing.lg),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Contest trade', style: AppText.cardTitle),
        const SizedBox(height: AppSpacing.xs),
        Text('Contest cash ${Money.wallet(widget.cash)}', style: AppText.bodySmall),
        const SizedBox(height: AppSpacing.md),
        if (widget.position == null) ...[
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [for (final m in _markets) ButtonSegment(value: m, label: Text(m == 'stock' ? 'Stocks' : m == 'crypto' ? 'Crypto' : m))],
            selected: {_market},
            onSelectionChanged: (s) => setState(() {
              _market = s.first;
              _symbol = null;
              _price = null;
              _results = const [];
              _query.clear();
            }),
          ),
          const SizedBox(height: AppSpacing.md),
          TextField(
            key: const Key('contest_search'),
            controller: _query,
            decoration: InputDecoration(hintText: _market == 'crypto' ? 'Search coins, e.g. BTC' : 'Search stocks, e.g. TCS'),
            onChanged: _search,
          ),
          for (final r in _results)
            ListTile(
              dense: true,
              title: Text('${r['symbol']}', style: AppText.bodyBold),
              subtitle: Text('${r['name'] ?? ''}', style: AppText.bodySmall, overflow: TextOverflow.ellipsis),
              onTap: () => _pick('${r['symbol']}', '${r['name'] ?? r['symbol']}'),
            ),
        ] else
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [ButtonSegment(value: 'buy', label: Text('Buy more')), ButtonSegment(value: 'sell', label: Text('Sell'))],
            selected: {_side},
            onSelectionChanged: (s) => setState(() => _side = s.first),
          ),
        if (_symbol != null) ...[
          const SizedBox(height: AppSpacing.md),
          Row(children: [
            Expanded(child: Text(_name ?? _symbol!, style: AppText.bodyBold, overflow: TextOverflow.ellipsis)),
            Text(price == null ? 'Loading price…' : Money.wallet(price, decimals: 2), style: AppFonts.mono(size: 14, weight: FontWeight.w600, color: AppColors.ink)),
          ]),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            key: const Key('contest_qty'),
            controller: _qty,
            keyboardType: TextInputType.numberWithOptions(decimal: _market == 'crypto'),
            decoration: InputDecoration(
              labelText: _market == 'crypto' ? 'Quantity (fractions allowed)' : 'Quantity (whole shares)',
              helperText: held != null && _side == 'sell' ? 'You hold ${Money.quantity(held, market: _market)}' : 'Max one holding: ${Money.wallet(positionCap(widget.contest))}',
            ),
            onChanged: (_) => setState(() {}),
          ),
          if (cost != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              _side == 'buy' ? 'About ${Money.wallet(cost, decimals: 2)} including the ${_feeBps / 100}% fee' : 'About ${Money.wallet(price! * qty!, decimals: 2)} before the ${_feeBps / 100}% fee',
              style: AppText.bodySmall,
            ),
          ],
        ],
        if (_error != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(_error!, key: const Key('contest_error'), style: AppFonts.sans(size: 13, color: AppColors.bear)),
        ],
        const SizedBox(height: AppSpacing.lg),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            key: const Key('contest_submit'),
            onPressed: _busy || _symbol == null || qty == null || qty <= 0 ? null : _submit,
            child: Text(_busy ? 'Placing…' : _side == 'buy' ? 'Buy with contest cash' : 'Sell'),
          ),
        ),
      ]),
    );
  }
}
