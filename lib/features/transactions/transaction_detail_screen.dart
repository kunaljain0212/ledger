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
import '../../domain/shared/shared_models.dart';
import '../../widgets/async.dart';
import '../../widgets/money_text.dart';
import '../../widgets/sheets.dart';
import '../../widgets/transaction_row.dart';
import '../friends/add_shared_expense_screen.dart';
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
    // Who the split is with, for the cancel confirmation copy.
    var splitWith = 'your friend';
    if (sharedExpense != null && me != null) {
      for (final c in sharedLedger?.connections ?? const []) {
        if (c.id == sharedExpense.connectionId) {
          splitWith = c.displayName(c.otherUid(me.uid));
          break;
        }
      }
    }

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
                    txn.kind.label.toUpperCase(),
                    style: AppType.sans(
                      11.5,
                      weight: FontWeight.w500,
                      color: AppColors.textTertiary,
                      letterSpacing: .9,
                    ),
                  ),
                  const SizedBox(height: 4),
                  MoneyText(
                    txn.amount,
                    serif: true,
                    serifSize: 46,
                    sign: SignMode.none,
                    hidden: hidden,
                    semanticPrefix: txn.kind.label,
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
                ],
              ),
            ),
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
                      onTap: shared
                          ? () => _pickPrivateTag(context, ref, repo, txn)
                          : null,
                    ),
                    if (txn.description?.isNotEmpty ?? false)
                      _field('Description', txn.description!),
                    if (shared)
                      _field(
                        'Split',
                        'Your share ${MoneyFormatter.magnitude(Money(txn.personalShareMinor ?? txn.amountMinor))} of ${MoneyFormatter.magnitude(txn.amount)}',
                      ),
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
                                if (!myShareDisputed) {
                                  final ok = await showLedgerConfirm(
                                    context,
                                    title: 'Dispute your share?',
                                    body:
                                        'Your share is removed from the balance with $splitWith '
                                        'and from your spending until it is resolved.',
                                    confirmLabel: 'Dispute',
                                    keepLabel: 'Keep it',
                                  );
                                  if (!ok) return;
                                }
                                final writer = ref.read(sharedWriterProvider);
                                if (writer == null) return;
                                try {
                                  await writer.setShareDispute(
                                    sharedExpense!,
                                    disputed: !myShareDisputed,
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
                                      'This reverses its effect on $acctLabel exactly once. '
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
                            : 'Part of a generated card statement — editing or deleting is blocked; record an adjustment on the current cycle instead.',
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

  Future<void> _pickPrivateTag(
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
