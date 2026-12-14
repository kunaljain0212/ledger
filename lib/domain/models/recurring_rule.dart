import 'package:flutter/foundation.dart';

import '../../core/money/money.dart';
import '../enums.dart';
import '../shared/split_math.dart';
import 'ledger_transaction.dart';

/// A template that generates real transactions on a schedule. Generation itself
/// runs in a Cloud Function (idempotent, month-end aware); this model is the
/// rule the app reads and edits.
@immutable
class RecurringRule {
  RecurringRule({
    required this.id,
    required this.kind,
    required this.title,
    required this.amountMinor,
    String? currency,
    this.tagId,
    this.source,
    this.destination,
    this.interval = RecurringInterval.monthly,
    this.anchorDay = 1,
    required this.nextOccurrence,
    this.lastGeneratedAt,
    this.endDate,
    this.mode = RecurringMode.automatic,
    this.state = RecurringState.enabled,
    this.reviewState = RecurrenceReviewState.auto,
    this.routeLabel = '',
    this.note,
    this.connectionId,
    this.splitMethod,
    this.splitParticipants = const [],
    this.schemaVersion = 1,
  }) : currency = currency ?? Money.ledgerCurrency;

  final String id;
  final TransactionKind kind;
  final String title;
  final int amountMinor;
  final String currency;
  final String? tagId;
  final AccountRef? source;
  final AccountRef? destination;
  final RecurringInterval interval;

  /// Day-of-month the rule fires (1–31); month-end falls back to last valid day.
  final int anchorDay;
  final DateTime nextOccurrence;
  final DateTime? lastGeneratedAt;
  final DateTime? endDate;
  final RecurringMode mode;
  final RecurringState state;

  /// Derived UI state: auto / review / blocked (attention needed).
  final RecurrenceReviewState reviewState;

  /// Denormalised "HDFC Savings → expense" style route line for display.
  final String routeLabel;
  final String? note;

  /// When set, this rule generates a *shared expense* with a friend each
  /// occurrence instead of a plain personal transaction. The [connectionId] is
  /// the friendship's deterministic id; [source] is the payer account (always
  /// the rule owner). Shared rules are always `expense` kind + `automatic` mode.
  final String? connectionId;
  final SplitMethod? splitMethod;
  final List<SplitParticipant> splitParticipants;
  final int schemaVersion;

  bool get isShared => connectionId != null;

  Money get amount => Money(amountMinor, currency: currency);

  Map<String, dynamic> toMap() => {
        'kind': kind.name,
        'title': title,
        'amountMinor': amountMinor,
        'currency': currency,
        'tagId': tagId,
        'source': source?.toMap(),
        'destination': destination?.toMap(),
        'interval': interval.name,
        'anchorDay': anchorDay,
        'nextOccurrence': nextOccurrence.toIso8601String(),
        'lastGeneratedAt': lastGeneratedAt?.toIso8601String(),
        'endDate': endDate?.toIso8601String(),
        'mode': mode.name,
        'state': state.name,
        'reviewState': reviewState.name,
        'routeLabel': routeLabel,
        'note': note,
        'connectionId': connectionId,
        'splitMethod': splitMethod?.name,
        'splitParticipants': [for (final p in splitParticipants) p.toMap()],
        'schemaVersion': schemaVersion,
      };

  factory RecurringRule.fromMap(String id, Map<String, dynamic> m) => RecurringRule(
        id: id,
        kind: TransactionKind.values.byName(m['kind'] as String),
        title: m['title'] as String,
        amountMinor: (m['amountMinor'] as num).toInt(),
        currency: (m['currency'] as String?) ?? 'INR',
        tagId: m['tagId'] as String?,
        source: m['source'] == null
            ? null
            : AccountRef.fromMap((m['source'] as Map).cast<String, dynamic>()),
        destination: m['destination'] == null
            ? null
            : AccountRef.fromMap((m['destination'] as Map).cast<String, dynamic>()),
        interval: RecurringInterval.values
            .byName((m['interval'] as String?) ?? 'monthly'),
        anchorDay: (m['anchorDay'] as num?)?.toInt() ?? 1,
        nextOccurrence: DateTime.parse(m['nextOccurrence'] as String),
        lastGeneratedAt: m['lastGeneratedAt'] == null
            ? null
            : DateTime.parse(m['lastGeneratedAt'] as String),
        endDate: m['endDate'] == null ? null : DateTime.parse(m['endDate'] as String),
        mode: RecurringMode.values.byName((m['mode'] as String?) ?? 'automatic'),
        state: RecurringState.values.byName((m['state'] as String?) ?? 'enabled'),
        reviewState: RecurrenceReviewState.values
            .byName((m['reviewState'] as String?) ?? 'auto'),
        routeLabel: (m['routeLabel'] as String?) ?? '',
        note: m['note'] as String?,
        connectionId: m['connectionId'] as String?,
        splitMethod: m['splitMethod'] == null
            ? null
            : SplitMethod.values.byName(m['splitMethod'] as String),
        splitParticipants: [
          for (final p in (m['splitParticipants'] as List? ?? []))
            SplitParticipant.fromMap((p as Map).cast<String, dynamic>()),
        ],
        schemaVersion: (m['schemaVersion'] as num?)?.toInt() ?? 1,
      );
}
