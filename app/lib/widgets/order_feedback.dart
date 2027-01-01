import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/money.dart';
import '../core/theme.dart';
import '../models/order.dart';
import '../services/churn_telemetry_service.dart';

/// "10" for whole quantities, "0.25" otherwise.
String orderQtyText(double q) {
  if (q == q.roundToDouble()) return q.toStringAsFixed(0);
  return q.toStringAsFixed(6).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
}

/// What the confirmation after an order says, in plain words: what was bought
/// or sold, how many, for how much, and the profit or loss on a sale.
String orderConfirmationText(Order order, {required bool isBuy, required String symbol}) {
  final sym = symbol.replaceFirst('NSE:', '');
  final qty = orderQtyText(order.quantity);
  if (!order.isExecuted) {
    final what = order.orderAmount != null ? '${Money.wallet(order.orderAmount!)} of $sym' : '$qty $sym';
    if (order.isStopAsleep) {
      return 'Stop-loss set. ${isBuy ? 'Buys' : 'Sells'} $what when the price reaches ${Money.instrument(order.triggerPrice!, market: order.market)}.';
    }
    return '${isBuy ? 'Buy' : 'Sell'} order for $what is placed. It waits until it fills or you cancel it.';
  }
  final amount = Money.wallet(order.total.abs());
  final base = '${isBuy ? 'Bought' : 'Sold'} $qty $sym for $amount';
  if (isBuy || order.realizedPnl == 0) return '$base.';
  final pnl = Money.wallet(order.realizedPnl.abs());
  return '$base · ${order.realizedPnl > 0 ? 'profit' : 'loss'} $pnl.';
}

const _ratingDoneKey = 'rating_ask_done';
const _ratingLastKey = 'rating_ask_last_ms';

/// Ask for a Play rating only right after a profitable sale, never again once
/// they've rated, and at most once every 60 days otherwise.
bool shouldAskForRating({required bool done, DateTime? lastAsked, required DateTime now, required double realizedPnl}) {
  if (done || realizedPnl <= 0) return false;
  if (lastAsked != null && now.difference(lastAsked) < const Duration(days: 60)) return false;
  return true;
}

const playStoreUrl = 'https://play.google.com/store/apps/details?id=com.kwm.tradingtitans';

/// Shows the rating ask after a profitable sale when [shouldAskForRating] allows.
/// Takes the [navigator] because it outlives the order screen that just closed.
Future<void> maybeAskForRating(NavigatorState navigator, Order order, {DateTime? now}) async {
  if (!order.isExecuted) return;
  final prefs = await SharedPreferences.getInstance();
  final last = prefs.getInt(_ratingLastKey);
  final ask = shouldAskForRating(
    done: prefs.getBool(_ratingDoneKey) ?? false,
    lastAsked: last == null ? null : DateTime.fromMillisecondsSinceEpoch(last),
    now: now ?? DateTime.now(),
    realizedPnl: order.realizedPnl,
  );
  if (!ask) return;
  await prefs.setInt(_ratingLastKey, (now ?? DateTime.now()).millisecondsSinceEpoch);
  if (!navigator.mounted) return;
  ChurnTelemetryService.instance.recordButtonTap('rating_ask_shown');
  final rate = await showDialog<bool>(
    context: navigator.context,
    builder: (dialogContext) => AlertDialog(
      // AppText colours are for light backgrounds; in dark mode the title was dark ink
      // on a dark dialog. Take the colours from the dialog's own theme instead.
      title: Text('Nice profit! Enjoying Trading Titans?',
          style: AppText.cardTitle.copyWith(color: Theme.of(dialogContext).colorScheme.onSurface)),
      content: Text('A quick rating on the Play Store helps other new traders find us.',
          style: AppText.body.copyWith(color: Theme.of(dialogContext).colorScheme.onSurfaceVariant)),
      actions: [
        TextButton(
          key: const Key('rating_ask_later'),
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('Not now'),
        ),
        FilledButton(
          key: const Key('rating_ask_rate'),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('Rate on Play'),
        ),
      ],
    ),
  );
  if (rate != true) return;
  ChurnTelemetryService.instance.recordButtonTap('rating_ask_rate');
  await prefs.setBool(_ratingDoneKey, true);
  try {
    await launchUrl(Uri.parse(playStoreUrl), mode: LaunchMode.externalApplication);
  } catch (_) {
    // Nothing to do: the Play Store couldn't open, and they can rate later.
  }
}
