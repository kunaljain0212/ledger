/// Domain models for Release 2 shared expenses (PRD §21).
///
/// Unlike the personal ledger (owned under `users/{uid}/…`), these live in
/// top-level collections readable/writable by every participant, scoped in
/// Security Rules by `memberUids`. There is no server; clients write directly
/// and balances are derived (see `balance_math.dart`) — no cache, no reconciler.
library;

import '../models/ledger_transaction.dart';
import 'split_math.dart';

enum ConnectionState { active, removed }

enum InvitationStatus { pending, accepted, declined }

/// Per-participant share state. `disputed` shares are excluded from settleable
/// balance, analytics, and net worth until the participant withdraws (CONSENT).
enum ShareState { confirmed, disputed }

enum SharedExpenseState { confirmed, cancelled }

enum SettlementState { pending, confirmed, rejected }

/// Where a settlement's cash moved for one side. `outside` records no account
/// entry (SETTLE-007).
enum SettlementMethod {
  account,
  cash,
  outside;

  String get label => switch (this) {
        SettlementMethod.account => 'Bank account',
        SettlementMethod.cash => 'Cash',
        SettlementMethod.outside => 'Outside tracked accounts',
      };
}

/// Deterministic connection id: the two uids sorted and joined, so both sides
/// derive the same document id without coordination.
String connectionIdFor(String a, String b) {
  final pair = [a, b]..sort();
  return '${pair[0]}_${pair[1]}';
}

class Invitation {
  const Invitation({
    required this.id,
    required this.fromUid,
    required this.fromName,
    required this.fromEmail,
    required this.toEmailLower,
    required this.status,
    this.createdAt,
  });

  final String id;
  final String fromUid;
  final String fromName;
  final String fromEmail;
  final String toEmailLower;
  final InvitationStatus status;
  final DateTime? createdAt;

  Map<String, dynamic> toMap() => {
        'fromUid': fromUid,
        'fromName': fromName,
        'fromEmail': fromEmail,
        'toEmailLower': toEmailLower,
        'status': status.name,
      };

  factory Invitation.fromMap(String id, Map<String, dynamic> m) => Invitation(
        id: id,
        fromUid: m['fromUid'] as String,
        fromName: (m['fromName'] as String?) ?? '',
        fromEmail: (m['fromEmail'] as String?) ?? '',
        toEmailLower: (m['toEmailLower'] as String?) ?? '',
        status: InvitationStatus.values.byName(m['status'] as String? ?? 'pending'),
        createdAt: _ts(m['createdAt']),
      );
}

/// A reciprocal friendship. `profiles` denormalises each side's name+email at
/// accept time so neither client needs to read the other's user doc.
class Connection {
  const Connection({
    required this.id,
    required this.memberUids,
    required this.profiles,
    required this.state,
    this.createdAt,
  });

  final String id;
  final List<String> memberUids;
  final Map<String, ({String name, String email})> profiles;
  final ConnectionState state;
  final DateTime? createdAt;

  String otherUid(String myUid) =>
      memberUids.firstWhere((u) => u != myUid, orElse: () => myUid);

  ({String name, String email})? profileOf(String uid) => profiles[uid];

  String displayName(String uid) {
    final p = profiles[uid];
    return (p == null || p.name.isEmpty) ? (p?.email ?? 'Friend') : p.name;
  }

  Map<String, dynamic> toMap() => {
        'memberUids': memberUids,
        'profiles': {
          for (final e in profiles.entries)
            e.key: {'name': e.value.name, 'email': e.value.email},
        },
        'state': state.name,
      };

  factory Connection.fromMap(String id, Map<String, dynamic> m) => Connection(
        id: id,
        memberUids: (m['memberUids'] as List).cast<String>(),
        profiles: {
          for (final e in ((m['profiles'] as Map?) ?? {}).entries)
            e.key as String: (
              name: ((e.value as Map)['name'] as String?) ?? '',
              email: ((e.value as Map)['email'] as String?) ?? '',
            ),
        },
        state: ConnectionState.values.byName(m['state'] as String? ?? 'active'),
        createdAt: _ts(m['createdAt']),
      );
}

class ParticipantShare {
  const ParticipantShare({
    required this.uid,
    required this.amountMinor,
    this.weight = 1,
    this.state = ShareState.confirmed,
    this.disputeNote,
  });

  final String uid;
  final int amountMinor;
  final int weight;
  final ShareState state;
  final String? disputeNote;

  bool get isConfirmed => state == ShareState.confirmed;

  ParticipantShare copyWith({ShareState? state, String? disputeNote}) =>
      ParticipantShare(
        uid: uid,
        amountMinor: amountMinor,
        weight: weight,
        state: state ?? this.state,
        disputeNote: disputeNote ?? this.disputeNote,
      );

  Map<String, dynamic> toMap() => {
        'uid': uid,
        'amountMinor': amountMinor,
        'weight': weight,
        'state': state.name,
        if (disputeNote != null) 'disputeNote': disputeNote,
      };

  factory ParticipantShare.fromMap(Map<String, dynamic> m) => ParticipantShare(
        uid: m['uid'] as String,
        amountMinor: (m['amountMinor'] as num).toInt(),
        weight: (m['weight'] as num?)?.toInt() ?? 1,
        state: ShareState.values.byName(m['state'] as String? ?? 'confirmed'),
        disputeNote: m['disputeNote'] as String?,
      );
}

class SharedExpense {
  const SharedExpense({
    required this.id,
    required this.connectionId,
    required this.memberUids,
    required this.creatorId,
    required this.title,
    required this.currency,
    required this.totalMinor,
    required this.date,
    required this.splitMethod,
    required this.shares,
    this.state = SharedExpenseState.confirmed,
    this.payerAccountLabel,
    this.tagId,
    this.createdAt,
  });

  final String id;
  final String connectionId;
  final List<String> memberUids;

  /// Creator == payer in R2. Stored explicitly so multiple payers unlock later.
  final String creatorId;
  final String title;
  final String currency;
  final int totalMinor;
  final DateTime date;
  final SplitMethod splitMethod;
  final List<ParticipantShare> shares;
  final SharedExpenseState state;

  /// Payer-private display label; never exposed to other participants' UI.
  final String? payerAccountLabel;

  /// The creator's tag, shared as a default category for every participant's
  /// own share (PRD rule 10 — a suggestion, not yet privately editable).
  final String? tagId;
  final DateTime? createdAt;

  bool get isActive => state == SharedExpenseState.confirmed;

  ParticipantShare? shareFor(String uid) {
    for (final s in shares) {
      if (s.uid == uid) return s;
    }
    return null;
  }

  int payerShareMinor() => shareFor(creatorId)?.amountMinor ?? 0;

  Map<String, dynamic> toMap() => {
        'connectionId': connectionId,
        'memberUids': memberUids,
        'creatorId': creatorId,
        'title': title,
        'currency': currency,
        'totalMinor': totalMinor,
        'date': date.toIso8601String(),
        'splitMethod': splitMethod.name,
        'shares': [for (final s in shares) s.toMap()],
        'state': state.name,
        if (payerAccountLabel != null) 'payerAccountLabel': payerAccountLabel,
        if (tagId != null) 'tagId': tagId,
      };

  factory SharedExpense.fromMap(String id, Map<String, dynamic> m) =>
      SharedExpense(
        id: id,
        connectionId: m['connectionId'] as String,
        memberUids: (m['memberUids'] as List).cast<String>(),
        creatorId: m['creatorId'] as String,
        title: (m['title'] as String?) ?? '',
        currency: (m['currency'] as String?) ?? 'INR',
        totalMinor: (m['totalMinor'] as num).toInt(),
        date: DateTime.parse(m['date'] as String),
        splitMethod:
            SplitMethod.values.byName(m['splitMethod'] as String? ?? 'equal'),
        shares: [
          for (final s in (m['shares'] as List? ?? []))
            ParticipantShare.fromMap((s as Map).cast<String, dynamic>()),
        ],
        state: SharedExpenseState.values
            .byName(m['state'] as String? ?? 'confirmed'),
        payerAccountLabel: m['payerAccountLabel'] as String?,
        tagId: m['tagId'] as String?,
        createdAt: _ts(m['createdAt']),
      );
}

class Settlement {
  const Settlement({
    required this.id,
    required this.connectionId,
    required this.memberUids,
    required this.fromUid,
    required this.toUid,
    required this.initiatorUid,
    required this.amountMinor,
    required this.currency,
    required this.method,
    required this.state,
    this.note,
    this.fromAccount,
    this.toAccount,
    this.createdAt,
  });

  final String id;
  final String connectionId;
  final List<String> memberUids;

  /// Debtor paying (fromUid) → creditor receiving (toUid).
  final String fromUid;
  final String toUid;

  /// Whoever recorded it. The *other* party is the one who confirms (SETTLE-002).
  final String initiatorUid;

  String counterpartyOf() => memberUids.firstWhere((u) => u != initiatorUid,
      orElse: () => initiatorUid);
  final int amountMinor;
  final String currency;
  final SettlementMethod method;
  final SettlementState state;
  final String? note;

  /// Each side's chosen account (null for cash/outside or not yet chosen).
  /// Stored so each user can write *their own* ledger entry when they observe
  /// the settlement confirmed — no cross-user ledger writes.
  final AccountRef? fromAccount;
  final AccountRef? toAccount;
  final DateTime? createdAt;

  bool get isConfirmed => state == SettlementState.confirmed;
  bool get isPending => state == SettlementState.pending;

  Map<String, dynamic> toMap() => {
        'connectionId': connectionId,
        'memberUids': memberUids,
        'fromUid': fromUid,
        'toUid': toUid,
        'initiatorUid': initiatorUid,
        'amountMinor': amountMinor,
        'currency': currency,
        'method': method.name,
        'state': state.name,
        if (note != null) 'note': note,
        if (fromAccount != null) 'fromAccount': fromAccount!.toMap(),
        if (toAccount != null) 'toAccount': toAccount!.toMap(),
      };

  Settlement copyWith({
    SettlementState? state,
    AccountRef? fromAccount,
    AccountRef? toAccount,
  }) =>
      Settlement(
        id: id,
        connectionId: connectionId,
        memberUids: memberUids,
        fromUid: fromUid,
        toUid: toUid,
        initiatorUid: initiatorUid,
        amountMinor: amountMinor,
        currency: currency,
        method: method,
        state: state ?? this.state,
        note: note,
        fromAccount: fromAccount ?? this.fromAccount,
        toAccount: toAccount ?? this.toAccount,
        createdAt: createdAt,
      );

  factory Settlement.fromMap(String id, Map<String, dynamic> m) => Settlement(
        id: id,
        connectionId: m['connectionId'] as String,
        memberUids: (m['memberUids'] as List).cast<String>(),
        fromUid: m['fromUid'] as String,
        toUid: m['toUid'] as String,
        initiatorUid: (m['initiatorUid'] as String?) ?? m['fromUid'] as String,
        amountMinor: (m['amountMinor'] as num).toInt(),
        currency: (m['currency'] as String?) ?? 'INR',
        method:
            SettlementMethod.values.byName(m['method'] as String? ?? 'outside'),
        state:
            SettlementState.values.byName(m['state'] as String? ?? 'pending'),
        note: m['note'] as String?,
        fromAccount: m['fromAccount'] == null
            ? null
            : AccountRef.fromMap((m['fromAccount'] as Map).cast<String, dynamic>()),
        toAccount: m['toAccount'] == null
            ? null
            : AccountRef.fromMap((m['toAccount'] as Map).cast<String, dynamic>()),
        createdAt: _ts(m['createdAt']),
      );
}

/// Firestore `Timestamp` (dynamic to avoid importing cloud_firestore here) or
/// ISO string → DateTime.
DateTime? _ts(Object? v) {
  if (v == null) return null;
  if (v is String) return DateTime.tryParse(v);
  try {
    return (v as dynamic).toDate() as DateTime; // Firestore Timestamp
  } catch (_) {
    return null;
  }
}
