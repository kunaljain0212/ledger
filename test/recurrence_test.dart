import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/recurrence.dart';

/// Mirrors `functions/src/recurrence.test.ts` (8 tests) so the Dart port stays
/// behaviourally identical to the TypeScript the Cloud Function uses.
DateTime d(String iso) => DateTime.parse(iso);

void main() {
  group('nextOccurrence — month-end fallback', () {
    test('31st anchor falls to 28 Feb in a non-leap year', () {
      final next = nextOccurrence(d('2026-01-31'), RecurringInterval.monthly, 31);
      expect(isoDate(next), '2026-02-28');
    });

    test('31st anchor falls to 30 Apr', () {
      final next = nextOccurrence(d('2026-03-31'), RecurringInterval.monthly, 31);
      expect(isoDate(next), '2026-04-30');
    });

    test('29th anchor hits 29 Feb in a leap year', () {
      final next = nextOccurrence(d('2028-01-29'), RecurringInterval.monthly, 29);
      expect(isoDate(next), '2028-02-29');
    });

    test('1st anchor is stable', () {
      expect(
        isoDate(nextOccurrence(d('2026-07-01'), RecurringInterval.monthly, 1)),
        '2026-08-01',
      );
    });

    test('daily and weekly advance correctly', () {
      expect(
        isoDate(nextOccurrence(d('2026-07-01'), RecurringInterval.daily, 1)),
        '2026-07-02',
      );
      expect(
        isoDate(nextOccurrence(d('2026-07-01'), RecurringInterval.weekly, 1)),
        '2026-07-08',
      );
    });

    test('yearly anchored on 29 Feb falls back off a leap year', () {
      // 29 Feb 2028 (leap) → 28 Feb 2029 (non-leap).
      expect(
        isoDate(nextOccurrence(d('2028-02-29'), RecurringInterval.yearly, 29)),
        '2029-02-28',
      );
    });
  });

  group('occurrencesBetween — catch-up', () {
    test('generates every missed monthly occurrence in order', () {
      final out = occurrencesBetween(
          d('2026-04-15'), d('2026-07-20'), RecurringInterval.monthly, 15);
      expect(out.map(isoDate).toList(),
          ['2026-05-15', '2026-06-15', '2026-07-15']);
    });

    test('no occurrences when already current', () {
      expect(
        occurrencesBetween(
            d('2026-07-15'), d('2026-07-20'), RecurringInterval.monthly, 15),
        isEmpty,
      );
    });

    test('daily catch-up yields one entry per day, inclusive of today', () {
      final out = occurrencesBetween(
          d('2026-07-01'), d('2026-07-05'), RecurringInterval.daily, 1);
      expect(out.map(isoDate).toList(),
          ['2026-07-02', '2026-07-03', '2026-07-04', '2026-07-05']);
    });

    test('respects the runaway cap', () {
      // Daily from far in the past would exceed the cap; length is bounded.
      final out = occurrencesBetween(
          d('2000-01-01'), d('2026-07-20'), RecurringInterval.daily, 1);
      expect(out.length, kMaxCatchupOccurrences);
    });
  });

  group('occurrenceKey — idempotency', () {
    test('stable per rule + due date', () {
      expect(occurrenceKey('rule1', d('2026-08-01')), 'rule1_2026-08-01');
    });

    test('transaction id matches the Cloud Function scheme', () {
      expect(occurrenceTransactionId('rule1', d('2026-08-01')),
          't_rule1_2026-08-01');
    });
  });

  group('recurrenceToday — Asia/Kolkata calendar date', () {
    test('late-UTC evening is already tomorrow in IST', () {
      // 2026-07-26 20:00 UTC = 2026-07-27 01:30 IST.
      final today = recurrenceToday(DateTime.utc(2026, 7, 26, 20));
      expect(isoDate(today), '2026-07-27');
    });
  });
}
