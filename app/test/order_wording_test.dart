// How waiting, stop-loss, by-amount and part-share orders read.

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/money.dart';
import 'package:mobile/models/order.dart';
import 'package:mobile/widgets/order_feedback.dart';

Order _o(Map<String, dynamic> x) => Order.fromJson({
      'id': '1', 'symbol': 'TCS', 'market': 'stock', 'side': 'buy', 'quantity': 0.384615,
      'price': 1300, 'total': 500, 'status': 'pending', 'order_type': 'market', ...x,
    });

void main() {
  test('share counts: whole numbers stay whole, part shares are trimmed', () {
    expect(Money.quantity(10, market: 'stock'), '10');
    expect(Money.quantity(100, market: 'us_stock'), '100');
    expect(Money.quantity(0.5, market: 'stock'), '0.5');
    expect(Money.quantity(0.384615, market: 'stock'), '0.384615');
    expect(Money.quantity(0.5, market: 'crypto'), '0.5000');
  });

  test('a stop is asleep until its trigger is reached', () {
    final stop = _o({'side': 'sell', 'trigger_price': 95});
    expect((stop.typeLabel, stop.isStopAsleep), ('SL-M', true));
    expect(_o({'trigger_price': 95, 'order_type': 'limit', 'limit_price': 94}).typeLabel, 'SL');
    expect(_o({'trigger_price': 95, 'triggered_at': '2026-12-22T04:00:00Z'}).isStopAsleep, isFalse);
    expect(_o({}).typeLabel, 'MARKET');
    expect(orderConfirmationText(stop, isBuy: false, symbol: 'TCS'), 'Stop-loss set. Sells 0.384615 TCS when the price reaches ₹95.00.');
  });

  test('a waiting order says what it is and that it stays', () {
    expect(orderConfirmationText(_o({'order_amount': 500}), isBuy: true, symbol: 'TCS'),
        'Buy order for ₹500 of TCS is placed. It waits until it fills or you cancel it.');
    expect(_o({'waiting_reason': 'insufficient_funds'}).reasonText, 'Waiting for enough cash in your wallet');
    expect(_o({'waiting_reason': 'insufficient_funds', 'status': 'executed'}).reasonText, isNull);
  });
}
