/// Domain enumerations. Stored in Firestore as their `name` string and
/// validated in Security Rules against the allowed sets.
library;


enum AccountType {
  bank,
  cash,
  investment,
  creditCard,
  otherAsset,
  otherLiability;

  /// Liabilities reduce net worth; assets add to it.
  bool get isLiability =>
      this == AccountType.creditCard || this == AccountType.otherLiability;

  String get label => switch (this) {
        AccountType.bank => 'Bank',
        AccountType.cash => 'Cash',
        AccountType.investment => 'Investment',
        AccountType.creditCard => 'Credit card',
        AccountType.otherAsset => 'Other asset',
        AccountType.otherLiability => 'Other liability',
      };
}

/// The five ledger entry kinds. Each has its own glyph + label in the UI so
/// colour alone never distinguishes them.
enum TransactionKind {
  expense,
  income,
  transfer,
  refund,
  adjustment,

  /// A real-world payment that reduces a shared-expense balance. Transfer-class
  /// for statistics: never income, never expense (PRD INV-1 / SETTLE-001).
  settlement;

  /// Transfers, balance adjustments, and settlements are excluded from
  /// income/spending analytics.
  bool get countsInAnalytics =>
      this != TransactionKind.transfer &&
      this != TransactionKind.adjustment &&
      this != TransactionKind.settlement;

  String get label => switch (this) {
        TransactionKind.expense => 'Expense',
        TransactionKind.income => 'Income',
        TransactionKind.transfer => 'Transfer',
        TransactionKind.refund => 'Refund',
        TransactionKind.adjustment => 'Balance adjustment',
        TransactionKind.settlement => 'Settlement',
      };

  /// Glyph used in transaction row badges (matches the design's `kindStyle`).
  String get glyph => switch (this) {
        TransactionKind.expense => '−',
        TransactionKind.income => '+',
        TransactionKind.transfer => '⇄',
        TransactionKind.refund => '↩',
        TransactionKind.adjustment => '=',
        TransactionKind.settlement => '↔',
      };
}

enum StatementStatus {
  due,
  partiallyPaid,
  paid,
  overdue;

  String get label => switch (this) {
        StatementStatus.due => 'Due',
        StatementStatus.partiallyPaid => 'Partially paid',
        StatementStatus.paid => 'Paid',
        StatementStatus.overdue => 'Overdue',
      };
}

enum RecurringState { enabled, paused, ended, attention }

enum RecurringInterval { daily, weekly, monthly, yearly, custom }

/// How a recurring rule creates entries.
enum RecurringMode { automatic, reviewBeforeAdding }

enum RecurrenceReviewState { auto, review, blocked }

/// Provenance of a transaction, for auditing and idempotency.
enum CreationSource { manual, recurring, import, system }

/// Sync state surfaced to the user for a write (offline-first).
enum SyncState { savedLocally, syncing, synced, failed }
