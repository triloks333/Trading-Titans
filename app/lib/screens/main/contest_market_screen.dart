import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/market_hours.dart';
import '../../core/theme.dart';
import '../../services/contest_markets.dart';
import '../../services/contest_service.dart';
import '../../services/market_service.dart';
import '../../widgets/contest_trade_sheet.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/error_state.dart';
import '../../widgets/market_nav_bar.dart';
import '../../widgets/market_row.dart';
import '../../widgets/price_freshness_note.dart';
import '../../widgets/skeleton.dart';
import 'trade_screen.dart' show kMoverUniverse;

typedef CupListLoader = Future<List<CupInstrument>> Function(String market);
typedef CupSearch = Future<List<Map<String, dynamic>>> Function(String query, String market);

/// Everything a player can trade in the Cup, market by market, with live prices.
/// Tapping a row opens the buy and sell sheet. Pops true if anything was traded.
class ContestMarketScreen extends StatefulWidget {
  const ContestMarketScreen({
    super.key,
    required this.api,
    required this.contest,
    required this.portfolio,
    this.listLoader,
    this.quoteLoader,
    this.search,
  });

  final ContestApi api;
  final Map<String, dynamic> contest;
  final Map<String, dynamic> portfolio;
  final CupListLoader? listLoader;
  final CupQuoteLoader? quoteLoader;
  final CupSearch? search;

  @override
  State<ContestMarketScreen> createState() => _ContestMarketScreenState();
}

class _ContestMarketScreenState extends State<ContestMarketScreen> {
  static const double _rowHeight = 64;

  late final CupPrices _prices = CupPrices(loader: widget.quoteLoader);
  late final List<String> _open = cupMarkets(widget.contest);
  late String _market = _open.first;
  late Map<String, dynamic> _portfolio = widget.portfolio;
  final _query = TextEditingController();
  final _scroll = ScrollController();
  Timer? _settle;
  Timer? _searchDebounce;
  List<CupInstrument>? _all;
  List<CupInstrument> _remote = const [];
  Object? _error;
  bool _traded = false;

  /// US stocks join from a later week when the server knows them but this contest
  /// started without them. Servers that say nothing about them get no tab.
  bool get _usLater => widget.contest['us_stocks'] == false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_watchSoon);
    _loadList();
  }

  @override
  void dispose() {
    _settle?.cancel();
    _searchDebounce?.cancel();
    _prices.dispose();
    _scroll.dispose();
    _query.dispose();
    super.dispose();
  }

  Future<void> _loadList() async {
    final market = _market;
    setState(() {
      _all = null;
      _error = null;
    });
    if (!_open.contains(market)) return;
    try {
      final list = await (widget.listLoader ?? ContestMarkets.list)(market);
      if (!mounted || market != _market) return;
      setState(() => _all = list);
      _watchSoon();
    } catch (e) {
      if (mounted && market == _market) setState(() => _error = e);
    }
  }

  void _select(String market) {
    if (market == _market) return;
    _searchDebounce?.cancel();
    _market = market;
    _remote = const [];
    _query.clear();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _loadList();
  }

  void _onQuery(String text) {
    setState(() => _remote = const []);
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _watchSoon();
    _searchDebounce?.cancel();
    // India and crypto lists are complete. The US list is the big names only.
    final q = text.trim(), market = _market;
    if (market != MarketHours.usStock || q.length < 2) return;
    _searchDebounce = Timer(const Duration(milliseconds: 350), () async {
      final found = await (widget.search ?? MarketService.search)(q, market);
      if (!mounted || market != _market || q != _query.text.trim()) return;
      setState(() => _remote = [for (final r in found) (symbol: '${r['symbol']}'.toUpperCase(), name: '${r['name'] ?? r['symbol']}')]);
      _watchSoon();
    });
  }

  List<CupInstrument> get _popular {
    final listed = {for (final i in _all ?? const <CupInstrument>[]) i.symbol};
    return [
      for (final m in kMoverUniverse[_market] ?? const [])
        if (listed.contains(m.symbol)) (symbol: m.symbol, name: m.name),
    ];
  }

  /// What the list shows: strings are headings.
  List<Object> get _items {
    final all = _all ?? const <CupInstrument>[];
    if (_query.text.trim().isNotEmpty) {
      final local = searchInstruments(all, _query.text);
      final seen = {for (final i in local) i.symbol};
      return [...local, for (final r in _remote) if (seen.add(r.symbol)) r];
    }
    final noun = _market == MarketHours.crypto ? 'COINS' : 'STOCKS';
    return ['POPULAR', ..._popular, '${_market == MarketHours.usStock ? 'BIG US' : 'ALL'} $noun, A TO Z · ${groupDigits('${all.length}')}', ...all];
  }

  /// Asks for prices of the rows on screen once scrolling pauses, not for all 3,000.
  void _watchSoon() {
    _settle?.cancel();
    _settle = Timer(const Duration(milliseconds: 200), () {
      if (!mounted) return;
      final items = _items;
      final view = _scroll.hasClients ? _scroll.position : null;
      final first = ((view?.pixels ?? 0) / _rowHeight).floor() - 2;
      final count = ((view?.viewportDimension ?? 800) / _rowHeight).ceil() + 5;
      _prices.watch([
        for (final i in items.skip(first < 0 ? 0 : first).take(count))
          if (i is CupInstrument) (symbol: i.symbol, market: _market),
      ]);
    });
  }

  double _held(String symbol) {
    for (final p in (_portfolio['positions'] as List? ?? const [])) {
      if (p['symbol'] == symbol && p['market'] == _market) return (p['quantity'] as num).toDouble();
    }
    return 0;
  }

  double get _cash => (_portfolio['cash'] as num?)?.toDouble() ?? 0;

  Future<void> _trade(CupInstrument i) async {
    FocusScope.of(context).unfocus();
    final filled = await showContestTradeSheet(
      context,
      api: widget.api,
      contest: widget.contest,
      cash: _cash,
      pair: (symbol: i.symbol, market: _market),
      name: i.name,
      held: _held(i.symbol),
      quoteLoader: widget.quoteLoader,
    );
    if (!filled) return;
    _traded = true;
    try {
      final fresh = await widget.api.portfolio();
      if (mounted && fresh != null) setState(() => _portfolio = fresh);
    } catch (_) {
      // The fill is safe on the server; the Cup screen reloads on the way back.
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) Navigator.of(context).pop(_traded);
        },
        child: Scaffold(
          appBar: AppBar(title: const Text('Trade in the Cup')),
          body: SafeArea(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.sm),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    Expanded(child: Text('Contest cash ${cupMoney(_cash)}', key: const Key('cup_market_cash'), style: AppText.bodyBold)),
                    const PriceFreshnessNote(),
                  ]),
                  const SizedBox(height: AppSpacing.md),
                  _tabs(),
                  const SizedBox(height: AppSpacing.md),
                  if (_open.contains(_market))
                    TextField(
                      key: const Key('contest_search'),
                      controller: _query,
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        hintText: MarketTab.byKey(_market).searchHint,
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: _query.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: 'Clear search',
                                icon: const Icon(Icons.close_rounded),
                                onPressed: () {
                                  _query.clear();
                                  _onQuery('');
                                },
                              ),
                      ),
                      onChanged: _onQuery,
                    ),
                  if (_open.contains(_market) && !MarketHours.isOpen(_market))
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpacing.sm),
                      child: Text('Closed now. ${MarketHours.nextOpen(_market)}. Prices are from the last close.',
                          key: const Key('cup_market_closed'), style: AppText.bodySmall),
                    ),
                ]),
              ),
              Expanded(child: _list()),
            ]),
          ),
        ),
      );

  Widget _tabs() {
    final keys = [
      for (final m in _open) ...[m, if (m == MarketHours.stock && _usLater) MarketHours.usStock],
    ];
    return SegmentedButton<String>(
      showSelectedIcon: false,
      segments: [for (final m in keys) ButtonSegment(value: m, label: Text(MarketTab.byKey(m).label))],
      selected: {_market},
      onSelectionChanged: (s) => _select(s.first),
    );
  }

  Widget _list() {
    if (!_open.contains(_market)) {
      return const EmptyState(
        icon: Icons.event_rounded,
        title: 'US stocks start next week',
        message: "This week's Cup began without them. They join when the next Cup opens on Monday.",
      );
    }
    if (_error != null) {
      return ErrorState(message: "We couldn't load the list. Please try again.", onRetry: _loadList, error: _error, screen: 'titans_cup_market');
    }
    if (_all == null) return const ListSkeleton();
    final items = _items;
    if (items.isEmpty) {
      return EmptyState(icon: Icons.search_off_rounded, title: 'Nothing found', message: 'No match for "${_query.text.trim()}" here. Try another name or market.');
    }
    final rate = cupUsdInr(widget.contest);
    return ListenableBuilder(
      listenable: _prices,
      builder: (context, _) => ListView.builder(
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        itemExtentBuilder: (n, _) => n >= items.length ? null : items[n] is CupInstrument ? _rowHeight : 36,
        itemCount: items.length,
        itemBuilder: (context, n) {
          final item = items[n];
          if (item is! CupInstrument) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.sm),
              child: Align(alignment: Alignment.bottomLeft, child: Text('$item', style: AppText.sectionLabel)),
            );
          }
          final held = _held(item.symbol);
          return MarketRow(
            symbol: item.symbol,
            name: item.name,
            market: _market,
            quote: _prices.of(item.symbol, _market),
            unavailable: _prices.unavailable(item.symbol, _market),
            priceText: (q) => cupMoney(cupPriceInr(q, rate), decimals: 2),
            tag: held > 0 ? 'HELD ${cupQuantity(held)}' : null,
            onTap: () => _trade(item),
          );
        },
      ),
    );
  }
}
