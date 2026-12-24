// What-If arithmetic: lump sum, monthly plan, currency, dividends, comparison, wording.

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/currency.dart';
import 'package:mobile/core/whatif_math.dart';

/// A price every day from [from], worked out by [price] from the day's position.
WhatIfSeries daily(DateTime from, int count, double Function(int) price,
        {List<double>? adj, List<double>? fx, bool fromStart = false}) =>
    WhatIfSeries(
      symbol: 'X',
      name: 'X',
      currency: 'USD',
      days: [for (var i = 0; i < count; i++) whatIfDay(from) + i],
      close: [for (var i = 0; i < count; i++) price(i)],
      adj: adj,
      fx: fx,
      fromStart: fromStart,
    );

void main() {
  final from = DateTime.utc(2020, 1, 31);

  test('CAGR and fixed deposit', () {
    expect(whatIfCagr(10000, 20000, 5), closeTo(14.87, 0.01));
    expect(whatIfCagr(10000, 10000, 3), 0);
    expect(whatIfCagr(0, 100, 3), 0);
    expect(fixedDepositValue(10000, 5), closeTo(14025.52, 0.01));
  });

  test('one payment that doubles in two years', () {
    final r = WhatIfResult.run(daily(from, 732, (i) => i < 731 ? 100 : 200), amount: 1000, start: from)!;
    expect(r.value, 2000);
    expect(r.gainPct, 100);
    expect(r.yearlyPct, closeTo(41.4, 0.1));
    expect(r.startedLate, isFalse);
    expect(r.payments.length, 1);
  });

  test('a year is needed before a yearly rate is shown', () {
    expect(WhatIfResult.run(daily(from, 200, (i) => 100.0 + i), amount: 1000, start: from)!.yearlyPct, isNull);
  });

  test('a stock listed later starts on its first day and is measured from there', () {
    final r = WhatIfResult.run(daily(from, 732, (i) => 100.0 + i), amount: 1000, start: DateTime.utc(2015))!;
    expect(r.startedLate, isTrue);
    expect(r.firstDay, whatIfDay(from));
    expect(r.years, closeTo(2, 0.01));
  });

  test('no result without an amount or without days to measure', () {
    final s = daily(from, 10, (_) => 100);
    expect(WhatIfResult.run(s, amount: 0, start: from), isNull);
    expect(WhatIfResult.run(s, amount: 100, start: DateTime.utc(2021)), isNull);
    expect(WhatIfResult.run(s, amount: 100, start: whatIfDate(s.days.last)), isNull);
  });

  test('monthly payments keep to the month end and count what was put in', () {
    // 31 Jan 2020 to 30 Jan 2021: February pays on the 29th, not in March.
    final r = WhatIfResult.run(daily(from, 366, (_) => 50), amount: 100, start: from, monthly: true)!;
    expect(r.payments.map((p) => whatIfDate(p.day).day), [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]);
    expect(r.invested, 1200);
    expect(r.value, closeTo(1200, 1e-6));
    expect(r.yearlyPct, closeTo(0, 0.01));
    expect(r.paid.first, 100);
  });

  test('yearly return of monthly payments is per payment, not per total', () {
    // 10% a year, every year: the rate must come back as 10 whatever the plan.
    double grow(int i) => 100 * fixedDepositValue(1, i / 365.25, ratePct: 10);
    final r = WhatIfResult.run(daily(from, 1500, grow), amount: 100, start: from, monthly: true)!;
    expect(r.yearlyPct, closeTo(10, 0.01));
    expect(r.gainPct, lessThan(30));
  });

  test('XIRR handles a loss and refuses nonsense', () {
    final d = whatIfDay(from);
    expect(whatIfXirr([(day: d, amount: 100)], 50, d + 365), closeTo(-50, 0.1));
    expect(whatIfXirr([], 50, d), isNull);
    expect(whatIfXirr([(day: d, amount: 100)], 0, d + 365), isNull);
  });

  test('currency and dividends', () {
    final s = daily(from, 3, (i) => [100.0, 100.0, 110.0][i], adj: [0.8, 1, 1], fx: [70, 70, 84]);
    final r = WhatIfResult.run(s, amount: 7000, start: from)!;
    expect(r.value, closeTo(9240, 1e-6)); // one share at 110 dollars, 84 rupees each
    expect(r.stockPct, closeTo(10, 1e-9));
    expect(r.currencyPct, closeTo(20, 1e-9));
    expect(r.valueWithDividends, closeTo(9240 / 0.8, 1e-6));
  });

  test('deepest fall is measured from the high before it', () {
    final p = [100.0, 200.0, 100.0, 150.0, 90.0, 300.0];
    final r = WhatIfResult.run(daily(from, 6, (i) => p[i]), amount: 100, start: from)!;
    expect(r.fallPct, closeTo(55, 1e-9));
    expect(r.fallFrom, whatIfDay(from) + 1);
    expect(r.fallTo, whatIfDay(from) + 4);
    expect(r.bestIndex, 5);
  });

  test('replaying into an index makes the same payments on the same days', () {
    final r = WhatIfResult.run(daily(from, 100, (_) => 10), amount: 100, start: from, monthly: true)!;
    final index = daily(from.subtract(const Duration(days: 5)), 105, (i) => i < 104 ? 100 : 200);
    final v = r.replay(index)!;
    expect(v.length, r.days.length);
    expect(v.first, 100);
    expect(v.last, closeTo(r.invested * 2, 1e-6));
    // An index that starts after the first payment can't be compared.
    expect(r.replay(daily(from.add(const Duration(days: 40)), 60, (_) => 1)), isNull);
  });

  test('reads what the server sends', () {
    final s = WhatIfSeries.fromJson({
      'symbol': 'LUCK.KA', 'name': 'Lucky Cement Limited', 'currency': 'PKR', 'days': [18000, 18001], 'close': [100, 101.5],
      'fx': [0.3, 0.31], 'from_start': true, 'drops': [{'d': 18001, 'pct': 40}], 'thin': false,
    });
    expect(s.price(1), closeTo(31.465, 1e-9));
    expect(s.adj, isNull);
    expect(s.drops.single.pct, 40);
  });

  test('money is grouped the way its readers write it', () {
    expect(whatIfMoney(1234567, Currency.inr), '₹12,34,567');
    expect(whatIfMoney(-1234567, Currency.usd), '−\$1,234,567');
    expect(whatIfMoney(150000, Currency.inr, compact: true), '₹1.50 L');
    expect(whatIfMoney(100000, Currency.inr, compact: true), '₹1 L');
    expect(whatIfMoney(10000, Currency.inr, compact: true), '₹10K');
    expect(whatIfMoney(5e7, Currency.pkr, compact: true), 'Rs 5 Cr');
    expect(whatIfMoney(2500000, Currency.eur, compact: true), '€2.50M');
    expect(whatIfPrice(1091.95, 'INR'), '₹1,092');
    expect(whatIfPrice(0.00000812, 'USD'), '\$0.00000812');
    expect(whatIfPrice(312.4, 'DKK'), '312.40 DKK');
    expect(whatIfPct(13.14), '+13.1%');
    expect(whatIfPct(-1234), '−1,234%');
  });
}
