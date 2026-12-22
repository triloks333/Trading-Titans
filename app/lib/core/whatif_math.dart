import 'dart:math' as math;

import 'package:intl/intl.dart';

import 'currency.dart';

/// The arithmetic behind the What-If simulator.
///
/// The server sends one price history per stock. Every answer on the screen is
/// worked out here from that history, so changing the amount, the date or the
/// plan is instant and costs no request.

const _msPerDay = 86400000;

/// A date as a UTC day number, the unit the history uses.
int whatIfDay(DateTime d) => DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/ _msPerDay;

DateTime whatIfDate(int day) => DateTime.fromMillisecondsSinceEpoch(day * _msPerDay, isUtc: true);

/// [d] moved by [months], kept inside the month: 31 Jan plus one is 28 Feb.
DateTime addMonths(DateTime d, int months) {
  final first = DateTime.utc(d.year, d.month + months);
  final last = DateTime.utc(first.year, first.month + 1, 0).day;
  return DateTime.utc(first.year, first.month, math.min(d.day, last));
}

/// Growth per year in percent, over any number of [years].
double whatIfCagr(double invested, double value, num years) =>
    invested <= 0 || value <= 0 || years <= 0 ? 0 : (math.pow(value / invested, 1 / years) - 1) * 100;

/// The same money in a fixed deposit compounding yearly at [ratePct].
double fixedDepositValue(double amount, num years, {double ratePct = 7}) => amount * math.pow(1 + ratePct / 100, years);

/// Yearly return in percent of several payments that are together worth [value]
/// on [endDay] (XIRR). Null when no rate fits.
double? whatIfXirr(List<({int day, double amount})> payments, double value, int endDay) {
  if (payments.isEmpty || value <= 0) return null;
  double gap(double rate) {
    var sum = -value;
    for (final p in payments) {
      sum += p.amount * math.pow(1 + rate, (endDay - p.day) / 365.25);
    }
    return sum;
  }

  var lo = -0.9999, hi = 1.0;
  while (gap(hi) < 0) {
    hi *= 4;
    if (hi > 1e6) return null;
  }
  if (gap(lo) > 0) return null;
  for (var i = 0; i < 100; i++) {
    final mid = (lo + hi) / 2;
    gap(mid) < 0 ? lo = mid : hi = mid;
  }
  return (lo + hi) / 2 * 100;
}

/// One stock's daily history, as the `whatif` function sends it.
class WhatIfSeries {
  WhatIfSeries({
    required this.symbol,
    required this.name,
    required this.currency,
    required this.days,
    required this.close,
    this.adj,
    this.fx,
    this.fromStart = false,
    this.drops = const [],
    this.thin = false,
  });

  factory WhatIfSeries.fromJson(Map<String, dynamic> j) {
    List<double>? doubles(Object? v) => v is List ? [for (final x in v) (x as num).toDouble()] : null;
    return WhatIfSeries(
      symbol: j['symbol'] as String,
      name: j['name'] as String? ?? j['symbol'] as String,
      currency: j['currency'] as String? ?? 'INR',
      days: [for (final d in j['days'] as List) (d as num).toInt()],
      close: doubles(j['close'])!,
      adj: doubles(j['adj']),
      fx: doubles(j['fx']),
      fromStart: j['from_start'] == true,
      drops: [for (final d in j['drops'] as List? ?? const []) (day: (d['d'] as num).toInt(), pct: (d['pct'] as num).toDouble())],
      thin: j['thin'] == true,
    );
  }

  final String symbol;
  final String name;

  /// The currency the stock trades in.
  final String currency;
  final List<int> days;

  /// Closing prices in [currency], corrected for splits.
  final List<double> close;

  /// What to multiply [close] by to count dividends as reinvested. Null when
  /// the stock has paid none.
  final List<double>? adj;

  /// Display currency per unit of [currency]. Null when they are the same.
  final List<double>? fx;

  /// True when [days] begins at the stock's first trading day.
  final bool fromStart;

  /// One-day falls so large they are usually a company split, not a crash.
  final List<({int day, double pct})> drops;

  /// True when the stock goes many days without a trade.
  final bool thin;

  double price(int i) => close[i] * (fx?[i] ?? 1);
  double priceWithDividends(int i) => price(i) * (adj?[i] ?? 1);

  /// The first trading day on or after [day], or null when there is none.
  int? indexFrom(int day) {
    var lo = 0, hi = days.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      days[mid] < day ? lo = mid + 1 : hi = mid;
    }
    return lo == days.length ? null : lo;
  }

  /// The last trading day on or before [day], or null when there is none.
  int? indexUpTo(int day) {
    final i = indexFrom(day + 1) ?? days.length;
    return i == 0 ? null : i - 1;
  }
}

/// What the money did, day by day and in total.
class WhatIfResult {
  WhatIfResult._({
    required this.days,
    required this.values,
    required this.paid,
    required this.payments,
    required this.valueWithDividends,
    required this.yearlyPct,
    required this.askedDay,
    required this.stockPct,
    required this.currencyPct,
    required this.fallPct,
    required this.fallFrom,
    required this.fallTo,
    required this.buyPrice,
    required this.lastPrice,
  });

  /// Invests [amount] once on [start], or on that day of every month since.
  /// Null when the history has fewer than two days to work with.
  static WhatIfResult? run(WhatIfSeries s, {required double amount, required DateTime start, bool monthly = false}) {
    if (amount <= 0) return null;
    final asked = whatIfDay(start), first = s.indexFrom(asked);
    if (first == null || first >= s.days.length - 1) return null;

    final buys = <int, double>{first: amount};
    if (monthly) {
      // Counted from the first buy, so a stock listed later starts later too.
      final from = whatIfDate(math.max(asked, s.days[first]));
      for (var m = 1;; m++) {
        final i = s.indexFrom(whatIfDay(addMonths(from, m)));
        if (i == null) break;
        buys[i] = (buys[i] ?? 0) + amount;
      }
    }

    final days = <int>[], values = <double>[], paid = <double>[];
    var units = 0.0, unitsWithDividends = 0.0, put = 0.0;
    var peak = s.price(first), peakDay = s.days[first], fall = 0.0, fallFrom = peakDay, fallTo = peakDay;
    for (var i = first; i < s.days.length; i++) {
      final price = s.price(i), buy = buys[i];
      if (buy != null) {
        units += buy / price;
        unitsWithDividends += buy / s.priceWithDividends(i);
        put += buy;
      }
      days.add(s.days[i]);
      values.add(units * price);
      paid.add(put);
      if (price > peak) {
        peak = price;
        peakDay = s.days[i];
      } else if (1 - price / peak > fall) {
        fall = 1 - price / peak;
        fallFrom = peakDay;
        fallTo = s.days[i];
      }
    }

    final last = s.days.length - 1;
    final payments = [for (final e in buys.entries) (day: s.days[e.key], amount: e.value)];
    final years = (s.days[last] - s.days[first]) / 365.25;
    return WhatIfResult._(
      days: days,
      values: values,
      paid: paid,
      payments: payments,
      valueWithDividends: s.adj == null ? null : unitsWithDividends * s.priceWithDividends(last),
      // A rate per year means nothing for a few months, so it needs a full year.
      yearlyPct: years < 0.99
          ? null
          : monthly
              ? whatIfXirr(payments, values.last, s.days[last])
              : whatIfCagr(amount, values.last, years),
      askedDay: asked,
      stockPct: (s.close[last] / s.close[first] - 1) * 100,
      currencyPct: s.fx == null ? null : (s.fx![last] / s.fx![first] - 1) * 100,
      fallPct: fall * 100,
      fallFrom: fallFrom,
      fallTo: fallTo,
      buyPrice: s.close[first],
      lastPrice: s.close[last],
    );
  }

  final List<int> days;
  final List<double> values;

  /// Money put in so far, for each of [days].
  final List<double> paid;
  final List<({int day, double amount})> payments;

  /// What it would be worth had every dividend bought more of the stock.
  final double? valueWithDividends;
  final double? yearlyPct;

  /// The day the person picked, which can be before the first buy.
  final int askedDay;

  /// Change of the price in the stock's own currency.
  final double stockPct;

  /// Change of that currency against the display currency.
  final double? currencyPct;

  /// Deepest fall of the price from an earlier high, and when it happened.
  final double fallPct;
  final int fallFrom, fallTo;
  final double buyPrice, lastPrice;

  double get invested => paid.last;
  double get value => values.last;
  double get gain => value - invested;
  double get gainPct => gain / invested * 100;
  int get firstDay => days.first;
  double get years => (days.last - days.first) / 365.25;

  /// More than two weeks between the day asked for and the first buy means the
  /// stock was not trading yet.
  bool get startedLate => firstDay - askedDay > 14;

  /// The day the holding was worth the most.
  int get bestIndex {
    var best = 0;
    for (var i = 1; i < values.length; i++) {
      if (values[i] > values[best]) best = i;
    }
    return best;
  }

  /// The same payments, on the same days, into [other]; one value for each of
  /// [days]. Null when [other] does not reach back far enough.
  List<double>? replay(WhatIfSeries other) {
    final units = <({int day, double units})>[];
    for (final p in payments) {
      final i = other.indexUpTo(p.day);
      if (i == null || p.day - other.days[i] > 14) return null;
      units.add((day: p.day, units: p.amount / other.price(i)));
    }
    final out = <double>[];
    var held = 0.0, next = 0, j = 0;
    for (final day in days) {
      while (next < units.length && units[next].day <= day) {
        held += units[next++].units;
      }
      while (j + 1 < other.days.length && other.days[j + 1] <= day) {
        j++;
      }
      out.add(held * other.price(j));
    }
    return out;
  }

  /// The same payments into a fixed deposit.
  double fixedDeposit({double ratePct = 7}) {
    var sum = 0.0;
    for (final p in payments) {
      sum += fixedDepositValue(p.amount, (days.last - p.day) / 365.25, ratePct: ratePct);
    }
    return sum;
  }
}

/// An amount already in [currency], with digits grouped the way its readers
/// write them: 12,34,567 for rupees, 1,234,567 for dollars and euros.
String whatIfMoney(double value, Currency currency, {bool compact = false}) {
  final south = currency == Currency.inr || currency == Currency.pkr;
  final v = value.abs();
  final text = compact ? _short(v, south) : NumberFormat.decimalPattern(south ? 'en_IN' : 'en_US').format(v.round());
  return '${value < 0 ? '−' : ''}${currency.symbol}$text';
}

String _short(double v, bool south) {
  final units = south ? const [(1e7, ' Cr'), (1e5, ' L'), (1e3, 'K')] : const [(1e9, 'B'), (1e6, 'M'), (1e3, 'K')];
  for (final (size, name) in units) {
    if (v >= size) {
      final n = v / size;
      return '${n.toStringAsFixed(n >= 100 ? 0 : n >= 10 ? 1 : 2).replaceFirst(RegExp(r'\.0+$'), '')}$name';
    }
  }
  return v.round().toString();
}

/// "Rs 1,230" style price in the stock's own currency, with cents when small.
String whatIfPrice(double price, String currency) {
  final known = Currency.values.where((c) => c.code == currency).firstOrNull;
  final digits = price >= 1000 ? 0 : price >= 1 ? 2 : price >= 0.01 ? 4 : 8;
  final text = (NumberFormat.decimalPattern(currency == 'INR' || currency == 'PKR' ? 'en_IN' : 'en_US')
        ..minimumFractionDigits = digits
        ..maximumFractionDigits = digits)
      .format(price);
  return known == null ? '$text $currency' : '${known.symbol}$text';
}

/// +12.3%, −4%, or +1,234% once decimals stop mattering.
String whatIfPct(double pct) {
  final v = pct.abs();
  final text = v >= 100 ? NumberFormat.decimalPattern('en_US').format(v.round()) : v.toStringAsFixed(1);
  return '${pct < 0 ? '−' : '+'}$text%';
}
