import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/screens/main/order_entry_screen.dart';

/// The order screen opened on an option the user already held threw
/// "type 'Null' is not a subtype of type 'num'" (TRADING-TITANS-B), because an
/// F&O position row has `net_qty` in lots and no `quantity`.
void main() {
  test('nothing held when there is no row', () {
    expect(existingHeldUnits(null, lotSize: 75), 0.0);
  });

  test('a share holding counts its quantity in units', () {
    expect(
      existingHeldUnits({'quantity': 12, 'avg_price': 100}, lotSize: 1),
      12.0,
    );
  });

  test('an F&O position turns its lots into units', () {
    final row = {'net_qty': 2, 'lot_size': 75, 'avg_entry_price': 120.5};
    expect(existingHeldUnits(row, lotSize: 50), 150.0);
  });

  test('a short F&O position stays negative', () {
    final row = {'net_qty': -1, 'lot_size': 75};
    expect(existingHeldUnits(row, lotSize: 75), -75.0);
  });

  test('an F&O row without a lot size uses the screen lot size', () {
    expect(existingHeldUnits({'net_qty': 3}, lotSize: 25), 75.0);
  });

  test('a row with neither figure counts as nothing held', () {
    expect(existingHeldUnits({'symbol': 'NIFTY'}, lotSize: 75), 0.0);
  });
}
