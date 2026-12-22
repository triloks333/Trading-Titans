import '../core/open_trades.dart';
import '../models/order.dart';
import 'market_service.dart';
import 'option_vol_service.dart';
import 'supabase_service.dart';

/// Loads what the user still holds, priced the same way Portfolio prices it.
class OpenTradesService {
  OpenTradesService._();

  /// [withDay] also grades the last 24 hours, which costs one price-history request
  /// per symbol and needs the user's recent [orders].
  static Future<List<OpenTrade>> load({bool withDay = false, List<Order> orders = const []}) async {
    final db = SupabaseService();
    if (db.currentUser == null) return [];
    final holdings = await db.getHoldings();
    final fo = await db.getFoPositions();
    final trades = [
      // getHoldings lists F&O too; those come from fo_positions, which has lots and margin.
      for (final h in holdings) if (h.isEquity && h.quantity != 0) OpenTrade.fromHolding(h),
      for (final p in fo) if (p.netQty != 0) OpenTrade.fromFo(p),
    ];
    if (trades.isEmpty) return trades;

    String key(OpenTrade t) => '${t.underlying}\x1F${t.market}';
    final needed = {for (final t in trades) key(t): (symbol: t.underlying, market: t.market)};
    final quotes = await MarketService.quotes(needed.values.toList());
    await OptionVolService.ensure([for (final t in trades) if (t.isOption) t.underlying]);

    final history = <String, List<(int, double)>>{};
    if (withDay) {
      final keys = needed.keys.toList();
      const batch = 6;
      for (var i = 0; i < keys.length; i += batch) {
        await Future.wait([
          for (final k in keys.skip(i).take(batch))
            MarketService.getHistory(needed[k]!.symbol, needed[k]!.market, '5d', interval: '15m').then((points) {
              history[k] = [
                for (final p in points) if (p['t'] is num && p['v'] is num) ((p['t'] as num).toInt(), (p['v'] as num).toDouble()),
              ];
            }),
        ]);
      }
    }

    for (final t in trades) {
      final q = quotes[key(t)];
      t.value(spot: q?.price, previousClose: q?.previousClose, history: history[key(t)] ?? const [], orders: orders);
    }
    return trades;
  }
}
