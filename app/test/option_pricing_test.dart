// Full-coverage tests for the shared F&O pricing model. This is the single
// source of truth used by the portfolio LTP, the order-history LTP, and the
// limit-fill engine — so a regression here would desync all three (the exact
// bug we just fixed).

import 'package:flutter_test/flutter_test.dart';
import 'package:glados/glados.dart' hide setUp, tearDown, test, group, expect;
import 'package:mobile/core/option_pricing.dart';

void main() {
  group('OptionPricing.optionPremium', () {
    test('deep ITM call ~ at least intrinsic value', () {
      final p = OptionPricing.optionPremium(
        optionType: 'CE', spot: 1500, strike: 1000, daysToExpiry: 7);
      expect(p, greaterThanOrEqualTo(500 - 1)); // intrinsic ~500
    });

    test('ITM call near expiry approaches intrinsic', () {
      final p = OptionPricing.optionPremium(
        optionType: 'CE', spot: 1332.7, strike: 1320, daysToExpiry: 7);
      // intrinsic is 12.7; with time value it must be >= intrinsic and reasonable
      expect(p, greaterThanOrEqualTo(12.7));
      expect(p, lessThan(60)); // sanity upper bound for a 7d ATM-ish option
    });

    test('OTM option still has positive time value before expiry', () {
      final call = OptionPricing.optionPremium(
        optionType: 'CE', spot: 1000, strike: 1100, daysToExpiry: 7);
      expect(call, greaterThan(0));
    });

    test('floored at 0.05', () {
      final p = OptionPricing.optionPremium(
        optionType: 'CE', spot: 100, strike: 100000, daysToExpiry: 1);
      expect(p, greaterThanOrEqualTo(0.05));
    });

    test('at expiry (<=0 days) returns intrinsic for CE', () {
      final p = OptionPricing.optionPremium(
        optionType: 'CE', spot: 120, strike: 100, daysToExpiry: 0);
      // tYears floored at 0.0001 so it is ~intrinsic
      expect(p, closeTo(20, 1.0));
    });

    test('PE is worth more than CE when deep OTM call / deep ITM put', () {
      final put = OptionPricing.optionPremium(
        optionType: 'PE', spot: 1000, strike: 1200, daysToExpiry: 7);
      final call = OptionPricing.optionPremium(
        optionType: 'CE', spot: 1000, strike: 1200, daysToExpiry: 7);
      expect(put, greaterThan(call));
    });

    test('guards against zero/negative spot or strike', () {
      expect(OptionPricing.optionPremium(optionType: 'CE', spot: 0, strike: 100, daysToExpiry: 7), 0.05);
      expect(OptionPricing.optionPremium(optionType: 'CE', spot: 100, strike: 0, daysToExpiry: 7), 0.05);
    });

    Glados2<int, int>(
      any.intInRange(500, 2000),
      any.intInRange(500, 2000),
    ).test('premium is always finite, non-negative and >= 0.05', (spot, strike) {
      final p = OptionPricing.optionPremium(
        optionType: 'CE', spot: spot.toDouble(), strike: strike.toDouble(), daysToExpiry: 7);
      expect(p.isFinite, true);
      expect(p, greaterThanOrEqualTo(0.05));
    });

    Glados<int>(any.intInRange(1000, 2000)).test(
        'call premium is monotonic non-decreasing in spot', (strikeInt) {
      final strike = strikeInt.toDouble();
      double prev = -1;
      for (var spot = 800.0; spot <= 2200; spot += 50) {
        final p = OptionPricing.optionPremium(
          optionType: 'CE', spot: spot, strike: strike, daysToExpiry: 7);
        expect(p, greaterThanOrEqualTo(prev - 0.05),
            reason: 'call premium should not fall as spot rises');
        prev = p;
      }
    });
  });

  group('volatility from the last NSE close', () {
    // The same cases as option_vol_test.ts: the app and the order engine must pick alike.
    const points = <VolPoint>[
      (expiry: '2026-12-29', strike: 200, vol: 0.33),
      (expiry: '2026-12-29', strike: 205, vol: 0.36),
      (expiry: '2027-01-28', strike: 205, vol: 0.29),
    ];
    final dec = DateTime(2026, 12, 29);
    double? pick(DateTime? expiry, double strike) => OptionPricing.contractVol('WIPRO', expiry, strike);
    double mark(double spot, {double days = 7}) => OptionPricing.positionMark(
        instrumentType: 'OPTION', optionType: 'CE', strike: 205, spot: spot, daysToExpiry: days,
        entryPrice: 4.95, underlying: 'WIPRO', expiry: dec);
    setUp(() => OptionPricing.setVols('WIPRO', points));
    tearDown(() => OptionPricing.setVols('WIPRO', const []));

    test('a strike uses its own, else the nearest strike of that expiry', () {
      expect(pick(dec, 205), 0.36);
      expect(pick(dec, 260), 0.36);
      expect(pick(dec, 202.5), 0.33, reason: 'the lower strike on a tie');
      OptionPricing.setVols('WIPRO', points.reversed.toList());
      expect(pick(dec, 202.5), 0.33);
    });

    test('no close to read from means none, and index names match', () {
      expect(pick(DateTime(2027, 2, 25), 205), isNull);
      expect(pick(null, 205), isNull);
      expect(OptionPricing.contractVol('TCS', dec, 205), isNull);
      for (final (name, key) in [('^NSEI', 'NIFTY'), ('NIFTY 50', 'NIFTY'), ('^NSEBANK', 'BANKNIFTY'), ('WIPRO.NS', 'WIPRO')]) {
        expect(OptionPricing.volKey(name), key);
      }
    });

    test('the 22 December Wipro call is worth paise that move, not a stuck 0.05', () {
      expect(mark(188.70), inInclusiveRange(0.12, 0.23)); // NSE closed it at 0.23 the day before
      expect(mark(190.70), greaterThan(mark(188.70)));
      expect(mark(186.70), lessThan(mark(188.70)));
      OptionPricing.setVols('WIPRO', const []);
      expect(mark(188.70), 0.05, reason: 'the old price, until the numbers load');
    });
  });

  group('OptionPricing.futurePrice', () {
    test('adds positive cost-of-carry before expiry', () {
      final f = OptionPricing.futurePrice(spot: 1000, daysToExpiry: 30);
      expect(f, greaterThan(1000));
      expect(f, lessThan(1010)); // tiny carry
    });

    test('equals spot at/after expiry', () {
      expect(OptionPricing.futurePrice(spot: 1000, daysToExpiry: 0), 1000);
      expect(OptionPricing.futurePrice(spot: 1000, daysToExpiry: -5), 1000);
    });

    test('returns spot unchanged for non-positive spot', () {
      expect(OptionPricing.futurePrice(spot: 0, daysToExpiry: 30), 0);
    });
  });
}
