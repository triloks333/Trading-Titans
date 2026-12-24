import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/fo_symbol.dart';
import 'package:mobile/core/option_pricing.dart';
import 'package:mobile/models/order.dart';
import 'package:mobile/screens/main/portfolio_screen.dart' show bookedResult;

double _mark(String type, double strike, double? spot, {double entry = 0.09, String instrument = 'OPTION'}) =>
    OptionPricing.positionMark(
        instrumentType: instrument, optionType: type, strike: strike, spot: spot, daysToExpiry: 10, entryPrice: entry);

void main() {
  test('every contract spelling resolves to its underlying', () {
    const cases = {
      'TATASTEEL26DEC150PE': 'TATASTEEL',
      'NSE:RELIANCE26DEC2500CE': 'RELIANCE',
      'WIPRO26DEC177.5PE': 'WIPRO',
      'NIFTY26D2224500CE': 'NIFTY',
      'NIFTY2710524500PE': 'NIFTY',
      '360ONE26DEC1000CE': '360ONE',
      'BAJAJ-AUTO26DEC10000CE': 'BAJAJ-AUTO',
      'M&M26DECFUT': 'M&M',
      'WIPRO-2026-12-29-177.5-PE': 'WIPRO',
      'BAJAJ-AUTO-2026-12-29-9000-CE': 'BAJAJ-AUTO',
      '^NSEI-2026-12-29-24500-CE': '^NSEI',
      '360ONE 29 Dec 26 FUT': '360ONE',
      'RELIANCE DEC FUT': 'RELIANCE',
      'RELIANCE-FUT': 'RELIANCE',
      // Shares are not contracts, even when they look a little like one.
      'RELIANCE': 'RELIANCE',
      'BAJAJ-AUTO': 'BAJAJ-AUTO',
      '3MINDIA': '3MINDIA',
      'BTCUSDT': 'BTCUSDT',
    };
    cases.forEach((symbol, underlying) => expect(foUnderlying(symbol), underlying, reason: symbol));
  });

  test('the 21 December put is worth paise, not its strike', () {
    // 2,750 units bought at ₹0.09 with Tata Steel near ₹161.
    final pnl = (_mark('PE', 150, 161.48) - 0.09) * 2750;
    expect(pnl.abs(), lessThan(1000));
  });

  test('with no share price the position shows no gain or loss', () {
    for (final spot in [null, 0.0, -1.0, double.nan]) {
      expect(_mark('PE', 150, spot), 0.09);
      expect(_mark('CE', 150, spot), 0.09);
      expect(_mark('', 0, spot, entry: 160, instrument: 'FUTURE'), 160);
    }
  });

  test('a position is marked at the volatility the order engine fills at', () {
    final fill = OptionPricing.optionPremium(optionType: 'PE', spot: 161, strike: 155, daysToExpiry: 10, sigma: 0.25);
    expect(_mark('PE', 155, 161), fill);
  });

  test('an exit reports the profit booked on its own closing order', () {
    Order order(String id, double pnl) => Order.fromJson({'id': id, 'realized_pnl': pnl});
    // The 21 December sale: booked at ₹0, reported as ₹4,12,060.
    expect(bookedResult(before: null, after: order('a', 0), capital: 247.5), (pnl: 0.0, pnlPct: 0.0));
    expect(bookedResult(before: order('a', 0), after: order('b', 55), capital: 1100), (pnl: 55.0, pnlPct: 5.0));
    // Nothing new was filled, so nothing is claimed.
    expect(bookedResult(before: order('a', 900), after: order('a', 900), capital: 100), isNull);
    expect(bookedResult(before: null, after: null, capital: 100), isNull);
  });
}
