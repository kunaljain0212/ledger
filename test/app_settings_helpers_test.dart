import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/data/app_settings.dart';

void main() {
  group('formatLedgerDate', () {
    final d = DateTime(2026, 7, 27);

    test('default option: day month year', () {
      expect(formatLedgerDate(d, '26 Jul 2026'), '27 Jul 2026');
    });

    test('US-style option', () {
      expect(formatLedgerDate(d, 'Jul 26, 2026'), 'Jul 27, 2026');
    });

    test('ISO option', () {
      expect(formatLedgerDate(d, '2026-07-26'), '2026-07-27');
    });

    test('slashed option', () {
      expect(formatLedgerDate(d, '26/07/2026'), '27/07/2026');
    });

    test('unknown option falls back to default', () {
      expect(formatLedgerDate(d, 'weird'), '27 Jul 2026');
    });
  });

  group('lockAfterDuration', () {
    test('immediately is zero', () {
      expect(lockAfterDuration('Immediately'), Duration.zero);
    });

    test('timed options map to their durations', () {
      expect(lockAfterDuration('After 1 minute'), const Duration(minutes: 1));
      expect(lockAfterDuration('After 5 minutes'), const Duration(minutes: 5));
      expect(lockAfterDuration('After 15 minutes'), const Duration(minutes: 15));
    });

    test('unknown value locks immediately (safe default)', () {
      expect(lockAfterDuration('garbage'), Duration.zero);
    });

    test('every selectable option is mapped', () {
      for (final o in kLockAfterOptions) {
        // No throw and a sane bound.
        expect(lockAfterDuration(o), lessThanOrEqualTo(const Duration(minutes: 15)));
      }
    });
  });
}
