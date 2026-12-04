import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/money.dart';

void main() {
  group('groupDigits', () {
    test('rupees use Indian grouping', () {
      expect(groupDigits('5214659.90', indian: true), '52,14,659.90');
      expect(groupDigits('100000', indian: true), '1,00,000');
      expect(groupDigits('12345678.00', indian: true), '1,23,45,678.00');
      expect(groupDigits('1234.50', indian: true), '1,234.50');
    });

    test('other currencies group in threes', () {
      expect(groupDigits('5214659.90'), '5,214,659.90');
      expect(groupDigits('1000000'), '1,000,000');
    });

    test('small numbers and signs are left alone', () {
      expect(groupDigits('999.99', indian: true), '999.99');
      expect(groupDigits('0.12', indian: true), '0.12');
      expect(groupDigits('-250000.50', indian: true), '-2,50,000.50');
      expect(groupDigits('+1500'), '+1,500');
    });
  });
}
