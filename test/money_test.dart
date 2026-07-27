import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/money/money.dart';
import 'package:ledger/core/money/money_formatter.dart';

void main() {
  group('Money', () {
    test('fromMajor converts rupees to paise', () {
      expect(Money.fromMajor(124500).minorUnits, 12450000);
    });

    test('addition and subtraction stay in minor units', () {
      expect((Money.fromMajor(100) + Money.fromMajor(50)).minorUnits, 15000);
      expect((Money.fromMajor(100) - Money.fromMajor(150)).minorUnits, -5000);
    });

    test('MoneyBucket keeps currencies separate', () {
      final b = MoneyBucket()
        ..add(const Money(100, currency: 'INR'))
        ..add(const Money(200, currency: 'USD'));
      expect(b.isMultiCurrency, isTrue);
      expect(b.single, isNull);
    });
  });

  group('MoneyFormatter (INR Indian grouping)', () {
    test('lakh grouping', () {
      expect(MoneyFormatter.magnitude(Money.fromMajor(842500)), '₹8,42,500');
      expect(MoneyFormatter.magnitude(Money.fromMajor(124000)), '₹1,24,000');
      expect(MoneyFormatter.magnitude(Money.fromMajor(4321785000)), '₹4,32,17,85,000');
    });

    test('small values are not grouped', () {
      expect(MoneyFormatter.magnitude(Money.fromMajor(750)), '₹750');
    });

    test('negative uses the minus glyph', () {
      expect(MoneyFormatter.signed(Money.fromMajor(-2320)), '−₹2,320');
    });

    test('flow sign shows plus for positive', () {
      expect(MoneyFormatter.withFlowSign(Money.fromMajor(120000)), '+₹1,20,000');
    });

    test('paise render with two decimals when non-zero', () {
      expect(MoneyFormatter.magnitude(const Money(9999)), '₹99.99');
      expect(MoneyFormatter.magnitude(const Money(9905)), '₹99.05');
      expect(MoneyFormatter.magnitude(const Money(50)), '₹0.50');
      expect(MoneyFormatter.magnitude(const Money(12450075)), '₹1,24,500.75');
    });

    test('whole amounts render without a fraction', () {
      expect(MoneyFormatter.magnitude(const Money(9900)), '₹99');
      expect(MoneyFormatter.magnitude(Money.zeroINR), '₹0');
    });

    test('signed keeps paise', () {
      expect(MoneyFormatter.signed(const Money(-232050)), '−₹2,320.50');
      expect(MoneyFormatter.withFlowSign(const Money(101)), '+₹1.01');
    });
  });
}
