import '../domain/enums.dart';
import '../domain/models/ledger_transaction.dart';
import 'firestore/transaction_writer.dart';

/// One forecast point on the net-worth chart, expressed in minor units.
typedef NetWorthProjectionPoint = ({DateTime month, int amountMinor});

const netWorthProjectionStepMonths = 3;
const netWorthProjectionHistoryMonths = 6;
const _projectionPointCount = 4;
const _minimumHistoryMonths = 3;

/// Extend today's net worth by the median monthly change in the most recent
/// complete months with recorded history. Using the median limits the effect
/// of unusually large months. Balance corrections are excluded from the trend,
/// but their effect remains in today's starting position.
List<NetWorthProjectionPoint> projectNetWorth({
  required DateTime currentMonth,
  required int currentMinor,
  required Set<String> accountIds,
  required List<LedgerTransaction> transactions,
  required bool hasMoreTransactions,
}) {
  final cutoff = DateTime(
    currentMonth.year,
    currentMonth.month - netWorthProjectionHistoryMonths,
  );
  final monthly = <DateTime, int>{};
  DateTime? firstLoaded;
  DateTime? firstRecorded;

  for (final transaction in transactions) {
    if (transaction.kind == TransactionKind.adjustment) continue;
    if (firstLoaded == null || transaction.date.isBefore(firstLoaded)) {
      firstLoaded = transaction.date;
    }
    final month = DateTime(transaction.date.year, transaction.date.month);
    if (!month.isBefore(currentMonth)) continue;
    final effects = TransactionWriter.balanceDeltas(
      transaction,
    ).entries.where((entry) => accountIds.contains(entry.key.accountId));
    if (effects.isEmpty) continue;

    if (firstRecorded == null || transaction.date.isBefore(firstRecorded)) {
      firstRecorded = transaction.date;
    }
    if (month.isBefore(cutoff)) continue;
    final change = effects.fold(0, (sum, entry) => sum + entry.value);
    monthly.update(month, (total) => total + change, ifAbsent: () => change);
  }
  if (firstRecorded == null) return const [];

  // The first tracked month may be partial. A paged window may also end
  // mid-month, even when an older balance correction was loaded separately.
  final coverage =
      hasMoreTransactions &&
          firstLoaded != null &&
          firstLoaded.isAfter(firstRecorded)
      ? firstLoaded
      : firstRecorded;
  final firstComplete = DateTime(coverage.year, coverage.month + 1);
  final start = firstComplete.isAfter(cutoff) ? firstComplete : cutoff;
  final changes = [
    for (
      var month = start;
      month.isBefore(currentMonth);
      month = DateTime(month.year, month.month + 1)
    )
      monthly[month] ?? 0,
  ]..sort();
  if (changes.length < _minimumHistoryMonths) return const [];
  final middle = changes.length ~/ 2;
  final trend = changes.length.isOdd
      ? changes[middle].toDouble()
      : (changes[middle - 1] + changes[middle]) / 2;

  return [
    for (var i = 1; i <= _projectionPointCount; i++)
      (
        month: DateTime(
          currentMonth.year,
          currentMonth.month + i * netWorthProjectionStepMonths,
        ),
        amountMinor:
            currentMinor + (trend * i * netWorthProjectionStepMonths).round(),
      ),
  ];
}
