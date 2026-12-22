import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../core/money.dart';
import '../core/open_trades.dart';
import '../core/theme.dart';
import '../services/churn_telemetry_service.dart';

Color _gradeColor(OpenGrade g) => switch (g) {
      OpenGrade.s => AppColors.titanGold,
      OpenGrade.a || OpenGrade.b => AppColors.bull,
      OpenGrade.c => AppColors.ink4,
      OpenGrade.d || OpenGrade.f => AppColors.bear,
    };

String _pct(double v) => '${v >= 0 ? '+' : '−'}${v.abs().toStringAsFixed(2)}%';

/// One open trade in Trade autopsy: its S to F grade and last 24 hours. Tapping
/// shows what the grade was measured from and the paper result since opening.
class OpenTradeCard extends StatefulWidget {
  const OpenTradeCard({super.key, required this.trade});
  final OpenTrade trade;

  @override
  State<OpenTradeCard> createState() => _OpenTradeCardState();
}

class _OpenTradeCardState extends State<OpenTradeCard> {
  bool _expanded = false;

  /// Plain words for the span the grade covers.
  static String span(DayMove d) {
    final when = d.at.toLocal();
    return switch (d.basis) {
      DayBasis.past24h => 'past 24 hours',
      DayBasis.lastSession => '24 hours to close, ${DateFormat('d MMM').format(when)}',
      DayBasis.previousClose => 'since the last close',
      DayBasis.sinceOpened => 'since you opened it, ${DateFormat('d MMM, h:mm a').format(when)}',
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.trade, d = t.day;
    final tone = d == null ? AppColors.ink4 : (d.pct >= 0 ? AppColors.bull : AppColors.bear);
    final color = d == null ? AppColors.birch : _gradeColor(d.grade);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: AppColors.pureWhite,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md), side: BorderSide(color: AppColors.birch)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            ChurnTelemetryService.instance.recordButtonTap('autopsy_open_trade_card');
            setState(() => _expanded = !_expanded);
          },
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Semantics(
                  label: d == null ? 'Not graded' : 'Grade ${d.grade.letter}',
                  excludeSemantics: true,
                  child: Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: color, width: 4)),
                    child: Text(d?.grade.letter ?? '–', style: AppFonts.mono(size: 17, weight: FontWeight.w700, color: AppColors.ink)),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text.rich(TextSpan(children: [
                      TextSpan(text: t.title, style: AppText.bodyBold),
                      if (t.isShort) TextSpan(text: '  SHORT', style: AppText.badge.copyWith(color: AppColors.bear)),
                    ])),
                    const SizedBox(height: 2),
                    Text(
                      d != null
                          ? d.grade.verdict
                          : t.isExpired
                              ? 'Expired, waiting to be settled'
                              : 'No grade yet: price not available',
                      style: AppFonts.sans(size: 12, color: AppColors.ink4),
                    ),
                  ]),
                ),
                if (d != null) ...[
                  const SizedBox(width: 8),
                  Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text(_pct(d.pct), style: AppFonts.mono(size: 15, weight: FontWeight.w600, color: tone)),
                    Text(Money.signedWallet(d.pnl), style: AppFonts.mono(size: 12, color: tone)),
                  ]),
                ],
                const SizedBox(width: 4),
                Icon(_expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: AppColors.ink4),
              ]),
              if (_expanded) ..._details(t, d),
            ]),
          ),
        ),
      ),
    );
  }

  List<Widget> _details(OpenTrade t, DayMove? d) {
    String price(double v) => Money.instrument(v, market: t.market);
    Widget line(String label, String value, {Color? color}) => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Text(label, style: AppFonts.sans(size: 13, color: AppColors.ink3))),
            const SizedBox(width: 12),
            Expanded(child: Text(value, textAlign: TextAlign.right, style: AppFonts.mono(size: 13, color: color ?? AppColors.ink))),
          ]),
        );
    final pnl = t.pnl;
    return [
      const SizedBox(height: 12),
      Divider(height: 1, color: AppColors.birch),
      if (d != null) ...[
        line('Graded on', span(d)),
        line('Price then and now', '${price(d.from)} → ${price(t.price!)}'),
      ],
      line(t.isShort ? 'Average price you sold at' : 'Average price you paid', price(t.entry)),
      if (pnl != null)
        line('Total so far, not booked', '${Money.signedWallet(pnl)} (${_pct(t.pnlPct ?? 0)})',
            color: pnl >= 0 ? AppColors.bull : AppColors.bear),
      if (t.isShort)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('You sold first, so this trade gains when the price falls.', style: AppFonts.sans(size: 12, color: AppColors.ink4)),
        ),
      if (t.isFo)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            '${t.isOption ? 'Option' : 'Futures'} prices are estimated from ${t.underlying}, the same way as in Portfolio.'
            '${t.margin != null ? ' The % is on the margin blocked for this trade.' : ''}',
            style: AppFonts.sans(size: 12, color: AppColors.ink4),
          ),
        ),
    ];
  }
}

/// What each letter takes, so a grade is never a mystery.
class GradeScale extends StatelessWidget {
  const GradeScale({super.key, this.fo = false});

  /// Also show the wider F&O bands.
  final bool fo;

  @override
  Widget build(BuildContext context) {
    String n(double v) => v == v.roundToDouble() ? v.abs().toStringAsFixed(0) : v.abs().toString();
    String band(OpenGrade g, double scale) {
      final f = [for (final x in OpenGrade.floors) x * scale];
      return switch (g) {
        OpenGrade.s => 'up ${n(f[0])}% or more',
        OpenGrade.a => 'up ${n(f[1])}% to ${n(f[0])}%',
        OpenGrade.b => 'up ${n(f[2])}% to ${n(f[1])}%',
        OpenGrade.c => 'within ${n(f[3])}% either way',
        OpenGrade.d => 'down ${n(f[3])}% to ${n(f[4])}%',
        OpenGrade.f => 'down ${n(f[4])}% or more',
      };
    }

    Widget cell(String s, {bool head = false}) => Padding(
          padding: const EdgeInsets.only(top: 6, right: 8),
          child: Text(s, style: AppFonts.sans(size: 12, weight: head ? FontWeight.w600 : FontWeight.w400, color: AppColors.ink3)),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('WHAT EACH GRADE TAKES IN 24 HOURS', style: AppText.sectionLabel),
      Table(
        columnWidths: const {0: FixedColumnWidth(28)},
        children: [
          if (fo) TableRow(children: [cell(''), cell('Shares and coins', head: true), cell('F&O', head: true)]),
          for (final g in OpenGrade.values)
            TableRow(children: [
              cell(g.letter, head: true),
              cell(band(g, 1)),
              if (fo) cell(band(g, OpenGrade.foScale)),
            ]),
        ],
      ),
      const SizedBox(height: 8),
      Text('A trade opened less than 24 hours ago is graded from the price you paid. When the market is shut, the grade covers its last trading day.',
          style: AppFonts.sans(size: 12, color: AppColors.ink4)),
    ]);
  }
}
