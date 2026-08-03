import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/recurrence.dart';
import 'ledger_data.dart';
import 'ledger_repository.dart';
import 'recurring_catchup.dart';

/// The most recent client-side recurring catch-up result, or null before the
/// first run this session. The Recurring screen reads its [CatchupReport.problems]
/// to surface otherwise-silent generation failures.
final lastCatchupReportProvider = StateProvider<CatchupReport?>((_) => null);

/// The month the dashboard/statistics summarise: the first day of the current
/// month, derived from the same Asia/Kolkata calendar-date logic as
/// [recurrenceToday] so summaries and recurring generation agree on "today".
final DateTime currentMonth = _firstOfMonth(recurrenceToday());

DateTime _firstOfMonth(DateTime d) => DateTime(d.year, d.month);

/// Holds the current [LedgerData] snapshot. In tests/dev without Firebase this
/// defaults to the design fixtures; when Firebase is live, `main` resets it to
/// empty and the Firestore sync controller streams the user's real data in.
final ledgerDataProvider =
    NotifierProvider<LedgerDataNotifier, LedgerData>(LedgerDataNotifier.new);

class LedgerDataNotifier extends Notifier<LedgerData> {
  @override
  LedgerData build() => LedgerData.sample();

  /// Replace the entire snapshot (called from a Firestore listener).
  void set(LedgerData data) => state = data;
}

/// Synchronous read surface over the current snapshot. Rebuilds whenever
/// [ledgerDataProvider] emits a new snapshot.
final ledgerRepositoryProvider = Provider<LedgerRepository>((ref) {
  final data = ref.watch(ledgerDataProvider);
  return InMemoryLedgerRepository(data);
});

/// Headline figures for the current month, derived from live data.
final summaryProvider = Provider<NetWorthSummary>((ref) {
  final repo = ref.watch(ledgerRepositoryProvider);
  return NetWorthSummary.from(repo, month: currentMonth);
});

/// The window the Statistics screen summarises. Each resolves to an inclusive
/// `[startMonth, endMonth]` range anchored at [currentMonth].
enum StatsPeriod {
  thisMonth('This month'),
  lastMonth('Last month'),
  threeMonths('3 months'),
  sixMonths('6 months'),
  thisYear('This year');

  const StatsPeriod(this.label);
  final String label;

  /// `(startMonth, endMonth)` — both first-of-month DateTimes, inclusive.
  (DateTime, DateTime) range(DateTime anchor) => switch (this) {
        StatsPeriod.thisMonth => (anchor, anchor),
        StatsPeriod.lastMonth => (
            DateTime(anchor.year, anchor.month - 1),
            DateTime(anchor.year, anchor.month - 1),
          ),
        StatsPeriod.threeMonths => (DateTime(anchor.year, anchor.month - 2), anchor),
        StatsPeriod.sixMonths => (DateTime(anchor.year, anchor.month - 5), anchor),
        StatsPeriod.thisYear => (DateTime(anchor.year, 1), anchor),
      };
}

/// The currently selected statistics period.
final statsPeriodProvider =
    NotifierProvider<StatsPeriodNotifier, StatsPeriod>(StatsPeriodNotifier.new);

class StatsPeriodNotifier extends Notifier<StatsPeriod> {
  @override
  StatsPeriod build() => StatsPeriod.thisMonth;
  void set(StatsPeriod p) => state = p;
}

/// All statistics derived from the canonical transactions + balances, over the
/// selected [statsPeriodProvider] window.
final statisticsProvider = Provider<Statistics>((ref) {
  final repo = ref.watch(ledgerRepositoryProvider);
  final period = ref.watch(statsPeriodProvider);
  final (start, end) = period.range(currentMonth);
  return Statistics.from(repo, month: end, startMonth: start, periodLabel: period.label);
});

/// Hidden-balance mode. Persisted to the user's Firestore settings doc (wired in
/// `data/firestore/firebase_providers.dart` via [HiddenBalanceNotifier.persist])
/// so it survives restarts and syncs across devices.
final hiddenBalanceProvider =
    NotifierProvider<HiddenBalanceNotifier, bool>(HiddenBalanceNotifier.new);

class HiddenBalanceNotifier extends Notifier<bool> {
  /// Injected by the Firebase layer to persist changes; no-op in fixture mode.
  Future<void> Function(bool)? persist;

  @override
  bool build() => false;

  void toggle() {
    state = !state;
    persist?.call(state);
  }

  void setLocal(bool value) => state = value;
}
