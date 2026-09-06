import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/data/firestore/firebase_providers.dart';
import 'package:ledger/data/firestore/transaction_search.dart';
import 'package:ledger/data/ledger_data.dart';
import 'package:ledger/data/insights.dart';
import 'package:ledger/data/ledger_repository.dart';
import 'package:ledger/data/providers.dart';
import 'package:ledger/domain/enums.dart';
import 'package:ledger/domain/models/account.dart';
import 'package:ledger/domain/models/ledger_transaction.dart';
import 'package:ledger/domain/models/tag.dart';
import 'package:ledger/features/transactions/transactions_screen.dart';

/// Pumps a few frames without waiting for the list to go still: a page with more
/// rows behind it shows an animated pagination spinner, which never settles.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Records what the screen asked the server for, and replays canned pages.
class _FakeSearch implements TransactionSearchApi {
  _FakeSearch(this.pages, {this.fail = false});

  /// Pages returned in order, one per call.
  final List<TxnPage> pages;
  final bool fail;

  final calls = <TxnCriteria>[];
  final cursors = <String?>[];
  int _next = 0;

  @override
  Future<TxnPage> page(TxnCriteria criteria, {String? cursor, int limit = 50}) async {
    calls.add(criteria);
    cursors.add(cursor);
    if (fail) throw Exception('callable not deployed');
    final page = pages[_next.clamp(0, pages.length - 1)];
    _next++;
    return page;
  }
}

LedgerTransaction _txn(String id, int minor, {String title = '', DateTime? date}) =>
    LedgerTransaction(
      id: id,
      kind: TransactionKind.expense,
      title: title.isEmpty ? 'Row $id' : title,
      amountMinor: minor,
      date: date ?? DateTime(2026, 8, 10),
      source: const AccountRef(
          accountId: 'bank', subAccountId: 'sav', label: 'Bank · Savings'),
    );

/// The streamed window the screen falls back to, plus one balance correction
/// (synthetic `adj_` row, which is never a transaction document).
InMemoryLedgerRepository _repo({bool withCorrection = false}) =>
    InMemoryLedgerRepository(LedgerData(
      accounts: const [Account(id: 'bank', name: 'Bank', type: AccountType.bank)],
      subAccounts: const [
        SubAccount(id: 'sav', accountId: 'bank', name: 'Savings')
      ],
      tags: const [Tag(id: 'dine', name: 'Dining')],
      transactions: [
        _txn('local1', 5000, title: 'Local only'),
        if (withCorrection)
          LedgerTransaction(
            id: 'adj_1',
            kind: TransactionKind.adjustment,
            title: 'Balance correction',
            amountMinor: 70000,
            date: DateTime(2026, 8, 9),
            source: const AccountRef(
                accountId: 'bank', subAccountId: 'sav', label: 'Savings'),
            creationSource: CreationSource.system,
          ),
      ],
    ));

Future<void> _pump(
  WidgetTester tester, {
  required TransactionSearchApi? api,
  required LedgerRepository repo,
  double width = 430,
}) async {
  tester.view.physicalSize = Size(width, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      ledgerRepositoryProvider.overrideWithValue(repo),
      // The callable needs an authenticated caller; the note about local results
      // is only shown to signed-in users.
      authUidProvider.overrideWithValue('u1'),
      transactionSearchProvider.overrideWithValue(api),
      // The month summary card runs its own query. Stubbed out here so the fake
      // API answers the list and nothing else — the card's independence from the
      // list's filters is what it is for, and is tested separately.
      monthToDateTotalsProvider.overrideWith((ref) async => null),
    ],
    child: MaterialApp(
      theme: AppTheme.light(),
      home: const Scaffold(body: TransactionsScreen()),
    ),
  ));
  await _settle(tester);
}

void main() {
  testWidgets('the list renders the server page, not the streamed window',
      (tester) async {
    final api = _FakeSearch([
      TxnPage(rows: [_txn('s1', 900000), _txn('s2', 100000)]),
    ]);
    await _pump(tester, api: api, repo: _repo());

    expect(find.text('Row s1'), findsOneWidget);
    expect(find.text('Row s2'), findsOneWidget);
    // The local window is not consulted when the server answered.
    expect(find.text('Local only'), findsNothing);
    expect(api.calls.single.sort, TxnSort.newest);
  });

  testWidgets('filters, sort and search travel to the server as criteria',
      (tester) async {
    final api = _FakeSearch([const TxnPage(rows: [])]);
    // Wide enough that the whole chip row is on screen: Filters and Sort lead it
    // now, so "Split" sits past the right edge of a phone.
    await _pump(tester, api: api, repo: _repo(), width: 900);

    // Kind chip.
    await tester.tap(find.text('Split'));
    await tester.pumpAndSettle();
    // Sort has its own chip now, and commits on tap.
    await tester.tap(find.text('Sort'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Highest amount first'));
    await tester.pumpAndSettle();
    // Text search — "dining" matches a tag name, so its id rides along.
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'dining');
    await tester.pumpAndSettle();

    final last = api.calls.last;
    expect(last.kind, 'split'); // "Split" is not a TransactionKind
    expect(last.sort, TxnSort.highest);
    expect(last.sort.wire, 'amount_desc');
    expect(last.q, 'dining');
    expect(last.tagIdsAny, ['dine']);
  });

  testWidgets('balance corrections are merged into the server page in sort order',
      (tester) async {
    // Corrections live in another collection, streamed in full — the server page
    // cannot contain them, so the screen merges them against the same criteria.
    final api = _FakeSearch([
      TxnPage(rows: [_txn('s1', 900000), _txn('s2', 10000)]),
    ]);
    await _pump(tester, api: api, repo: _repo(withCorrection: true));

    expect(find.text('Balance correction'), findsOneWidget);
    final titles = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .where((d) =>
            d == 'Row s1' || d == 'Row s2' || d == 'Balance correction')
        .toList();
    // Newest first: 10 Aug rows, then the 9 Aug correction.
    expect(titles, ['Row s1', 'Row s2', 'Balance correction']);
  });

  testWidgets('scrolling to the end asks the server for the next page',
      (tester) async {
    final api = _FakeSearch([
      TxnPage(rows: [for (var i = 0; i < 12; i++) _txn('a$i', 100000 - i)],
          nextCursor: 'cursor-1'),
      TxnPage(rows: [_txn('b0', 500)]),
    ]);
    await _pump(tester, api: api, repo: _repo());

    expect(api.cursors, [null]);
    await tester.drag(find.byType(ListView).first, const Offset(0, -2000));
    await _settle(tester);

    expect(api.cursors, [null, 'cursor-1']);
    expect(find.text('Row b0'), findsOneWidget);
    expect(find.text('Row a0'), findsOneWidget); // earlier page kept
  });

  testWidgets('an unreachable search service falls back and says so',
      (tester) async {
    // Day-one behaviour until the callable is deployed.
    final api = _FakeSearch(const [], fail: true);
    await _pump(tester, api: api, repo: _repo());

    expect(find.text('Local only'), findsOneWidget);
    expect(find.textContaining('loaded on this device'), findsOneWidget);
  });

  testWidgets('the header reports the whole result set, not the loaded page',
      (tester) async {
    // The bug: with 118 matches the header added up the 50 rows it had and
    // labelled them "50 shown", which reads as a total.
    final api = _FakeSearch([
      TxnPage(
        rows: [for (var i = 0; i < 12; i++) _txn('a$i', 10000)],
        nextCursor: 'cursor-1',
        totals: const TxnTotals(
            count: 118, incomeMinor: 24355400, spendingMinor: 4537100),
      ),
    ]);
    await _pump(tester, api: api, repo: _repo());

    expect(find.text('12 of 118'), findsOneWidget);
    // In/out figures are not the list's business any more: they described
    // "whatever is filtered", which is a number nobody could name. The month
    // card owns them, over its own window.
    expect(find.textContaining('2,43,554'), findsNothing);
    expect(find.textContaining('45,371'), findsNothing);
  });

  testWidgets('a count cut short by the scan ceiling is marked as a floor',
      (tester) async {
    final api = _FakeSearch([
      TxnPage(
        rows: [_txn('s1', 900000)],
        totals: const TxnTotals(
            count: 2000, incomeMinor: 0, spendingMinor: 900000, exact: false),
      ),
    ]);
    await _pump(tester, api: api, repo: _repo());

    expect(find.text('1 of 2000+'), findsOneWidget);
  });

  testWidgets('without server totals the header says what it actually counted',
      (tester) async {
    // A server deployed before totals existed, or local fallback.
    final api = _FakeSearch([
      TxnPage(rows: [_txn('s1', 900000)], nextCursor: 'more'),
    ]);
    await _pump(tester, api: api, repo: _repo());

    expect(find.text('1 loaded · scroll for older'), findsOneWidget);
  });

  testWidgets('a partial scan is labelled instead of implying completeness',
      (tester) async {
    final api = _FakeSearch([
      TxnPage(rows: [_txn('s1', 900000)], degraded: true),
    ]);
    await _pump(tester, api: api, repo: _repo());

    expect(find.textContaining('stopped early'), findsOneWidget);
  });

  testWidgets('signed out, the screen filters locally without a warning',
      (tester) async {
    tester.view.physicalSize = const Size(430, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        ledgerRepositoryProvider.overrideWithValue(_repo()),
        transactionSearchProvider.overrideWithValue(null),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: TransactionsScreen()),
      ),
    ));
    await _settle(tester);

    expect(find.text('Local only'), findsOneWidget);
    expect(find.textContaining('loaded on this device'), findsNothing);
  });
}
