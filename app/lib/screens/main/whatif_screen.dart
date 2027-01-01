import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/currency.dart';
import '../../core/market_hours.dart';
import '../../core/money.dart';
import '../../core/theme.dart';
import '../../core/whatif_math.dart';
import '../../services/app_flags_service.dart';
import '../../services/churn_telemetry_service.dart';
import '../../services/plan_service.dart';
import '../../services/supabase_service.dart';
import '../../services/theme_service.dart';
import '../../services/whatif_service.dart';
import '../../widgets/auth_kit.dart';
import '../../widgets/upgrade_sheet.dart';
import '../../widgets/whatif_chart.dart';
import '../../widgets/whatif_search_sheet.dart';
import 'stock_detail_screen.dart';

/// Counts one use against the free daily limit; false when it is used up.
typedef WhatIfMeter = Future<bool> Function(String ref);

typedef _Pick = ({String symbol, String name});

const _europe = 'europe';

/// Market key, tab name, and the picks shown under it, best known first.
const List<(String, String, List<_Pick>)> _markets = [
  (MarketHours.stock, 'India', [
    (symbol: 'RELIANCE', name: 'Reliance'), (symbol: 'TCS', name: 'TCS'), (symbol: 'HDFCBANK', name: 'HDFC Bank'),
    (symbol: 'INFY', name: 'Infosys'), (symbol: 'NIFTY', name: 'Nifty 50'),
  ]),
  (MarketHours.usStock, 'US', [
    (symbol: 'AAPL', name: 'Apple'), (symbol: 'NVDA', name: 'NVIDIA'), (symbol: 'TSLA', name: 'Tesla'),
    (symbol: 'MSFT', name: 'Microsoft'), (symbol: 'AMZN', name: 'Amazon'),
  ]),
  (_europe, 'Europe', [
    (symbol: 'ASML.AS', name: 'ASML'), (symbol: 'MC.PA', name: 'LVMH'), (symbol: 'SAP.DE', name: 'SAP'),
    (symbol: 'RACE.MI', name: 'Ferrari'), (symbol: 'SHEL.L', name: 'Shell'),
  ]),
  (MarketHours.pakistanStock, 'Pakistan', [
    (symbol: 'LUCK.KA', name: 'Lucky Cement'), (symbol: 'OGDC.KA', name: 'OGDC'), (symbol: 'HBL.KA', name: 'Habib Bank'),
    (symbol: 'SYS.KA', name: 'Systems'), (symbol: 'FFC.KA', name: 'Fauji Fertilizer'),
  ]),
  (MarketHours.crypto, 'Crypto', [
    (symbol: 'BTC', name: 'Bitcoin'), (symbol: 'ETH', name: 'Ethereum'), (symbol: 'SOL', name: 'Solana'),
    (symbol: 'DOGE', name: 'Dogecoin'), (symbol: 'XRP', name: 'XRP'),
  ]),
  (MarketHours.commodity, 'Gold & more', [
    (symbol: 'GC=F', name: 'Gold'), (symbol: 'SI=F', name: 'Silver'), (symbol: 'CL=F', name: 'Crude Oil'),
    (symbol: 'NG=F', name: 'Natural Gas'), (symbol: 'HG=F', name: 'Copper'),
  ]),
];

const _notes = {
  MarketHours.pakistanStock: 'Some companies, such as Hub Power, are missing because our price source has no history for them.',
  _europe: 'Covers 21 exchanges, from London and Paris to Warsaw and Istanbul.',
};

class WhatIfScreen extends StatefulWidget {
  const WhatIfScreen({super.key, this.service, this.meter});

  /// Replace the history service and the free-use counter (tests).
  final WhatIfService? service;
  final WhatIfMeter? meter;

  @override
  State<WhatIfScreen> createState() => _WhatIfScreenState();
}

class _WhatIfScreenState extends State<WhatIfScreen> {
  static const _years = [1, 3, 5, 10];

  late final WhatIfService _service = widget.service ?? WhatIfService.instance;
  final Currency _home = Money.display;
  bool get _south => _home == Currency.inr || _home == Currency.pkr;

  // Opens on a stock the person is likely to know.
  late String _market = switch (_home) {
    Currency.inr => MarketHours.stock,
    Currency.usd => MarketHours.usStock,
    Currency.eur => _europe,
    Currency.pkr => MarketHours.pakistanStock,
  };
  late _Pick _pick = _picks.first;
  late final String _example = '$_market:${_pick.symbol}';

  int? _yearsAgo = 5; // null with no _date means as far back as it goes
  DateTime? _date;
  bool _monthly = false;
  late final _amount = TextEditingController(text: _south ? '10000' : '1000');

  bool _loading = false, _locked = false;
  int _request = 0;
  WhatIfSeries? _series, _bench;
  WhatIfFailure? _failure;

  List<_Pick> get _picks => _markets.firstWhere((m) => m.$1 == _market).$3;
  double get _money => double.tryParse(_amount.text.replaceAll(',', '')) ?? 0;

  /// The index the stock is measured against, in the same currency.
  (String, String, String) get _benchmark => switch (_market) {
        MarketHours.stock => ('NIFTY', MarketHours.stock, 'Nifty 50'),
        MarketHours.usStock => ('^GSPC', MarketHours.usStock, 'S&P 500'),
        _europe => ('^STOXX', _europe, 'Europe 600'),
        _ when _home == Currency.inr => ('NIFTY', MarketHours.stock, 'Nifty 50'),
        _ => ('^GSPC', MarketHours.usStock, 'S&P 500'),
      };

  @override
  void initState() {
    super.initState();
    _example; // fixed before anything can change the pick
    _load();
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  /// Free accounts get one stock a day, with any amount, plan and period. The
  /// stock the screen opens on is an example and never counts.
  Future<bool> _allowed() async {
    if ('$_market:${_pick.symbol}' == _example) return true;
    final day = DateTime.now().toIso8601String().substring(0, 10), ref = '$day:$_market:${_pick.symbol}';
    if (widget.meter != null) return widget.meter!(ref);
    if (PlanService.instance.limitFor(PlanFeature.whatIf) == null) return true;
    try {
      final res = await SupabaseService().client.rpc('use_feature', params: {'p_feature': PlanFeature.whatIf, 'p_ref': ref});
      return !(res is Map && res['allowed'] == false);
    } catch (_) {
      return true; // a metering hiccup must not break the screen
    }
  }

  Future<void> _load() async {
    final id = ++_request, pick = _pick, market = _market;
    final (benchSymbol, benchMarket, _) = _benchmark;
    setState(() {
      _loading = true;
      _locked = false;
      _failure = null;
      _series = null;
      _bench = null;
    });
    // The history first: a stock that fails to load must not cost the free use.
    WhatIfSeries? series;
    WhatIfFailure? failure;
    try {
      series = await _service.series(pick.symbol, market, _home.code);
    } on WhatIfFailure catch (e) {
      failure = e;
    }
    if (!mounted || id != _request) return;
    final allowed = failure != null || await _allowed();
    if (widget.meter == null) unawaited(PlanService.instance.refreshUsage());
    if (!mounted || id != _request) return;
    setState(() {
      _loading = false;
      _locked = !allowed;
      _failure = failure;
      _series = allowed ? series : null;
    });
    if (_series == null || benchSymbol == pick.symbol) return;
    try {
      final bench = await _service.series(benchSymbol, benchMarket, _home.code);
      if (mounted && id == _request) setState(() => _bench = bench);
    } on WhatIfFailure {/* the comparison is extra; the answer stands without it */}
  }

  void _choose(_Pick pick, [String? market]) {
    if (pick.symbol == _pick.symbol && (market ?? _market) == _market && _failure == null) return;
    setState(() {
      _market = market ?? _market;
      _pick = pick;
    });
    ChurnTelemetryService.instance.recordButtonTap('whatif_run_simulation_cta', extra: {'sym': pick.symbol});
    _load();
  }

  Future<void> _openSearch() async {
    final hit = await showModalBottomSheet<WhatIfHit>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => WhatIfSearchSheet(
        market: _market,
        marketName: switch (_market) {
          MarketHours.crypto => 'Crypto',
          MarketHours.commodity => 'Gold & more',
          _ => '${_markets.firstWhere((m) => m.$1 == _market).$2} stocks',
        },
        service: _service,
        note: _notes[_market],
      ),
    );
    if (hit != null) _choose((symbol: hit.symbol, name: hit.name));
  }

  Future<void> _pickDate() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final first = _series == null ? DateTime(today.year - 20, today.month, today.day) : DateUtils.dateOnly(whatIfDate(_series!.days.first));
    final last = today.subtract(const Duration(days: 7));
    if (!first.isBefore(last)) return;
    final now = _date ?? DateTime(today.year - (_yearsAgo ?? 5), today.month, today.day);
    final picked = await showDatePicker(
      context: context,
      firstDate: first,
      lastDate: last,
      initialDate: now.isBefore(first) ? first : now.isAfter(last) ? last : now,
      helpText: _monthly ? 'First payment on' : 'Money put in on',
    );
    if (picked != null && mounted) {
      setState(() {
        _date = picked;
        _yearsAgo = null;
      });
    }
  }

  DateTime _start(WhatIfSeries s) {
    if (_date != null) return _date!;
    if (_yearsAgo == null) return whatIfDate(s.days.first);
    return addMonths(DateTime.now(), -12 * _yearsAgo!);
  }

  String _fmt(double v) => whatIfMoney(v, _home);
  static String _day(int d) => DateFormat('d MMM yyyy').format(whatIfDate(d));

  /// True when the app has a page to trade this on. Tickers with a hyphen and
  /// indices have none, and in Europe only Milan does.
  String? get _tradeMarket {
    final s = _pick.symbol;
    return switch (_market) {
      MarketHours.stock => s.contains('-') || const {'NIFTY', 'BANKNIFTY', 'SENSEX'}.contains(s) ? null : _market,
      MarketHours.usStock => s.contains('-') || !AppFlagsService.instance.usStocksEnabled ? null : _market,
      _europe => s.endsWith('.MI') ? MarketHours.italyStock : null,
      MarketHours.crypto => s.contains('-') ? null : _market,
      _ => _market,
    };
  }

  @override
  Widget build(BuildContext context) {
    final s = _series;
    final r = s == null ? null : WhatIfResult.run(s, amount: _money, start: _start(s), monthly: _monthly);
    final bench = r == null || _bench == null ? null : r.replay(_bench!);
    final tradeMarket = _tradeMarket;

    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 10, AppSpacing.lg, 10),
            child: Row(children: [
              AuthIconButton(icon: Icons.arrow_back_rounded, label: 'Back', onTap: () => Navigator.of(context).maybePop()),
              const SizedBox(width: 10),
              Expanded(child: Text('What-If simulator', style: AppFonts.sans(size: 20, weight: FontWeight.w700, color: AppColors.ink))),
              ListenableBuilder(
                listenable: ThemeService(),
                builder: (_, _) => AuthIconButton(
                  icon: AppColors.isDark ? Icons.dark_mode_outlined : Icons.light_mode_outlined,
                  label: 'Toggle light or dark theme',
                  onTap: () => ThemeService().setThemeMode(AppColors.isDark ? ThemeMode.light : ThemeMode.dark),
                ),
              ),
            ]),
          ),
          _chipRow([
            for (final (key, label, picks) in _markets)
              _chip(label, key == _market, () {
                if (key != _market) _choose(picks.first, key);
              }),
          ], padding: AppSpacing.lg),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 12, AppSpacing.lg, AppSpacing.lg),
              children: [
                _inputs(),
                const SizedBox(height: 12),
                if (_locked)
                  const LockedFeatureCard(
                    title: 'Today\'s free stock is used',
                    message: 'Free accounts can look up one stock a day, with any amount and period. Pro has no limit.',
                    source: 'whatif_daily',
                  )
                else if (s == null || r == null)
                  _placeholder(s)
                else ...[
                  _answer(s, r, bench),
                  const SizedBox(height: 12),
                  _comparison(r, bench),
                  const SizedBox(height: 12),
                  _ride(s, r),
                  ..._caveats(s, r),
                ],
                const SizedBox(height: 12),
                const UsageChip(feature: PlanFeature.whatIf, noun: 'What-If stocks', period: 'today'),
                const SizedBox(height: 10),
                Text(
                  'Worked out from daily closing prices, without fees or tax. Past returns don\'t guarantee future returns.',
                  style: AppFonts.sans(size: 11, color: AppColors.ink4),
                ),
                if (tradeMarket != null) ...[
                  const SizedBox(height: 14),
                  ElevatedButton(
                    onPressed: () => Navigator.of(context)
                        .push(MaterialPageRoute(builder: (_) => StockDetailScreen(symbol: _pick.symbol, market: tradeMarket, name: _pick.name))),
                    child: Text('Practise trading ${_pick.name}', maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ],
              ],
            ),
          ),
        ]),
      ),
    );
  }

  // ── What to simulate ───────────────────────────────────────────────────────

  Widget _inputs() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Material(
          color: AppColors.pureWhite,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.lg), side: BorderSide(color: AppColors.birch)),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.lg),
            onTap: _openSearch,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(children: [
                WhatIfBadge(symbol: _pick.symbol),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(_pick.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.bodyBold),
                    Text(whatIfTicker(_pick.symbol), style: AppFonts.mono(size: 12, color: AppColors.ink4)),
                  ]),
                ),
                Icon(Icons.search_rounded, size: 18, color: AppColors.goldMid),
                const SizedBox(width: 4),
                Text('Search', style: AppFonts.sans(size: 13, weight: FontWeight.w600, color: AppColors.goldMid)),
                const SizedBox(width: 4),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 8),
        _chipRow([for (final p in _picks) _chip(p.name, p.symbol == _pick.symbol, () => _choose(p))]),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(child: _chip('One time', !_monthly, () => setState(() => _monthly = false))),
          const SizedBox(width: 6),
          Expanded(child: _chip('Every month', _monthly, () => setState(() => _monthly = true))),
        ]),
        const SizedBox(height: 12),
        TextField(
          controller: _amount,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9,]')), LengthLimitingTextInputFormatter(12)],
          style: AppFonts.mono(size: 16, weight: FontWeight.w500, color: AppColors.ink),
          decoration: InputDecoration(
            labelText: _monthly ? 'Amount each month' : 'Amount',
            prefixText: '${_home.symbol.trim()} ',
            prefixStyle: AppFonts.mono(size: 16, color: AppColors.ink3),
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        Row(children: [
          for (final (i, v) in (_south ? const [1000.0, 10000.0, 100000.0, 500000.0] : const [100.0, 1000.0, 5000.0, 10000.0]).indexed) ...[
            if (i > 0) const SizedBox(width: 6),
            Expanded(
              child: _chip(whatIfMoney(v, _home, compact: true), _money == v, () => setState(() => _amount.text = v.round().toString()), mono: true),
            ),
          ],
        ]),
        const SizedBox(height: 14),
        Row(children: [
          for (final y in _years) ...[
            Expanded(child: _chip('${y}Y', _yearsAgo == y, () => _setYears(y), mono: true)),
            const SizedBox(width: 6),
          ],
          Expanded(child: _chip('Max', _yearsAgo == null && _date == null, () => _setYears(null), mono: true)),
          const SizedBox(width: 6),
          Expanded(
            flex: _date == null ? 1 : 2,
            child: _chip(_date == null ? 'Date' : DateFormat('d MMM yy').format(_date!), _date != null, _pickDate),
          ),
        ]),
      ]);

  void _setYears(int? years) => setState(() {
        _yearsAgo = years;
        _date = null;
      });

  /// Chips that scroll sideways when they don't fit.
  Widget _chipRow(List<Widget> chips, {double padding = 0}) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: padding),
        child: Row(spacing: 6, children: chips),
      );

  Widget _chip(String label, bool on, VoidCallback onTap, {bool mono = false}) {
    final color = on ? AppColors.goldMid : AppColors.ink3;
    return Semantics(
      selected: on,
      button: true,
      child: Material(
        color: on ? AppColors.goldPale : Colors.transparent,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.sm), side: BorderSide(color: on ? AppColors.goldMid : AppColors.birch)),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 34),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            alignment: Alignment.center,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label,
                    maxLines: 1,
                    style: mono
                        ? AppFonts.mono(size: 13, weight: FontWeight.w600, color: color)
                        : AppFonts.sans(size: 13, weight: FontWeight.w600, color: color)),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── The answer ─────────────────────────────────────────────────────────────

  Widget _placeholder(WhatIfSeries? s) {
    final failure = _failure;
    final text = failure?.message ??
        (_money <= 0 ? 'Enter an amount to see the result.' : 'Not enough price history for that period. Pick an earlier date.');
    return Container(
      constraints: const BoxConstraints(minHeight: 200),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: AppCard.primary,
      child: _loading
          ? const CircularProgressIndicator()
          : Column(mainAxisSize: MainAxisSize.min, children: [
              if (failure != null) ...[
                Icon(failure.canRetry ? Icons.cloud_off_rounded : Icons.search_off_rounded, size: 28, color: AppColors.ink4),
                const SizedBox(height: 10),
              ],
              Text(text, textAlign: TextAlign.center, style: AppText.body),
              if (failure != null) ...[
                const SizedBox(height: 6),
                TextButton(
                  onPressed: failure.canRetry ? _load : _openSearch,
                  child: Text(failure.canRetry ? 'Try again' : 'Pick another'),
                ),
              ],
            ]),
    );
  }

  Widget _answer(WhatIfSeries s, WhatIfResult r, List<double>? bench) {
    final up = r.gain >= 0, tone = up ? AppColors.bull : AppColors.bear;
    final strong = TextStyle(fontWeight: FontWeight.w700, color: AppColors.ink);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppCard.primary,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Text.rich(TextSpan(style: AppFonts.sans(size: 14, color: AppColors.ink3, height: 1.4), children: [
              TextSpan(text: _fmt(_money), style: strong),
              TextSpan(text: _monthly ? ' a month in ' : ' in '),
              TextSpan(text: _pick.name, style: strong),
              TextSpan(text: '${_monthly ? ' since ' : ' on '}${_day(r.firstDay)} is now'),
            ])),
          ),
          IconButton(
            tooltip: 'Copy result',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.copy_rounded, size: 18, color: AppColors.ink4),
            onPressed: () => _copy(r),
          ),
        ]),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(_fmt(r.value), key: const Key('whatif_value'), style: AppFonts.mono(size: 38, weight: FontWeight.w600, color: tone)),
        ),
        const SizedBox(height: 4),
        Text.rich(TextSpan(style: AppFonts.mono(size: 13, color: AppColors.ink4), children: [
          TextSpan(
            text: '${up ? '+' : ''}${_fmt(r.gain)} (${whatIfPct(r.gainPct)})',
            style: TextStyle(color: tone, fontWeight: FontWeight.w600),
          ),
          if (r.yearlyPct != null) TextSpan(text: '  ${whatIfPct(r.yearlyPct!)} a year'),
        ])),
        const SizedBox(height: 4),
        Text(
          _monthly
              ? '${r.payments.length} payments, ${_fmt(r.invested)} put in'
              : 'Price then ${whatIfPrice(r.buyPrice, s.currency)}, now ${whatIfPrice(r.lastPrice, s.currency)}',
          style: AppFonts.sans(size: 12, color: AppColors.ink4),
        ),
        const SizedBox(height: 16),
        WhatIfChart(
          days: r.days,
          lines: [
            (name: whatIfTicker(_pick.symbol), color: tone, values: r.values, dashed: false),
            if (bench != null) (name: _benchmark.$3, color: AppColors.violet, values: bench, dashed: false),
            (name: 'Put in', color: AppColors.ink4, values: r.paid, dashed: true),
          ],
          format: (v) => whatIfMoney(v, _home, compact: true),
          semanticsLabel: 'Value of the investment from ${_day(r.firstDay)} to ${_day(r.days.last)}, now ${_fmt(r.value)}',
        ),
      ]),
    );
  }

  void _copy(WhatIfResult r) {
    final what = '${_fmt(_money)}${_monthly ? ' a month' : ''} in ${_pick.name} ${_monthly ? 'since' : 'on'} ${_day(r.firstDay)}';
    Clipboard.setData(ClipboardData(
      text: 'What if? $what would be ${_fmt(r.value)} today (${whatIfPct(r.gainPct)}). Tried on Trading Titans: https://thetradingtitans.com',
    ));
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Result copied')));
  }

  Widget _comparison(WhatIfResult r, List<double>? bench) {
    final rows = <(String, double, Color)>[
      (_pick.name, r.value, r.gain >= 0 ? AppColors.bull : AppColors.bear),
      if (bench != null) (_benchmark.$3, bench.last, AppColors.violet),
      if (_home == Currency.inr) ('Fixed deposit at 7%', r.fixedDeposit(), AppColors.titanGold),
      ('Kept as cash', r.invested, AppColors.ink4),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    final most = rows.map((e) => e.$2).reduce(math.max);
    return _section('The same money elsewhere', [
      for (final (name, value, color) in rows)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _pair(name, _fmt(value), bold: name == _pick.name),
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(value: most <= 0 ? 0 : value / most, minHeight: 6, color: color, backgroundColor: AppColors.cream),
            ),
          ]),
        ),
    ]);
  }

  Widget _ride(WhatIfSeries s, WhatIfResult r) {
    final best = r.bestIndex, withDividends = r.valueWithDividends, currency = r.currencyPct;
    return _section('How the ride went', [
      _fact('Highest it reached', _fmt(r.values[best]), 'On ${_day(r.days[best])}'),
      if (r.fallPct >= 0.1)
        _fact('Deepest fall in price', whatIfPct(-r.fallPct), 'From ${_day(r.fallFrom)} to ${_day(r.fallTo)}', tone: AppColors.bear),
      if (withDividends != null && withDividends > r.value * 1.001)
        _fact('With dividends reinvested', _fmt(withDividends), '${_fmt(withDividends - r.value)} more than the price alone'),
      if (currency != null && !_monthly) ...[
        _fact('Price in ${s.currency}', whatIfPct(r.stockPct), 'What the stock itself did'),
        _fact('${s.currency} against ${_home.code}', whatIfPct(currency), currency >= 0 ? 'The exchange rate added to the result' : 'The exchange rate took from the result'),
      ],
    ]);
  }

  List<Widget> _caveats(WhatIfSeries s, WhatIfResult r) {
    final drops = [for (final d in s.drops) if (d.day > r.firstDay) d];
    return [
      if (r.startedLate)
        _note(s.fromStart
            ? '${_pick.name} has prices only since ${_day(r.firstDay)}, so the money goes in then.'
            : 'Our price history for ${_pick.name} starts on ${_day(r.firstDay)}, so the money goes in then.'),
      for (final d in drops)
        _note('The price fell ${d.pct.round()}% in one day on ${_day(d.day)}. When a company splits in two, holders also get '
            'shares in the new company, and this result does not count those.'),
      if (s.thin) _note('${_pick.name} goes many days without a trade, so these prices may not be ones you could have got.'),
      if (_market == MarketHours.commodity) _note('Follows the futures price. Holding futures for years also has costs that are not counted here.'),
    ];
  }

  // ── Small parts ────────────────────────────────────────────────────────────

  Widget _section(String title, List<Widget> children) => Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        decoration: AppCard.primary,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: AppText.bodyBold), ...children]),
      );

  Widget _pair(String name, String value, {bool bold = false, Color? tone}) => Row(children: [
        Expanded(
          child: Text(name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppFonts.sans(size: 13, weight: bold ? FontWeight.w700 : FontWeight.w500, color: bold ? AppColors.ink : AppColors.ink2)),
        ),
        const SizedBox(width: 10),
        Text(value, style: AppFonts.mono(size: 13, weight: FontWeight.w600, color: tone ?? AppColors.ink)),
      ]);

  Widget _fact(String name, String value, String detail, {Color? tone}) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _pair(name, value, tone: tone),
          const SizedBox(height: 2),
          Text(detail, style: AppFonts.sans(size: 12, color: AppColors.ink4)),
        ]),
      );

  Widget _note(String text) => Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: AppColors.titanGoldSoft, borderRadius: BorderRadius.circular(AppRadius.md)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.info_outline_rounded, size: 16, color: AppColors.titanGold),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: AppFonts.sans(size: 12, color: AppColors.ink2, height: 1.4))),
        ]),
      );
}
