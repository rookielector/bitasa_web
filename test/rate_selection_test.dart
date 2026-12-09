import 'package:bitasa_web/features/calculator/providers/calculator_provider.dart';
import 'package:bitasa_web/features/currency/exchange_rate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RateSelection', () {
    final friday = DateTime(2026, 12, 4);

    test('flags a selected date without its own rate', () {
      final selection = RateSelection(
        requestedDate: DateTime(2026, 12, 5),
        rate: ExchangeRate(date: friday, usdRate: 930, eurRate: 1000),
      );

      expect(selection.hasRateForRequestedDate, isFalse);
    });

    test('accepts a rate published for the selected date', () {
      final selection = RateSelection(
        requestedDate: friday,
        rate: ExchangeRate(date: friday, usdRate: 930, eurRate: 1000),
      );

      expect(selection.hasRateForRequestedDate, isTrue);
    });
  });
}
