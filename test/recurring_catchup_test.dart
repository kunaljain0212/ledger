import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/data/recurring_catchup.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/models/recurring_rule.dart';
import 'package:ledger/domain/recurrence.dart';

/// In-memory gateway that records what the service would write, so the planner
/// can be tested without Firestore.
class FakeCatchupGateway implements RecurringCatchupGateway {
  final List<LedgerTransaction> created = [];
  final Map<String, ({DateTime last, DateTime next})> watermarks = {};

  /// Pre-existing transaction ids (idempotency): seeded to simulate a prior run.
  final Set<String> existing = {};

  @override
  Future<bool> transactionExists(String id) async =>
      existing.contains(id) || created.any((t) => t.id == id);

  @override
  Future<void> createTransaction(LedgerTransaction txn) async {
    created.add(txn);
    existing.add(txn.id);
  }

  @override
  Future<void> markRuleGenerated(String ruleId,
      {required DateTime lastGeneratedAt, required DateTime nextOccurrence}) async {
    watermarks[ruleId] = (last: lastGeneratedAt, next: nextOccurrence);
  }
}

AccountRef _ref(String sub) => AccountRef(accountId: 'acc', subAccountId: sub);

RecurringRule _rule({
  String id = 'r',
  TransactionKind kind = TransactionKind.expense,
  RecurringInterval interval = RecurringInterval.monthly,
  int anchorDay = 1,
  required DateTime nextOccurrence,
  DateTime? lastGeneratedAt,
  DateTime? endDate,
  RecurringMode mode = RecurringMode.automatic,
  RecurringState state = RecurringState.enabled,
  AccountRef? source,
  AccountRef? destination,
}) =>
    RecurringRule(
      id: id,
      kind: kind,
      title: 'Rule $id',
      amountMinor: 100000,
      interval: interval,
      anchorDay: anchorDay,
      nextOccurrence: nextOccurrence,
      lastGeneratedAt: lastGeneratedAt,
      endDate: endDate,
      mode: mode,
      state: state,
      source: source ?? _ref('sav'),
      destination: destination,
    );

void main() {
  final today = DateTime(2026, 7, 27);
  const liveSubs = {'sav', 'fd', 'mf'};

  group('plannedOccurrences', () {
    test('seeds from nextOccurrence when never generated', () {
      final rule = _rule(nextOccurrence: DateTime(2026, 5, 1), anchorDay: 1);
      final due = plannedOccurrences(rule, today);
      expect(due.map(isoDate).toList(),
          ['2026-05-01', '2026-06-01', '2026-07-01']);
    });

    test('resumes strictly after lastGeneratedAt when present', () {
      final rule = _rule(
        nextOccurrence: DateTime(2026, 5, 1),
        lastGeneratedAt: DateTime(2026, 5, 1),
        anchorDay: 1,
      );
      final due = plannedOccurrences(rule, today);
      expect(due.map(isoDate).toList(), ['2026-06-01', '2026-07-01']);
    });

    test('empty when the next occurrence is still in the future', () {
      final rule = _rule(nextOccurrence: DateTime(2026, 8, 1));
      expect(plannedOccurrences(rule, today), isEmpty);
    });

    test('stops at endDate', () {
      final rule = _rule(
        nextOccurrence: DateTime(2026, 5, 1),
        endDate: DateTime(2026, 6, 15),
        anchorDay: 1,
      );
      expect(plannedOccurrences(rule, today).map(isoDate).toList(),
          ['2026-05-01', '2026-06-01']);
    });

    test('custom intervals plan nothing (no computable schedule)', () {
      final rule = _rule(
        interval: RecurringInterval.custom,
        nextOccurrence: DateTime(2026, 5, 1),
        anchorDay: 1,
      );
      expect(plannedOccurrences(rule, today), isEmpty);
    });
  });

  group('RecurringCatchupService.run', () {
    test('creates the correct occurrences and advances the watermark', () async {
      final gw = FakeCatchupGateway();
      final rule = _rule(id: 'rent', nextOccurrence: DateTime(2026, 5, 1));
      final report = await RecurringCatchupService(gw)
          .run(rules: [rule], liveSubAccountIds: liveSubs, today: today);

      expect(report.created, 3);
      expect(gw.created.map((t) => t.id).toList(), [
        't_rent_2026-05-01',
        't_rent_2026-06-01',
        't_rent_2026-07-01',
      ]);
      // Generated transactions carry provenance.
      expect(gw.created.every((t) => t.creationSource == CreationSource.recurring),
          isTrue);
      expect(gw.created.every((t) => t.recurringRuleId == 'rent'), isTrue);
      // Watermark advanced to last due + its next occurrence.
      expect(isoDate(gw.watermarks['rent']!.last), '2026-07-01');
      expect(isoDate(gw.watermarks['rent']!.next), '2026-08-01');
    });

    test('is idempotent on re-run (nothing duplicated)', () async {
      final gw = FakeCatchupGateway();
      final rule = _rule(id: 'rent', nextOccurrence: DateTime(2026, 5, 1));
      final svc = RecurringCatchupService(gw);

      await svc.run(rules: [rule], liveSubAccountIds: liveSubs, today: today);
      final before = gw.created.length;
      // Second launch: same rule, but ids already exist → no new writes.
      final second =
          await svc.run(rules: [rule], liveSubAccountIds: liveSubs, today: today);

      expect(gw.created.length, before);
      expect(second.created, 0);
    });

    test('skips review-before-adding rules', () async {
      final gw = FakeCatchupGateway();
      final rule = _rule(
        id: 'sip',
        mode: RecurringMode.reviewBeforeAdding,
        nextOccurrence: DateTime(2026, 5, 1),
      );
      final report = await RecurringCatchupService(gw)
          .run(rules: [rule], liveSubAccountIds: liveSubs, today: today);

      expect(gw.created, isEmpty);
      expect(report.results.single.skipped, SkipReason.reviewRequired);
    });

    test('skips paused / ended / attention rules', () async {
      final gw = FakeCatchupGateway();
      final rules = [
        _rule(id: 'p', state: RecurringState.paused, nextOccurrence: DateTime(2026, 5, 1)),
        _rule(id: 'e', state: RecurringState.ended, nextOccurrence: DateTime(2026, 5, 1)),
        _rule(id: 'a', state: RecurringState.attention, nextOccurrence: DateTime(2026, 5, 1)),
      ];
      final report = await RecurringCatchupService(gw)
          .run(rules: rules, liveSubAccountIds: liveSubs, today: today);

      expect(gw.created, isEmpty);
      expect(report.results.every((r) => r.skipped == SkipReason.notEnabled),
          isTrue);
    });

    test('skips rules whose source/destination account is gone', () async {
      final gw = FakeCatchupGateway();
      final rule = _rule(
        id: 'maid',
        source: _ref('archived_sub'), // not in liveSubs
        nextOccurrence: DateTime(2026, 5, 1),
      );
      final report = await RecurringCatchupService(gw)
          .run(rules: [rule], liveSubAccountIds: liveSubs, today: today);

      expect(gw.created, isEmpty);
      expect(report.results.single.skipped, SkipReason.blockedAccount);
      expect(report.blockedRuleIds, ['maid']);
    });

    test('picks up where a prior partial run left off (advances only after last)',
        () async {
      final gw = FakeCatchupGateway();
      // Simulate May already generated on a previous device session.
      gw.existing.add('t_rent_2026-05-01');
      final rule = _rule(id: 'rent', nextOccurrence: DateTime(2026, 5, 1));
      final report = await RecurringCatchupService(gw)
          .run(rules: [rule], liveSubAccountIds: liveSubs, today: today);

      // Only June + July newly created; May skipped as already present.
      expect(gw.created.map((t) => t.id).toList(),
          ['t_rent_2026-06-01', 't_rent_2026-07-01']);
      expect(report.created, 2);
      expect(isoDate(gw.watermarks['rent']!.last), '2026-07-01');
    });

    test('never auto-generates custom-interval rules', () async {
      final gw = FakeCatchupGateway();
      final rule = _rule(
        id: 'cust',
        interval: RecurringInterval.custom,
        nextOccurrence: DateTime(2026, 5, 1),
      );
      final report = await RecurringCatchupService(gw)
          .run(rules: [rule], liveSubAccountIds: liveSubs, today: today);

      expect(gw.created, isEmpty);
      expect(gw.watermarks, isEmpty);
      expect(report.results.single.skipped, SkipReason.nothingDue);
    });

    test('a transfer needs both sub-accounts live', () async {
      final gw = FakeCatchupGateway();
      final ok = _rule(
        id: 'sip_ok',
        kind: TransactionKind.transfer,
        nextOccurrence: DateTime(2026, 7, 1),
        source: _ref('sav'),
        destination: _ref('mf'),
      );
      final broken = _rule(
        id: 'sip_bad',
        kind: TransactionKind.transfer,
        nextOccurrence: DateTime(2026, 7, 1),
        source: _ref('sav'),
        destination: _ref('gone'),
      );
      final report = await RecurringCatchupService(gw).run(
          rules: [ok, broken], liveSubAccountIds: liveSubs, today: today);

      expect(gw.created.map((t) => t.id).toList(), ['t_sip_ok_2026-07-01']);
      expect(
        report.results.firstWhere((r) => r.ruleId == 'sip_bad').skipped,
        SkipReason.blockedAccount,
      );
    });
  });

  group('reviewQueue', () {
    test('surfaces the oldest pending occurrence of each review rule', () {
      final rule = _rule(
        id: 'sip',
        mode: RecurringMode.reviewBeforeAdding,
        nextOccurrence: DateTime(2026, 5, 1),
      );
      final q = reviewQueue([rule], {}, today);
      expect(q.length, 1);
      expect(q.single.rule.id, 'sip');
      expect(isoDate(q.single.date), '2026-05-01'); // oldest first
      expect(q.single.transactionId, 't_sip_2026-05-01');
    });

    test('excludes automatic rules and future-only review rules', () {
      final auto = _rule(id: 'rent', nextOccurrence: DateTime(2026, 5, 1));
      final future = _rule(
        id: 'sip',
        mode: RecurringMode.reviewBeforeAdding,
        nextOccurrence: DateTime(2026, 8, 1),
      );
      expect(reviewQueue([auto, future], {}, today), isEmpty);
    });

    test('advances to the next occurrence once the oldest is handled', () {
      final rule = _rule(
        id: 'sip',
        mode: RecurringMode.reviewBeforeAdding,
        nextOccurrence: DateTime(2026, 5, 1),
      );
      // Simulate May approved → its transaction now exists.
      final q = reviewQueue([rule], {'t_sip_2026-05-01'}, today);
      expect(isoDate(q.single.date), '2026-06-01');
    });

    test('ignores paused/ended review rules', () {
      final rule = _rule(
        id: 'sip',
        mode: RecurringMode.reviewBeforeAdding,
        state: RecurringState.paused,
        nextOccurrence: DateTime(2026, 5, 1),
      );
      expect(reviewQueue([rule], {}, today), isEmpty);
    });
  });
}
