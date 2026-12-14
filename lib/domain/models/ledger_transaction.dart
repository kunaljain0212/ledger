import 'package:flutter/foundation.dart';

import '../../core/money/money.dart';
import '../enums.dart';

/// A reference to a specific sub-account (the level that holds balances).
@immutable
class AccountRef {
  const AccountRef({
    required this.accountId,
    required this.subAccountId,
    this.label,
  });

  final String accountId;
  final String subAccountId;

  /// Denormalised display label captured at write time, so history keeps its
  /// label even if the account is later renamed or archived.
  final String? label;

  Map<String, dynamic> toMap() => {
        'accountId': accountId,
        'subAccountId': subAccountId,
        'label': label,
      };

  factory AccountRef.fromMap(Map<String, dynamic> m) => AccountRef(
        accountId: m['accountId'] as String,
        subAccountId: m['subAccountId'] as String,
        label: m['label'] as String?,
      );

  // Value equality on the identity pair (label is denormalised display only) —
  // required because AccountRef is used as a map key when applying balance
  // deltas across a Firestore transaction.
  @override
  bool operator ==(Object other) =>
      other is AccountRef &&
      other.accountId == accountId &&
      other.subAccountId == subAccountId;

  @override
  int get hashCode => Object.hash(accountId, subAccountId);
}

/// A single ledger entry. Named `LedgerTransaction` to avoid colliding with
/// `cloud_firestore`'s `Transaction`.
///
/// Invariants (enforced in the ledger service + Security Rules, not just UI):
/// - expense requires [source]; income requires [destination];
///   transfer/refund-to-card require both.
/// - source and destination must differ (transfers between two sub-accounts of
///   the same account are allowed).
/// - amount effects are applied atomically and exactly once.
@immutable
class LedgerTransaction {
  LedgerTransaction({
    required this.id,
    required this.kind,
    required this.title,
    required this.amountMinor,
    required this.date,
    String? currency,
    this.description,
    this.timeZone,
    this.source,
    this.destination,
    this.tagId,
    this.recurringRuleId,
    this.statementId,
    this.sharedExpenseId,
    this.personalShareMinor,
    this.creationSource = CreationSource.manual,
    this.createdAt,
    this.updatedAt,
    this.deleted = false,
    this.schemaVersion = 1,
  }) : currency = currency ?? Money.ledgerCurrency;

  final String id;
  final TransactionKind kind;
  final String title;

  /// Always stored as a positive magnitude; [kind] determines direction.
  final int amountMinor;
  final String currency;

  /// User-selected effective date (local). Server timestamps are audit-only.
  final DateTime date;
  final String? description;
  final String? timeZone;

  final AccountRef? source;
  final AccountRef? destination;
  final String? tagId;
  final String? recurringRuleId;
  final String? statementId;

  /// Links this account entry to a shared expense (payer side) or a settlement.
  final String? sharedExpenseId;

  /// The creator/payer's own share of a shared expense. When set, analytics
  /// count this instead of [amountMinor] so the payer's spending reflects only
  /// their share, while the account still moved by the full amount (PRD §9.1).
  final int? personalShareMinor;

  final CreationSource creationSource;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final bool deleted;
  final int schemaVersion;

  Money get amount => Money(amountMinor, currency: currency);

  /// Signed amount as it appears in a flat activity list (expense negative).
  /// A settlement is one-sided (source XOR destination), so its sign follows
  /// the cash direction: incoming (creditor received) is positive, outgoing
  /// (debtor paid) is negative.
  Money get signedAmount {
    final positive = kind == TransactionKind.income ||
        kind == TransactionKind.refund ||
        (kind == TransactionKind.settlement && destination != null);
    return Money(positive ? amountMinor : -amountMinor, currency: currency);
  }

  bool get countsInAnalytics => kind.countsInAnalytics;

  /// Magnitude analytics should attribute to this entry: the payer's own share
  /// when this is a shared expense, otherwise the full amount.
  int get analyticsMinor => personalShareMinor ?? amountMinor;

  Map<String, dynamic> toMap() => {
        'kind': kind.name,
        'title': title,
        'amountMinor': amountMinor,
        'currency': currency,
        'date': date.toIso8601String(),
        'description': description,
        'timeZone': timeZone,
        'source': source?.toMap(),
        'destination': destination?.toMap(),
        'tagId': tagId,
        'recurringRuleId': recurringRuleId,
        'statementId': statementId,
        'sharedExpenseId': sharedExpenseId,
        'personalShareMinor': personalShareMinor,
        'creationSource': creationSource.name,
        'deleted': deleted,
        'schemaVersion': schemaVersion,
        // createdAt/updatedAt are set with server timestamps by the repository.
      };

  factory LedgerTransaction.fromMap(String id, Map<String, dynamic> m) =>
      LedgerTransaction(
        id: id,
        kind: TransactionKind.values.byName(m['kind'] as String),
        title: m['title'] as String,
        amountMinor: (m['amountMinor'] as num).toInt(),
        currency: (m['currency'] as String?) ?? 'INR',
        date: DateTime.parse(m['date'] as String),
        description: m['description'] as String?,
        timeZone: m['timeZone'] as String?,
        source: m['source'] == null
            ? null
            : AccountRef.fromMap((m['source'] as Map).cast<String, dynamic>()),
        destination: m['destination'] == null
            ? null
            : AccountRef.fromMap(
                (m['destination'] as Map).cast<String, dynamic>()),
        tagId: m['tagId'] as String?,
        recurringRuleId: m['recurringRuleId'] as String?,
        statementId: m['statementId'] as String?,
        sharedExpenseId: m['sharedExpenseId'] as String?,
        personalShareMinor: (m['personalShareMinor'] as num?)?.toInt(),
        creationSource: CreationSource.values
            .byName((m['creationSource'] as String?) ?? 'manual'),
        createdAt: _parseTimestamp(m['createdAt']),
        deleted: m['deleted'] as bool? ?? false,
        schemaVersion: (m['schemaVersion'] as num?)?.toInt() ?? 1,
      );

  /// Reads a stored timestamp without coupling the domain to `cloud_firestore`.
  /// Firestore delivers a `Timestamp` (duck-typed via `.toDate()`); other paths
  /// may hand back a `DateTime` or an ISO `String`.
  static DateTime? _parseTimestamp(Object? v) {
    if (v == null) return null;
    if (v is DateTime) return v;
    if (v is String) return DateTime.tryParse(v);
    try {
      return (v as dynamic).toDate() as DateTime?;
    } catch (_) {
      return null;
    }
  }
}
