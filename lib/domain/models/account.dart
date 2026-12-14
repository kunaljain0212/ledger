import 'package:flutter/foundation.dart';

import '../../core/money/money.dart';
import '../enums.dart';

/// Credit-card specific fields, present only when [Account.type] is
/// [AccountType.creditCard].
@immutable
class CreditCardInfo {
  const CreditCardInfo({
    required this.limitMinor,
    this.statementDay,
    this.dueDay,
    this.last4,
    this.nickname,
  });

  /// Credit limit in minor units.
  final int limitMinor;

  /// Day of month the statement is generated (1–31).
  final int? statementDay;

  /// Day of month payment is due.
  final int? dueDay;
  final String? last4;
  final String? nickname;

  Money limit(String currency) => Money(limitMinor, currency: currency);

  Map<String, dynamic> toMap() => {
        'limitMinor': limitMinor,
        if (statementDay != null) 'statementDay': statementDay,
        if (dueDay != null) 'dueDay': dueDay,
        if (last4 != null) 'last4': last4,
        if (nickname != null) 'nickname': nickname,
      };

  factory CreditCardInfo.fromMap(Map<String, dynamic> m) => CreditCardInfo(
        limitMinor: (m['limitMinor'] as num).toInt(),
        statementDay: (m['statementDay'] as num?)?.toInt(),
        dueDay: (m['dueDay'] as num?)?.toInt(),
        last4: m['last4'] as String?,
        nickname: m['nickname'] as String?,
      );
}

/// A top-level place where money or debt is held. Its balance is always
/// **derived** from its sub-accounts; it is never edited directly.
@immutable
class Account {
  Account({
    required this.id,
    required this.name,
    required this.type,
    this.institution,
    String? currency,
    this.icon,
    this.colorTone = const [0xFFEDECE6, 0xFF4C4F47],
    this.notes,
    this.sortOrder = 0,
    this.pinned = false,
    this.includeInNetWorth = true,
    this.archived = false,
    this.card,
    this.schemaVersion = 1,
  }) : currency = currency ?? Money.ledgerCurrency;

  final String id;
  final String name;
  final AccountType type;
  final String? institution;
  final String currency;
  final String? icon;

  /// `[backgroundColor, foregroundColor]` ARGB ints for the account badge.
  final List<int> colorTone;
  final String? notes;
  final int sortOrder;
  final bool pinned;
  final bool includeInNetWorth;
  final bool archived;

  /// Present only for credit-card accounts.
  final CreditCardInfo? card;
  final int schemaVersion;

  bool get isCard => type == AccountType.creditCard;
  bool get isLiability => type.isLiability;

  String get initial => name.isEmpty ? '?' : name[0].toUpperCase();

  Map<String, dynamic> toMap() => {
        'name': name,
        'type': type.name,
        'institution': institution,
        'currency': currency,
        'icon': icon,
        'colorTone': colorTone,
        'notes': notes,
        'sortOrder': sortOrder,
        'pinned': pinned,
        'includeInNetWorth': includeInNetWorth,
        'archived': archived,
        'card': card?.toMap(),
        'schemaVersion': schemaVersion,
      };

  factory Account.fromMap(String id, Map<String, dynamic> m) => Account(
        id: id,
        name: m['name'] as String,
        type: AccountType.values.byName(m['type'] as String),
        institution: m['institution'] as String?,
        currency: (m['currency'] as String?) ?? 'INR',
        icon: m['icon'] as String?,
        colorTone: (m['colorTone'] as List?)?.cast<int>() ??
            const [0xFFEDECE6, 0xFF4C4F47],
        notes: m['notes'] as String?,
        sortOrder: (m['sortOrder'] as num?)?.toInt() ?? 0,
        pinned: m['pinned'] as bool? ?? false,
        includeInNetWorth: m['includeInNetWorth'] as bool? ?? true,
        archived: m['archived'] as bool? ?? false,
        card: m['card'] == null
            ? null
            : CreditCardInfo.fromMap((m['card'] as Map).cast<String, dynamic>()),
        schemaVersion: (m['schemaVersion'] as num?)?.toInt() ?? 1,
      );
}

/// A subdivision of an [Account] that actually holds a balance (Savings, FD,
/// Stocks, …). Balances live here; the parent account total is their sum.
@immutable
class SubAccount {
  SubAccount({
    required this.id,
    required this.accountId,
    required this.name,
    this.classification,
    String? currency,
    this.openingBalanceMinor = 0,
    this.currentBalanceMinor = 0,
    this.sortOrder = 0,
    this.archived = false,
    this.metaLine,
    this.schemaVersion = 1,
  }) : currency = currency ?? Money.ledgerCurrency;

  final String id;
  final String accountId;
  final String name;
  final String? classification;
  final String currency;
  final int openingBalanceMinor;

  /// Cached current balance (rebuildable from the ledger). See ADR-0002.
  final int currentBalanceMinor;
  final int sortOrder;
  final bool archived;

  /// Optional descriptive line ("Matures 12 Mar 2027 · updated 18 Jul").
  final String? metaLine;
  final int schemaVersion;

  Money get balance => Money(currentBalanceMinor, currency: currency);

  SubAccount copyWith({int? currentBalanceMinor, bool? archived}) => SubAccount(
        id: id,
        accountId: accountId,
        name: name,
        classification: classification,
        currency: currency,
        openingBalanceMinor: openingBalanceMinor,
        currentBalanceMinor: currentBalanceMinor ?? this.currentBalanceMinor,
        sortOrder: sortOrder,
        archived: archived ?? this.archived,
        metaLine: metaLine,
        schemaVersion: schemaVersion,
      );

  Map<String, dynamic> toMap() => {
        'accountId': accountId,
        'name': name,
        'classification': classification,
        'currency': currency,
        'openingBalanceMinor': openingBalanceMinor,
        'currentBalanceMinor': currentBalanceMinor,
        'sortOrder': sortOrder,
        'archived': archived,
        'metaLine': metaLine,
        'schemaVersion': schemaVersion,
      };

  factory SubAccount.fromMap(String id, Map<String, dynamic> m) => SubAccount(
        id: id,
        accountId: m['accountId'] as String,
        name: m['name'] as String,
        classification: m['classification'] as String?,
        currency: (m['currency'] as String?) ?? 'INR',
        openingBalanceMinor: (m['openingBalanceMinor'] as num?)?.toInt() ?? 0,
        currentBalanceMinor: (m['currentBalanceMinor'] as num?)?.toInt() ?? 0,
        sortOrder: (m['sortOrder'] as num?)?.toInt() ?? 0,
        archived: m['archived'] as bool? ?? false,
        metaLine: m['metaLine'] as String?,
        schemaVersion: (m['schemaVersion'] as num?)?.toInt() ?? 1,
      );
}
