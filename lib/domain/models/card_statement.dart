import 'package:flutter/foundation.dart';

import '../../core/money/money.dart';
import '../enums.dart';

/// A durable credit-card billing cycle. Unsettled cycles accept late entries;
/// payment allocations and settled statements are preserved.
@immutable
class CardStatement {
  CardStatement({
    required this.id,
    required this.cardAccountId,
    required this.periodStart,
    required this.periodEnd,
    required this.statementMinor,
    this.openingMinor = 0,
    this.paidMinor = 0,
    this.dueDate,
    this.generatedAt,
    this.transactionIds = const [],
    this.markedPaid = false,
    String? currency,
    this.schemaVersion = 1,
  }) : currency = currency ?? Money.ledgerCurrency;

  final String id;
  final String cardAccountId;
  final DateTime periodStart;
  final DateTime periodEnd;
  final int statementMinor;

  /// Balance the card already carried at setup, folded into this first
  /// statement. Already included in [statementMinor]; shown as a separate line
  /// so the total reconciles with the listed transactions. 0 on later cycles.
  final int openingMinor;
  final int paidMinor;
  final DateTime? dueDate;
  final DateTime? generatedAt;
  final List<String> transactionIds;
  final bool markedPaid;
  final String currency;
  final int schemaVersion;

  Money get statement => Money(statementMinor, currency: currency);
  Money get opening => Money(openingMinor, currency: currency);
  Money get paid => Money(paidMinor, currency: currency);
  Money get remaining => Money(statementMinor - paidMinor, currency: currency);

  /// A zero/credit cycle with no payment may still receive forgotten charges.
  /// Actual full payment or an explicit "mark paid" closes reconciliation.
  bool get acceptsLateTransactions =>
      !markedPaid && (paidMinor == 0 || paidMinor < statementMinor);

  /// Derived status: overdue depends on the due date (never stored). A missing
  /// due date never becomes overdue.
  StatementStatus status({DateTime? now}) {
    if (markedPaid || remaining.minorUnits <= 0) return StatementStatus.paid;
    final due = dueDate;
    if (due != null && (now ?? DateTime.now()).isAfter(due)) {
      return StatementStatus.overdue;
    }
    return paidMinor > 0 ? StatementStatus.partiallyPaid : StatementStatus.due;
  }

  Map<String, dynamic> toMap() => {
        'cardAccountId': cardAccountId,
        'periodStart': periodStart.toIso8601String(),
        'periodEnd': periodEnd.toIso8601String(),
        'statementMinor': statementMinor,
        'openingMinor': openingMinor,
        'paidMinor': paidMinor,
        'dueDate': dueDate?.toIso8601String(),
        'transactionIds': transactionIds,
        'markedPaid': markedPaid,
        'currency': currency,
        'schemaVersion': schemaVersion,
      };

  factory CardStatement.fromMap(String id, Map<String, dynamic> m) => CardStatement(
        id: id,
        cardAccountId: m['cardAccountId'] as String,
        periodStart: DateTime.parse(m['periodStart'] as String),
        periodEnd: DateTime.parse(m['periodEnd'] as String),
        statementMinor: (m['statementMinor'] as num).toInt(),
        openingMinor: (m['openingMinor'] as num?)?.toInt() ?? 0,
        paidMinor: (m['paidMinor'] as num?)?.toInt() ?? 0,
        dueDate: m['dueDate'] == null ? null : DateTime.parse(m['dueDate'] as String),
        generatedAt: m['generatedAt'] is String
            ? DateTime.parse(m['generatedAt'] as String)
            : null,
        transactionIds: (m['transactionIds'] as List?)?.cast<String>() ?? const [],
        markedPaid: m['markedPaid'] as bool? ?? false,
        currency: (m['currency'] as String?) ?? 'INR',
        schemaVersion: (m['schemaVersion'] as num?)?.toInt() ?? 1,
      );
}
