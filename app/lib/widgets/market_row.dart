import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../core/money.dart';
import '../core/theme.dart';
import '../models/quote.dart';

/// One instrument in a market list: initials, symbol, name and live price.
/// Shared by the Trade page and the Titans Cup list.
class MarketRow extends StatelessWidget {
  const MarketRow({
    super.key,
    required this.symbol,
    required this.name,
    required this.quote,
    required this.market,
    required this.onTap,
    this.isStale = false,
    this.unavailable = false,
    this.tag,
    this.priceText,
  });

  final String symbol;
  final String name;
  final Quote? quote;
  final String market;
  final VoidCallback onTap;
  final bool isStale;
  final bool unavailable;

  /// Small label after the symbol, e.g. "Held 10".
  final String? tag;

  /// Overrides how the price is written. Defaults to the instrument's own price
  /// in the player's display currency.
  final String Function(Quote quote)? priceText;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: 12),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.birch))),
          child: Row(children: [
            Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: AppColors.cream, borderRadius: BorderRadius.circular(AppRadius.sm)),
              child: Text(symbol.length >= 2 ? symbol.substring(0, 2) : symbol,
                  style: AppFonts.mono(size: 12, weight: FontWeight.w600, color: AppColors.ink3)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                Row(children: [
                  Flexible(child: Text(symbol, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.bodyBold)),
                  if (tag != null)
                    Container(
                      margin: const EdgeInsets.only(left: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: AppCard.badge(AppColors.goldPale),
                      child: Text(tag!, style: AppText.badge.copyWith(color: AppColors.ink2)),
                    ),
                ]),
                Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppFonts.sans(size: 12, color: AppColors.ink4)),
              ]),
            ),
            const SizedBox(width: 8),
            LivePrice(quote: quote, market: market, isStale: isStale, unavailable: unavailable, priceText: priceText),
          ]),
        ),
      );
}

/// Renders one row's price. Stateless: the screen owns fetching, so there is no
/// per-row timer to leak and every row on screen shows the same tick.
class LivePrice extends StatelessWidget {
  final Quote? quote;
  final String market;

  /// True when the last few polls failed. Dims the figure and shows a dot, so a
  /// wedged feed is distinguishable from a price that is genuinely flat.
  final bool isStale;

  /// Shown instead of the spinner once a price has been asked for and not found.
  final bool unavailable;

  final String Function(Quote quote)? priceText;

  const LivePrice({
    super.key,
    required this.quote,
    required this.market,
    this.isStale = false,
    this.unavailable = false,
    this.priceText,
  });

  @override
  Widget build(BuildContext context) {
    final q = quote;
    if (q == null) {
      if (unavailable) return Text('–', style: AppFonts.mono(size: 14, color: AppColors.ink4));
      return const SizedBox(
        width: 16,
        height: 16,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    final isPositive = q.change >= 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isStale) ...[
              Tooltip(
                message: 'Price is not updating — check your connection',
                child: Icon(Icons.cloud_off_rounded,
                    size: 11, color: AppColors.ink5),
              ),
              const SizedBox(width: 4),
            ],
            Text(
              priceText?.call(q) ?? Money.instrument(q.price, market: market),
              style: GoogleFonts.ibmPlexMono(fontFeatures: const [FontFeature.tabularFigures()], 
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: isStale ? AppColors.ink4 : AppColors.ink,
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          '${isPositive ? '▲ +' : '▼ −'}${q.changePct.abs().toStringAsFixed(2)}%',
          style: GoogleFonts.ibmPlexMono(fontFeatures: const [FontFeature.tabularFigures()], 
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: isPositive ? AppColors.bull : AppColors.bear,
          ),
        ),
      ],
    );
  }
}
