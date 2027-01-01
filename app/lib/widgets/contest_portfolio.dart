import 'package:flutter/material.dart';

import '../core/market_hours.dart';
import '../core/theme.dart';
import '../services/contest_markets.dart';
import '../services/contest_service.dart';
import 'contest_trade_sheet.dart';

/// The Cup's "My trades" tab, laid out like the app's Portfolio page: a summary
/// card, holdings with Buy and Sell on each, then the trades behind them. All
/// figures are contest cash, valued at the prices it is given.

Color _tone(num v) => v >= 0 ? AppColors.bull : AppColors.bear;

String _marketTag(String market) => switch (market) {
      MarketHours.stock => 'NSE',
      MarketHours.usStock => 'US',
      _ => market.toUpperCase(),
    };

class CupSummaryCard extends StatelessWidget {
  const CupSummaryCard({super.key, required this.holdings, required this.orders, required this.cash, required this.startingCash});

  final List<CupHolding> holdings;
  final List<Map<String, dynamic>> orders;
  final double cash;
  final double startingCash;

  @override
  Widget build(BuildContext context) {
    final value = holdings.fold(0.0, (s, h) => s + h.value);
    final invested = holdings.fold(0.0, (s, h) => s + h.invested);
    final pnl = value - invested;
    final day = [for (final h in holdings) h.dayPnl(orders)].nonNulls.fold(0.0, (s, d) => s + d);
    // Whatever moved the balance besides open holdings: closed trades and fees.
    final booked = cash + invested - startingCash;
    Widget cell(String label, String text, {Color? color, bool end = false}) => Expanded(
          child: Column(crossAxisAlignment: end ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
            Text(label, style: AppFonts.sans(size: 11, color: AppColors.ink4)),
            FittedBox(fit: BoxFit.scaleDown, child: Text(text, style: AppFonts.mono(size: 14, weight: FontWeight.w500, color: color ?? AppColors.ink))),
          ]),
        );
    return Container(
      key: const Key('cup_summary'),
      margin: const EdgeInsets.fromLTRB(AppSpacing.lg, 4, AppSpacing.lg, 0),
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(color: AppColors.pureWhite, borderRadius: BorderRadius.circular(AppRadius.md), border: Border.all(color: AppColors.birch)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('CURRENT VALUE', style: AppText.sectionLabel),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(cupMoney(value, decimals: 2), style: AppFonts.mono(size: 24, weight: FontWeight.w600, color: AppColors.ink)),
              ),
            ]),
          ),
          const SizedBox(width: AppSpacing.sm),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('TOTAL P&L', style: AppText.sectionLabel),
            Text(cupMoney(pnl, decimals: 2, signed: true), key: const Key('cup_total_pnl'), style: AppFonts.mono(size: 17, weight: FontWeight.w600, color: _tone(pnl))),
            Text(contestPct(invested > 0 ? pnl / invested * 100 : 0), style: AppFonts.mono(size: 12, color: _tone(pnl))),
          ]),
        ]),
        Divider(height: 28, color: AppColors.birch),
        Row(children: [
          cell('Invested', cupMoney(invested, decimals: 2)),
          cell('Today', cupMoney(day, decimals: 2, signed: true), color: _tone(day), end: true),
        ]),
        const SizedBox(height: AppSpacing.md),
        Row(children: [
          cell('Contest cash', cupMoney(cash, decimals: 2)),
          cell('Sold trades and fees', cupMoney(booked, decimals: 2, signed: true), color: _tone(booked), end: true),
        ]),
      ]),
    );
  }
}

class CupHoldingRow extends StatelessWidget {
  const CupHoldingRow({super.key, required this.holding, required this.onOpen, this.onBuy, this.onSell});

  final CupHolding holding;
  final VoidCallback onOpen;

  /// Null when this contest or entry cannot trade it.
  final VoidCallback? onBuy;
  final VoidCallback? onSell;

  @override
  Widget build(BuildContext context) {
    final h = holding;
    final muted = AppFonts.sans(size: 12, color: AppColors.ink4);
    final mono = AppFonts.mono(size: 12, color: AppColors.ink2);
    Widget line(List<InlineSpan> left, Widget right) => Row(children: [
          Expanded(child: Text.rich(TextSpan(children: left), maxLines: 1, overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 8),
          right,
        ]);
    return InkWell(
      onTap: onOpen,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: 12),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.birch))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          line([
            TextSpan(text: 'Qty. ', style: muted),
            TextSpan(text: cupQuantity(h.quantity), style: mono),
            TextSpan(text: '  •  Avg. ', style: muted),
            TextSpan(text: cupMoney(h.avgPrice, decimals: 2), style: mono),
          ], Text(contestPct(h.pnlPct), style: AppFonts.mono(size: 12, color: _tone(h.pnl)))),
          const SizedBox(height: 4),
          Row(children: [
            Expanded(
              child: Row(children: [
                Flexible(child: Text(h.symbol, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.bodyBold)),
                Container(
                  margin: const EdgeInsets.only(left: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: AppCard.badge(AppColors.cream),
                  child: Text(_marketTag(h.market), style: AppText.badge.copyWith(color: AppColors.ink3)),
                ),
              ]),
            ),
            const SizedBox(width: 8),
            Text(cupMoney(h.pnl, decimals: 2, signed: true), style: AppFonts.mono(size: 15, weight: FontWeight.w600, color: _tone(h.pnl))),
          ]),
          const SizedBox(height: 4),
          line([
            TextSpan(text: 'Invested ', style: muted),
            TextSpan(text: cupMoney(h.invested), style: mono),
          ], Text.rich(TextSpan(children: [
            TextSpan(text: 'LTP ', style: muted),
            TextSpan(text: cupMoney(h.price, decimals: 2), style: mono),
            if (h.quote != null) TextSpan(text: ' (${contestPct(h.dayPct)})', style: AppFonts.mono(size: 12, color: _tone(h.dayPct))),
          ]))),
          const SizedBox(height: 10),
          CupTradeButtons(symbol: h.symbol, onBuy: onBuy, onSell: onSell, compact: true),
        ]),
      ),
    );
  }
}

/// Buy and Sell side by side.
class CupTradeButtons extends StatelessWidget {
  const CupTradeButtons({super.key, required this.symbol, this.onBuy, this.onSell, this.compact = false});

  final String symbol;
  final VoidCallback? onBuy;
  final VoidCallback? onSell;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    Widget button(String label, Color color, Color tint, VoidCallback? onTap) => Expanded(
          child: Semantics(
            button: true,
            label: '$label $symbol',
            excludeSemantics: true,
            child: FilledButton(
              key: Key('cup_${label.toLowerCase()}_$symbol'),
              style: FilledButton.styleFrom(
                backgroundColor: compact ? tint : color,
                foregroundColor: compact ? color : Colors.white,
                minimumSize: Size.fromHeight(compact ? 40 : 48),
                padding: EdgeInsets.zero,
              ),
              onPressed: onTap,
              child: Text(label),
            ),
          ),
        );
    return Row(children: [
      button('Buy', AppColors.bull, AppColors.bullLight, onBuy),
      const SizedBox(width: AppSpacing.sm),
      button('Sell', AppColors.bear, AppColors.bearLight, onSell),
    ]);
  }
}

/// One line of trade history.
class CupTradeRow extends StatelessWidget {
  const CupTradeRow({super.key, required this.order});
  final Map<String, dynamic> order;

  @override
  Widget build(BuildContext context) {
    final buy = order['side'] == 'buy';
    final at = DateTime.tryParse('${order['created_at']}')?.toUtc().add(const Duration(hours: 5, minutes: 30));
    final price = order['price'] as num?, pnl = order['realized_pnl'] as num?;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: 10),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.birch))),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${buy ? 'Bought' : 'Sold'} ${cupQuantity((order['quantity'] as num?) ?? 0)} ${order['symbol']}', style: AppText.bodyBold),
            Text(
              [if (price != null) 'at ${cupMoney(price, decimals: 2)}', if (at != null) cupTradeTime(at)].join(' · '),
              style: AppText.bodySmall,
            ),
          ]),
        ),
        const SizedBox(width: 8),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(cupMoney((order['total'] as num?) ?? 0, decimals: 2), style: AppFonts.mono(size: 13, color: AppColors.ink)),
          if (!buy && pnl != null) Text(cupMoney(pnl, decimals: 2, signed: true), style: AppFonts.mono(size: 12, color: _tone(pnl))),
        ]),
      ]),
    );
  }
}

/// "22 Dec, 11:41" for a time whose fields already read as IST.
String cupTradeTime(DateTime ist) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${ist.day} ${months[ist.month - 1]}, ${ist.hour.toString().padLeft(2, '0')}:${ist.minute.toString().padLeft(2, '0')}';
}

/// Everything about one holding. [holding] is read on every tick of [prices], and
/// pops 'buy' or 'sell' when a button is tapped.
class CupHoldingSheet extends StatelessWidget {
  const CupHoldingSheet({
    super.key,
    required this.prices,
    required this.holding,
    required this.orders,
    required this.cap,
    required this.canBuy,
    required this.canSell,
  });

  final Listenable prices;
  final CupHolding Function() holding;
  final List<Map<String, dynamic>> orders;
  final double cap;
  final bool canBuy;
  final bool canSell;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: prices,
        builder: (context, _) {
          final h = holding();
          final day = h.dayPnl(orders);
          final mine = [for (final o in orders) if (o['symbol'] == h.symbol && o['market'] == h.market) o];
          Widget row(String label, String value, {Color? color}) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(children: [
                  Expanded(child: Text(label, style: AppText.body)),
                  Text(value, style: AppFonts.mono(size: 14, weight: FontWeight.w500, color: color ?? AppColors.ink)),
                ]),
              );
          return SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: AppSpacing.lg),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(h.symbol, style: AppText.cardTitle),
                        if (h.quote != null && h.quote!.name != h.symbol)
                          Text(h.quote!.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.bodySmall),
                      ]),
                    ),
                    Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                      Text(cupMoney(h.pnl, decimals: 2, signed: true), style: AppText.valueMed.copyWith(color: _tone(h.pnl))),
                      Text(contestPct(h.pnlPct), style: AppFonts.mono(size: 12, color: _tone(h.pnl))),
                    ]),
                  ]),
                  const SizedBox(height: AppSpacing.md),
                  row('Quantity', cupQuantity(h.quantity)),
                  row('Average price', cupMoney(h.avgPrice, decimals: 2)),
                  row('Live price', cupMoney(h.price, decimals: 2)),
                  if (h.market == MarketHours.usStock && h.quote != null) row('In dollars', '\$${h.quote!.price.toStringAsFixed(2)}'),
                  row('Invested', cupMoney(h.invested, decimals: 2)),
                  row('Current value', cupMoney(h.value, decimals: 2)),
                  if (day != null) row(h.market == MarketHours.crypto ? 'Last 24 hours' : 'Today', cupMoney(day, decimals: 2, signed: true), color: _tone(day)),
                  row('Room left in this holding', cupMoney(cap > h.value ? cap - h.value : 0)),
                  const SizedBox(height: AppSpacing.sm),
                  OutlinedButton.icon(
                    onPressed: () => openCupChart(context, (symbol: h.symbol, market: h.market), quote: h.quote),
                    icon: const Icon(Icons.show_chart_rounded, size: 18),
                    label: const Text('View chart'),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  CupTradeButtons(
                    symbol: h.symbol,
                    onBuy: canBuy ? () => Navigator.of(context).pop('buy') : null,
                    onSell: canSell ? () => Navigator.of(context).pop('sell') : null,
                  ),
                ]),
              ),
              if (mine.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.xl, AppSpacing.lg, AppSpacing.xs),
                  child: Text('YOUR ${h.symbol} TRADES', style: AppText.sectionLabel),
                ),
                for (final o in mine) CupTradeRow(order: o),
              ],
            ]),
          );
        },
      );
}
