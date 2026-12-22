import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/currency.dart';
import '../core/market_hours.dart';
import '../core/money.dart';
import '../models/quote.dart';
import 'currency_service.dart';
import 'market_service.dart';
import 'price_store.dart';

/// Everything a player can trade in the Titans Cup, its live prices, and the
/// rupee maths for them. The server decides every fill; this is for display.

typedef CupInstrument = ({String symbol, String name});
typedef CupPair = ({String symbol, String market});

// ── Lists ───────────────────────────────────────────────────────────────────

/// NSE tickers with a hyphen in the name itself. `MarketService.normalizeSymbol`
/// cuts them at the hyphen, so no part of the app can price them yet.
const _unpriceable = {'BAJAJ-AUTO', 'HCL-INSYS', 'MCCHRLS-B', 'NAM-INDIA', 'BOSCH-HCIL', 'KLBRENG-B'};

/// Left out of the price feed on purpose.
const _hiddenCoins = {'LTC', 'XAU'};

/// Large US companies to browse. There is no table of US shares; search asks the
/// server, so any other US share can still be found by name.
const List<CupInstrument> kCupUsStocks = [
  (symbol: 'MMM', name: '3M'), (symbol: 'ABT', name: 'Abbott Laboratories'), (symbol: 'ABBV', name: 'AbbVie'),
  (symbol: 'ACN', name: 'Accenture'), (symbol: 'ADBE', name: 'Adobe'), (symbol: 'ABNB', name: 'Airbnb'),
  (symbol: 'GOOGL', name: 'Alphabet (Google)'), (symbol: 'AMZN', name: 'Amazon'), (symbol: 'AMD', name: 'AMD'),
  (symbol: 'AXP', name: 'American Express'), (symbol: 'AMGN', name: 'Amgen'), (symbol: 'AAPL', name: 'Apple'),
  (symbol: 'AMAT', name: 'Applied Materials'), (symbol: 'ARM', name: 'Arm Holdings'), (symbol: 'T', name: 'AT&T'),
  (symbol: 'BAC', name: 'Bank of America'), (symbol: 'BRK-B', name: 'Berkshire Hathaway B'), (symbol: 'BLK', name: 'BlackRock'),
  (symbol: 'BA', name: 'Boeing'), (symbol: 'BKNG', name: 'Booking Holdings'), (symbol: 'BMY', name: 'Bristol-Myers Squibb'),
  (symbol: 'AVGO', name: 'Broadcom'), (symbol: 'CAT', name: 'Caterpillar'), (symbol: 'CVX', name: 'Chevron'),
  (symbol: 'CMG', name: 'Chipotle'), (symbol: 'CSCO', name: 'Cisco'), (symbol: 'C', name: 'Citigroup'),
  (symbol: 'KO', name: 'Coca-Cola'), (symbol: 'COIN', name: 'Coinbase'), (symbol: 'CL', name: 'Colgate-Palmolive'),
  (symbol: 'CMCSA', name: 'Comcast'), (symbol: 'COP', name: 'ConocoPhillips'), (symbol: 'COST', name: 'Costco'),
  (symbol: 'CRWD', name: 'CrowdStrike'), (symbol: 'CVS', name: 'CVS Health'), (symbol: 'DE', name: 'Deere'),
  (symbol: 'DELL', name: 'Dell Technologies'), (symbol: 'DAL', name: 'Delta Air Lines'), (symbol: 'DIS', name: 'Disney'),
  (symbol: 'EBAY', name: 'eBay'), (symbol: 'LLY', name: 'Eli Lilly'), (symbol: 'XOM', name: 'Exxon Mobil'),
  (symbol: 'FDX', name: 'FedEx'), (symbol: 'F', name: 'Ford'), (symbol: 'GE', name: 'GE Aerospace'),
  (symbol: 'GM', name: 'General Motors'), (symbol: 'GILD', name: 'Gilead Sciences'), (symbol: 'GS', name: 'Goldman Sachs'),
  (symbol: 'HD', name: 'Home Depot'), (symbol: 'HON', name: 'Honeywell'), (symbol: 'HPQ', name: 'HP'),
  (symbol: 'IBM', name: 'IBM'), (symbol: 'INTC', name: 'Intel'), (symbol: 'INTU', name: 'Intuit'),
  (symbol: 'JNJ', name: 'Johnson & Johnson'), (symbol: 'JPM', name: 'JPMorgan Chase'), (symbol: 'LMT', name: 'Lockheed Martin'),
  (symbol: 'LOW', name: "Lowe's"), (symbol: 'LULU', name: 'Lululemon'), (symbol: 'MAR', name: 'Marriott'),
  (symbol: 'MRVL', name: 'Marvell Technology'), (symbol: 'MA', name: 'Mastercard'), (symbol: 'MCD', name: "McDonald's"),
  (symbol: 'MRK', name: 'Merck'), (symbol: 'META', name: 'Meta Platforms'), (symbol: 'MU', name: 'Micron'),
  (symbol: 'MSFT', name: 'Microsoft'), (symbol: 'MRNA', name: 'Moderna'), (symbol: 'MDLZ', name: 'Mondelez'),
  (symbol: 'MS', name: 'Morgan Stanley'), (symbol: 'NFLX', name: 'Netflix'), (symbol: 'NKE', name: 'Nike'),
  (symbol: 'NVDA', name: 'NVIDIA'), (symbol: 'ORCL', name: 'Oracle'), (symbol: 'PLTR', name: 'Palantir'),
  (symbol: 'PANW', name: 'Palo Alto Networks'), (symbol: 'PYPL', name: 'PayPal'), (symbol: 'PEP', name: 'PepsiCo'),
  (symbol: 'PFE', name: 'Pfizer'), (symbol: 'PM', name: 'Philip Morris'), (symbol: 'PG', name: 'Procter & Gamble'),
  (symbol: 'QCOM', name: 'Qualcomm'), (symbol: 'RIVN', name: 'Rivian'), (symbol: 'HOOD', name: 'Robinhood'),
  (symbol: 'CRM', name: 'Salesforce'), (symbol: 'NOW', name: 'ServiceNow'), (symbol: 'SHOP', name: 'Shopify'),
  (symbol: 'SNOW', name: 'Snowflake'), (symbol: 'SBUX', name: 'Starbucks'), (symbol: 'SMCI', name: 'Super Micro Computer'),
  (symbol: 'TGT', name: 'Target'), (symbol: 'TSLA', name: 'Tesla'), (symbol: 'TXN', name: 'Texas Instruments'),
  (symbol: 'UBER', name: 'Uber'), (symbol: 'UPS', name: 'UPS'), (symbol: 'UNH', name: 'UnitedHealth'),
  (symbol: 'VZ', name: 'Verizon'), (symbol: 'V', name: 'Visa'), (symbol: 'WMT', name: 'Walmart'), (symbol: 'WFC', name: 'Wells Fargo'),
];

/// The coin table has no names, so the well-known ones are spelled out here.
const _coinNames = {
  'BTC': 'Bitcoin', 'ETH': 'Ethereum', 'SOL': 'Solana', 'BNB': 'BNB', 'XRP': 'Ripple', 'ADA': 'Cardano', 'DOGE': 'Dogecoin',
  'POL': 'Polygon', 'AVAX': 'Avalanche', 'DOT': 'Polkadot', 'LINK': 'Chainlink', 'TRX': 'Tron', 'SHIB': 'Shiba Inu', 'PEPE': 'Pepe',
  'BCH': 'Bitcoin Cash', 'ETC': 'Ethereum Classic', 'XLM': 'Stellar', 'UNI': 'Uniswap', 'AAVE': 'Aave', 'ATOM': 'Cosmos',
  'NEAR': 'NEAR Protocol', 'APT': 'Aptos', 'SUI': 'Sui', 'ARB': 'Arbitrum', 'OP': 'Optimism', 'FIL': 'Filecoin', 'ICP': 'Internet Computer',
  'HBAR': 'Hedera', 'TON': 'Toncoin', 'WBTC': 'Wrapped Bitcoin', 'USDT': 'Tether', 'USDC': 'USD Coin', 'ALGO': 'Algorand',
  'SAND': 'The Sandbox', 'MANA': 'Decentraland', 'AXS': 'Axie Infinity', 'INJ': 'Injective', 'RENDER': 'Render', 'FET': 'Fetch.ai',
  'LDO': 'Lido DAO', 'CRV': 'Curve', 'MKR': 'Maker', 'COMP': 'Compound', 'GRT': 'The Graph', 'SNX': 'Synthetix', 'BONK': 'Bonk',
  'FLOKI': 'Floki', 'WIF': 'dogwifhat', 'ZEC': 'Zcash', 'DASH': 'Dash', 'XTZ': 'Tezos', 'VET': 'VeChain', 'JUP': 'Jupiter',
};

class ContestMarkets {
  ContestMarkets._();

  static final Map<String, List<CupInstrument>> _cache = {};

  /// Every instrument players can browse in [market], A to Z by ticker. Kept for the
  /// session. Throws when the list cannot be loaded, so the screen can offer a retry.
  static Future<List<CupInstrument>> list(String market) async =>
      _cache[market] ??= switch (market) {
        MarketHours.usStock => [...kCupUsStocks]..sort((a, b) => a.symbol.compareTo(b.symbol)),
        MarketHours.crypto => await _coins(),
        _ => await _nseShares(),
      };

  static Future<List<CupInstrument>> _nseShares() async {
    const page = 1000;
    final out = <CupInstrument>[];
    for (var from = 0;; from += page) {
      final rows = await Supabase.instance.client
          .from('instruments')
          .select('symbol, name')
          .eq('market', 'stock')
          .eq('instrument_type', 'EQUITY')
          .eq('tradeable', true)
          .like('symbol', 'NSE:%-EQ')
          .order('symbol')
          .range(from, from + page - 1);
      for (final r in rows) {
        final raw = r['symbol'] as String;
        final symbol = raw.substring(4, raw.length - 3);
        if (!_unpriceable.contains(symbol)) out.add((symbol: symbol, name: companyName(r['name'] as String? ?? symbol)));
      }
      if (rows.length < page) return out;
    }
  }

  static Future<List<CupInstrument>> _coins() async {
    final rows = await Supabase.instance.client.from('crypto_coins').select('base_currency').eq('quote_currency', 'INR').order('base_currency').limit(1000);
    final symbols = {for (final r in rows) (r['base_currency'] as String).toUpperCase()}..removeAll(_hiddenCoins);
    return [for (final s in symbols) (symbol: s, name: _coinNames[s] ?? '$s / INR')];
  }
}

/// "360 ONE WAM LIMITED" as "360 One Wam Limited". Names that are not all capitals
/// are left alone, and so are words of three letters or fewer (ITC, SBI).
String companyName(String raw) {
  if (raw != raw.toUpperCase()) return raw;
  return raw.trim().split(RegExp(r'\s+')).map((w) {
    if (w == 'LTD' || w == 'LTD.') return 'Ltd';
    if (w.length <= 3) return w;
    return w[0] + w.substring(1).toLowerCase();
  }).join(' ');
}

/// [all] narrowed to [query]: exact ticker, then tickers starting with it, then
/// tickers containing it, then names containing it.
List<CupInstrument> searchInstruments(List<CupInstrument> all, String query) {
  final q = query.trim().toUpperCase();
  if (q.isEmpty) return all;
  final ranked = List.generate(4, (_) => <CupInstrument>[]);
  for (final i in all) {
    final s = i.symbol.toUpperCase();
    if (s == q) {
      ranked[0].add(i);
    } else if (s.startsWith(q)) {
      ranked[1].add(i);
    } else if (s.contains(q)) {
      ranked[2].add(i);
    } else if (i.name.toUpperCase().contains(q)) {
      ranked[3].add(i);
    }
  }
  return [for (final r in ranked) ...r];
}

// ── Contest rules ───────────────────────────────────────────────────────────

/// Markets this contest trades. US stocks come under their own key, because older
/// app versions would price them in rupees.
List<String> cupMarkets(Map<String, dynamic> contest) => [
      for (final m in (contest['markets'] as List? ?? const ['stock', 'crypto']))
        if (m != MarketHours.usStock) ...['$m', if (m == 'stock' && contest['us_stocks'] == true) MarketHours.usStock],
    ];

String cupMarketName(String market) => switch (market) {
      MarketHours.stock => 'Indian stocks',
      MarketHours.usStock => 'US stocks',
      _ => market,
    };

/// Rupees per dollar for this contest. It is fixed by the first US trade of the
/// week; until then the app's current rate is the best estimate.
double cupUsdInr(Map<String, dynamic> contest) => (contest['usd_inr'] as num?)?.toDouble() ?? CurrencyService.instance.usdInr;

/// What one unit costs in contest cash.
double cupPriceInr(Quote q, double usdInr) => q.market == MarketHours.usStock ? q.price * usdInr : q.price;

/// The largest quantity [cash] and the one-holding cap allow, in tradeable units.
double cupMaxBuy({required double price, required double cash, required double cap, required double held, required int feeBps, required bool fractional}) {
  if (price <= 0) return 0;
  final byCash = cash / (price * (1 + feeBps / 10000));
  final byCap = cap / price - held;
  return floorQuantity(byCash < byCap ? byCash : byCap, fractional: fractional);
}

/// [qty] cut down to a whole share, or to six decimals for coins.
double floorQuantity(double qty, {required bool fractional}) {
  if (!qty.isFinite || qty <= 0) return 0;
  return fractional ? (qty * 1e6 + 1e-6).floorToDouble() / 1e6 : (qty + 1e-9).floorToDouble();
}

/// "10", "0.0125": a quantity with no trailing zeros.
String cupQuantity(num qty) => qty.toStringAsFixed(6).replaceFirst(RegExp(r'\.?0+$'), '');

// ── Money ───────────────────────────────────────────────────────────────────

/// A rupee figure with separators: ₹10,00,000, or $11,111 for a player who shows
/// the app in dollars.
String cupMoney(num inr, {int decimals = 0, bool signed = false}) {
  final v = Money.toDisplay(inr, from: Currency.inr);
  final digits = v.abs().toStringAsFixed(decimals);
  final negative = v < 0 && double.parse(digits) != 0;
  final sign = signed ? (negative ? '−' : '+') : (negative ? '−' : '');
  return '$sign${Money.symbol}${groupDigits(digits, indian: Money.display == Currency.inr)}';
}

/// Thousands separators for a plain decimal string.
String groupDigits(String digits, {bool indian = true}) {
  final dot = digits.indexOf('.');
  final whole = dot < 0 ? digits : digits.substring(0, dot);
  final rest = dot < 0 ? '' : digits.substring(dot);
  if (whole.length <= 3) return digits;
  final tail = whole.substring(whole.length - 3);
  final head = whole.substring(0, whole.length - 3).replaceAllMapped(RegExp(indian ? r'\B(?=(\d{2})+$)' : r'\B(?=(\d{3})+$)'), (_) => ',');
  return '$head,$tail$rest';
}

// ── Holdings ────────────────────────────────────────────────────────────────

/// One Cup holding valued at the latest price the phone has.
class CupHolding {
  CupHolding(Map<String, dynamic> row, {this.quote, required double usdInr})
      : symbol = row['symbol'] as String,
        market = row['market'] as String,
        quantity = (row['quantity'] as num).toDouble(),
        avgPrice = (row['avg_price'] as num).toDouble(),
        fx = row['market'] == MarketHours.usStock ? usdInr : 1,
        price = quote == null
            ? ((row['last_price'] as num?) ?? row['avg_price'] as num).toDouble()
            : cupPriceInr(quote, usdInr);

  final String symbol;
  final String market;
  final double quantity;

  /// Rupees, like every figure here.
  final double avgPrice;
  final double price;
  final double fx;
  final Quote? quote;

  double get invested => quantity * avgPrice;
  double get value => quantity * price;
  double get pnl => value - invested;
  double get pnlPct => invested > 0 ? pnl / invested * 100 : 0;
  double get dayPct => quote?.changePct ?? 0;

  /// Profit since the last close (or the past 24 hours for coins), counting shares
  /// bought today from what they cost. Null until a live price is in.
  double? dayPnl(List<Map<String, dynamic>> orders, {DateTime? now}) {
    final q = quote;
    if (q == null || q.previousClose <= 0) return null;
    final start = cupDayStart(market, now: now);
    var before = quantity, bought = 0.0, sold = 0.0;
    for (final o in orders) {
      if (o['symbol'] != symbol || o['market'] != market) continue;
      final at = DateTime.tryParse('${o['created_at']}');
      if (at == null || at.isBefore(start)) continue;
      final qty = (o['quantity'] as num).toDouble(), total = (o['total'] as num).toDouble();
      if (o['side'] == 'buy') {
        before -= qty;
        bought += total;
      } else {
        before += qty;
        sold += total;
      }
    }
    return value + sold - bought - before * q.previousClose * fx;
  }
}

/// When the day behind a quote's `previous_close` began: midnight before the
/// latest session, or 24 hours ago for coins.
DateTime cupDayStart(String market, {DateTime? now}) {
  final t = now ?? DateTime.now();
  if (market == MarketHours.crypto) return t.subtract(const Duration(hours: 24));
  var session = MarketHours.valuationTime(market, at: t).toUtc();
  final offset = market == MarketHours.usStock
      ? Duration(hours: MarketHours.isUsDst(session) ? -4 : -5)
      : const Duration(hours: 5, minutes: 30);
  final local = session.add(offset);
  return DateTime.utc(local.year, local.month, local.day).subtract(offset);
}

// ── Live prices ─────────────────────────────────────────────────────────────

typedef CupQuoteLoader = Future<Map<String, Quote>> Function(List<CupPair> pairs);

/// Prices for whatever is on screen: pushed ones as they arrive, and a check every
/// five seconds for the rest. Pauses while the app is in the background.
class CupPrices extends ChangeNotifier {
  CupPrices({CupQuoteLoader? loader}) : _load = loader ?? MarketService.browseQuotes {
    PriceStore.instance.addListener(_onPush);
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => refresh());
  }

  final CupQuoteLoader _load;
  late final Timer _timer;
  final Map<String, Quote> _quotes = {};
  final Set<String> _asked = {};
  Set<CupPair> _watching = const {};
  bool _busy = false;
  bool _again = false;
  bool _disposed = false;

  static String _key(String symbol, String market) => '$symbol\x1F$market';

  Quote? of(String symbol, String market) => _quotes[_key(symbol, market)];

  /// True once a price was asked for and none came back.
  bool unavailable(String symbol, String market) => of(symbol, market) == null && _asked.contains(_key(symbol, market));

  /// Replaces the set of instruments to keep current.
  void watch(Iterable<CupPair> pairs) {
    _watching = pairs.toSet();
    if (_watching.any((p) => of(p.symbol, p.market) == null)) refresh();
  }

  void _onPush() {
    var changed = false;
    for (final p in _watching) {
      final q = PriceStore.instance.get(MarketService.cacheKeyFor(p.symbol, p.market), p.market, requestedSymbol: p.symbol);
      if (q == null || q.price == of(p.symbol, p.market)?.price) continue;
      _quotes[_key(p.symbol, p.market)] = q;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  Future<void> refresh() async {
    final state = WidgetsBinding.instance.lifecycleState;
    if (_disposed || _watching.isEmpty || (state != null && state != AppLifecycleState.resumed)) return;
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    final pairs = _watching.toList();
    try {
      _quotes.addAll(await _load(pairs));
    } catch (_) {
      // Keep the last prices; the next check tries again.
    }
    _busy = false;
    if (_disposed) return;
    _asked.addAll([for (final p in pairs) _key(p.symbol, p.market)]);
    notifyListeners();
    if (_again) {
      _again = false;
      await refresh();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer.cancel();
    PriceStore.instance.removeListener(_onPush);
    super.dispose();
  }
}
