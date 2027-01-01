import 'package:flutter/material.dart';

import '../core/fo_symbol.dart';
import '../core/money.dart';
import '../core/theme.dart';
import '../models/position_model.dart';

/// One open F&O position in Portfolio.
///
/// The contract has the first line to itself and every line wraps: sharing it with
/// the badges, value and P&L left a phone showing "WI…" and no average price, so
/// nobody could tell what they had bought.
class FoPositionRow extends StatelessWidget {
  const FoPositionRow({
    super.key,
    required this.position,
    required this.price,
    required this.value,
    required this.onTap,
    required this.onExit,
  });

  final FoPosition position;

  /// Estimated price of one unit now.
  final double price;

  /// What the whole position is worth now.
  final double value;
  final VoidCallback onTap, onExit;

  @override
  Widget build(BuildContext context) {
    final p = position;
    final pnl = p.unrealizedPnl(price), pct = p.unrealizedPnlPct(price);
    final long = p.netQty > 0, lots = p.netQty.abs();
    final pnlColor = pnl >= 0 ? AppColors.bull : AppColors.bear;
    final name = contractName(
      underlying: foUnderlying(p.symbol),
      expiry: p.expiry,
      strike: p.strikePrice,
      optionType: p.instrumentType == 'OPTION' ? p.optionType : null,
    );
    final muted = AppFonts.sans(size: 12, color: AppColors.ink4), num = AppFonts.mono(size: 12, color: AppColors.ink2);
    String money(double v) => Money.wallet(v, decimals: 2);
    // Splits the row's width between two texts, and moves the second below the first
    // when both do not fit (small phone, large font).
    Widget pair(Widget a, Widget b) => Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 2,
          children: [a, b],
        );
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: 12),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.birch))),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(name, style: AppText.bodyBold),
              const SizedBox(height: 4),
              pair(
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: AppCard.badge(long ? AppColors.bullLight : AppColors.bearLight),
                  child: Text(long ? 'LONG' : 'SHORT', style: AppText.badge.copyWith(color: long ? AppColors.bull : AppColors.bear)),
                ),
                Text(
                  '${Money.signedWallet(pnl, decimals: 2)} (${pct >= 0 ? '+' : '−'}${pct.abs().toStringAsFixed(2)}%)',
                  style: AppFonts.mono(size: 14, weight: FontWeight.w600, color: pnlColor),
                ),
              ),
              const SizedBox(height: 4),
              pair(
                Text('$lots ${lots == 1 ? 'lot' : 'lots'} × ${p.lotSize}', style: num),
                Text.rich(TextSpan(children: [
                  TextSpan(text: 'Avg. ', style: muted),
                  TextSpan(text: money(p.avgEntryPrice), style: num),
                ])),
              ),
              const SizedBox(height: 4),
              pair(
                Text.rich(TextSpan(children: [
                  TextSpan(text: 'Value ', style: muted),
                  TextSpan(text: money(value), style: num),
                ])),
                Text.rich(TextSpan(children: [
                  TextSpan(text: 'LTP ', style: muted),
                  TextSpan(text: money(price), style: num),
                ])),
              ),
            ]),
          ),
          const SizedBox(width: 10),
          Material(
            color: AppColors.bearLight,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: InkWell(
              onTap: onExit,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: Semantics(
                button: true,
                label: 'Exit $name',
                excludeSemantics: true,
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  alignment: Alignment.center,
                  child: Text('Exit', style: AppFonts.sans(size: 12, weight: FontWeight.w700, color: AppColors.bear)),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
