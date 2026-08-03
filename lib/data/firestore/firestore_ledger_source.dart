import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../domain/enums.dart';
import '../../domain/models/account.dart';
import '../../domain/models/card_statement.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/models/recurring_rule.dart';
import '../../domain/models/tag.dart';
import '../ledger_data.dart';
import 'firestore_refs.dart';

/// Streams a user's Firestore collections and combines them into a single
/// [LedgerData] snapshot emitted on [dataStream]. Sub-accounts are read via a
/// collection-group query filtered to the user's account subtree.
///
/// Note: this loads the working set into memory for the synchronous read
/// surface used by the UI. Transactions are capped to a recent window
/// ([txnLimit]) to avoid unbounded reads; older history is paginated on demand
/// in the transactions feature (Phase 4+).
class FirestoreLedgerSource {
  FirestoreLedgerSource(FirebaseFirestore db, this.refs, {this.pageSize = 200})
      : _txnLimit = pageSize;
  final FirestoreRefs refs;

  /// How many more transactions each [loadMoreTransactions] call reveals; also
  /// the initial window size.
  final int pageSize;

  /// Current cap on the streamed transaction window. Grows by [pageSize] each
  /// time the feature asks for older rows.
  int _txnLimit;

  /// Whether the last transaction snapshot filled the window (more may exist).
  bool _txnHasMore = false;

  /// The live transaction listener, replaced when the window grows.
  StreamSubscription? _txnSub;

  final _controller = StreamController<LedgerData>.broadcast();
  final List<StreamSubscription> _subs = [];

  /// Per-account sub-account listeners, reconciled when the account set changes.
  final Map<String, StreamSubscription> _subAccountSubs = {};
  final Map<String, List<SubAccount>> _subsByAccount = {};

  List<Account> _accounts = const [];
  List<Tag> _tags = const [];
  List<LedgerTransaction> _txns = const [];
  List<RecurringRule> _rules = const [];
  List<CardStatement> _statements = const [];

  /// Raw `balanceAdjustments` correction records. These live in their own
  /// collection (no `transactions` doc), so without this they'd be invisible in
  /// the app. Surfaced as synthetic `adjustment` transactions in [_emit] — shown
  /// in the ledger + account adjustment-history, excluded from analytics.
  List<({String id, String subAccountId, String accountId, int diffMinor, DateTime date, DateTime? createdAt, String? note})>
      _adjustments = const [];

  /// Which top-level collections have delivered their first snapshot. `loaded`
  /// stays false until every collection (and every existing account's
  /// sub-accounts) has reported once, so downstream consumers — notably the
  /// recurring catch-up, which needs the full rules + sub-accounts set — never
  /// act on a partially-streamed snapshot. Collections arrive in a
  /// nondeterministic order, so a single-listener "first emit" is not enough.
  final Set<String> _seen = {};

  Stream<LedgerData> get dataStream => _controller.stream;

  /// True once the initial snapshot of every collection has arrived. Each
  /// existing account must also have reported its sub-accounts.
  bool get _initialLoadComplete {
    const flat = {'accounts', 'tags', 'txns', 'rules', 'statements', 'adjustments'};
    if (!flat.every(_seen.contains)) return false;
    for (final a in _accounts) {
      if (!_subsByAccount.containsKey(a.id)) return false;
    }
    return true;
  }

  void start() {
    _subs.add(refs.accounts.snapshots().listen((snap) {
      _accounts = snap.docs.map((d) => Account.fromMap(d.id, d.data())).toList();
      _seen.add('accounts');
      _reconcileSubAccountListeners();
      _emit();
    }, onError: _onError));

    _subs.add(refs.tags.snapshots().listen((snap) {
      _tags = snap.docs.map((d) => Tag.fromMap(d.id, d.data())).toList();
      _seen.add('tags');
      _emit();
    }, onError: _onError));

    _subscribeTransactions();

    _subs.add(refs.recurringRules.snapshots().listen((snap) {
      _rules =
          snap.docs.map((d) => RecurringRule.fromMap(d.id, d.data())).toList();
      _seen.add('rules');
      _emit();
    }, onError: _onError));

    _subs.add(refs.cardStatements.snapshots().listen((snap) {
      _statements =
          snap.docs.map((d) => CardStatement.fromMap(d.id, d.data())).toList();
      _seen.add('statements');
      _emit();
    }, onError: _onError));

    // Balance *corrections* only (the reconcile path also writes kind
    // 'transaction' rows here, but those already have a `transactions` doc — see
    // TransactionWriter.reconcile — so mapping them too would double-count).
    _subs.add(refs.balanceAdjustments
        .where('kind', isEqualTo: 'correction')
        .snapshots()
        .listen((snap) {
      _adjustments = [
        for (final d in snap.docs)
          (
            id: d.id,
            subAccountId: (d.data()['subAccountId'] as String?) ?? '',
            accountId: (d.data()['accountId'] as String?) ?? '',
            diffMinor: (d.data()['diffMinor'] as num?)?.toInt() ?? 0,
            date: DateTime.tryParse(
                    (d.data()['effectiveDate'] as String?) ?? '') ??
                DateTime.now(),
            createdAt: (d.data()['createdAt'] as Timestamp?)?.toDate(),
            note: d.data()['note'] as String?,
          ),
      ];
      _seen.add('adjustments');
      _emit();
    }, onError: _onError));
  }

  /// (Re)subscribes the transaction listener at the current [_txnLimit]. The old
  /// listener is cancelled first so only one window is live at a time.
  void _subscribeTransactions() {
    _txnSub?.cancel();
    _txnSub = refs.transactions
        .where('deleted', isEqualTo: false)
        .orderBy('date', descending: true)
        .limit(_txnLimit)
        .snapshots()
        .listen((snap) {
      _txns = snap.docs
          .map((d) => LedgerTransaction.fromMap(d.id, d.data()))
          .toList();
      // The window is full → older rows may remain. A short page means the end.
      _txnHasMore = snap.docs.length >= _txnLimit;
      _seen.add('txns');
      _emit();
    }, onError: _onError);
  }

  /// Reveals the next page of older transactions by growing the streamed window.
  /// A no-op once the end has been reached. The widened listener re-emits the
  /// full window (including the extra rows) through [dataStream].
  void loadMoreTransactions() {
    if (!_txnHasMore) return;
    _txnLimit += pageSize;
    _subscribeTransactions();
  }

  /// Subscribe to each account's sub-accounts; drop listeners for accounts that
  /// no longer exist.
  void _reconcileSubAccountListeners() {
    final ids = _accounts.map((a) => a.id).toSet();
    for (final gone in _subAccountSubs.keys.toList()) {
      if (!ids.contains(gone)) {
        _subAccountSubs.remove(gone)?.cancel();
        _subsByAccount.remove(gone);
      }
    }
    for (final a in _accounts) {
      if (_subAccountSubs.containsKey(a.id)) continue;
      _subAccountSubs[a.id] = refs.subAccounts(a.id).snapshots().listen((snap) {
        _subsByAccount[a.id] =
            snap.docs.map((d) => SubAccount.fromMap(d.id, d.data())).toList();
        _emit();
      }, onError: _onError);
    }
  }

  void _emit() {
    final subAccounts = [for (final list in _subsByAccount.values) ...list];
    _controller.add(LedgerData(
      accounts: _accounts,
      subAccounts: subAccounts,
      tags: _tags,
      transactions: [..._txns, ..._correctionTxns(subAccounts)],
      recurringRules: _rules,
      statements: _statements,
      loaded: _initialLoadComplete,
      hasMoreTransactions: _txnHasMore,
    ));
  }

  /// Maps correction records to synthetic `adjustment` transactions. A drop in
  /// balance (negative diff) reads as money leaving the sub-account (`source`);
  /// a rise as money in (`destination`) — matching the reconcile income/expense
  /// convention, and letting the account adjustment-history filter (which keys
  /// on `subAccountId`) find them. The repository sorts by date, so ordering
  /// among the real transactions is handled downstream.
  List<LedgerTransaction> _correctionTxns(List<SubAccount> subAccounts) {
    if (_adjustments.isEmpty) return const [];
    final labelById = {for (final s in subAccounts) s.id: s.name};
    return [
      for (final a in _adjustments)
        LedgerTransaction(
          id: 'adj_${a.id}',
          kind: TransactionKind.adjustment,
          title: (a.note?.trim().isNotEmpty ?? false)
              ? a.note!.trim()
              : 'Balance correction',
          amountMinor: a.diffMinor.abs(),
          date: a.date,
          createdAt: a.createdAt,
          source: a.diffMinor < 0
              ? AccountRef(
                  accountId: a.accountId,
                  subAccountId: a.subAccountId,
                  label: labelById[a.subAccountId])
              : null,
          destination: a.diffMinor >= 0
              ? AccountRef(
                  accountId: a.accountId,
                  subAccountId: a.subAccountId,
                  label: labelById[a.subAccountId])
              : null,
          creationSource: CreationSource.system,
        ),
    ];
  }

  void _onError(Object e, StackTrace st) {
    if (kDebugMode) debugPrint('[Ledger] Firestore listener error: $e');
  }

  Future<void> dispose() async {
    await _txnSub?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    for (final s in _subAccountSubs.values) {
      await s.cancel();
    }
    await _controller.close();
  }
}
