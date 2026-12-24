import 'package:flutter/material.dart';

import '../core/market_hours.dart';
import '../core/theme.dart';
import '../models/quote.dart';
import '../screens/main/fullscreen_chart_screen.dart';
import '../services/contest_markets.dart';
import '../services/contest_service.dart';

/// Opens the Cup's buy and sell sheet for one instrument. Returns true after a fill,
/// having told the player about it.
Future<bool> showContestTradeSheet(
  BuildContext context, {
  required ContestApi api,
  required Map<String, dynamic> contest,
  required double cash,
  required CupPair pair,
  String? name,
  double held = 0,
  bool sell = false,
  CupQuoteLoader? quoteLoader,
}) async {
  final done = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: AppColors.pureWhite,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
    builder: (_) => ContestTradeSheet(
      api: api,
      contest: contest,
      cash: cash,
      pair: pair,
      name: name,
      held: held,
      sell: sell,
      quoteLoader: quoteLoader,
    ),
  );
  if (done == null) return false;
  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
  return true;
}

/// Opens the full-screen chart, without its main-wallet Buy and Sell buttons.
void openCupChart(BuildContext context, CupPair pair, {String? name, Quote? quote}) => Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => FullscreenChartScreen(symbol: pair.symbol, market: pair.market, name: name ?? pair.symbol, quote: quote, showOrderButtons: false),
      ),
    );

/// Buy or sell one instrument with contest cash.
class ContestTradeSheet extends StatefulWidget {
  const ContestTradeSheet({
    super.key,
    required this.api,
    required this.contest,
    required this.cash,
    required this.pair,
    this.name,
    this.held = 0,
    this.sell = false,
    this.quoteLoader,
  });

  final ContestApi api;
  final Map<String, dynamic> contest;
  final double cash;
  final CupPair pair;
  final String? name;
  final double held;
  final bool sell;
  final CupQuoteLoader? quoteLoader;

  @override
  State<ContestTradeSheet> createState() => _ContestTradeSheetState();
}

class _ContestTradeSheetState extends State<ContestTradeSheet> {
  late final CupPrices _prices = CupPrices(loader: widget.quoteLoader)..watch([widget.pair]);
  late bool _sell = widget.sell && widget.held > 0;
  final _qty = TextEditingController();
  bool _busy = false;
  String? _error;

  String get _symbol => widget.pair.symbol;
  String get _market => widget.pair.market;
  bool get _fractional => MarketHours.isFractional(_market);
  int get _feeBps => (widget.contest['fee_bps'] as num?)?.toInt() ?? 10;
  double get _minPrice => (widget.contest['min_price'] as num?)?.toDouble() ?? 0;
  double? get _quantity => double.tryParse(_qty.text.trim());

  @override
  void dispose() {
    _prices.dispose();
    _qty.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final qty = _quantity;
    if (qty == null || qty <= 0 || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final fill = await widget.api.order(symbol: _symbol, market: _market, side: _sell ? 'sell' : 'buy', quantity: qty);
      final price = (fill['price'] as num?);
      if (mounted) {
        Navigator.of(context).pop('${_sell ? 'Sold' : 'Bought'} ${cupQuantity(qty)} $_symbol${price == null ? '' : ' at ${cupMoney(price, decimals: 2)}'}');
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _fill(double qty) => setState(() {
        _qty.text = cupQuantity(qty);
        _qty.selection = TextSelection.collapsed(offset: _qty.text.length);
      });

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: _prices, builder: (context, _) => _sheet(context));

  Widget _sheet(BuildContext context) {
    final quote = _prices.of(_symbol, _market);
    final price = quote == null ? null : cupPriceInr(quote, cupUsdInr(widget.contest));
    final qty = _quantity;
    final open = MarketHours.isOpen(_market);
    final tooCheap = !_sell && quote != null && quote.price < _minPrice;
    final max = _sell
        ? widget.held
        : price == null
            ? 0.0
            : cupMaxBuy(price: price, cash: widget.cash, cap: positionCap(widget.contest), held: widget.held, feeBps: _feeBps, fractional: _fractional);
    final badQty = qty != null && !_fractional && qty != qty.truncateToDouble();
    final chips = <(String, double)>[
      if (_sell)
        for (final p in const [25, 50, 100]) (p == 100 ? 'All' : '$p%', p == 100 ? widget.held : floorQuantity(widget.held * p / 100, fractional: _fractional))
      else if (price != null) ...[
        for (final amount in const [10000, 50000, 100000]) (cupMoney(amount), floorQuantity(amount / price, fractional: _fractional)),
        ('Max', max),
      ],
    ];
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, MediaQuery.viewInsetsOf(context).bottom + AppSpacing.lg),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _header(quote, price),
        if (widget.held > 0) ...[
          const SizedBox(height: AppSpacing.md),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [ButtonSegment(value: false, label: Text('Buy')), ButtonSegment(value: true, label: Text('Sell'))],
            selected: {_sell},
            onSelectionChanged: (s) => setState(() {
              _sell = s.first;
              _error = null;
              _qty.clear();
            }),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        TextField(
          key: const Key('contest_qty'),
          controller: _qty,
          keyboardType: TextInputType.numberWithOptions(decimal: _fractional),
          decoration: InputDecoration(
            labelText: _fractional ? 'Quantity (fractions allowed)' : 'Quantity (whole shares)',
            helperText: _sell
                ? 'You hold ${cupQuantity(widget.held)}'
                : price == null
                    ? 'Cash ${cupMoney(widget.cash)}'
                    : 'Cash ${cupMoney(widget.cash)} · you can buy up to ${cupQuantity(max)}',
            helperMaxLines: 2,
            errorText: badQty ? 'Shares trade in whole numbers' : null,
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: AppSpacing.sm),
        Wrap(spacing: AppSpacing.sm, children: [
          for (final (label, amount) in chips)
            if (amount > 0 && amount <= max) ActionChip(label: Text(label), onPressed: () => _fill(amount)),
        ]),
        if (price != null && qty != null && qty > 0) ...[
          const SizedBox(height: AppSpacing.sm),
          _totals(price, qty),
        ],
        if (!open) _note('${cupMarketName(_market)} are closed. ${MarketHours.nextOpen(_market)}.', key: const Key('contest_closed')),
        if (tooCheap)
          _note('$_symbol is priced too low for the Cup. The lowest price you can buy at is ${_market == MarketHours.usStock ? '\$' : '₹'}${cupQuantity(_minPrice)}.'),
        if (_prices.unavailable(_symbol, _market)) _note("We can't get a price for $_symbol right now."),
        if (_error != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(_error!, key: const Key('contest_error'), style: AppFonts.sans(size: 13, color: AppColors.bear)),
        ],
        const SizedBox(height: AppSpacing.lg),
        FilledButton(
          key: const Key('contest_submit'),
          style: FilledButton.styleFrom(backgroundColor: _sell ? AppColors.bear : AppColors.bull, foregroundColor: Colors.white),
          onPressed: _busy || !open || tooCheap || badQty || qty == null || qty <= 0 ? null : _submit,
          child: Text(_busy
              ? 'Placing…'
              : !open
                  ? 'Market closed'
                  : '${_sell ? 'Sell' : 'Buy'} $_symbol'),
        ),
      ]),
    );
  }

  Widget _header(Quote? quote, double? price) {
    final up = (quote?.change ?? 0) >= 0;
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_symbol, style: AppText.cardTitle),
          Text(widget.name ?? quote?.name ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.bodySmall),
          TextButton.icon(
            style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
            onPressed: () => openCupChart(context, widget.pair, name: widget.name, quote: quote),
            icon: const Icon(Icons.show_chart_rounded, size: 18),
            label: const Text('Chart'),
          ),
        ]),
      ),
      const SizedBox(width: AppSpacing.sm),
      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Text(price == null ? '…' : cupMoney(price, decimals: 2), style: AppText.valueMed),
        if (quote != null)
          Text('${contestPct(quote.changePct)} today', style: AppFonts.mono(size: 12, color: up ? AppColors.bull : AppColors.bear)),
        if (quote != null && _market == MarketHours.usStock) Text('\$${quote.price.toStringAsFixed(2)}', style: AppText.bodySmall),
      ]),
    ]);
  }

  Widget _totals(double price, double qty) {
    final total = price * qty, fee = total * _feeBps / 10000;
    Widget line(String label, String value, {bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text(label, style: bold ? AppText.bodyBold : AppText.bodySmall)),
            Text(value, style: AppFonts.mono(size: bold ? 14 : 12, weight: bold ? FontWeight.w600 : null, color: AppColors.ink)),
          ]),
        );
    return Column(children: [
      line('Fee (${_feeBps / 100}%)', cupMoney(fee, decimals: 2)),
      line(_sell ? 'You get about' : 'You pay about', cupMoney(_sell ? total - fee : total + fee, decimals: 2), bold: true),
    ]);
  }

  Widget _note(String text, {Key? key}) => Padding(
        key: key,
        padding: const EdgeInsets.only(top: AppSpacing.sm),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.info_outline_rounded, size: 16, color: AppColors.ink4),
          const SizedBox(width: 6),
          Expanded(child: Text(text, style: AppText.bodySmall)),
        ]),
      );
}
