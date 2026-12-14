import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/firestore/transaction_writer.dart';
import '../../data/firestore/shared_providers.dart';
import '../../data/providers.dart';
import '../../data/ledger_repository.dart';
import '../../domain/enums.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/models/tag.dart';
import '../../domain/shared/balance_math.dart';
import '../../domain/shared/shared_models.dart';
import '../../domain/shared/split_math.dart';
import '../../widgets/async.dart';
import '../../widgets/money_text.dart';
import '../../widgets/sheets.dart';
import '../../widgets/transaction_row.dart';
import '../friends/add_shared_expense_screen.dart';
import '../friends/components/share_dispute_sheet.dart';
import '../friends/friends_ui.dart';
import 'add_transaction_screen.dart';

/// Transaction details — full record with its balance effect and safe
/// destructive paths. Shows before/after balances for each affected
/// sub-account; delete confirmation names the balances that will change.
class TransactionDetailScreen extends ConsumerWidget {
  const TransactionDetailScreen({super.key, required this.txnId});
  final String txnId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final hidden = ref.watch(hiddenBalanceProvider);
    final txn = repo.transactions.where((t) => t.id == txnId).firstOrNull;

    if (txn == null) {
      return Scaffold(
        backgroundColor: AppColors.canvas,
        body: SafeArea(
          child: Column(
            children: [
              const BackHeader(label: 'Transactions'),
              const Spacer(),
              Text('Transaction not found', style: AppType.sectionTitle),
              const Spacer(),
            ],
          ),
        ),
      );
    }

    final ks = KindStyle.of(txn.kind);
    final tag = repo.tagById(txn.tagId);
    final acctLabel = txn.source?.label ?? txn.destination?.label ?? '—';
    // Statement-linked transactions are locked: they can't be edited or
    // deleted without breaking the statement's totals.
    final statementLocked = txn.statementId != null;
    // A shared-expense ledger entry (`t_se_…`, recurring-generated or manual)
    // has a paired doc in `sharedExpenses` with per-participant shares. The
    // plain expense flow can't edit those shares and its Save/Delete would strip
    // `sharedExpenseId`/`personalShareMinor` and orphan the shared doc — so it's
    // managed only from Friends (cancel/dispute). Lock it here like a statement.
    final shared = txn.sharedExpenseId != null;
    final locked = statementLocked || shared;
    final me = shared ? ref.watch(sharedUserProvider) : null;
    final sharedLedger = shared
        ? ref.watch(sharedLedgerProvider).valueOrNull
        : null;
    SharedExpense? sharedExpense;
    if (sharedLedger != null) {
      for (final expense in sharedLedger.expenses) {
        if (expense.id == txn.sharedExpenseId) {
          sharedExpense = expense;
          break;
        }
      }
    }
    final canEditShared =
        sharedExpense != null &&
        sharedExpense.creatorId == me?.uid &&
        sharedExpense.isActive;
    final canEdit = !locked || canEditShared;
    // My own share of someone else's split — the only part of a shared expense
    // a non-creator may act on (dispute / withdraw).
    final myShare =
        (sharedExpense != null && me != null && sharedExpense.creatorId != me.uid
                && sharedExpense.isActive)
            ? sharedExpense.shareFor(me.uid)
            : null;
    final myShareDisputed = myShare?.state == ShareState.disputed;
    final sharedHasDispute = sharedExpense?.shares
            .any((share) => share.state == ShareState.disputed) ==
        true;
    // Who the split is with, for the cancel confirmation copy.
    var splitWith = 'your friend';
    Connection? connection;
    if (sharedExpense != null && me != null) {
      for (final c in sharedLedger?.connections ?? const <Connection>[]) {
        if (c.id == sharedExpense.connectionId) {
          connection = c;
          splitWith = c.displayName(c.otherUid(me.uid));
          break;
        }
      }
    }
    final iPaid = sharedExpense != null && sharedExpense.creatorId == me?.uid;
    // The settlement-aware truth about who is out of pocket lives in the pair
    // balance, not in this one expense: shares here may already be settled.
    final pairBalances = (me != null && connection != null && sharedLedger != null)
        ? friendBalances(
            myUid: me.uid,
            friendUid: connection.otherUid(me.uid),
            expenses: sharedLedger.expensesWith(connection.id),
            settlements: sharedLedger.settlementsWith(connection.id),
          )
        : const <FriendBalance>[];
    // The hero shows the whole bill. A participant's ledger row carries only
    // their share, so the bill comes from the shared document when it has landed.
    final billMinor = sharedExpense?.totalMinor ?? txn.amountMinor;
    final myShareMinor = me == null
        ? txn.personalShareMinor ?? txn.amountMinor
        : sharedExpense?.shareFor(me.uid)?.amountMinor ??
            txn.personalShareMinor ??
            txn.amountMinor;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 40),
          children: [
            BackHeader(
              label: 'Transactions',
              trailing: canEdit ? 'Edit' : null,
              onTrailingTap: !canEdit
                  ? null
                  : () {
                      if (canEditShared) {
                        context.push(
                          '/friends/${sharedExpense!.connectionId}/add-expense',
                          extra: SharedExpensePrefill(editing: sharedExpense),
                        );
                      } else {
                        context.push(
                          '/add',
                          extra: AddTransactionArgs(edit: txn),
                        );
                      }
                    },
            ),
            const SizedBox(height: 24),
            Center(
              child: Column(
                children: [
                  if (shared)
                    SplitBadge(size: 44, disputed: sharedHasDispute)
                  else
                    Container(
                      width: 44,
                      height: 44,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: ks.bg,
                        borderRadius: BorderRadius.circular(Radii.field),
                      ),
                      child: Text(
                        txn.kind.glyph,
                        style: AppType.sans(
                          18,
                          weight: FontWeight.w600,
                          color: ks.fg,
                        ),
                      ),
                    ),
                  const SizedBox(height: 12),
                  Text(
                    shared ? 'SPLIT EXPENSE' : txn.kind.label.toUpperCase(),
                    style: AppType.sans(
                      11.5,
                      weight: FontWeight.w500,
                      color: AppColors.textTertiary,
                      letterSpacing: .9,
                    ),
                  ),
                  const SizedBox(height: 4),
                  MoneyText(
                    sharedExpense == null
                        ? txn.amount
                        : Money(billMinor, currency: txn.currency),
                    serif: true,
                    serifSize: 46,
                    sign: SignMode.none,
                    hidden: hidden,
                    semanticPrefix:
                        sharedExpense == null ? txn.kind.label : 'Full bill',
                  ),
                  const SizedBox(height: 6),
                  Text(
                    txn.title,
                    style: AppType.sans(15, weight: FontWeight.w600),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    _dateLine(txn.date),
                    style: AppType.sans(12, color: AppColors.textTertiary),
                  ),
                  // Until the shared document lands this row only knows its own
                  // amount, so the split figures stay off the hero rather than
                  // claiming a share is the whole bill.
                  if (sharedExpense != null) ...[
                    const SizedBox(height: 8),
                    _SharePill(
                      disputed: myShareDisputed,
                      label: myShareDisputed
                          ? 'Your share is disputed — not counted'
                          : hidden
                              ? 'Your share of this bill'
                              : 'Your share ${MoneyFormatter.magnitude(Money(myShareMinor, currency: txn.currency))} '
                                  'of ${MoneyFormatter.magnitude(Money(billMinor, currency: txn.currency))}',
                    ),
                  ],
                ],
              ),
            ),
            if (sharedExpense != null && me != null) ...[
              const SizedBox(height: 20),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: _SplitCard(
                  expense: sharedExpense,
                  connection: connection,
                  myUid: me.uid,
                  iPaid: iPaid,
                  payerName: splitWith,
                  payerAccountLabel: iPaid ? txn.source?.label : null,
                  hidden: hidden,
                ),
              ),
            ],
            const SizedBox(height: 22),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Container(
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(Radii.card),
                  border: Border.all(color: AppColors.hairline),
                ),
                child: Column(
                  children: [
                    _field('Type', txn.kind.label),
                    if (txn.kind == TransactionKind.transfer) ...[
                      _field('From', txn.source?.label ?? '—'),
                      _field('To', txn.destination?.label ?? '—'),
                    ] else
                      _field(
                        txn.destination != null && txn.source == null
                            ? 'To'
                            : 'From',
                        acctLabel,
                      ),
                    _field(
                      'Tag',
                      tag?.name ??
                          (txn.kind == TransactionKind.transfer
                              ? 'Transfer'
                              : 'Uncategorized'),
                      // A locked row still owns its category: the tag is
                      // bookkeeping of my own, and changing it moves no money —
                      // no statement total or split share depends on it.
                      onTap: shared || statementLocked
                          ? () => _pickTag(context, ref, repo, txn)
                          : null,
                    ),
                    if (txn.description?.isNotEmpty ?? false)
                      _field('Description', txn.description!),
                    _field(
                      'Recurring',
                      txn.recurringRuleId == null ? 'Not linked' : 'Linked',
                    ),
                    _field(
                      'Created',
                      _dateLine(txn.createdAt ?? txn.date),
                      divider: false,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(Radii.card),
                  border: Border.all(color: AppColors.hairline),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Effect on balances',
                      style: AppType.sans(12.5, weight: FontWeight.w600),
                    ),
                    const SizedBox(height: 11),
                    // A participant's share moves no cash at all — the row used
                    // to show nothing here, which read as "no effect".
                    if (shared && !iPaid) ...[
                      Text(
                        'No account moved — $splitWith paid the bill. Your share '
                        'counts as spending and sits in the balance below.',
                        style: AppType.sans(11.5,
                            height: 1.45, color: AppColors.textSecondary),
                      ),
                      const SizedBox(height: 11),
                    ] else if (!shared &&
                        TransactionWriter.balanceDeltas(txn).isEmpty) ...[
                      Text(
                        'Not linked to an account, so no balance changed. It '
                        'still counts in your income and spending.',
                        style: AppType.sans(11.5,
                            height: 1.45, color: AppColors.textSecondary),
                      ),
                      const SizedBox(height: 11),
                    ],
                    for (final entry in TransactionWriter.balanceDeltas(
                      txn,
                    ).entries) ...[
                      Text(
                        entry.key.label ??
                            repo.subById(entry.key.subAccountId)?.name ??
                            '—',
                        style: AppType.sans(11, color: AppColors.textTertiary),
                      ),
                      const SizedBox(height: 2),
                      Builder(
                        builder: (_) {
                          final current = repo
                              .subById(entry.key.subAccountId)
                              ?.currentBalanceMinor;
                          if (current == null) {
                            return Text(
                              'Applied ${_signed(entry.value)}',
                              style: AppType.sans(
                                12.5,
                                weight: FontWeight.w500,
                                numeric: true,
                              ),
                            );
                          }
                          final before = current - entry.value;
                          return Text(
                            '${MoneyFormatter.magnitude(Money(before))} → ${MoneyFormatter.magnitude(Money(current))}',
                            style: AppType.sans(
                              12.5,
                              weight: FontWeight.w500,
                              numeric: true,
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 10),
                    ],
                    // The live balance with this friend, across every split and
                    // settlement — tappable through to where it can be settled.
                    if (shared && connection != null) ...[
                      InkWell(
                        onTap: () => context.push('/friends/${connection!.id}'),
                        borderRadius: BorderRadius.circular(9),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(children: [
                            Expanded(
                              child: pairBalances.isEmpty
                                  ? Text('Balance with $splitWith · all settled',
                                      style: AppType.sans(12.5,
                                          weight: FontWeight.w500))
                                  : BalanceLine(pairBalances.first, splitWith),
                            ),
                            const Text('›',
                                style: TextStyle(
                                    fontSize: 16, color: Color(0xFFC6C9BE))),
                          ]),
                        ),
                      ),
                      if (myShareDisputed)
                        Text('Unchanged while your share is disputed.',
                            style: AppType.sans(11,
                                color: AppColors.textTertiary)),
                      const SizedBox(height: 6),
                    ],
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        // Duplicating a split would produce a plain expense
                        // detached from its shared document (and, for a
                        // participant's share row, one with no account at all),
                        // so it is offered on ordinary transactions only.
                        if (!shared)
                          Expanded(
                            child: _MiniAction(
                              label: 'Duplicate',
                              bg: AppColors.fill,
                              fg: AppColors.neutralFg,
                              onTap: () => context.push(
                                '/add',
                                extra: AddTransactionArgs(template: txn),
                              ),
                            ),
                          ),
                        // A participant can't edit or cancel someone else's
                        // split, but they can flag their own share — the action
                        // that used to live only in the Friends bottom sheet.
                        if (myShare != null)
                          Expanded(
                            child: BusyButton(
                              label: myShareDisputed
                                  ? 'Withdraw dispute'
                                  : 'Dispute share',
                              height: 38,
                              fontSize: 12.5,
                              color: myShareDisputed
                                  ? AppColors.greenTintBg
                                  : AppColors.amberTintBg,
                              foreground: myShareDisputed
                                  ? AppColors.green
                                  : AppColors.amberText,
                              onTap: () async {
                                String? disputeNote;
                                if (!myShareDisputed) {
                                  disputeNote = await showShareDisputeSheet(
                                    context,
                                    friendName: splitWith,
                                  );
                                  if (disputeNote == null) return;
                                }
                                final writer = ref.read(sharedWriterProvider);
                                if (writer == null) return;
                                try {
                                  await writer.setShareDispute(
                                    sharedExpense!,
                                    disputed: !myShareDisputed,
                                    note: disputeNote?.isEmpty == true
                                        ? null
                                        : disputeNote,
                                  );
                                  await refreshSharedLedger(ref);
                                } catch (_) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          "Couldn't update — nothing changed.",
                                        ),
                                      ),
                                    );
                                  }
                                }
                              },
                            ),
                          ),
                        // A split expense can't be deleted like a plain
                        // transaction (it has a shared document behind it), but
                        // the payer can cancel it right here — no detour through
                        // Friends just to undo a mistaken split.
                        if (canEditShared) ...[
                          const SizedBox(width: 9),
                          Expanded(
                            child: BusyButton(
                              label: 'Cancel split',
                              height: 38,
                              fontSize: 12.5,
                              color: AppColors.terracottaTintBg,
                              foreground: AppColors.terracotta,
                              onTap: () async {
                                final ok = await showLedgerConfirm(
                                  context,
                                  title: 'Cancel this split?',
                                  body:
                                      'This reverses the $acctLabel payment, removes it from your spending, '
                                      'and updates your balance with $splitWith. '
                                      'Both of you keep it in history, struck through.',
                                  confirmLabel: 'Cancel split',
                                );
                                if (!ok) return;
                                final writer = ref.read(sharedWriterProvider);
                                if (writer == null) return;
                                try {
                                  await writer.cancelSharedExpense(
                                    sharedExpense!,
                                  );
                                  await refreshSharedLedger(ref);
                                  if (context.mounted) {
                                    Navigator.of(context).maybePop();
                                  }
                                } catch (_) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          "Couldn't cancel — nothing changed.",
                                        ),
                                      ),
                                    );
                                  }
                                }
                              },
                            ),
                          ),
                        ],
                        if (!locked) ...[
                          const SizedBox(width: 9),
                          Expanded(
                            child: _MiniAction(
                              label: 'Delete',
                              bg: AppColors.terracottaTintBg,
                              fg: AppColors.terracotta,
                              onTap: () async {
                                final ok = await showLedgerConfirm(
                                  context,
                                  title: 'Delete this transaction?',
                                  body:
                                      '${TransactionWriter.balanceDeltas(txn).isEmpty ? '' : 'This reverses its effect on $acctLabel exactly once. '}'
                                      '${tag?.name != null ? 'The ${tag!.name} total changes and ' : ''}'
                                      'spending analytics update.',
                                  confirmLabel: 'Delete',
                                );
                                if (!ok || !context.mounted) return;
                                final writer = ref.read(
                                  transactionWriterProvider,
                                );
                                if (writer == null) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        "Not signed in — can't delete.",
                                      ),
                                    ),
                                  );
                                  return;
                                }
                                try {
                                  await writer.delete(txn);
                                  if (context.mounted) {
                                    Navigator.of(context).maybePop();
                                  }
                                } catch (_) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          "Couldn't delete — nothing changed.",
                                        ),
                                      ),
                                    );
                                  }
                                }
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (locked) ...[
                      const SizedBox(height: 8),
                      Text(
                        shared
                            ? canEditShared
                                  ? 'Split expense — edit its amount and split here, or change only your private category above.'
                                  : 'Split expense — only the payer can change the split. The category above is private to you.'
                            : 'Part of a generated card statement — its amount and account are fixed; record an adjustment on the current cycle instead. The category above is still yours to change.',
                        style: AppType.sans(
                          11,
                          height: 1.4,
                          color: AppColors.textTertiary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickTag(
    BuildContext context,
    WidgetRef ref,
    LedgerRepository repo,
    LedgerTransaction txn,
  ) async {
    final picked = await showPickerSheet(
      context,
      title: 'Choose a tag',
      searchHint: 'Search tags',
      items: [
        const PickerItem(id: '', label: 'Uncategorized', glyph: '—'),
        for (final tag in repo.tags)
          PickerItem(
            id: tag.id,
            label: tag.name,
            glyph: tag.glyph,
            tone: tag.colorTone,
          ),
      ],
      selectedId: txn.tagId ?? '',
      createNoun: 'tag',
      onCreate: (name) async {
        final writer = ref.read(tagWriterProvider);
        if (writer == null || name.trim().isEmpty) return null;
        return writer.create(Tag(id: '', name: name.trim()));
      },
    );
    if (picked == null || !context.mounted) return;
    final writer = ref.read(transactionWriterProvider);
    if (writer == null) return;
    try {
      await writer.updateTag(txn, picked.isEmpty ? null : picked);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Couldn't update category — nothing changed."),
          ),
        );
      }
    }
  }

  Widget _field(
    String k,
    String v, {
    bool divider = true,
    VoidCallback? onTap,
  }) => InkWell(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: divider
          ? const BoxDecoration(
              border: Border(bottom: BorderSide(color: AppColors.hairline)),
            )
          : null,
      child: Row(
        children: [
          Text(k, style: AppType.sans(12.5, color: AppColors.textTertiary)),
          const SizedBox(width: 12),
          // Takes all remaining width so every value right-aligns to the same
          // edge (a Spacer here would split the free space and pull short
          // values inward).
          Expanded(
            child: Text(
              v,
              textAlign: TextAlign.right,
              style: AppType.sans(13, weight: FontWeight.w500),
            ),
          ),
          if (onTap != null) ...[
            const SizedBox(width: 7),
            const Text(
              '›',
              style: TextStyle(fontSize: 16, color: Color(0xFFC6C9BE)),
            ),
          ],
        ],
      ),
    ),
  );

  String _signed(int minor) =>
      '${minor < 0 ? '−' : '+'}${MoneyFormatter.magnitude(Money(minor.abs()))}';

  String _dateLine(DateTime d) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }
}

/// The hero's one-line summary of what part of the bill is the user's.
class _SharePill extends StatelessWidget {
  const _SharePill({required this.label, required this.disputed});
  final String label;
  final bool disputed;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color:
              disputed ? AppColors.terracottaTintBg : AppColors.greenTintBg,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(label,
            textAlign: TextAlign.center,
            style: AppType.sans(11,
                weight: FontWeight.w600,
                numeric: true,
                color: disputed
                    ? AppColors.terracottaText
                    : AppColors.greenTintFg)),
      );
}

/// Explains the split rather than listing it: how the bill divides, who each
/// segment belongs to, and what it means for this user's money.
///
/// Every figure comes from the shared document — there is no per-share settled
/// state to show here, so this card never claims what is still owed; the
/// settlement-aware balance lives in "Effect on balances".
class _SplitCard extends StatelessWidget {
  const _SplitCard({
    required this.expense,
    required this.connection,
    required this.myUid,
    required this.iPaid,
    required this.payerName,
    required this.payerAccountLabel,
    required this.hidden,
  });

  final SharedExpense expense;
  final Connection? connection;
  final String myUid;
  final bool iPaid;

  /// The friend on the other side of this connection (the payer when [iPaid] is
  /// false).
  final String payerName;

  /// The account the bill was paid from — known for the user's own payment only
  /// (a friend's account is private to them).
  final String? payerAccountLabel;
  final bool hidden;

  int get _myShareMinor => expense.shareFor(myUid)?.amountMinor ?? 0;
  bool get _myDisputed =>
      expense.shareFor(myUid)?.state == ShareState.disputed;
  List<ParticipantShare> get _otherDisputes => expense.shares
      .where((share) =>
          share.uid != myUid && share.state == ShareState.disputed)
      .toList();
  bool get _hasDispute => _myDisputed || _otherDisputes.isNotEmpty;

  String _name(String uid) => uid == myUid
      ? 'You'
      : (connection?.displayName(uid) ?? payerName);

  String _money(int minor) => hidden
      ? MoneyFormatter.hiddenMask
      : MoneyFormatter.magnitude(Money(minor, currency: expense.currency));

  @override
  Widget build(BuildContext context) {
    final shares = expense.shares;
    final others = shares.where((s) => s.uid != myUid);
    final othersTotal = others.fold(0, (sum, s) => sum + s.amountMinor);
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(Radii.card),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Split ${shares.length} ways · ${_methodLabel()}',
            style: AppType.sans(12.5, weight: FontWeight.w600)),
        const SizedBox(height: 2),
        Text(
          iPaid
              ? 'You paid the full bill${payerAccountLabel == null ? '' : ' from $payerAccountLabel'}'
              : '$payerName paid the full bill · nothing left your accounts',
          style: AppType.sans(11, height: 1.4, color: AppColors.textTertiary),
        ),
        const SizedBox(height: 14),
        // Flex-weighted segments, never percentages of the total: shares may not
        // sum to the bill to the paisa, and the bar must still fill.
        SizedBox(
          height: 9,
          child: Row(children: [
            for (final (i, s) in shares.indexed) ...[
              if (i > 0) const SizedBox(width: 3),
              Expanded(
                flex: s.amountMinor <= 0 ? 1 : s.amountMinor,
                child: Opacity(
                  opacity: s.uid == myUid && _myDisputed ? .55 : 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: s.uid == myUid
                          ? AppColors.green
                          : (i.isEven ? AppColors.greenSoft : const Color(0xFFC3D6C8)),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
              ),
            ],
          ]),
        ),
        const SizedBox(height: 13),
        for (final s in shares) _participantRow(s),
        const SizedBox(height: 11),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            color: _hasDispute ? AppColors.terracottaTintBg : AppColors.fill,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_outcome(othersTotal),
                style: AppType.sans(12,
                    height: 1.35,
                    weight: FontWeight.w600,
                    color: _hasDispute
                        ? AppColors.terracottaText
                        : AppColors.textPrimary)),
            const SizedBox(height: 3),
            Text(_outcomeSub(),
                style: AppType.sans(10.5,
                    height: 1.45, color: AppColors.textSecondary)),
          ]),
        ),
      ]),
    );
  }

  /// How the split was made, in words that finish the header sentence.
  String _methodLabel() => switch (expense.splitMethod) {
        SplitMethod.equal => 'equally',
        SplitMethod.exact => 'by exact amounts',
        SplitMethod.ratio => 'by shares',
      };

  /// What this split means for the user, stated from the shares alone.
  String _outcome(int othersTotal) {
    if (_myDisputed) return 'You disputed your share';
    if (_otherDisputes.isNotEmpty) {
      final share = _otherDisputes.first;
      return '${_name(share.uid)} disputed their ${_money(share.amountMinor)} share';
    }
    if (iPaid) {
      if (othersTotal == 0) return 'The whole bill is your share';
      return '${_money(othersTotal)} of this bill is other people\'s shares';
    }
    return 'Your share is ${_money(_myShareMinor)}, paid by $payerName';
  }

  String _outcomeSub() {
    if (_myDisputed) {
      return 'It counts in nothing — not your spending, not the balance with '
          '$payerName — until the dispute is withdrawn.';
    }
    if (_otherDisputes.isNotEmpty) {
      final share = _otherDisputes.first;
      final note = share.disputeNote?.trim();
      final reason = note == null || note.isEmpty ? '' : ' Reason: $note.';
      return 'Their share is excluded from the balance until they withdraw '
          'the dispute.$reason';
    }
    if (iPaid) {
      return 'Your account moved by the full bill, but only your own share '
          'counts as your spending.';
    }
    return 'It counts as your spending even though no money left your accounts.';
  }

  Widget _participantRow(ParticipantShare s) {
    final mine = s.uid == myUid;
    final disputed = s.state == ShareState.disputed;
    return Container(
      margin: const EdgeInsets.only(bottom: 2),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: mine
          ? BoxDecoration(
              color: AppColors.green.withValues(alpha: .06),
              borderRadius: BorderRadius.circular(11),
            )
          : null,
      child: Row(children: [
        FriendAvatar(_name(s.uid), size: 26),
        const SizedBox(width: 9),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_name(s.uid),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppType.sans(12.5, weight: FontWeight.w500)),
            Text(_note(s),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppType.sans(10.5, color: AppColors.textTertiary)),
          ]),
        ),
        Text(_money(s.amountMinor),
            style: AppType.sans(12.5,
                    weight: FontWeight.w600,
                    numeric: true,
                    color: disputed
                        ? AppColors.textSecondary
                        : (mine ? AppColors.green : AppColors.textPrimary))
                .copyWith(
                    decoration:
                        disputed ? TextDecoration.lineThrough : null)),
      ]),
    );
  }

  /// Only states that actually exist in the data: who paid, and whose share is
  /// disputed. Per-share settlement is not recorded, so it is never implied.
  String _note(ParticipantShare s) {
    if (s.state == ShareState.disputed) {
      return s.uid == myUid ? 'you disputed this' : 'disputed';
    }
    if (s.uid == expense.creatorId) return 'paid the bill';
    return s.uid == myUid ? 'your share' : 'owes the payer';
  }
}

class _MiniAction extends StatelessWidget {
  const _MiniAction({
    required this.label,
    required this.bg,
    required this.fg,
    required this.onTap,
  });
  final String label;
  final Color bg;
  final Color fg;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 38,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(11),
        ),
        child: Text(
          label,
          style: AppType.sans(12.5, weight: FontWeight.w600, color: fg),
        ),
      ),
    );
  }
}
