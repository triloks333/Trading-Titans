import '../models/order.dart';
import '../models/portfolio.dart';
import '../models/position_model.dart';
import 'fo_symbol.dart';
import 'market_hours.dart';
import 'money.dart';
import 'option_pricing.dart';

/// Market name used in P&L breakdowns, with F&O split out from cash equity.
String marketGroup(String market, String? instrumentType) => instrumentType == 'OPTION' || instrumentType == 'FUTURE'
    ? 'F&O'
    : switch (market) {
        'us_stock' => 'US',
        'crypto' => 'Crypto',
        'commodity' => 'Commodities',
        'pakistan_stock' => 'Pakistan',
        'italy_stock' => 'Italy',
        _ => 'India',
      };

/// S to F, best first.
enum OpenGrade {
  s('S', 'Outstanding day'),
  a('A', 'Strong day'),
  b('B', 'Moving your way'),
  c('C', 'Barely moved'),
  d('D', 'Moving against you'),
  f('F', 'Sharp move against you');

  const OpenGrade(this.letter, this.verdict);
  final String letter, verdict;

  /// Where S, A, B, C and D end, as a % return on a share or coin.
  static const floors = [3.0, 1.5, 0.5, -0.5, -2.0];

  /// F&O returns are measured on the premium or margin, which is a fraction of the
  /// contract, so the same move in the share is several times bigger. Without this
  /// nearly every option would be an S or an F.
  static const foScale = 5.0;

  static OpenGrade of(double pct, {bool fo = false}) {
    final scaled = fo ? pct / foScale : pct;
    for (final (i, floor) in floors.indexed) {
      // Gains reach a grade at its floor; losses drop out of one at its floor.
      if (i < 3 ? scaled >= floor : scaled > floor) return values[i];
    }
    return f;
  }
}

/// What a [DayMove] was measured from.
enum DayBasis {
  /// The price 24 hours ago.
  past24h,

  /// The market is shut: the 24 hours up to its last trade.
  lastSession,

  /// No recent price history, so yesterday's close stands in.
  previousClose,

  /// The whole position is younger than the window: from the price paid.
  sinceOpened,
}

/// How an open trade did over the last 24 hours of trading.
class DayMove {
  const DayMove({required this.pct, required this.pnl, required this.from, required this.basis, required this.grade, required this.at});

  /// Return on the money in the trade; positive when the trade gained, long or short.
  final double pct;

  /// The same move in rupees.
  final double pnl;

  /// Average price the move is measured from, in the instrument's own currency.
  final double from;
  final DayBasis basis;
  final OpenGrade grade;

  /// [DayBasis.sinceOpened]: when it was opened, if known. [DayBasis.lastSession]: that
  /// session. Otherwise the start of the window.
  final DateTime at;
}

/// One position the user still holds. Nothing here is booked: [Order.realizedPnl]
/// stays the only source for closed results.
class OpenTrade {
  OpenTrade._({
    required this.symbol,
    required this.title,
    required this.market,
    required this.instrumentType,
    required this.units,
    required this.entry,
    this.optionType = '',
    this.strike = 0,
    this.expiry,
    this.margin,
    this.openedAt,
  });

  factory OpenTrade.fromHolding(Holding h) {
    // avg_price is always rupees. Prices abroad are not, so compare like with like.
    final perUnit = Money.inrValueOf(1, market: h.market);
    return OpenTrade._(
      symbol: h.symbol,
      title: h.name.isEmpty ? h.symbol : h.name,
      market: h.market,
      instrumentType: 'EQUITY',
      units: h.quantity,
      entry: h.nativeAvgPrice ?? (perUnit > 0 ? h.avgPrice / perUnit : h.avgPrice),
    );
  }

  factory OpenTrade.fromFo(FoPosition p) {
    final option = p.instrumentType == 'OPTION';
    final units = (p.netQty * p.lotSize).toDouble();
    return OpenTrade._(
      symbol: p.symbol,
      title: contractName(
        underlying: foUnderlying(p.symbol),
        expiry: p.expiry,
        strike: p.strikePrice,
        optionType: option ? p.optionType : null,
      ),
      market: 'stock',
      instrumentType: p.instrumentType,
      units: units,
      entry: p.avgEntryPrice,
      optionType: p.optionType,
      strike: p.strikePrice,
      expiry: p.expiry,
      // A bought option costs its premium. Everything else ties up margin, 15% of the
      // contract in the order engine, used here only if the row does not carry it.
      margin: option && units > 0
          ? null
          : (p.marginBlocked > 0 ? p.marginBlocked : p.avgEntryPrice * units.abs() * 0.15),
      openedAt: p.createdAt,
    );
  }

  final String symbol, title, market, instrumentType, optionType;

  /// Signed: negative for a short.
  final double units;

  /// Average entry price, in the instrument's own currency.
  final double entry;
  final double strike;
  final DateTime? expiry;

  /// Rupees blocked, for futures and sold options.
  final double? margin;
  final DateTime? openedAt;

  /// Price of one unit now, in its own currency. Null when it could not be read.
  double? price;
  DayMove? day;

  bool get isFo => instrumentType != 'EQUITY';
  bool get isOption => instrumentType == 'OPTION';
  bool get isShort => units < 0;
  String get underlying => isFo ? foUnderlying(symbol) : symbol;
  String get group => marketGroup(market, instrumentType);
  bool get isExpired => expiry != null && MarketHours.daysToExpiry(expiry, market: market) <= 0;

  double _inr(double native) => Money.inrValueOf(native, market: market);

  /// Rupees put into the trade.
  double get capital => margin ?? _inr(entry * units.abs());

  /// Profit or loss so far, in rupees, before charges. Null without a price.
  double? get pnl => price == null ? null : _inr((price! - entry) * units);
  double? get pnlPct => pnl == null || capital <= 0 ? null : pnl! / capital * 100;

  /// What one unit is worth when the share, index or coin is at [spot]. F&O goes
  /// through the one shared pricer, on the underlying's price.
  double markAt(double spot, {DateTime? at, double extraDays = 0}) => isFo
      ? OptionPricing.positionMark(
          instrumentType: instrumentType,
          optionType: optionType,
          strike: strike,
          spot: spot,
          daysToExpiry: MarketHours.daysToExpiry(expiry, market: market, at: at) + extraDays,
          entryPrice: entry,
          underlying: underlying,
          expiry: expiry,
        )
      : spot;

  /// Sets [price] and [day] from the current [spot].
  ///
  /// [history] is (epoch ms, price) of the underlying, oldest first; [orders] tells
  /// units bought inside the window (measured from what was paid) from older ones
  /// (measured from the price 24 hours ago).
  void value({
    required double? spot,
    double? previousClose,
    List<(int, double)> history = const [],
    List<Order> orders = const [],
    DateTime? now,
  }) {
    price = spot != null && spot.isFinite && spot > 0 ? markAt(spot, at: now) : null;
    day = price == null ? null : _dayMove(spot!, previousClose, history, orders, now ?? DateTime.now());
  }

  static const _window = Duration(hours: 24);

  DayMove? _dayMove(double spot, double? previousClose, List<(int, double)> history, List<Order> orders, DateTime now) {
    final open = MarketHours.isOpen(market, at: now);
    var start = MarketHours.valuationTime(market, at: now).subtract(_window);
    var basis = DayBasis.previousClose;
    double? before;

    // History and quote come from different feeds. If they disagree by this much the
    // history is stale or for another listing, and the "move" would be made up.
    final last = history.lastOrNull;
    final lastAt = last == null ? null : DateTime.fromMillisecondsSinceEpoch(last.$1);
    if (last != null && now.difference(lastAt!) < const Duration(days: 7) && (last.$2 / spot - 1).abs() < 0.05) {
      final from = (open ? now : lastAt).subtract(_window);
      final old = history.where((p) => p.$1 <= from.millisecondsSinceEpoch).lastOrNull;
      if (old != null && old.$2 > 0) {
        start = from;
        basis = open ? DayBasis.past24h : DayBasis.lastSession;
        before = markAt(old.$2, at: from);
      }
    }
    // The prior session has one more day to expiry, as Portfolio prices it.
    if (before == null && previousClose != null && previousClose > 0) before = markAt(previousClose, at: now, extraDays: isFo ? 1 : 0);

    // Expired before the window began: only waiting to be settled.
    if (expiry != null && MarketHours.daysToExpiry(expiry, market: market, at: start) <= 0) return null;

    final held = units.abs();
    var fresh = 0.0, paid = 0.0;
    DateTime? opened;
    for (final o in orders) {
      final at = o.executedAt ?? o.createdAt;
      if (!o.isExecuted || at == null || !at.isAfter(start)) continue;
      if (o.symbol != symbol || o.market != market || o.isBuy == isShort) continue;
      fresh += o.quantity;
      paid += o.quantity * o.displayPrice;
      if (opened == null || at.isBefore(opened)) opened = at;
    }
    var freshPrice = fresh > 0 ? paid / fresh : entry;
    fresh = fresh.clamp(0, held);
    if (fresh == 0 && openedAt != null && openedAt!.isAfter(start)) {
      (fresh, freshPrice, opened) = (held, entry, openedAt);
    }
    final old = held - fresh;
    final allFresh = old <= held * 1e-6;
    if (held == 0 || (!allFresh && before == null)) return null;

    final from = allFresh ? freshPrice : (old * before! + fresh * freshPrice) / held;
    final gain = _inr((price! - from) * units);
    final base = margin ?? _inr(from * held);
    if (base <= 0) return null;
    final pct = gain / base * 100;
    return DayMove(
      pct: pct,
      pnl: gain,
      from: from,
      basis: allFresh ? DayBasis.sinceOpened : basis,
      grade: OpenGrade.of(pct, fo: isFo),
      at: allFresh ? opened ?? start : (basis == DayBasis.lastSession ? lastAt! : start),
    );
  }
}

/// Best 24 hours first, trades without a grade last. F&O is put on the share scale
/// first, so the order always agrees with the letters.
List<OpenTrade> rankOpenTrades(Iterable<OpenTrade> trades) {
  double score(OpenTrade t) =>
      t.day == null ? double.negativeInfinity : t.day!.pct / (t.isFo ? OpenGrade.foScale : 1);
  return trades.toList()..sort((a, b) => score(b).compareTo(score(a)));
}

/// Totals over open trades, for Analytics. Paper figures only, never mixed into the
/// booked ones.
class OpenStats {
  OpenStats(this.all) : priced = [for (final t in all) if (t.pnl != null) t];

  final List<OpenTrade> all, priced;

  int get trades => all.length;
  int get unpriced => all.length - priced.length;
  double get total => priced.fold(0.0, (s, t) => s + t.pnl!);
  double get capital => priced.fold(0.0, (s, t) => s + t.capital);
  double get pct => capital > 0 ? total / capital * 100 : 0;
  int get inProfit => priced.where((t) => t.pnl! > 0).length;

  OpenTrade? get best => priced.isEmpty ? null : priced.reduce((a, b) => b.pnl! > a.pnl! ? b : a);
  OpenTrade? get worst => priced.isEmpty ? null : priced.reduce((a, b) => b.pnl! < a.pnl! ? b : a);

  Map<String, double> get byMarket {
    final out = <String, double>{};
    for (final t in priced) {
      out[t.group] = (out[t.group] ?? 0) + t.pnl!;
    }
    return out;
  }
}
